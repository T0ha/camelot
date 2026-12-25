%{
  title: "Setting up OpenCode",
  description: "Run tasks on OpenCode's free models with no API key: pick OpenCode on a task and go.",
  order: 5,
  published: true
}
---
# Setting up OpenCode

OpenCode needs **no setup**. It is the one Agent CLI on 🏰 Camelot AI
that works without an API key: pick **OpenCode** in the CLI Agent
dropdown on a task and run it.

OpenCode (`@opencode/cli`) is the fifth built-in Agent CLI, alongside
[Claude Code](claude-code.md), [Codex](codex.md),
[Kimi Code](kimi-code.md) and [Antigravity](antigravity.md). It runs
OpenCode's **free** `opencode/*` models, which answer with no
credential and no signed-in integration. The integration was verified
against OpenCode **2.5.1**, which the runner image pins. Like the
other non-Claude agents it is newer than the Claude Code integration.
**Claude Code is still the only Agent CLI that is fully integrated and
tested.**

## 1. Pick OpenCode on a task

OpenCode is pre-seeded with slug `opencode`. It requires no credential
kind, so the board enables it for every user and the task form shows
no "API key absent" label. Onboarding counts an installed keyless
agent as completing the "Add an agent key" step, so a new user can go
straight to their first task.

There is nothing to paste on the API keys page. Paid OpenCode models
and reusing Claude, OpenAI or Gemini keys through OpenCode are not
supported yet.

## 2. Models

The **Model** dropdown offers the free models OpenCode 2.5.1 lists
with no credential. Each one was checked with a keyless run that
reported `"cost": 0`:

- `opencode/deepseek-v4.1-flash-free` (the default)
- `opencode/big-pickle`
- `opencode/flint-v1.1-free`
- `opencode/hy4-flash-free`
- `opencode/iceman-free`
- `opencode/mimo-v2.6-flash-free`
- `opencode/muse-ember-1.1-free`
- `opencode/nemotron-3.5-lightning-free`
- `opencode/nemotron-3.5-super-vl-free`

"Use agent default" picks `opencode/deepseek-v4.1-flash-free`, so it
also works keyless.

**Free models rotate.** OpenCode adds and retires free models over
time. There is no key to probe with, so Camelot does no live
discovery: the list is pinned together with the CLI version in
`runner-images/opencode/Dockerfile` and
`Camelot.Agents.OpenCodeDefaults`. When a model is retired, the run
fails with `opencode error: Model unavailable: opencode/<id>`. Pick
another model, or have an admin update the list at `/agents`.

## 3. Rate limits

Free models are shared and rate limited by OpenCode. A rate-limited
run fails with a message like:

```
opencode error: APIError (429): Rate limit exceeded for free model …
```

The task then goes through the **normal retry path**
(`base_retry_delay_ms` 5000, `max_retries` 3), like any other failed
run. A keyless run has no credential row to mark limited, so Camelot
does **not** pause the task or your other OpenCode tasks the way it
pauses a Claude or Kimi credential that hit its quota. If retries run
out, re-run later or try another free model.

Each run still records cost and tokens: Camelot sums `cost` (normally
`0`) and the input, output, reasoning and cache token counts across
the run's `step_finish` events.

## 4. Data and privacy

Free models are offered by OpenCode and its model partners, and their
terms may let prompts and outputs be logged or used to improve the
models. **Your task prompt, the plan and the repository content the
agent reads all go to that provider.** Don't use OpenCode's free
models on code or data you can't share. Use an agent backed by your
own key for that.

## 5. How a run is shaped

Every stage runs one-shot and headless:

```
opencode run --standalone --format json [stage args] \
  --model <id> "<system prompt>\n\n<prompt>"
```

- `--standalone` gives the run its own private server instead of a
  shared background one. `--format json` produces the JSONL event
  stream that the `:opencode_jsonl` parser reads.
- The prompt is positional. OpenCode has no system-prompt flag, so the
  stage's system prompt (`opencode_planning_system_prompt`,
  `opencode_execution_system_prompt`, `opencode_pr_system_prompt`, all
  editable at `/prompts`) is prepended to it.
- OpenCode has no schema flag either, so every stage's system prompt
  asks for one bare JSON result object as the final message (planning:
  `plan` | `question`; executing: `pr` | `question` | `blocked`; pr:
  `done` | `question` | `blocked`). Camelot also accepts the object
  inside a code fence or after a sentence. Anything else is no result
  object, and the card waits for input. See
  [the agent output contract](../agent-output-contract.md).

| Stage | Stage args | Agent |
|---|---|---|
| planning | `--agent camelot-plan` | read-only, see below |
| executing | `--auto` | OpenCode's default `build` agent |
| pr | `--auto` | OpenCode's default `build` agent |

All three stages are supported.

## 6. Non-interactive and planning safety

OpenCode reads a project's own `opencode.json`, plugins and agent
definitions, and it can stop to ask for permission or ask the user a
question. A headless runner must never wait for input, and planning
must not change the repository. Camelot handles this as follows
(checked against the 2.5.1 binary).

**A Camelot-managed config only.** The runner image and the agent
template's env vars both set:

| Env var | Effect |
|---|---|
| `OPENCODE_CONFIG_DIR=/opt/agent-cli/opencode` | loads the managed `opencode.json` baked into the image |
| `OPENCODE_DISABLE_PROJECT_CONFIG=1` | ignores the cloned repo's `opencode.json`, plugins and agents |
| `OPENCODE_DISABLE_AUTOUPDATE=1` | keeps the CLI from updating itself in a throwaway runner |

A repository therefore can't widen permissions or redefine
`camelot-plan`. You can check which agents and permissions are loaded
with `opencode debug agents --standalone`. This applies to every
stage, so runs behave the same whatever the repository contains.

**No `ask`, ever.** Every permission in the managed config is an
explicit `allow` or `deny`. The `question` tool is denied for every
agent, so planning questions come back through the JSON decision
instead. Executing and pr also pass `--auto`, which approves anything
the config does not deny.

**Read-only planning.** The `camelot-plan` agent denies every
permission (`"*": "deny"`) except:

- `read`, `grep`, `glob`, `list` and `lsp`;
- `webfetch` and `websearch`;
- a read-only shell allowlist: `ls`, `pwd`, `cat`, `head`, `tail`,
  `wc`, `grep`, `rg`, `tree` and `git status|log|diff|show|branch|
  ls-files|blame|grep|rev-parse`.

Edits, subagents and every other shell command are denied, and so is
any command containing a redirect (`>`) or `--output`. In real
planning runs `touch`, `echo > x`, `cat … > x`, `cat … >> x`,
`… | tee x` and the edit tool were all refused and no file was
created. `git log`, `git diff` and file reads worked.

**Trade-off:** the planner can't run the test suite while planning,
because test commands aren't on the allowlist.

## 7. Self-hosted: runner image

- **Docker / Swarm backends** use
  `ghcr.io/t0ha/camelot-runner-opencode:latest`, built from
  `runner-images/opencode/Dockerfile` on the base image. It installs
  the pinned `@opencode/cli` npm package (its postinstall copies the
  native binary for `linux/amd64` or `linux/arm64`) under
  `/opt/agent-cli`, so the `/home/agent` cache volume can't shadow it.
  It also bakes the managed config. No secrets or entrypoint wiring
  are involved.
- **Local dev (`LocalPort` backend)** runs the host's `opencode`. Set
  the same three env vars (for example in the agent template at
  `/agents`) and point `OPENCODE_CONFIG_DIR` at a copy of
  `runner-images/opencode/opencode.json` to get the same posture.
  Otherwise `--agent camelot-plan` fails because the agent is not
  defined.

MCP configuration is not passed to OpenCode yet.

## Troubleshooting

- **`opencode error: APIError (429): …`**: the free model is rate
  limited. The task retries on its own. If it keeps failing, wait or
  pick another free model.
- **`opencode error: Model unavailable: opencode/<id>`**: the free
  model was retired. Pick another, and update the pinned list at
  `/agents`.
- **"Agent finished without a valid result object"**: the model ignored
  the JSON contract and answered in prose. Camelot never parses prose,
  so re-running or choosing a stronger free model usually helps.

---

See also: [Setting up Claude Code](claude-code.md) ·
[Setting up Codex](codex.md) · [Setting up Kimi Code](kimi-code.md) ·
[Setting up Antigravity](antigravity.md)
