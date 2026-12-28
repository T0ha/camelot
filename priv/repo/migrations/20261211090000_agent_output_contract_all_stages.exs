defmodule Camelot.Repo.Migrations.AgentOutputContractAllStages do
  @moduledoc """
  Puts every stage of the four built-in agents on the result-object
  contract of `Camelot.Runtime.OutputContract` (see
  `docs/agent-output-contract.md`).

  Until now only planning ended with a schema-validated object; the
  executing and pr stages printed a PR URL "as the last line", which
  Camelot scraped with a regex. This migration:

    * gives `claude_code` and `antigravity` a `--json-schema` on every
      stage, and `codex` an `--output-schema` (plus the schema in
      `output_schema_by_stage`) on every stage — planning's schema
      gains `plan_file`;
    * rewrites the planning, execution and pr system prompts so they
      ask for the result object instead of a trailing PR URL.

  Follows `20260831120100_…` and `20260922072000_…`: the old values are
  frozen literals and every write is guarded on them, so an args list
  or prompt edited at `/agents` or `/prompts` is left alone — and
  logged, so an operator knows which rows still need the contract by
  hand. The new values are read from the `*Defaults` modules, the seed
  script's source of truth, as `20260831120100_…` does.
  """

  use Ecto.Migration

  alias Camelot.Agents.AntigravityDefaults
  alias Camelot.Agents.ClaudeCodeDefaults
  alias Camelot.Agents.CodexDefaults
  alias Camelot.Agents.KimiDefaults

  require Logger

  @old_lenient_planning_schema %{
    "type" => "object",
    "properties" => %{
      "decision" => %{
        "type" => "string",
        "enum" => ["plan", "question"],
        "description" =>
          ~s(Use "plan" when you have a complete implementation plan ) <>
            ~s(ready for approval. Use "question" when you need input, a ) <>
            ~s(decision, or clarification from the user before the plan ) <>
            ~s(can be finalized.)
      },
      "plan" => %{
        "type" => "string",
        "description" =>
          ~s(The full implementation plan in Markdown. Required when ) <>
            ~s(decision is "plan".)
      },
      "questions" => %{
        "type" => "array",
        "items" => %{"type" => "string"},
        "description" =>
          ~s(One clarifying question per item. Required when decision ) <>
            ~s(is "question".)
      }
    },
    "required" => ["decision"]
  }

  @old_strict_planning_schema %{
    "type" => "object",
    "additionalProperties" => false,
    "properties" => %{
      "decision" => %{
        "type" => "string",
        "enum" => ["plan", "question"],
        "description" =>
          ~s(Use "plan" when you have a complete implementation plan ) <>
            ~s(ready for approval. Use "question" when you need input, a ) <>
            ~s(decision, or clarification from the user before the plan ) <>
            ~s(can be finalized.)
      },
      "plan" => %{
        "type" => ["string", "null"],
        "description" =>
          ~s(The full implementation plan in Markdown. Required when ) <>
            ~s(decision is "plan"; null otherwise.)
      },
      "questions" => %{
        "type" => ["array", "null"],
        "items" => %{"type" => "string"},
        "description" =>
          ~s(One clarifying question per item. Required when decision ) <>
            ~s(is "question"; null otherwise.)
      }
    },
    "required" => ["decision", "plan", "questions"]
  }

  @old_claude_planning_body "You are in planning mode: investigate the " <>
                              "repository read-only, then deliver your result " <>
                              "by calling the StructuredOutput tool. Set " <>
                              ~s(decision="plan" with a complete Markdown plan ) <>
                              "when you are ready for approval, or " <>
                              ~s(decision="question" with specific questions ) <>
                              "when you need input or a decision before " <>
                              "planning can complete. Never ask questions as " <>
                              "plain assistant text; always use StructuredOutput."

  @old_claude_execution_body "You are running fully autonomously in a " <>
                               "headless, single-turn session: there is no " <>
                               "interactive user to answer you and no follow-up " <>
                               "turn, so you must complete the whole task before " <>
                               "your turn ends. Do NOT use background tasks or " <>
                               "run any command in the background; run every " <>
                               "command (tests, builds, git) synchronously and " <>
                               "wait for it to finish inline. Do NOT stop to " <>
                               "wait for a notification, approval, or " <>
                               "confirmation — the plan is already approved. " <>
                               "Finish the task by opening a pull request with " <>
                               "`gh pr create`, and print the resulting PR URL " <>
                               "as the last line of your final message so it is " <>
                               "captured."

  @old_codex_planning_body "You are in planning mode: investigate the " <>
                             "repository read-only and do not modify, " <>
                             "create, or delete any file. Your final message " <>
                             "is validated against a JSON Schema. Set " <>
                             ~s(decision="plan" with the complete ) <>
                             "implementation plan in Markdown under `plan` " <>
                             "when you are ready for approval, or " <>
                             ~s(decision="question" with specific questions ) <>
                             "under `questions` when you need input or a " <>
                             "decision before planning can complete. Leave " <>
                             "the field you are not using null."

  @old_agy_planning_body "You are in planning mode: investigate the " <>
                           "repository read-only and do not modify, " <>
                           "create, or delete any file. Your final answer " <>
                           "is validated against a JSON Schema. Set " <>
                           ~s(decision="plan" with the complete ) <>
                           "implementation plan in Markdown under `plan` " <>
                           "when you are ready for approval, or " <>
                           ~s(decision="question" with specific questions ) <>
                           "under `questions` when you need input or a " <>
                           "decision before planning can complete."

  @old_kimi_planning_body "You are in planning mode: investigate the " <>
                            "repository read-only and do not modify, " <>
                            "create, or delete any file. Answer with ONLY " <>
                            "a JSON object as your final message — no " <>
                            "prose, no code fences. Its shape is " <>
                            ~s({"decision": "plan" | "question", ) <>
                            ~s("plan": string | null, ) <>
                            ~s("questions": [string] | null}. Set ) <>
                            ~s("decision" to "plan" with the complete ) <>
                            "implementation plan in Markdown under " <>
                            ~s("plan" when you are ready for approval, or ) <>
                            ~s(to "question" with specific questions under ) <>
                            ~s("questions" when you need input or a ) <>
                            "decision before planning can complete. Set " <>
                            "the field you are not using to null."

  # Codex, Antigravity and Kimi shared one execution and one pr text.
  @old_cli_execution_body "You are running fully autonomously in a " <>
                            "headless, single-turn session: there is no " <>
                            "interactive user to answer you and no follow-up " <>
                            "turn, so you must complete the whole task before " <>
                            "your turn ends. Do NOT run any command in the " <>
                            "background; run every command (tests, builds, " <>
                            "git) synchronously and wait for it to finish " <>
                            "inline. Do NOT stop to wait for a notification, " <>
                            "approval, or confirmation — the plan is already " <>
                            "approved. Finish the task by opening a pull " <>
                            "request with `gh pr create`, and print the " <>
                            "resulting PR URL as the last line of your final " <>
                            "message so it is captured."

  @old_cli_pr_body "You are addressing review feedback and CI failures on " <>
                     "an existing pull request, autonomously and in a " <>
                     "single turn. Push your fixes to the pull request's " <>
                     "own branch — do not open a second pull request — and " <>
                     "print the pull request URL as the last line of your " <>
                     "final message."

  def up do
    for {slug, stage, old, new} <- stage_args() do
      set_stage_args(slug, stage, old, new)
    end

    set_codex_schemas(old_codex_schemas(), CodexDefaults.output_schema_by_stage())

    for {slug, old, new} <- prompt_bodies() do
      set_prompt_body(slug, old, new)
    end
  end

  def down do
    for {slug, stage, old, new} <- stage_args() do
      set_stage_args(slug, stage, new, old)
    end

    set_codex_schemas(CodexDefaults.output_schema_by_stage(), old_codex_schemas())

    for {slug, old, new} <- prompt_bodies() do
      set_prompt_body(slug, new, old)
    end
  end

  defp stage_args do
    claude = ClaudeCodeDefaults.permission_args_by_stage()
    codex = CodexDefaults.permission_args_by_stage()
    agy = AntigravityDefaults.permission_args_by_stage()

    [
      {"claude_code", "planning", old_claude_args("planning"), claude["planning"]},
      {"claude_code", "executing", old_claude_args("executing"), claude["executing"]},
      {"claude_code", "pr", old_claude_args("pr"), claude["pr"]},
      {"codex", "executing", ["--dangerously-bypass-approvals-and-sandbox"], codex["executing"]},
      {"codex", "pr", ["--dangerously-bypass-approvals-and-sandbox"], codex["pr"]},
      {"antigravity", "planning", old_agy_args("planning"), agy["planning"]},
      {"antigravity", "executing", old_agy_args("executing"), agy["executing"]},
      {"antigravity", "pr", old_agy_args("pr"), agy["pr"]}
    ]
  end

  defp old_claude_args("planning") do
    [
      "--permission-mode",
      "plan",
      "--append-system-prompt",
      "{{prompt:claude_planning_system_prompt}}",
      "--json-schema",
      Jason.encode!(@old_lenient_planning_schema)
    ]
  end

  defp old_claude_args("executing") do
    [
      "--permission-mode",
      "acceptEdits",
      "--append-system-prompt",
      "{{prompt:claude_execution_system_prompt}}"
    ]
  end

  defp old_claude_args("pr") do
    ["--append-system-prompt", "{{prompt:claude_pr_system_prompt}}"]
  end

  defp old_agy_args("planning") do
    [
      "--mode",
      "plan",
      "--dangerously-skip-permissions",
      "--json-schema",
      Jason.encode!(@old_lenient_planning_schema)
    ]
  end

  defp old_agy_args(_stage) do
    ["--mode", "accept-edits", "--dangerously-skip-permissions"]
  end

  defp old_codex_schemas do
    %{"planning" => Jason.encode!(@old_strict_planning_schema)}
  end

  defp prompt_bodies do
    [
      {"claude_planning_system_prompt", @old_claude_planning_body,
       ClaudeCodeDefaults.planning_system_prompt()},
      {"claude_execution_system_prompt", @old_claude_execution_body,
       ClaudeCodeDefaults.execution_system_prompt()},
      {"claude_pr_system_prompt", "", ClaudeCodeDefaults.pr_system_prompt()},
      {"codex_planning_system_prompt", @old_codex_planning_body,
       CodexDefaults.planning_system_prompt()},
      {"codex_execution_system_prompt", @old_cli_execution_body,
       CodexDefaults.execution_system_prompt()},
      {"codex_pr_system_prompt", @old_cli_pr_body, CodexDefaults.pr_system_prompt()},
      {"agy_planning_system_prompt", @old_agy_planning_body,
       AntigravityDefaults.planning_system_prompt()},
      {"agy_execution_system_prompt", @old_cli_execution_body,
       AntigravityDefaults.execution_system_prompt()},
      {"agy_pr_system_prompt", @old_cli_pr_body, AntigravityDefaults.pr_system_prompt()},
      {"kimi_planning_system_prompt", @old_kimi_planning_body,
       KimiDefaults.planning_system_prompt()},
      {"kimi_execution_system_prompt", @old_cli_execution_body,
       KimiDefaults.execution_system_prompt()},
      {"kimi_pr_system_prompt", @old_cli_pr_body, KimiDefaults.pr_system_prompt()}
    ]
  end

  defp set_stage_args(slug, stage, guard_args, args) do
    repo().query!(
      """
      UPDATE agents
         SET permission_args_by_stage =
               jsonb_set(permission_args_by_stage, $1::text[], $2::text::jsonb)
       WHERE slug = $3
         AND permission_args_by_stage -> $4 = $5::text::jsonb
      """,
      [[stage], Jason.encode!(args), slug, stage, Jason.encode!(guard_args)]
    )

    %{rows: rows} =
      repo().query!(
        """
        SELECT 1 FROM agents
         WHERE slug = $1
           AND (permission_args_by_stage -> $2) IS DISTINCT FROM $3::text::jsonb
        """,
        [slug, stage, Jason.encode!(args)]
      )

    log_skipped(rows, "agents.permission_args_by_stage[#{stage}] of #{slug}")
  end

  defp set_codex_schemas(guard_schemas, schemas) do
    repo().query!(
      """
      UPDATE agents
         SET output_schema_by_stage = $1::text::jsonb
       WHERE slug = 'codex'
         AND output_schema_by_stage = $2::text::jsonb
      """,
      [Jason.encode!(schemas), Jason.encode!(guard_schemas)]
    )

    %{rows: rows} =
      repo().query!(
        """
        SELECT 1 FROM agents
         WHERE slug = 'codex'
           AND output_schema_by_stage IS DISTINCT FROM $1::text::jsonb
        """,
        [Jason.encode!(schemas)]
      )

    log_skipped(rows, "agents.output_schema_by_stage of codex")
  end

  defp set_prompt_body(slug, old_body, new_body) do
    repo().query!(
      """
      UPDATE prompt_templates
         SET body = $1
       WHERE slug = $2
         AND project_id IS NULL
         AND user_id IS NULL
         AND body = $3
      """,
      [new_body, slug, old_body]
    )

    %{rows: rows} =
      repo().query!(
        """
        SELECT 1 FROM prompt_templates
         WHERE slug = $1
           AND project_id IS NULL
           AND user_id IS NULL
           AND body <> $2
        """,
        [slug, new_body]
      )

    log_skipped(rows, "prompt_templates #{slug}")
  end

  defp log_skipped([], _what), do: :ok

  defp log_skipped(_rows, what) do
    Logger.warning(
      "Left #{what} unchanged: it no longer matches the old default, so " <>
        "it was edited by hand. Update it to the result-object contract " <>
        "(docs/agent-output-contract.md) yourself."
    )
  end
end
