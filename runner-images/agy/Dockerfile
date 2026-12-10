ARG BASE_IMAGE=ghcr.io/t0ha/camelot-runner-base:latest

FROM ${BASE_IMAGE}

# Google Antigravity CLI (`agy`) ships as a standalone native binary.
# Its official installer (antigravity.google/cli/install.sh) always
# fetches whatever the release manifest currently calls "latest", so
# instead of piping it into bash, download one pinned release artifact
# per architecture and check it against the SHA-512 the release
# manifest published for it. Bumping the CLI means updating all four
# values below together (the manifests live at
# antigravity-cli-auto-updater-974169037036.us-central1.run.app/
# manifests/linux_<amd64|arm64>.json) and re-checking the
# `:antigravity_json` parser against the new version's output.
#
# The binary goes into /opt/agent-cli/bin (on PATH ahead of the asdf
# shims, owned by `agent`) rather than $HOME/.local/bin, because the
# runner's $HOME is a cache volume that would shadow it.
ARG AGY_RELEASE=1.5.28-5974023193100288
ARG AGY_SHA512_AMD64=011437903a2f6ecd91e7ad84730a8601429ae143efdbd3ffe1878147674bd5d083a692d6af5324dd85bb81806d7e78deacf0b97b2cb24e5a75711699597ebc11
ARG AGY_SHA512_ARM64=1e38c0ebd06af60180a5966bbae154679b96dd1532cb90e2ca812ca4b8f0ade8cee7d2fc81a8038424beadd3f557bfdc9b7f69db9ba9fe62806b169326f98d16
ARG TARGETARCH

RUN bash -euo pipefail -c ' \
      case "${TARGETARCH:-amd64}" in \
        amd64) dir=linux-x64; file=cli_linux_x64.tar.gz; sum=${AGY_SHA512_AMD64} ;; \
        arm64) dir=linux-arm; file=cli_linux_arm64.tar.gz; sum=${AGY_SHA512_ARM64} ;; \
        *) echo "unsupported arch: ${TARGETARCH}" >&2; exit 1 ;; \
      esac; \
      tmp=$(mktemp -d); \
      curl -fsSL -o "$tmp/agy.tar.gz" \
        "https://storage.googleapis.com/antigravity-public/antigravity-cli/${AGY_RELEASE}/${dir}/${file}"; \
      echo "${sum}  $tmp/agy.tar.gz" | sha512sum -c -; \
      tar -xzf "$tmp/agy.tar.gz" -C "$tmp" antigravity; \
      mkdir -p /opt/agent-cli/bin; \
      install -m 0755 "$tmp/antigravity" /opt/agent-cli/bin/agy; \
      rm -rf "$tmp"; \
      /opt/agent-cli/bin/agy --version'
