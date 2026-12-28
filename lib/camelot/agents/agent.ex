defmodule Camelot.Agents.Agent do
  @moduledoc """
  Configuration template for an AI coding agent CLI ("Agent CLI").

  One row per agent type (e.g. `claude_code`, `codex`).
  Holds the executable name, base CLI args, per-stage
  permission arguments, output parser choice, env vars,
  and an optional `command_prefix` for running the agent
  inside Docker, a terminal emulator, or any other wrapper.

  A `Camelot.Board.Task` picks one of these at creation time —
  there is no durable per-project agent instance. Per-project
  tweaks are expressed as nullable `*_override` fields on
  `Camelot.Projects.Project` and apply to every task in that
  project.
  """
  use Ash.Resource,
    domain: Camelot.Agents,
    data_layer: AshPostgres.DataLayer,
    authorizers: [],
    simple_notifiers: [Camelot.Telemetry.Notifier]

  @parsers [
    :claude_code_json,
    :codex_jsonl,
    :kimi_jsonl,
    :opencode_jsonl,
    :antigravity_json,
    :raw_text
  ]

  postgres do
    table("agents")
    repo(Camelot.Repo)
  end

  attributes do
    uuid_primary_key(:id)

    attribute :slug, :string do
      allow_nil?(false)
      public?(true)
      description("Stable identifier, e.g. claude_code, codex, kimi, opencode")
    end

    attribute :name, :string do
      allow_nil?(false)
      public?(true)
      description("Human-readable name shown in the UI")
    end

    attribute :command_prefix, :string do
      allow_nil?(true)
      public?(true)

      description(
        "Optional wrapper prepended to the executable. " <>
          "Whitespace-tokenized at dispatch. Supports the " <>
          "{{project_path}} placeholder. Example: " <>
          "`docker run --rm -v {{project_path}}:/w -w /w img`"
      )
    end

    attribute :executable, :string do
      allow_nil?(false)
      public?(true)
      description("CLI binary name, resolved via PATH")
    end

    attribute :base_args, {:array, :string} do
      allow_nil?(false)
      public?(true)
      default([])
      description("Static args prepended before stage/tool/prompt args")
    end

    attribute :prompt_flag, :string do
      allow_nil?(true)
      public?(true)
      description("Flag for the prompt (e.g. -p); nil = positional")
    end

    attribute :tools_flag, :string do
      allow_nil?(true)
      public?(true)
      description("Flag for the allowed-tools list (e.g. --allowedTools)")
    end

    attribute :model_flag, :string do
      allow_nil?(true)
      public?(true)

      description(
        "Flag for selecting a model (e.g. --model); " <>
          "nil means this CLI doesn't support switching models"
      )
    end

    attribute :available_models, {:array, :string} do
      allow_nil?(false)
      public?(true)
      default([])
      description("Model ids/aliases valid for this CLI's model_flag")
    end

    attribute :models_probe, :map do
      allow_nil?(true)
      public?(true)

      description(
        "How to ask the provider which models this user's " <>
          "credential may use, e.g. " <>
          ~s(%{"strategy" => "http_models_endpoint", ) <>
          ~s("url" => "https://api.anthropic.com/v1/models", ) <>
          ~s("auth" => "anthropic", "credential_kind" => ) <>
          ~s("claude_api_key", "include" => "^claude-"}. ) <>
          "Nil disables discovery and pins the dropdown to " <>
          "available_models. See `Camelot.Agents.ModelDiscovery`."
      )
    end

    attribute :default_model, :string do
      allow_nil?(true)
      public?(true)
      description("Model used when a task has no explicit next_model")
    end

    attribute :tools_separator, :string do
      allow_nil?(false)
      public?(true)
      default(",")
    end

    attribute :permission_args_by_stage, :map do
      allow_nil?(false)
      public?(true)
      default(%{})

      description(
        "Map of task stage (string) to extra CLI args, " <>
          ~s(e.g. %{"planning" => ["--permission-mode", "plan"]})
      )
    end

    attribute :system_prompt_by_stage, :map do
      allow_nil?(false)
      public?(true)
      default(%{})

      description(
        "Map of task stage (string) to a system prompt prepended " <>
          "to the prompt itself. For CLIs with no " <>
          "append-system-prompt flag (e.g. Codex); CLIs that have " <>
          "one carry it in permission_args_by_stage instead. " <>
          "Supports {{prompt:<slug>}} placeholders."
      )
    end

    attribute :output_schema_by_stage, :map do
      allow_nil?(false)
      public?(true)
      default(%{})

      description(
        "Map of task stage (string) to a JSON Schema the CLI " <>
          "should constrain its final message to. For CLIs that " <>
          "take the schema as a FILE (e.g. Codex's " <>
          "--output-schema); the app materialises it per run and " <>
          "{{output_schema_path}} in permission_args_by_stage " <>
          "resolves to its path."
      )
    end

    attribute :internal_tools, {:array, :string} do
      allow_nil?(false)
      public?(true)
      default([])
      description("Tool names filtered out of the allowed_tools list")
    end

    attribute :env_vars, :map do
      allow_nil?(false)
      public?(true)
      default(%{})
      description("Environment variables passed to the CLI port")
    end

    attribute :parser, :atom do
      allow_nil?(false)
      public?(true)
      default(:raw_text)
      constraints(one_of: @parsers)
      description("Output parser strategy")
    end

    attribute :pr_url_pattern, :string do
      allow_nil?(false)
      public?(true)
      default("https://github\\.com/[^\\s]+/pull/(\\d+)")
      description("Regex for extracting the PR URL + number from output")
    end

    attribute :question_phrases, {:array, :string} do
      allow_nil?(false)
      public?(true)
      default([])
      description("Phrases that mark output as a clarifying question")
    end

    attribute :base_retry_delay_ms, :integer do
      allow_nil?(false)
      public?(true)
      default(5_000)
      description("Initial retry delay; doubled per attempt")
    end

    attribute :max_retries, :integer do
      allow_nil?(false)
      public?(true)
      default(3)
      description("How many times to re-dispatch after a failed run")
    end

    attribute :runner_image, :string do
      allow_nil?(true)
      public?(true)

      description(
        "OCI image reference used by the Swarm/DockerEngine " <>
          "runner, e.g. `ghcr.io/t0ha/camelot-runner-elixir:1.19`. " <>
          "Nil falls back to a generic base image."
      )
    end

    attribute :runner_resources, :map do
      allow_nil?(false)
      public?(true)
      default(%{})

      description(
        "Resource reservations passed to `docker service " <>
          "create`. Example: " <>
          ~s(`%{"cpu" => "1.0", "memory" => "2G"}`)
      )
    end

    attribute :required_credential_kinds, Camelot.Agents.CredentialKinds do
      allow_nil?(false)
      public?(true)
      default([])

      description(
        "Credential kinds the runner needs at /run/secrets/. " <>
          "Drives `SecretSync` reconciliation. Example: " <>
          "`[:claude_api_key]`. GitHub auth is automatic " <>
          "(App token / SSH) and isn't declared here."
      )
    end

    timestamps()
  end

  relationships do
    has_many :tasks, Camelot.Board.Task do
      destination_attribute(:agent_id)
    end
  end

  identities do
    identity(:unique_slug, [:slug])
  end

  actions do
    defaults([:read, :destroy])

    create :create do
      primary?(true)

      accept([
        :slug,
        :name,
        :command_prefix,
        :executable,
        :base_args,
        :prompt_flag,
        :tools_flag,
        :tools_separator,
        :permission_args_by_stage,
        :system_prompt_by_stage,
        :output_schema_by_stage,
        :internal_tools,
        :env_vars,
        :parser,
        :pr_url_pattern,
        :question_phrases,
        :base_retry_delay_ms,
        :max_retries,
        :runner_image,
        :runner_resources,
        :required_credential_kinds,
        :model_flag,
        :available_models,
        :models_probe,
        :default_model
      ])
    end

    update :update do
      primary?(true)

      accept([
        :name,
        :command_prefix,
        :executable,
        :base_args,
        :prompt_flag,
        :tools_flag,
        :tools_separator,
        :permission_args_by_stage,
        :system_prompt_by_stage,
        :output_schema_by_stage,
        :internal_tools,
        :env_vars,
        :parser,
        :pr_url_pattern,
        :question_phrases,
        :base_retry_delay_ms,
        :max_retries,
        :runner_image,
        :runner_resources,
        :required_credential_kinds,
        :model_flag,
        :available_models,
        :models_probe,
        :default_model
      ])
    end
  end
end
