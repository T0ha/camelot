# 🏰 Camelot AI

> Run your AI agents in the background, not on your laptop.

<p align="center">
  <a href="https://camelotai.tech?utm_source=github&utm_medium=readme&utm_campaign=hero">
    <img src="https://img.shields.io/badge/Website-camelotai.tech-blue?style=flat-square" alt="Website">
  </a>
  <img src="https://img.shields.io/badge/Elixir-1.15+-purple?style=flat-square" alt="Elixir">
  <img src="https://img.shields.io/badge/Phoenix-1.8-orange?style=flat-square" alt="Phoenix">
  <img src="https://img.shields.io/badge/version-0.1.0--alpha-blue?style=flat-square" alt="Version">
  <img src="https://img.shields.io/github/license/T0ha/camelot?style=flat-square" alt="License">
  <img src="https://img.shields.io/badge/PRs-welcome-brightgreen?style=flat-square" alt="PRs Welcome">
  <a href="https://ko-fi.com/war1and">
    <img src="https://img.shields.io/badge/Ko--fi-support-FF5E5B?style=flat-square&logo=ko-fi&logoColor=white" alt="Support on Ko-fi">
  </a>
</p>

<p align="center">
  <a href="https://trendshift.io/repositories/27720?utm_source=trendshift-badge&amp;utm_medium=badge&amp;utm_campaign=badge-trendshift-27720" target="_blank" rel="noopener noreferrer"><img src="https://trendshift.io/api/badge/trendshift/repositories/27720/daily?language=Elixir" alt="T0ha%2Fcamelot | Trendshift" width="250" height="55"/></a>
</p>

🏰 Camelot AI is an open-source agent harness that runs Claude Code, Codex, Kimi Code,
Antigravity and OpenCode on your GitHub issues, each in its own container. It schedules runs around
your subscription limits, and no code is written until you approve the plan. Nothing
merges without your review.

**Try it without installing anything:**
[Camelot AI Cloud](https://app.camelotai.tech/sign-in?utm_source=github&utm_medium=readme&utm_campaign=cloud)
is free during the public beta. Or self-host the open-source core below. It's the
same code.

<p align="center">
  <img src="priv/static/images/screenshot.png" alt="Camelot AI kanban board" width="800">
</p>

## How It Works

1. **Create tasks** on a kanban board — or sync them from GitHub Issues
2. **AI agents pick up tasks**, write a plan, and wait for your approval
3. **You approve the plan** — agents execute it and open a PR
4. **Watch it happen** in real-time with live session streaming
5. **Review the PR**, merge, done — agents handle reviewer comments and CI failures too

## Features

- **Kanban board** — 6-stage workflow: todo, planning, executing, pr, done, cancelled. Set priorities, track state at a glance.
- **Multi-agent coordination** — Run Claude Code, Kimi Code, Codex, Antigravity and OpenCode agents in parallel across projects. Priority-based task dispatch.
- **Human-in-the-loop** — Agents propose plans before writing code. You approve before anything ships. No surprise commits.
- **GitHub-native** — Sync issues as tasks, track PRs, monitor CI checks. Tasks auto-complete when PRs merge.
- **Customizable prompts** — Per-project prompt templates with `{{variable}}` interpolation. Tune agent behavior to match your conventions.
- **Tool permissions** — Whitelist which CLI tools agents can use. Full control over agent capabilities.
- **Real-time streaming** — Watch agent output live via WebSocket. Full session logs for every execution.
- **Self-hosted** — Your code never leaves your infrastructure. PostgreSQL on your servers. No SaaS dependency.
- **Magic link auth** — No passwords to manage. Email-based authentication out of the box.

## Tech Stack

| Component | Technology |
|-----------|-----------|
| Backend | Elixir, Phoenix LiveView 1.1 |
| Data layer | Ash Framework 3.0 |
| Database | PostgreSQL (via Ecto + AshPostgres) |
| Background jobs | Oban |
| Real-time | Phoenix PubSub + WebSocket |
| Frontend | Phoenix LiveView + Tailwind CSS v4 |
| Auth | AshAuthentication (magic link) |
| HTTP client | Req |

## Getting Started

### Prerequisites

- Elixir >= 1.15 and Erlang/OTP (use [asdf](https://asdf-vm.com/) or [mise](https://mise.jdx.dev/) for version management)
- PostgreSQL >= 14
- An SSH key is auto-provisioned per user; a GitHub App is optional and
  admin-configured for PR/issue polling — see
  [`docs/self-hosting/github-app.md`](docs/self-hosting/github-app.md)
- At least one agent CLI installed: [Claude Code](https://docs.anthropic.com/en/docs/claude-code), [Kimi Code](https://docs.camelotai.tech/agents/kimi-code), [Codex](https://github.com/openai/codex), [Google Antigravity](docs/agents/antigravity.md) (`agy`) or [OpenCode](docs/agents/opencode.md) (`opencode`, no API key needed: runs free models)

### Installation

```bash
# Clone the repo
git clone https://github.com/T0ha/camelot.git
cd camelot

# Install dependencies, create DB, run migrations, build assets
mix setup

# Generate a secret key
mix phx.gen.secret
# Set it as SECRET_KEY_BASE in your environment

# Start the server
iex -S mix phx.server
```

Visit [`localhost:4000`](http://localhost:4000).

### First Steps

1. Sign in with a magic link sent to your email
2. Create a project pointing to a local git repository
3. Create a task, pick a CLI Agent (Claude Code, Kimi Code, Codex, Antigravity or OpenCode) from the
   dropdown, and watch it flow through the board

See [Get Started](https://docs.camelotai.tech/cloud/get-started) (source:
[`docs/cloud/get-started.md`](docs/cloud/get-started.md)) for a full
walkthrough from first login to your first merged PR.

**Coming from another tool?** Moving to Camelot AI takes about 10 minutes:
see the guides for [Vibe Kanban](https://docs.camelotai.tech/migration/from-vibe-kanban),
[Cline Kanban](https://docs.camelotai.tech/migration/from-cline-kanban) and
[GitHub Copilot coding agent](https://docs.camelotai.tech/migration/from-copilot-coding-agent).

## Configuration

Key environment variables (see `config/runtime.exs` for full details):

| Variable | Description | Required |
|----------|-------------|----------|
| `DATABASE_URL` | PostgreSQL connection string | Production (optional override in dev/test) |
| `SECRET_KEY_BASE` | Cookie signing secret (`mix phx.gen.secret`) | Production |
| `PHX_HOST` | Application hostname | Production |
| `PORT` | HTTP port (default: 4000) | No |
| `POOL_SIZE` | Database pool size (default: 10) | No |
| `REGISTRATION_ENABLED` | When `false`, new sign-ups are blocked; existing users can still sign in (default: `true`) | No |
| `MAGIC_LINK_ENABLED` | When `false`, email magic-link sign-in is disabled (requests, mailed links and the sign-in form); GitHub login remains. Make sure the GitHub App is configured first (default: `true`) | No |
| `GITHUB_APP_*` | GitHub App integration (`GITHUB_APP_ID`, `_SLUG`, `_CLIENT_ID`, `_CLIENT_SECRET`, `_PRIVATE_KEY_B64`, `_WEBHOOK_SECRET`) — see [`docs/self-hosting/github-app.md`](docs/self-hosting/github-app.md) | No (opt-in per deployment) |

### Bootstrapping users

When `REGISTRATION_ENABLED=false` (invite-only mode), the sign-in screen rejects unknown emails. Use the mix task to add users — the first invocation creates an admin who can then add more users from `/admin/users`:

```sh
# First admin (bootstrap)
mix camelot.create_user me@example.com

# Subsequent users
mix camelot.create_user teammate@example.com --role user
```

Inside a release:

```sh
bin/camelot eval 'Mix.Tasks.Camelot.CreateUser.run(["me@example.com"])'
```

## Architecture

```
Agent CLI ──→ Tasks ──→ Sessions
                 │
Projects ────────┤
                 │
           PromptTemplates
```

- **Projects** map to local git repositories with optional GitHub integration
- **Agent CLI** configs wrap a CLI tool (Claude Code, Kimi Code, Codex, Antigravity or OpenCode) — executable, args, parser, runner image — configured once (admin-only) and picked per task
- **Tasks** pick a fixed Agent CLI at creation and flow through a state machine: draft → todo → planning → executing → pr → done
- **Sessions** record each execution of a task, driven by a `TaskRunner` process, with full output logs
- **Prompt Templates** are customizable per-project with variable interpolation

Key modules: `Camelot.Board.Task`, `Camelot.Agents.Agent`,
`Camelot.Runtime.TaskRunner`, `Camelot.Projects.Project`,
`Camelot.Prompts.PromptTemplate`

## Development

```bash
mix test              # Run tests
mix format            # Format code
mix credo             # Lint
mix dialyzer          # Type checking
mix precommit         # All checks before committing
```

See `CLAUDE.md` and `AGENTS.md` for AI-assisted development guidelines.

## Deployment

🏰 Camelot AI is a standard Phoenix application. See the
[Phoenix deployment guides](https://hexdocs.pm/phoenix/deployment.html)
for general instructions.

Run `docker compose up` to deploy with the included `Dockerfile` and
`docker-compose.yml`.

## Roadmap

- [x] Kanban board with full task lifecycle
- [x] Claude Code and Codex agent support
- [x] Kimi Code agent support
- [x] Google Antigravity agent support
- [x] OpenCode agent support (keyless free models)
- [x] Usage-aware scheduling (weekly / monthly caps, run windows)
- [x] GitHub issue sync and PR tracking
- [x] Prompt template customization
- [x] Real-time session streaming
- [x] Tool permission controls
- [x] Docker / docker-compose deployment
- [ ] Webhook-based GitHub integration
- [ ] Additional agent types
- [ ] Team / multi-user collaboration
- [x] 🏰 Camelot AI Cloud (hosted version, public beta)

## Contributing

PRs welcome — see the roadmap above for ideas.

- Branch off `develop` and **open your PR against `develop`** — `main` is
  release-only and is updated through an automatic `develop` → `main` PR
- Follow the [Elixir Style Guide](https://github.com/christopheradams/elixir_style_guide)
- Run `mix precommit`, `mix credo` and `mix dialyzer` before submitting
- Open an issue first for large changes

Branching model, CI pipelines and the release flow are documented in
[docs/contributing.md](docs/contributing.md).

## Support

If Camelot AI is useful to you, you can support its development on
[Ko-fi](https://ko-fi.com/war1and).

## License

[GPL-2.0](LICENSE)

---

<p align="center">
  <a href="https://camelotai.tech?utm_source=github&utm_medium=readme&utm_campaign=footer">camelotai.tech</a>
</p>
