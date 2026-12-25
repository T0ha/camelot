defmodule Camelot.Agents.OpenCodeDefaults do
  @moduledoc """
  Canonical CLI defaults for the built-in `opencode` agent template,
  written against OpenCode CLI 2.5.1 (`@opencode/cli`).

  Single source of truth shared by `priv/repo/seeds.exs`, the data
  migration that seeds already-installed databases, and the
  regression tests — the role `Camelot.Agents.KimiDefaults` plays for
  `kimi`.

  OpenCode is the one built-in agent that needs **no credential**: its
  `opencode/*-free` models answer with no API key and no
  authenticated integration, so `required_credential_kinds/0` is
  empty and every user can pick it.

  Three things shape everything below:

    * Headless runs are `opencode run --standalone --format json
      [--agent <name>] [--auto] --model <id> "<prompt>"`. The prompt
      is positional. `--standalone` runs a private server for the one
      run, rather than a shared background service that would keep the
      environment it first started with.

    * OpenCode reads project `opencode.json` files, plugins and agent
      definitions, and can ask for permission or ask questions. The
      runner image therefore points `OPENCODE_CONFIG_DIR` at a
      Camelot-managed config, sets `OPENCODE_DISABLE_PROJECT_CONFIG`,
      denies the `question` tool, and gives every permission an explicit
      `allow` or `deny`, so no `ask` can stall a headless run. Planning
      selects the read-only `camelot-plan` agent baked into that config
      (`planning_agent/0`).

    * There is no system-prompt flag and no schema flag, so the
      per-stage system prompt is prepended to the prompt by
      `Camelot.Runtime.AgentConfig` (as for Codex and Kimi), and
      each stage's result object
      (`Camelot.Runtime.OutputContract.bare_object_instructions/1`) is
      spelled out in that prompt.

  See `docs/agents/opencode.md` and `docs/agent-output-contract.md`.
  """

  alias Camelot.Runtime.OutputContract

  @doc "CLI binary name."
  @spec executable() :: String.t()
  def executable, do: "opencode"

  @doc "Prompt flag: none, the prompt is the positional message."
  @spec prompt_flag() :: nil
  def prompt_flag, do: nil

  @doc "Flag selecting the `provider/model` id."
  @spec model_flag() :: String.t()
  def model_flag, do: "--model"

  @doc """
  Static args prepended to every run.

  `run` is the one-shot subcommand, `--standalone` gives the run its
  own private server, and `--format json` switches the output onto
  the JSONL event stream the `:opencode_jsonl` parser reads.
  """
  @spec base_args() :: [String.t()]
  def base_args, do: ["run", "--standalone", "--format", "json"]

  @doc "Directory the runner image bakes the managed OpenCode config into."
  @spec config_dir() :: String.t()
  def config_dir, do: "/opt/agent-cli/opencode"

  @doc """
  Env every run gets, via `Agent.env_vars` and
  `Camelot.Runtime.AgentConfig.env_for_port/1`.

  The runner image sets the same values, so a run stays locked down
  even if an admin clears them at `/agents`. They point OpenCode at the
  managed config (`config_dir/0`), stop a cloned repository's own
  `opencode.json`, plugins and agents from loading, and keep the CLI
  from updating itself in a throwaway runner.
  """
  @spec env_vars() :: %{String.t() => String.t()}
  def env_vars do
    %{
      "OPENCODE_CONFIG_DIR" => config_dir(),
      "OPENCODE_DISABLE_PROJECT_CONFIG" => "1",
      "OPENCODE_DISABLE_AUTOUPDATE" => "1"
    }
  end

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

  @doc """
  The free models `opencode models` lists on OpenCode 2.5.1 with no
  credential at all. Each one was checked with a keyless
  `opencode run` and reported `"cost": 0`.

  OpenCode rotates its free models, so this list is pinned together
  with the CLI version in `runner-images/opencode/Dockerfile`. Paid
  models need an OpenCode account and are out of scope for now.
  """
  @spec available_models() :: [String.t()]
  def available_models, do: @available_models

  @doc """
  Model pinned when a task does not pick one: a free model, so "Use
  agent default" works with no key.
  """
  @spec default_model() :: String.t()
  def default_model, do: "opencode/deepseek-v4.1-flash-free"

  @doc """
  Probe config for live model discovery: empty, so
  `Camelot.Agents.ModelDiscovery` always offers `available_models/0`.
  Without a credential there is nothing to probe with.
  """
  @spec models_probe() :: map()
  def models_probe, do: %{}

  @doc """
  Credential kinds this CLI needs: none. The free models are keyless,
  so the board's credential gate lets every user pick `opencode`.
  """
  @spec required_credential_kinds() :: [atom()]
  def required_credential_kinds, do: []

  @doc """
  Image carrying the OpenCode CLI and its managed config
  (`runner-images/opencode/Dockerfile`).
  """
  @spec runner_image() :: String.t()
  def runner_image, do: "ghcr.io/t0ha/camelot-runner-opencode:latest"

  @doc """
  Read-only agent defined in the managed `opencode.json`.

  It denies every permission except reading, searching and an
  allowlist of read-only shell commands (`git log`, `git diff`,
  `cat`, …). Shell redirection, `--output` and anything else is
  denied, as are edits, subagents and questions.
  """
  @spec planning_agent() :: String.t()
  def planning_agent, do: "camelot-plan"

  @planning_system_prompt_head "You are in planning mode: investigate the " <>
                                 "repository read-only and do not modify, " <>
                                 "create, or delete any file. You cannot ask " <>
                                 "the user anything with a tool; put every " <>
                                 "question in your answer instead. "

  @doc "Literal default system prompt for the planning run."
  @spec planning_system_prompt() :: String.t()
  def planning_system_prompt do
    @planning_system_prompt_head <> result_instructions(:planning)
  end

  @doc "Slug of the `PromptTemplate` row holding the planning system prompt."
  @spec planning_system_prompt_slug() :: String.t()
  def planning_system_prompt_slug, do: "opencode_planning_system_prompt"

  @execution_system_prompt_head "You are running fully autonomously in a " <>
                                  "headless, single-turn session: there is no " <>
                                  "interactive user to answer you and no " <>
                                  "follow-up turn, so you must complete the " <>
                                  "whole task before your turn ends. Do NOT " <>
                                  "run any command in the background; run " <>
                                  "every command (tests, builds, git) " <>
                                  "synchronously and wait for it to finish " <>
                                  "inline. Do NOT stop to wait for a " <>
                                  "notification, approval, or confirmation — " <>
                                  "the plan is already approved. Finish the " <>
                                  "task by opening a pull request with " <>
                                  "`gh pr create`, then end by returning the " <>
                                  "result object. "

  @doc "Literal default system prompt for the execution run."
  @spec execution_system_prompt() :: String.t()
  def execution_system_prompt do
    @execution_system_prompt_head <> result_instructions(:executing)
  end

  @doc "Slug of the `PromptTemplate` row holding the execution system prompt."
  @spec execution_system_prompt_slug() :: String.t()
  def execution_system_prompt_slug, do: "opencode_execution_system_prompt"

  @pr_system_prompt_head "You are addressing review feedback and CI " <>
                           "failures on an existing pull request, " <>
                           "autonomously and in a single turn. Push your " <>
                           "fixes to the pull request's own branch — do not " <>
                           "open a second pull request — then end by " <>
                           "returning the result object. "

  @doc "Literal default system prompt for the pr-review run."
  @spec pr_system_prompt() :: String.t()
  def pr_system_prompt, do: @pr_system_prompt_head <> result_instructions(:pr)

  # OpenCode has no schema flag, so the result object's shape is spelled
  # out in the prompt.
  defp result_instructions(stage), do: OutputContract.bare_object_instructions(stage)

  @doc "Slug of the `PromptTemplate` row holding the pr-review system prompt."
  @spec pr_system_prompt_slug() :: String.t()
  def pr_system_prompt_slug, do: "opencode_pr_system_prompt"

  @doc """
  Per-stage args for the `opencode` template.

  Planning selects the read-only `planning_agent/0`. Executing and pr
  run OpenCode's default `build` agent with `--auto`, which approves
  anything the managed config does not deny. The config already
  allows everything except `question`, so `--auto` is a second guard
  against an `ask` stalling the run.
  """
  @spec permission_args_by_stage() :: %{optional(String.t()) => [String.t()]}
  def permission_args_by_stage do
    %{
      "planning" => ["--agent", planning_agent()],
      "executing" => ["--auto"],
      "pr" => ["--auto"]
    }
  end

  @doc """
  Per-stage JSON Schema — none: OpenCode has no schema flag. Explicitly
  empty so `Camelot.Runtime.AgentConfig` writes no schema file nobody
  reads.
  """
  @spec output_schema_by_stage() :: %{optional(String.t()) => String.t()}
  def output_schema_by_stage, do: %{}

  @doc """
  Per-stage system prompts as `{{prompt:<slug>}}` placeholders,
  resolved by `Camelot.Runtime.AgentConfig.render_system_prompts/3`
  and prepended to the prompt.
  """
  @spec system_prompt_by_stage() :: %{optional(String.t()) => String.t()}
  def system_prompt_by_stage do
    %{
      "planning" => "{{prompt:#{planning_system_prompt_slug()}}}",
      "executing" => "{{prompt:#{execution_system_prompt_slug()}}}",
      "pr" => "{{prompt:#{pr_system_prompt_slug()}}}"
    }
  end

  @doc """
  Output parser for this CLI: the `run --format json` event stream.
  See `Camelot.Runtime.OutputParser`.
  """
  @spec parser() :: :opencode_jsonl
  def parser, do: :opencode_jsonl
end
