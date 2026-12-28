ARG BASE_IMAGE=ghcr.io/t0ha/camelot-runner-base:latest

FROM ${BASE_IMAGE}

# OpenCode CLI ships as the npm package `@opencode/cli`. It has one
# optional dependency per platform (`@opencode/cli-linux-arm64`,
# `-linux-x64`, …), and a postinstall that copies the right native
# binary over `bin/opencode.exe`, so scripts must run (no
# --ignore-scripts). The result is a native binary, not a node script,
# so there is no shebang to pin. The version is pinned because the
# `:opencode_jsonl` parser, the managed config below, and the free model
# list in Camelot.Agents.OpenCodeDefaults were all checked against it.
#
# It installs under /opt/agent-cli (on PATH ahead of the asdf shims,
# owned by `agent`) rather than $HOME, because the runner's $HOME is a
# cache volume that would shadow it.
ARG OPENCODE_VERSION=2.5.1

RUN bash -c "npm install --prefix /opt/agent-cli -g @opencode/cli@${OPENCODE_VERSION} \
          && /opt/agent-cli/bin/opencode --version"

# Camelot-managed config: every permission is an explicit allow or
# deny (never `ask`), the `question` tool is denied, and the read-only
# `camelot-plan` agent that planning runs select with `--agent` is
# defined here. See docs/agents/opencode.md.
COPY --chown=agent:agent opencode.json /opt/agent-cli/opencode/opencode.json

# Load only the managed config: ignore a cloned repository's own
# opencode.json, plugins and agents, which could otherwise widen
# permissions or redefine `camelot-plan`. The agent template sets the
# same values; setting them here keeps the image locked down even if
# they are cleared at /agents.
ENV OPENCODE_CONFIG_DIR=/opt/agent-cli/opencode \
    OPENCODE_DISABLE_PROJECT_CONFIG=1 \
    OPENCODE_DISABLE_AUTOUPDATE=1
