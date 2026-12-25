# Agent output contract

How 🏰 Camelot AI learns what an agent run produced: a **plan**, a
**pull request**, a finished **PR review**, a **question** for the user,
or a **blocked** run.

## Why a contract is needed

Camelot used to read an agent's prose to decide what happened next.
Two failures came from that:

- **The wrong PR got recorded.** Executing runs were told to "print the
  PR URL as the last line", and Camelot took the *first*
  `github.com/…/pull/N` URL anywhere in the final message, without
  checking the repository. A run that mentioned another project's PR
  under "Things to know" (task `6c093a57`: `T0ha/camelot#237` instead of
  `T0ha/content_vault#66`) linked the card to the wrong PR.
- **Cards stayed in executing after a PR existed.** Claude Code's final
  `result` field holds only the agent's *last* assistant turn. A URL
  printed one turn earlier, followed by a trailing sentence, was simply
  lost. Planning had the same problem and fixed it with `--json-schema`
  first; free-text questions and `TASK BLOCKED: …` endings were guessed
  at with a list of "question phrases".

Now every run ends with **one JSON object**, and Camelot routes **only**
on that object. Prose is shown to the user as context, never parsed.

## The result object

`Camelot.Runtime.OutputContract` is the single source of the per-stage
schemas:

| Stage | `decision` | Fields |
|---|---|---|
| planning | `plan` \| `question` | `plan`, `plan_file`, `questions` |
| executing | `pr` \| `question` \| `blocked` | `pr_url`, `summary`, `questions`, `reason` |
| pr | `done` \| `question` \| `blocked` | `summary`, `questions`, `reason` |

```json
{"decision": "pr", "pr_url": "https://github.com/acme/api/pull/42", "summary": "Adds the retry flag."}
```

- `plan_file` names a file holding the complete plan (Claude Code plan
  mode writes one under `~/.claude/plans/`). Camelot fetches it from the
  task workspace into `task.full_plan`.
- `questions` is a list; it is rendered as a bulleted message.
- `reason` explains a `blocked` run and is shown to the user verbatim.

## How each CLI delivers it

| CLI | Mechanism |
|---|---|
| Claude Code | `--json-schema` on **every** stage (`permission_args_by_stage`); the injected `StructuredOutput` tool returns the object in the result event's `structured_output` |
| Antigravity | `--json-schema` on every stage, same `structured_output` field |
| Codex | `--output-schema {{output_schema_path}}` on every stage; `output_schema_by_stage` holds the **strict** variant — every property in `required`, unused ones nullable, `additionalProperties: false` |
| Kimi, OpenCode | no schema flag: the stage system prompt spells out the shape (`OutputContract.bare_object_instructions/1`) and the final answer must be one bare JSON object |
| Custom (`raw_text`) | as Kimi: the final output must be one JSON object |

The stage system prompts (`*_planning_system_prompt`,
`*_execution_system_prompt`, `*_pr_system_prompt` at `/prompts`) tell
the agent which decision to pick when
(`OutputContract.decision_guide/1`). None of them asks for a PR URL on
the last line any more.

## How it is parsed

`Camelot.Runtime.OutputParser` surfaces the object as
`parsed.structured` for every format:

1. the CLI's own structured field (`structured_output`) when present;
2. otherwise the final answer, tried as-is, unfenced (```` ```json ````),
   then as its outermost `{…}`.

Only an object carrying `decision` counts. Anything else leaves
`structured` nil — it is never reinterpreted as prose.

## How it is routed

`Camelot.Runtime.TaskRunner.result_action/3` decides, without touching
the database:

| Stage | Object | Outcome |
|---|---|---|
| any | `question` | waiting for input with the questions |
| executing, pr | `blocked` | waiting for input with `reason` (also recorded on the session) |
| planning | `plan` | `submit_plan` (plus `plan_file`, when set) |
| executing | `pr` | the PR is verified, see below |
| pr | `done` | waiting for input with `summary` as the agent's message |
| any | none or invalid | waiting for input: "Agent finished without a valid result object.", followed by the agent's last message as context |

Permission denials (the CLI's structured `permission_denials` events,
minus `internal_tools`) still route to waiting for input, after a
`question`, `blocked` or `plan` object.

### Verifying an executing PR

`TaskRunner.pr_outcome/2` reads owner, repo and number from `pr_url`
itself and accepts the PR **only** when owner and repo match the
project's `github_owner`/`github_repo` (case-insensitively). Otherwise —
a missing `pr_url`, one in another repository, or no valid object at
all — it falls back to the GitHub API: an open PR on the task's own
`camelot/task-<id>` branch. If neither finds one, the card waits for
input ("Finished executing but no pull request was opened…").

A project without `github_owner`/`github_repo` cannot verify a PR, so
its executing runs always end waiting for input.

## Invariants

- A question, blocked or no-result path always persists a `TaskMessage`
  with real text.
- A plan path stores the full plan, never a trailing sentence.
- A recorded PR always belongs to the project's own repository.

## Out of scope

Usage-limit and rate-limit detection (`Camelot.Runtime.UsageLimit`,
`Camelot.Runtime.RateLimitEvents`) still reads the CLI's error output.
That is not the agent's answer.
