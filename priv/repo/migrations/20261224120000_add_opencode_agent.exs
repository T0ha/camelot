defmodule Camelot.Repo.Migrations.AddOpenCodeAgent do
  @moduledoc """
  Adds the built-in `opencode` agent row (OpenCode CLI 2.5.1, keyless
  free models) and its three stage system prompt templates to existing
  installs.

  Values are frozen literals rather than calls into
  `Camelot.Agents.OpenCodeDefaults`, following
  `20261028090000_add_kimi_agent.exs`: this migration's effect must not
  change if those defaults are edited later.

  Idempotent and safe for a hand-customised install:

    * the agent row inserts with `ON CONFLICT (slug) DO NOTHING`, so an
      `opencode` row someone created by hand at `/agents` is left
      alone;

    * the `PromptTemplate` rows insert under `WHERE NOT EXISTS`, and
      `down` only deletes a row whose body (or, for the agent, whose
      `base_args`) still matches what `up` wrote — and never an agent
      row that tasks, sessions or usage policies already reference.

  No schema change is needed for the new `:opencode_jsonl` parser: the
  column is plain text, constrained only in Ash. The agent requires
  no credential kind at all.

  `up/0` and `down/0` delegate to `seed/1` and `unseed/1`, which take
  the repo explicitly so a sandboxed test can run them.
  """

  use Ecto.Migration

  @base_args ["run", "--standalone", "--format", "json"]

  @available_models [
    "opencode/deepseek-v4.1-flash-free",
    "opencode/big-pickle",
    "opencode/flint-v1.1-free",
    "opencode/hy4-flash-free",
    "opencode/iceman-free",
    "opencode/mimo-v2.6-flash-free",
    "opencode/muse-ember-1.1-free",
    "opencode/nemotron-3.5-lightning-free",
    "opencode/nemotron-3.5-super-vl-free"
  ]

  @default_model "opencode/deepseek-v4.1-flash-free"

  @permission_args %{
    "planning" => ["--agent", "camelot-plan"],
    "executing" => ["--auto"],
    "pr" => ["--auto"]
  }

  @system_prompts %{
    "planning" => "{{prompt:opencode_planning_system_prompt}}",
    "executing" => "{{prompt:opencode_execution_system_prompt}}",
    "pr" => "{{prompt:opencode_pr_system_prompt}}"
  }

  @env_vars %{
    "OPENCODE_CONFIG_DIR" => "/opt/agent-cli/opencode",
    "OPENCODE_DISABLE_PROJECT_CONFIG" => "1",
    "OPENCODE_DISABLE_AUTOUPDATE" => "1"
  }

  @question_phrases [
    "could you",
    "can you",
    "please provide",
    "please clarify",
    "please specify",
    "what would",
    "which approach",
    "do you want",
    "would you like",
    "waiting for",
    "need more information",
    "let me know"
  ]

  @pr_url_pattern "https://github\\.com/[^\\s]+/pull/(\\d+)"

  @runner_image "ghcr.io/t0ha/camelot-runner-opencode:latest"

  @planning_body "You are in planning mode: investigate the " <>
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

  @execution_body "You are running fully autonomously in a " <>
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

  @pr_body "You are addressing review feedback and CI failures on " <>
             "an existing pull request, autonomously and in a " <>
             "single turn. Push your fixes to the pull request's " <>
             "own branch — do not open a second pull request — and " <>
             "print the pull request URL as the last line of your " <>
             "final message."

  @description "Prepended to the prompt — OpenCode has no " <>
                 "system-prompt flag."

  @templates [
    {"opencode_planning_system_prompt", "OpenCode Planning System Prompt", @planning_body},
    {"opencode_execution_system_prompt", "OpenCode Execution System Prompt", @execution_body},
    {"opencode_pr_system_prompt", "OpenCode PR Review System Prompt", @pr_body}
  ]

  def up, do: seed(repo())

  def down, do: unseed(repo())

  @doc "Inserts the agent row and its prompt templates unless present."
  def seed(repo) do
    Enum.each(@templates, fn {slug, name, body} -> seed_template(repo, slug, name, body) end)

    repo.query!(
      """
      INSERT INTO agents (
        slug, name, executable, base_args, prompt_flag, model_flag,
        available_models, default_model, models_probe, tools_separator,
        permission_args_by_stage, system_prompt_by_stage,
        output_schema_by_stage, internal_tools, env_vars, parser,
        pr_url_pattern, question_phrases, base_retry_delay_ms,
        max_retries, runner_image, required_credential_kinds
      )
      VALUES (
        'opencode', 'OpenCode', 'opencode', $1::text[], NULL, '--model',
        $2::text[], $3, '{}'::jsonb, ',',
        $4::text::jsonb, $5::text::jsonb,
        '{}'::jsonb, ARRAY[]::text[], $6::text::jsonb, 'opencode_jsonl',
        $7, $8::text[], 5000,
        3, $9, ARRAY[]::text[]
      )
      ON CONFLICT (slug) DO NOTHING
      """,
      [
        @base_args,
        @available_models,
        @default_model,
        Jason.encode!(@permission_args),
        Jason.encode!(@system_prompts),
        Jason.encode!(@env_vars),
        @pr_url_pattern,
        @question_phrases,
        @runner_image
      ]
    )

    :ok
  end

  @doc "Removes what `seed/1` wrote, unless it was customised or is in use."
  def unseed(repo) do
    # A row tasks or sessions already point at stays: deleting it
    # would fail on their foreign keys.
    repo.query!(
      """
      DELETE FROM agents
       WHERE slug = 'opencode'
         AND base_args = $1::text[]
         AND NOT EXISTS (SELECT 1 FROM tasks WHERE agent_id = agents.id)
         AND NOT EXISTS (SELECT 1 FROM sessions WHERE agent_id = agents.id)
         AND NOT EXISTS (
           SELECT 1 FROM usage_policies WHERE agent_id = agents.id
         )
      """,
      [@base_args]
    )

    Enum.each(@templates, fn {slug, _name, body} -> unseed_template(repo, slug, body) end)
  end

  defp seed_template(repo, slug, name, body) do
    repo.query!(
      """
      INSERT INTO prompt_templates (slug, name, body, description)
      SELECT $1, $2, $3, $4
       WHERE NOT EXISTS (
         SELECT 1 FROM prompt_templates
          WHERE slug = $1
            AND project_id IS NULL
            AND user_id IS NULL
       )
      """,
      [slug, name, body, @description]
    )
  end

  defp unseed_template(repo, slug, seeded_body) do
    repo.query!(
      """
      DELETE FROM prompt_templates
       WHERE project_id IS NULL
         AND user_id IS NULL
         AND slug = $1
         AND body = $2
      """,
      [slug, seeded_body]
    )
  end
end
