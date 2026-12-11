defmodule Camelot.Agents.ClaudeCodeDefaults do
  @moduledoc """
  Canonical CLI defaults for the built-in `claude_code` agent template.

  Every stage ends with the result object defined by
  `Camelot.Runtime.OutputContract`, delivered through `--json-schema`
  (Claude Code's injected `StructuredOutput` tool) so the seed
  script, the data migration, and the regression tests never drift.
  See `docs/agent-output-contract.md`.

  The `*_system_prompt/0` functions below return the literal default
  body for each stage's `--append-system-prompt` text. They are the
  seed-migration source of truth and the runtime fallback used by
  `Camelot.Runtime.AgentConfig.render_permission_args/3` when the
  corresponding `PromptTemplate` row (see `*_system_prompt_slug/0`) is
  missing — the actual editable text lives in `PromptTemplate` rows at
  `/prompts`, not here.
  """

  alias Camelot.Runtime.OutputContract

  @planning_system_prompt "You are in planning mode: investigate the " <>
                            "repository read-only, then deliver your result " <>
                            "by calling the StructuredOutput tool. Set " <>
                            ~s(decision="plan" with a complete Markdown plan ) <>
                            "when you are ready for approval, or " <>
                            ~s(decision="question" with specific questions ) <>
                            "when you need input or a decision before " <>
                            "planning can complete. If you wrote the " <>
                            "complete plan to a file, set plan_file to its " <>
                            "absolute path. Never ask questions as plain " <>
                            "assistant text; always use StructuredOutput."

  @doc "Literal default system prompt for the planning run."
  @spec planning_system_prompt() :: String.t()
  def planning_system_prompt, do: @planning_system_prompt

  @doc "Slug of the `PromptTemplate` row holding the planning system prompt."
  @spec planning_system_prompt_slug() :: String.t()
  def planning_system_prompt_slug, do: "claude_planning_system_prompt"

  @doc """
  Credential kinds that satisfy this CLI's auth.

  `:claude_api_key`, which `Camelot.Runtime.Runner.SecretEnv` mounts
  as `ANTHROPIC_API_KEY` — or as `CLAUDE_CODE_OAUTH_TOKEN` when the
  stored value is an `sk-ant-oat` token.

  The column arrived with `default: []` and nothing ever filled it in
  for this row, so `Camelot.Runtime.TaskRunner.build_secrets/2`
  iterated an empty list: the user's key was never mounted and the
  CLI failed minutes later with a bare 401. It did not even reach the
  "missing credential" warning, because nothing was asked for.
  """
  @spec required_credential_kinds() :: [atom()]
  def required_credential_kinds, do: [:claude_api_key]

  @models_probe %{
    "strategy" => "http_models_endpoint",
    "url" => "https://api.anthropic.com/v1/models",
    "auth" => "anthropic",
    "credential_kind" => "claude_api_key",
    "list_key" => "data",
    "id_key" => "id",
    "include" => "^claude-"
  }

  @doc """
  Probe config for live, per-user model discovery — see
  `Camelot.Agents.ModelDiscovery`.

  Anthropic's `GET /v1/models` lists exactly what the presented
  credential may use, costs no tokens, and needs the version header
  the `"anthropic"` auth strategy adds. The `include` filter keeps the
  listing to the chat models the CLI's `--model` flag accepts.
  """
  @spec models_probe() :: map()
  def models_probe, do: @models_probe

  @execution_system_prompt "You are running fully autonomously in a " <>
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
                             "`gh pr create`, then end by returning the " <>
                             "result object through the StructuredOutput " <>
                             "tool. "

  @doc "Literal default system prompt for the execution run."
  @spec execution_system_prompt() :: String.t()
  def execution_system_prompt do
    @execution_system_prompt <> OutputContract.decision_guide(:executing)
  end

  @doc "Slug of the `PromptTemplate` row holding the execution system prompt."
  @spec execution_system_prompt_slug() :: String.t()
  def execution_system_prompt_slug, do: "claude_execution_system_prompt"

  @pr_system_prompt "You are addressing review feedback and CI failures on " <>
                      "an existing pull request, autonomously and in a " <>
                      "single turn. Push your fixes to the pull request's " <>
                      "own branch — do not open a second pull request — " <>
                      "then end by returning the result object through " <>
                      "the StructuredOutput tool. "

  @doc "Literal default system prompt for the pr-review run."
  @spec pr_system_prompt() :: String.t()
  def pr_system_prompt, do: @pr_system_prompt <> OutputContract.decision_guide(:pr)

  @doc "Slug of the `PromptTemplate` row holding the pr-review system prompt."
  @spec pr_system_prompt_slug() :: String.t()
  def pr_system_prompt_slug, do: "claude_pr_system_prompt"

  @doc """
  JSON Schema (encoded string) passed as `--json-schema` for `stage`.

  The runner's Claude Code omits `ExitPlanMode` from the headless tool
  registry, and its final `result` field holds only the last assistant
  turn, so every stage delivers its outcome through the injected
  `StructuredOutput` tool instead.
  """
  @spec json_schema(OutputContract.stage()) :: String.t()
  def json_schema(stage), do: OutputContract.json_schema(stage)

  @doc "`json_schema/1` for the planning stage."
  @spec planning_json_schema() :: String.t()
  def planning_json_schema, do: json_schema(:planning)

  @doc """
  Per-stage permission/CLI args for the `claude_code` template.

  The `--append-system-prompt` values are `{{prompt:<slug>}}`
  placeholders resolved at dispatch time by
  `Camelot.Runtime.AgentConfig.render_permission_args/3` against the
  `PromptTemplate` rows named by the `*_system_prompt_slug/0`
  functions above.
  """
  @spec permission_args_by_stage() :: %{optional(String.t()) => [String.t()]}
  def permission_args_by_stage do
    %{
      "planning" => [
        "--permission-mode",
        "plan",
        "--append-system-prompt",
        "{{prompt:#{planning_system_prompt_slug()}}}",
        "--json-schema",
        planning_json_schema()
      ],
      "executing" => [
        "--permission-mode",
        "acceptEdits",
        "--append-system-prompt",
        "{{prompt:#{execution_system_prompt_slug()}}}",
        "--json-schema",
        json_schema(:executing)
      ],
      "pr" => [
        "--append-system-prompt",
        "{{prompt:#{pr_system_prompt_slug()}}}",
        "--json-schema",
        json_schema(:pr)
      ]
    }
  end
end
