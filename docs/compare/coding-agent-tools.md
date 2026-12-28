%{
  title: "Camelot AI vs Vibe Kanban, Pi, Oh My Pi and OpenRig",
  description: "Camelot AI compared with Vibe Kanban, Pi, Oh My Pi and OpenRig: where each runs, which agents it drives, isolation, self-hosting and licence, with sources.",
  order: 4,
  published: true
}
---
# Camelot AI vs Vibe Kanban, Pi, Oh My Pi and OpenRig

Camelot AI is the one of these five that waits for you to approve the
plan on the GitHub issue before any code is written, and runs each
agent in its own container.

Camelot AI Cloud is free during beta and starts with **Sign in with GitHub** at
[app.camelotai.tech](https://app.camelotai.tech/sign-in?utm_source=docs&utm_medium=content&utm_campaign=background-agents&utm_content=compare)
(the planned price after beta is $20 per user per month, 2 tasks in parallel,
models on your own subscription). Hosting it yourself? See
[Cluster runners](../self-hosting/cluster-runners.md).

| | Camelot AI | Pi | OMP | OpenRig | Vibe Kanban |
|---|---|---|---|---|---|
| **What it runs on** | A web app: Camelot AI Cloud (EU and US) or your own servers; each agent runs in a Docker container ([landing](https://camelotai.tech/)) | A terminal CLI on macOS, Linux or Windows, Node.js 22.19+ ([README](https://github.com/earendil-works/pi/blob/main/README.md)) | A terminal CLI on macOS, Linux or Windows, a prebuilt binary or Bun 1.4.4+ ([README](https://github.com/can1357/oh-my-pi/blob/main/README.md)) | A local daemon, CLI and terminal UI built on tmux, macOS or Linux (WSL2 on Windows) ([README](https://github.com/mvschwarz/openrig/blob/main/README.md)) | A local web app started with `npx vibe-kanban` ([README](https://github.com/BloopAI/vibe-kanban/blob/main/README.md)) |
| **Which agents it drives** | Claude Code (fully supported), Kimi Code (supported), Codex (supported, less tested); Antigravity in progress ([landing](https://camelotai.tech/)) | It is the agent: calls model providers directly (OpenAI, Anthropic, Google and others) | It is the agent: 60+ providers, by API key or subscription login | Claude Code and Codex, with Pi and OMP seats | 10+ agents, including Claude Code, Codex, Gemini CLI, GitHub Copilot, Amp, Cursor and OpenCode |
| **Where work is reviewed** | Plan as a comment on the GitHub issue (`/approve` or 👍), then the PR; the board shows every run ([guide](../guides/github-issues-workflow.md)) | Chat in the terminal; no plan mode built in | Chat in the terminal, with a plan mode role, `/review` by reviewer subagents and an advisor model | Through a lead agent and reviewer seats in the terminal UI | Kanban issues for the plan, diff review with inline comments in the UI, then a PR on GitHub |
| **Isolation per run** | One fresh container per agent run; the repo is cloned into an ephemeral `/workspace` ([self-hosting doc](../self-hosting/local-docker-runners.md)) | None built in: runs with your user's permissions; containerising is documented as an option | Subagent tasks in isolated worktrees or copy-on-write workspaces | A tmux session per seat; no sandbox stated; default permissions are broad | A workspace per task with its own branch, terminal and dev server, on git worktrees |
| **Self-hosting** | Yes, free; or Camelot AI Cloud ([self-hosting doc](../self-hosting/cluster-runners.md)) | Runs locally; no server | Runs locally; no server | Runs locally | Runs locally; a guide to host your own cloud instance |
| **Usage-limit handling** | Weekly cap, run windows, deadlines; a task pauses on "limit reached" and resumes; Claude Code usage read automatically, others entered by hand ([docs](../guides/usage-scheduling.md)) | not stated | Fallback chains on 429 or quota errors, and round-robin keys per provider | Records available Claude rate-limit data; handling not stated | not stated |
| **Licence** | GPL-2.0 ([repo](https://github.com/T0ha/camelot)) | MIT ([repo](https://github.com/earendil-works/pi)) | MIT ([repo](https://github.com/can1357/oh-my-pi)) | Apache-2.0 ([repo](https://github.com/mvschwarz/openrig)) | Apache-2.0 ([repo](https://github.com/BloopAI/vibe-kanban)) |
| **Requirements to start** | Cloud: GitHub sign-in, the GitHub App on the repos you pick, a Claude, Kimi or Codex key. Self-host: Elixir 1.15+, PostgreSQL 14+, Docker, an agent CLI ([README](https://github.com/T0ha/camelot/blob/main/README.md)) | Node.js 22.19+ and a subscription or API key | The installer (or Bun 1.4.4+) and a provider login | Node.js 22 or 24, tmux, macOS or Linux, Claude Code or Codex signed in | Node.js for `npx` and one coding agent already signed in |

## Where the others are ahead

- **Models and agents.** Pi and OMP reach far more providers, and
  Vibe Kanban drives 10+ agent CLIs. Camelot AI drives three.
- **Nothing to host.** All four run on your machine with no server
  and no account. Camelot AI needs Cloud sign-in or a self-hosted
  server with PostgreSQL and Docker.
- **Teams of agents.** OpenRig and OMP coordinate several agents on
  one job (a lead, builders, reviewers). Camelot AI runs one agent
  per card.
- **Review in the tool.** Vibe Kanban has inline diff comments and a
  built-in browser preview. Camelot AI reviews on GitHub.

## Where Camelot AI differs

The plan is approved on the GitHub issue before code is written,
every run gets its own container, and scheduling works around your
usage limit.

Camelot AI Cloud is free during beta and starts with **Sign in with GitHub** at
[app.camelotai.tech](https://app.camelotai.tech/sign-in?utm_source=docs&utm_medium=content&utm_campaign=background-agents&utm_content=compare)
(the planned price after beta is $20 per user per month, 2 tasks in parallel,
models on your own subscription).

Checked on 15 December 2026.
