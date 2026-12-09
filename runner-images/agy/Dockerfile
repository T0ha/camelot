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
ARG AGY_RELEASE=1.5.27-6126849739325440
ARG AGY_SHA512_AMD64=10e4b681c388e020d56f25e07c1838d5dee2a23a57b2cd36bc354c02a58d212b6cbc3b0b7e713c8acd697ac1e74317abbd60aeebb6351ae21c3a158c7ecef8be
ARG AGY_SHA512_ARM64=a3fd0c0844122e9c49471dca97064a34767291243466465be87ade0a258c2f3f36b206b3d0b3c4d281464a8541f56f8675c179952bb258b75d018b95e4d2bf23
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
