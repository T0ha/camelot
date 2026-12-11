%{
  title: "Setting up Antigravity",
  description: "Get a Gemini API key, add it as a credential, and pick Google Antigravity CLI for a task.",
  order: 3,
  published: true
}
---
# Setting up Antigravity

The Google Antigravity CLI (`agy`) is a supported Agent CLI on
🏰 Camelot AI, alongside [Claude Code](claude-code.md) and
[Codex](codex.md). It's the newest integration — **Claude Code is the
only Agent CLI that's fully integrated and tested** today.

## 1. Get an API key

Create a Gemini API key in [Google AI Studio](https://aistudio.google.com/apikey).
Antigravity on Camelot runs inside a runner container with no browser,
so a Google-account login isn't an option — an API key is the only
supported path.

## 2. Add it as a Credential

Open the avatar menu (top right) and choose **API keys** (any
signed-in user, not admin-only), or go to `/profile/api-keys`. Find the
**Gemini API key — Antigravity** row, paste the API key from step 1 and
click **Save**. Saving again replaces it; **Remove** deletes it.

Keys are encrypted at rest and shipped securely to the runner
container that executes your tasks. The `gemini_api_key` credential is
mapped to `GEMINI_API_KEY` (and `GOOGLE_API_KEY`) before the runner
starts — `agy` reads `GEMINI_API_KEY` when `modelProvider` is `"gemini"`.

## 3. Pick Antigravity on a task

When creating a task on the board, the **CLI Agent** dropdown lets you
choose which Agent CLI template runs it. Pick **Antigravity** — it's
pre-seeded, so there's nothing to configure per-project beyond having
the credential from step 2.

Each stage runs `agy` headless with `--output-format stream-json`,
`--settings '{"modelProvider":"gemini"}'` (so `agy` uses
`GEMINI_API_KEY` instead of prompting for OAuth sign-in), the prompt
passed to `-p`, and `--dangerously-skip-permissions` (there is no TTY
to approve tool requests at):

| Stage | Mode | Extra |
|-------|------|-------|
| planning | `--mode plan` | `--json-schema` — the planning result object |
| executing | `--mode accept-edits` | `--json-schema` — the executing result object |
| pr | `--mode accept-edits` | `--json-schema` — the pr result object |

Every stage ends with the result object described in
[Agent output contract](../agent-output-contract.md); Camelot never
parses the agent's prose.

`agy` has no `--append-system-prompt` flag, so each stage's system
prompt is prepended to the prompt itself. The text lives in the
`agy_planning_system_prompt`, `agy_execution_system_prompt` and
`agy_pr_system_prompt` templates at `/prompts`, where it can be edited
per project or per user.

## 4. Models

The template is pinned to `gemini-3.8-flash-high` by default, and the
offline list offers the Gemini models `agy` 1.5.28 accepts under
`modelProvider: "gemini"`:

- `gemini-4-neon-high`, `gemini-4-neon-xhigh`, `gemini-4-neon-medium`, `gemini-4-neon-low`
- `gemini-4-carbon-high`, `gemini-4-carbon-medium`, `gemini-4-carbon-low`
- `gemini-4-hydrogen-high`, `gemini-4-hydrogen-xhigh`, `gemini-4-hydrogen-medium`, `gemini-4-hydrogen-low`
- `gemini-4-argon-high`, `gemini-4-argon-medium`, `gemini-4-argon-low`
- `gemini-3.8-flash-high`, `gemini-3.8-flash-medium`, `gemini-3.8-flash-low`
- `gemini-3.7-flash-high`, `gemini-3.7-flash-medium`, `gemini-3.7-flash-low`
- `gemini-3.6-flash-high`, `gemini-3.6-flash-medium`, `gemini-3.6-flash-low`
- `gemini-3.1-pro-high`, `gemini-3.1-pro-low`

The template ships with an empty **Model discovery probe** (`{}`), so the
**Model** dropdown always offers this pinned list. The only HTTP model
listing a Gemini key can reach is Google's Gemini API catalog
(`GET https://generativelanguage.googleapis.com/v1beta/models`). It
lists ids such as `gemini-3.8-flash`, not the effort-suffixed ids
`agy --model` takes, so a card pinned to one of its ids could fail on
every run. `agy models` prints the CLI's own list, but it is a CLI
command rather than an HTTP call, so Camelot can't ask it per user.

If you have confirmed that the Gemini API ids work with your `agy`
version, you can opt in to live discovery at `/agents` with:

```json
{
  "strategy": "http_models_endpoint",
  "url": "https://generativelanguage.googleapis.com/v1beta/models",
  "auth": "google",
  "credential_kind": "gemini_api_key",
  "list_key": "models",
  "id_key": "name",
  "strip_prefix": "models/",
  "include": "^gemini-"
}
```

Camelot then calls that endpoint with the credential that will run the
task (on the `x-goog-api-key` header) and uses the answer instead of the
pinned list. When the call can't answer (no key, Google unreachable, key
refused), the dropdown falls back to the pinned list. Answers are cached
for an hour (a minute if the call failed), per user and key.

## 5. Admin: tuning the template

Workspace admins can review or tune the Antigravity template at
`/agents` (admin-only):

- **Model discovery probe** — empty by default; see the opt-in JSON
  above. `auth` is `google`; `strip_prefix` trims `models/`; `include`
  filters ids.
- **Available models** / **Default model** — the pinned list and the
  model used when a task doesn't pick one. Once you set a probe, the
  per-row **Check models** action shows what your own key is entitled
  to, and **Pin these** copies it here only when you ask.
- **Permission args by stage** — the per-stage flags in the table
  above.

## 6. Self-hosted: runner image

- **Docker / Swarm backends** run `agy` inside the project's runner
  container. The `ghcr.io/t0ha/camelot-runner-agy:latest` image is
  built from `runner-images/agy/Dockerfile`. Instead of running
  Google's install script (which always fetches the latest release),
  it downloads one pinned `agy` release (1.5.28) per architecture,
  checks the SHA-512 Google publishes for it, and installs the binary
  as `/opt/agent-cli/bin/agy`. To move to a newer release, update the
  `AGY_RELEASE` and `AGY_SHA512_*` build args together. Build it locally with:

  ```sh
  docker build \
    --build-arg BASE_IMAGE=ghcr.io/t0ha/camelot-runner-base:latest \
    -t ghcr.io/t0ha/camelot-runner-agy:latest runner-images/agy
  ```

- **Local dev (`LocalPort` backend)** runs the CLI directly on the host
  running Camelot, so `agy` must be installed and on `PATH` there too.
  Because the seeded template skips `agy`'s permission prompts on the
  assumption that a throwaway container is the sandbox, running it
  under `LocalPort` gives it unprompted access to whatever checkout
  it's pointed at — tighten `permission_args_by_stage` at `/agents`
  (or per-project) before doing that.

## Troubleshooting

- **`antigravity error: …` on the task** — the run's closing result
  event reported a status other than `SUCCESS`; the message after the
  colon is what `agy` returned.
- **401 / 403 from the model probe or the CLI** — check the key is
  stored as `gemini_api_key` and is still valid in AI Studio.
- **Model rejected** — the task's model isn't available to your key;
  pick another, or adjust **Available models** at `/agents`.

---

See also: [Setting up Claude Code](claude-code.md) ·
[Setting up Codex](codex.md) ·
[Get Started with Camelot Cloud](../cloud/get-started.md)
