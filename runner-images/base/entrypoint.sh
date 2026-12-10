#!/usr/bin/env bash
# Camelot runner entrypoint.
#
# Idempotent boot:
#   1. Materialise /run/secrets/<kind> into the right dotfile.
#   2. Merge image-baked MCPs with PROJECT_MCP_CONFIG_JSON.
#   3. If BOOTSTRAP=1, run the command and exit (no clone).
#   4. Else, clone REPO_URL into /workspace, asdf install, exec command.
#
# The cache volume at /home/agent is treated as disposable — every step
# below works fine on an empty volume.

set -euo pipefail

log() { printf '[entrypoint] %s\n' "$*" >&2; }

# Machine-readable counterpart to log(). The collector tails
# `camelot-task-<uuid>` containers, so each stage prints one line that
# joins the container's output back to a task.
#
# It deliberately does NOT use the `[entrypoint] ` prefix:
# `Camelot.Runtime.Runner.Swarm.ProvisionMonitor.entrypoint_line/1`
# takes the last such line and renders it to the user verbatim as the
# task page's progress line, where a uuid and a stage token read as a
# leak rather than as a status.
log_stage() {
  printf '[camelot] task_id=%s stage=%s\n' "${CAMELOT_TASK_ID:-unknown}" "$1" >&2
}

# Per-task containers boot once with this entrypoint, then sleep.
# Per-session `docker exec` invocations bypass entrypoint.sh and
# inherit only the container's create-time env — so they don't see
# anything `materialise_secrets` exports here. We mirror each export
# to /tmp/camelot.env (sourced by /exec-wrapper.sh) so subsequent
# execs get the same credentials.
CAMELOT_ENV_FILE="/tmp/camelot.env"
CAMELOT_READY_FILE="/tmp/camelot-ready"

persist_env() {
  printf 'export %s=%q\n' "$1" "$2" >> "$CAMELOT_ENV_FILE"
}

materialise_secrets() {
  # Source 1: Swarm secrets at /run/secrets/<kind> — used in the
  # Swarm backend. Source 2: env vars (canonical for known CLI tools
  # plus CAMELOT_SECRET_<KIND> for anything else) — used in the
  # DockerEngine / LocalPort backends. Both paths are idempotent.

  local secrets_dir=/run/secrets
  if [ -d "$secrets_dir" ]; then
    local f kind
    for f in "$secrets_dir"/*; do
      [ -f "$f" ] || continue
      kind="$(basename "$f")"
      materialise_one "$kind" "$(cat "$f")"
    done
  fi

  # Canonical env vars set by the DockerEngine runner.
  [ -n "${ANTHROPIC_API_KEY:-}" ] && materialise_one claude_api_key   "$ANTHROPIC_API_KEY"
  [ -n "${OPENAI_API_KEY:-}"    ] && materialise_one openai_api_key   "$OPENAI_API_KEY"
  [ -n "${GEMINI_API_KEY:-}"    ] && materialise_one gemini_api_key   "$GEMINI_API_KEY"
  [ -n "${GH_TOKEN:-}"          ] && materialise_one github_app_token "$GH_TOKEN"

  # Generic CAMELOT_SECRET_* env var fallback for kinds without a
  # natural canonical env var (claude_oauth, ssh_private_key, generic).
  #
  # Iterate variable NAMES via compgen and look up values with bash
  # indirect expansion — `env | while read` would split multi-line
  # values (e.g. OpenSSH private keys) at the first newline.
  local var kind
  while IFS= read -r var; do
    case "$var" in
      CAMELOT_SECRET_*)
        kind="$(printf '%s' "${var#CAMELOT_SECRET_}" | tr '[:upper:]' '[:lower:]')"
        materialise_one "$kind" "${!var}"
        ;;
    esac
  done < <(compgen -e)
}

# Codex reads its credentials from $CODEX_HOME/auth.json, never from
# OPENAI_API_KEY. With the key only in the environment every request
# goes out unauthenticated and the CLI reports
#
#   401 Unauthorized: Missing bearer or basic authentication in header
#
# which reads as a bad key rather than an unused one. `codex login
# --with-api-key` takes the key on stdin, so it never lands in argv or
# `ps`. No-op in images without the CLI (base, elixir, python).
codex_login() {
  command -v codex >/dev/null 2>&1 || return 0

  if printf '%s' "$1" | codex login --with-api-key >/dev/null 2>&1; then
    log "codex login: authenticated from the mounted API key"
  else
    log "codex login failed; Codex runs will 401"
  fi
}

# Kimi Code has no API-key env var or `login --with-api-key`: `kimi
# login` is a device-code OAuth flow. Instead the key goes into
# $KIMI_CODE_HOME/config.toml as a provider, with a `kimi-code/<id>`
# model alias for every id the key may use — the alias form `kimi
# login` itself writes, which `-m` names (see
# Camelot.Agents.KimiDefaults).
#
# One Camelot credential takes either a Kimi Code Console key or a Kimi
# Open Platform key, so the endpoint is probed: the first base URL
# whose /models answers 200 for the key wins. KIMI_BASE_URL (agent
# env_vars or a project override) skips the probe, for gateways.
#
# No-op in images without the CLI.
KIMI_CANDIDATE_BASE_URLS=(
  "https://api.kimi.ai/coding/v1"
  "https://api.moonshot.ai/v1"
  "https://api.kimi.com/coding/v1"
  "https://api.moonshot.cn/v1"
)

# Prints the /models body for base URL $1 and key $2; fails unless the
# endpoint answered 2xx. The key goes in via a curl config on stdin so
# it never lands in argv or `ps`.
kimi_models() {
  printf 'header = "Authorization: Bearer %s"\n' "$2" \
    | curl -fsS -m 10 -K - "$1/models" 2>/dev/null
}

# TOML basic-string escaping for a value we write verbatim.
kimi_toml_string() {
  local s="${1//\\/\\\\}"
  printf '"%s"' "${s//\"/\\\"}"
}

kimi_configure() {
  command -v kimi >/dev/null 2>&1 || return 0

  local key="$1" base_url="${KIMI_BASE_URL:-}" body="" candidate

  if [ -n "$base_url" ]; then
    body="$(kimi_models "$base_url" "$key" || true)"
  else
    for candidate in "${KIMI_CANDIDATE_BASE_URLS[@]}"; do
      if body="$(kimi_models "$candidate" "$key")"; then
        base_url="$candidate"
        break
      fi
    done
  fi

  if [ -z "$base_url" ]; then
    log "kimi: no endpoint accepted the mounted key; Kimi runs will 401"
    # Fall back to the CLI's env-only model config so a run fails with
    # its own clear 401 rather than "model not configured".
    export KIMI_MODEL_NAME=k3 KIMI_MODEL_API_KEY="$key" \
      KIMI_MODEL_BASE_URL="${KIMI_CANDIDATE_BASE_URLS[0]}"
    persist_env KIMI_MODEL_NAME k3
    persist_env KIMI_MODEL_API_KEY "$key"
    persist_env KIMI_MODEL_BASE_URL "${KIMI_CANDIDATE_BASE_URLS[0]}"
    return 0
  fi

  # Tolerant of a listing shape we haven't seen: no ids means the
  # pinned list, the same fallback Camelot's model dropdown uses.
  local ids
  ids="$(printf '%s' "$body" | jq -r '.data[]?.id // empty' 2>/dev/null || true)"
  [ -n "$ids" ] || ids="$(printf '%s\n' k3 k3.1-pro k3.1-pro-highspeed k3-256k \
    kimi-for-coding kimi-for-coding-highspeed)"

  local default_id
  if grep -qx k3 <<< "$ids"; then
    default_id=k3
  else
    default_id="$(head -n 1 <<< "$ids")"
  fi

  local home="${KIMI_CODE_HOME:-$HOME/.kimi-code}" id
  mkdir -p "$home"
  (
    umask 077
    {
      printf 'default_model = %s\n\n' "$(kimi_toml_string "kimi-code/$default_id")"
      printf '[providers.camelot]\ntype = "kimi"\n'
      printf 'base_url = %s\n' "$(kimi_toml_string "$base_url")"
      printf 'api_key = %s\n' "$(kimi_toml_string "$key")"
      while IFS= read -r id; do
        [ -n "$id" ] || continue
        printf '\n[models.%s]\n' "$(kimi_toml_string "kimi-code/$id")"
        printf 'provider = "camelot"\nmodel = %s\n' "$(kimi_toml_string "$id")"
        printf 'max_context_size = 262144\n'
      done <<< "$ids"
    } > "$home/config.toml"
  )
  log "kimi: configured against $base_url"
}

# `agy` ignores GEMINI_API_KEY and waits for browser OAuth unless
# modelProvider is set to "gemini" in settings.json (or passed via
# --settings). Setting it here covers manual or pre-migration runs
# inside the runner container too. No-op in images without the CLI.
agy_configure() {
  command -v agy >/dev/null 2>&1 || return 0

  local dir="$HOME/.gemini/antigravity-cli"
  local settings="$dir/settings.json"
  mkdir -p "$dir"
  if [ -f "$settings" ]; then
    local tmp
    tmp="$(jq '. + {"modelProvider": "gemini"}' "$settings" 2>/dev/null \
      || printf '{"modelProvider":"gemini"}\n')"
    printf '%s\n' "$tmp" > "$settings"
  else
    printf '{"modelProvider":"gemini"}\n' > "$settings"
  fi
}

materialise_one() {
  local kind="$1"
  local value="$2"
  case "$kind" in
    claude_api_key)
      case "$value" in
        sk-ant-oat*)
          unset ANTHROPIC_API_KEY
          export CLAUDE_CODE_OAUTH_TOKEN="$value"
          persist_env CLAUDE_CODE_OAUTH_TOKEN "$value"
          ;;
        *)
          export ANTHROPIC_API_KEY="$value"
          persist_env ANTHROPIC_API_KEY "$value"
          ;;
      esac
      ;;
    openai_api_key|codex_api_key)
      export OPENAI_API_KEY="$value"
      persist_env OPENAI_API_KEY "$value"
      codex_login "$value"
      ;;
    gemini_api_key)
      export GEMINI_API_KEY="$value"
      export GOOGLE_API_KEY="$value"
      persist_env GEMINI_API_KEY "$value"
      persist_env GOOGLE_API_KEY "$value"
      agy_configure
      ;;
    kimi_api_key)
      kimi_configure "$value"
      ;;
    github_app_token)
      export GH_TOKEN="$value"
      export GITHUB_TOKEN="$value"
      persist_env GH_TOKEN "$value"
      persist_env GITHUB_TOKEN "$value"
      # Neither this nor the old PAT path wires up plain `git`
      # (clone/push over HTTPS) on their own — only `gh` CLI calls
      # pick up GH_TOKEN automatically. `gh auth setup-git` installs
      # a git credential helper for github.com (and any GH_HOST) so
      # `git clone`/`git push` over HTTPS also authenticate.
      gh auth setup-git || log "gh auth setup-git failed; git HTTPS auth may not work"
      # A GitHub App gives us an HTTPS installation token, never an SSH
      # key. When a project's clone URL is `git@github.com:…` (or
      # `ssh://git@github.com/…`) the transport would go over SSH and
      # need the user's per-user key registered on GitHub — which App
      # users haven't done. Rewrite GitHub SSH URLs to HTTPS so every
      # git op (clone here, plus fetch/push the agent runs) resolves
      # over HTTPS and authenticates with the token via the helper
      # above. Only applied when a token is present; the mounted SSH
      # key still serves non-GitHub hosts and GitHub without an App.
      # --unset-all first keeps this idempotent across container boots
      # on a persisted /home/agent cache volume.
      git config --global --unset-all url."https://github.com/".insteadOf 2>/dev/null || true
      git config --global --add url."https://github.com/".insteadOf "git@github.com:"
      git config --global --add url."https://github.com/".insteadOf "ssh://git@github.com/"
      ;;
    ssh_private_key)
      mkdir -p "$HOME/.ssh"
      # OpenSSH requires the PEM file to end with a newline; reject as
      # "invalid format" / "error in libcrypto" otherwise. Strip a
      # trailing newline if the source already has one, then re-add
      # exactly one — idempotent across sources that do and don't.
      printf '%s\n' "${value%$'\n'}" > "$HOME/.ssh/id_ed25519"
      chmod 600 "$HOME/.ssh/id_ed25519"
      ssh-keyscan -t ed25519 github.com >> "$HOME/.ssh/known_hosts" 2>/dev/null || true
      ;;
    generic)
      :
      ;;
    *)
      log "unknown secret kind: $kind"
      ;;
  esac
}

merge_mcp_config() {
  local defaults=/etc/camelot/mcp.defaults.json
  local out="$HOME/.config/camelot/mcp.json"

  mkdir -p "$(dirname "$out")"

  if [ -n "${PROJECT_MCP_CONFIG_JSON:-}" ]; then
    # Resolve ${credential:<kind>} placeholders. Each placeholder is
    # replaced with the value of /run/secrets/<kind> if present.
    local resolved
    resolved="$(printf '%s' "$PROJECT_MCP_CONFIG_JSON" | \
      awk '
        function read_file(p,   line, out) {
          out = ""
          while ((getline line < p) > 0) out = out line
          close(p)
          return out
        }
        {
          line = $0
          while (match(line, /\${credential:[a-z_]+}/)) {
            placeholder = substr(line, RSTART, RLENGTH)
            kind = substr(placeholder, 14, RLENGTH - 14)
            secret = read_file("/run/secrets/" kind)
            line = substr(line, 1, RSTART - 1) secret substr(line, RSTART + RLENGTH)
          }
          print line
        }')"
    printf '%s' "$resolved" > "$out"
  else
    cp "$defaults" "$out"
  fi
}

clone_workspace() {
  local url="${REPO_URL:-}"
  local branch="${REPO_BRANCH:-}"

  [ -n "$url" ] || { log "no REPO_URL set; skipping clone"; return 0; }

  log_stage clone
  log "cloning $url into /workspace"
  cd /workspace
  if [ -n "$branch" ]; then
    git clone --depth 50 --branch "$branch" "$url" .
  else
    git clone --depth 50 "$url" .
  fi
}

fetch_attachments() {
  [ -n "${ATTACHMENTS_JSON:-}" ] || return 0

  local dir="/workspace/.camelot/attachments"
  mkdir -p "$dir"

  printf '%s' "$ATTACHMENTS_JSON" | jq -c '.[]' | while IFS= read -r entry; do
    local filename url
    filename="$(printf '%s' "$entry" | jq -r '.filename')"
    url="$(printf '%s' "$entry" | jq -r '.url')"
    log "fetching attachment $filename"
    curl -fsSL "$url" -o "$dir/$filename" || log "failed to fetch attachment $filename"
  done
}

install_repo_languages() {
  cd /workspace
  if [ -f .tool-versions ]; then
    log "asdf install (from .tool-versions)"
    # Best-effort — don't fail the run if a plugin is missing.
    asdf install || log "asdf install reported errors; continuing"
  fi
}

mark_ready() {
  touch "$CAMELOT_READY_FILE"
}

# Seed $HOME files that would otherwise be hidden by the per-task profile
# volume mounted at /home/agent. The image bakes immutable defaults under
# /opt; this seeds the mutable per-user view on first boot.
seed_home() {
  if [ ! -f "$HOME/.tool-versions" ] && [ -f /opt/asdf/default-tool-versions ]; then
    cp /opt/asdf/default-tool-versions "$HOME/.tool-versions"
  fi
}

main() {
  source "${ASDF_DIR:-/opt/asdf}/asdf.sh" 2>/dev/null || true
  seed_home

  # Truncate any stale env from a previous container lifecycle (only
  # relevant if /tmp is somehow persisted; defensive).
  : > "$CAMELOT_ENV_FILE"

  log_stage boot

  materialise_secrets
  merge_mcp_config

  if [ "${BOOTSTRAP:-0}" = "1" ]; then
    log "bootstrap mode; running command without clone"
    mark_ready
    exec "$@"
  fi

  clone_workspace
  fetch_attachments
  install_repo_languages
  mark_ready

  log "exec: $*"
  exec "$@"
}

main "$@"
