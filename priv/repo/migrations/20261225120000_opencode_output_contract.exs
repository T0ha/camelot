defmodule Camelot.Repo.Migrations.OpenCodeOutputContract do
  @moduledoc """
  Puts the built-in `opencode` agent on the result-object contract of
  `Camelot.Runtime.OutputContract` (see `docs/agent-output-contract.md`),
  as `20261211090000_agent_output_contract_all_stages.exs` did for the
  other four agents.

  OpenCode has no schema flag, so only its three stage system prompts
  change: they ask for one bare JSON result object per stage instead of
  a trailing PR URL (executing, pr) or the planning-only object.

  The old bodies are the frozen literals
  `20261224120000_add_opencode_agent.exs` wrote, and every write is
  guarded on them, so a prompt edited at `/prompts` is left alone — and
  logged. The new bodies are read from `Camelot.Agents.OpenCodeDefaults`,
  the seed script's source of truth.

  `up/0` and `down/0` delegate to `migrate/1` and `revert/1`, which
  take the repo explicitly so a sandboxed test can run them.
  """

  use Ecto.Migration

  alias Camelot.Agents.OpenCodeDefaults

  require Logger

  @old_planning_body "You are in planning mode: investigate the " <>
                       "repository read-only and do not modify, " <>
                       "create, or delete any file. You cannot ask " <>
                       "the user anything with a tool; put every " <>
                       "question in your answer instead. Answer with " <>
                       "ONLY a JSON object as your final message — " <>
                       "no prose, no code fences. Its shape is " <>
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

  @old_execution_body "You are running fully autonomously in a " <>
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

  @old_pr_body "You are addressing review feedback and CI failures on " <>
                 "an existing pull request, autonomously and in a " <>
                 "single turn. Push your fixes to the pull request's " <>
                 "own branch — do not open a second pull request — and " <>
                 "print the pull request URL as the last line of your " <>
                 "final message."

  def up, do: migrate(repo())

  def down, do: revert(repo())

  @doc "Moves the default prompts onto the result-object contract."
  def migrate(repo) do
    Enum.each(prompt_bodies(), fn {slug, old, new} -> set_prompt_body(repo, slug, old, new) end)
  end

  @doc "Restores the bodies `20261224120000_add_opencode_agent.exs` wrote."
  def revert(repo) do
    Enum.each(prompt_bodies(), fn {slug, old, new} -> set_prompt_body(repo, slug, new, old) end)
  end

  defp prompt_bodies do
    [
      {OpenCodeDefaults.planning_system_prompt_slug(), @old_planning_body,
       OpenCodeDefaults.planning_system_prompt()},
      {OpenCodeDefaults.execution_system_prompt_slug(), @old_execution_body,
       OpenCodeDefaults.execution_system_prompt()},
      {OpenCodeDefaults.pr_system_prompt_slug(), @old_pr_body,
       OpenCodeDefaults.pr_system_prompt()}
    ]
  end

  defp set_prompt_body(repo, slug, old_body, new_body) do
    repo.query!(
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
      repo.query!(
        """
        SELECT 1 FROM prompt_templates
         WHERE slug = $1
           AND project_id IS NULL
           AND user_id IS NULL
           AND body <> $2
        """,
        [slug, new_body]
      )

    log_skipped(rows, slug)
  end

  defp log_skipped([], _slug), do: :ok

  defp log_skipped(_rows, slug) do
    Logger.warning(
      "Left prompt_templates #{slug} unchanged: it no longer matches the " <>
        "old default, so it was edited by hand. Update it to the " <>
        "result-object contract (docs/agent-output-contract.md) yourself."
    )
  end
end
