defmodule Camelot.Agents.AgentTest do
  use Camelot.DataCase, async: true

  alias Camelot.Agents.Agent
  alias Camelot.Agents.AntigravityDefaults
  alias Camelot.Agents.ClaudeCodeDefaults
  alias Camelot.Agents.CodexDefaults
  alias Camelot.Agents.KimiDefaults
  alias Ecto.Adapters.SQL

  describe "seeded data" do
    # The migrated database, not just the defaults modules, must be on
    # the result-object contract: `20261211090000_…` rewrites the rows
    # earlier migrations left on the "PR URL on the last line" prompts.
    test "every built-in stage prompt asks for the result object" do
      for module <- [ClaudeCodeDefaults, CodexDefaults, AntigravityDefaults, KimiDefaults],
          stage <- [:planning, :execution, :pr] do
        slug = apply(module, :"#{stage}_system_prompt_slug", [])

        %{rows: [[body]]} =
          SQL.query!(
            Camelot.Repo,
            "SELECT body FROM prompt_templates WHERE slug = $1 AND project_id IS NULL AND user_id IS NULL",
            [slug]
          )

        assert body == apply(module, :"#{stage}_system_prompt", []), slug
        refute body =~ "last line", slug
      end
    end

    test "every built-in agent carries the result-object schema on every stage" do
      assert agent!("claude_code").permission_args_by_stage ==
               ClaudeCodeDefaults.permission_args_by_stage()

      assert agent!("antigravity").permission_args_by_stage ==
               AntigravityDefaults.permission_args_by_stage()

      codex = agent!("codex")
      assert codex.permission_args_by_stage == CodexDefaults.permission_args_by_stage()
      assert codex.output_schema_by_stage == CodexDefaults.output_schema_by_stage()
    end

    test "claude_code agent exists with expected fields" do
      agent = agent!("claude_code")

      assert agent.name == "Claude Code"
      assert agent.executable == "claude"
      assert agent.base_args == ["--output-format", "stream-json", "--verbose"]
      assert agent.prompt_flag == "-p"
      assert agent.tools_flag == "--allowedTools"
      assert agent.parser == :claude_code_json
      assert "EnterPlanMode" in agent.internal_tools
      assert "ExitPlanMode" in agent.internal_tools
      assert agent.env_vars == %{"CLAUDECODE" => "false"}
      assert agent.max_retries == 3
      assert agent.model_flag == "--model"
      assert "claude-sonnet-5" in agent.available_models
      assert agent.default_model == "claude-sonnet-5"
      assert agent.models_probe == ClaudeCodeDefaults.models_probe()
    end

    test "claude_code declares the credential kind carrying its API key" do
      agent = agent!("claude_code")

      # Empty for the column's whole life: nothing backfilled it and
      # the seed never set it, so `TaskRunner.build_secrets/2`
      # iterated an empty list and mounted no ANTHROPIC_API_KEY at
      # all — the CLI 401'd minutes into the run.
      assert agent.required_credential_kinds ==
               ClaudeCodeDefaults.required_credential_kinds()

      assert agent.required_credential_kinds == [:claude_api_key]
    end

    test "antigravity agent is seeded from AntigravityDefaults" do
      agent = agent!("antigravity")

      assert agent.name == "Antigravity"
      assert agent.executable == "agy"
      assert agent.base_args == AntigravityDefaults.base_args()
      assert agent.prompt_flag == "-p"
      assert agent.model_flag == "--model"
      assert agent.available_models == AntigravityDefaults.available_models()
      assert agent.default_model == AntigravityDefaults.default_model()
      assert agent.models_probe == AntigravityDefaults.models_probe()
      assert agent.parser == :antigravity_json

      assert agent.permission_args_by_stage ==
               AntigravityDefaults.permission_args_by_stage()

      assert agent.system_prompt_by_stage ==
               AntigravityDefaults.system_prompt_by_stage()

      assert agent.runner_image == AntigravityDefaults.runner_image()
      assert agent.required_credential_kinds == [:gemini_api_key]
    end

    test "codex agent exists with raw_text parser" do
      agent = agent!("codex")

      assert agent.name == "Codex"
      assert agent.parser == CodexDefaults.parser()
      assert agent.base_args == CodexDefaults.base_args()
      assert agent.prompt_flag == nil
      assert agent.model_flag == "--model"
      assert agent.available_models == CodexDefaults.available_models()
      assert agent.default_model == nil
      assert agent.models_probe == CodexDefaults.models_probe()
    end

    test "codex agent offers models for the task form's dropdown" do
      agent = agent!("codex")

      # BoardLive.next_model_options/2 builds the Model select from
      # this; empty rendered only the "Use agent default" placeholder.
      assert agent.available_models != []
      assert "gpt-5.6-terra" in agent.available_models

      # Left nil on purpose: the accepted ids are account-scoped, so
      # the CLI picking its own default degrades better than a pin.
      assert is_nil(agent.default_model)
    end

    test "codex agent is configured for the modern CLI" do
      agent = agent!("codex")

      # `codex exec`, not the removed `--quiet` of the CLI this row was
      # originally seeded against, which exited 2 before any model call.
      assert List.first(agent.base_args) == "exec"
      refute "--quiet" in agent.base_args

      # The JSONL event stream, not the human transcript: with
      # :raw_text the whole 122 KB run became the "plan".
      assert "--json" in agent.base_args
      assert agent.parser == :codex_jsonl

      # No --append-system-prompt equivalent: the stage system prompt
      # rides in on the prompt itself.
      assert agent.system_prompt_by_stage == CodexDefaults.system_prompt_by_stage()
      assert agent.permission_args_by_stage == CodexDefaults.permission_args_by_stage()

      # Planning answers through a schema file, not inferred from prose.
      assert agent.output_schema_by_stage == CodexDefaults.output_schema_by_stage()

      assert "--output-schema" in agent.permission_args_by_stage["planning"]
      assert "{{output_schema_path}}" in agent.permission_args_by_stage["planning"]

      # A nil runner_image resolves to alpine:latest, which has no codex.
      assert agent.runner_image == CodexDefaults.runner_image()
      # Names the provider, not the CLI. Requiring the since-retired
      # :codex_api_key meant a user who stored the obvious
      # :openai_api_key got no key mounted and a bare 401.
      assert agent.required_credential_kinds == [:openai_api_key]
    end

    test "kimi agent is seeded from KimiDefaults" do
      agent = agent!("kimi")

      assert agent.name == "Kimi Code"
      assert agent.executable == KimiDefaults.executable()
      assert agent.base_args == KimiDefaults.base_args()
      assert agent.prompt_flag == KimiDefaults.prompt_flag()
      assert agent.model_flag == KimiDefaults.model_flag()
      assert agent.parser == :kimi_jsonl
      assert agent.available_models == KimiDefaults.available_models()
      assert is_nil(agent.default_model)
      assert agent.models_probe == KimiDefaults.models_probe()
      assert agent.permission_args_by_stage == KimiDefaults.permission_args_by_stage()
      assert agent.system_prompt_by_stage == KimiDefaults.system_prompt_by_stage()
      assert agent.output_schema_by_stage == %{}
      assert agent.env_vars == KimiDefaults.env_vars()
      assert agent.runner_image == KimiDefaults.runner_image()
      assert agent.required_credential_kinds == [:kimi_api_key]
    end

    test "kimi system prompt templates are seeded" do
      for slug <- [
            KimiDefaults.planning_system_prompt_slug(),
            KimiDefaults.execution_system_prompt_slug(),
            KimiDefaults.pr_system_prompt_slug()
          ] do
        assert %{num_rows: 1} =
                 SQL.query!(
                   Camelot.Repo,
                   "SELECT 1 FROM prompt_templates WHERE slug = $1 AND project_id IS NULL AND user_id IS NULL",
                   [slug]
                 )
      end
    end
  end

  describe "create" do
    test "creates a custom agent" do
      assert {:ok, agent} =
               Ash.create(Agent, %{
                 slug: "aider",
                 name: "Aider",
                 executable: "aider",
                 base_args: ["--no-stream"],
                 parser: :raw_text
               })

      assert agent.slug == "aider"
      assert agent.tools_separator == ","
      assert agent.base_retry_delay_ms == 5_000
      assert agent.max_retries == 3
      assert agent.model_flag == nil
      assert agent.available_models == []
      assert agent.default_model == nil
    end

    test "creates a custom agent with model selection configured" do
      assert {:ok, agent} =
               Ash.create(Agent, %{
                 slug: "aider-models",
                 name: "Aider",
                 executable: "aider",
                 model_flag: "--model",
                 available_models: ["gpt-5.1", "claude-sonnet-5"],
                 default_model: "gpt-5.1"
               })

      assert agent.model_flag == "--model"
      assert agent.available_models == ["gpt-5.1", "claude-sonnet-5"]
      assert agent.default_model == "gpt-5.1"
      assert agent.models_probe == nil
    end

    test "creates a custom agent with live model discovery configured" do
      probe = %{
        "strategy" => "http_models_endpoint",
        "url" => "https://api.openai.com/v1/models",
        "auth" => "bearer",
        "credential_kind" => "openai_api_key",
        "include" => "^gpt-"
      }

      assert {:ok, agent} =
               Ash.create(Agent, %{
                 slug: "aider-discovery",
                 name: "Aider",
                 executable: "aider",
                 model_flag: "--model",
                 models_probe: probe
               })

      assert agent.models_probe == probe
    end

    test "creates a custom agent with an explicit max_retries" do
      assert {:ok, agent} =
               Ash.create(Agent, %{
                 slug: "no-retry",
                 name: "No Retry",
                 executable: "no-retry",
                 max_retries: 0
               })

      assert agent.max_retries == 0
    end

    test "enforces unique slug" do
      assert {:error, _} =
               Ash.create(Agent, %{
                 slug: "claude_code",
                 name: "Dup",
                 executable: "x"
               })
    end

    test "rejects unknown parser" do
      assert {:error, _} =
               Ash.create(Agent, %{
                 slug: "weird",
                 name: "Weird",
                 executable: "weird",
                 parser: :not_a_parser
               })
    end
  end

  describe "update" do
    test "edits CLI args without changing slug" do
      agent = agent!("codex")

      assert {:ok, updated} =
               Ash.update(agent, %{
                 base_args: ["--quiet", "--no-color"]
               })

      assert updated.base_args == ["--quiet", "--no-color"]
      assert updated.slug == "codex"
    end

    test "edits max_retries" do
      agent = agent!("codex")

      assert {:ok, updated} = Ash.update(agent, %{max_retries: 5})
      assert updated.max_retries == 5
    end

    test "edits model selection fields" do
      agent = agent!("codex")

      assert {:ok, updated} =
               Ash.update(agent, %{
                 model_flag: "--model",
                 available_models: ["o4-mini"],
                 default_model: "o4-mini"
               })

      assert updated.model_flag == "--model"
      assert updated.available_models == ["o4-mini"]
      assert updated.default_model == "o4-mini"
    end

    test "edits the model discovery probe, and clears it back to nil" do
      probe = %{"strategy" => "http_models_endpoint", "url" => "https://example.test/models"}

      assert {:ok, updated} = Ash.update(agent!("codex"), %{models_probe: probe})
      assert updated.models_probe == probe

      assert {:ok, cleared} = Ash.update(updated, %{models_probe: nil})
      assert cleared.models_probe == nil
    end
  end

  describe "required_credential_kinds legacy values" do
    test "loads a row carrying a retired kind, dropping it instead of failing" do
      agent = agent!("claude_code")

      # Simulate data left behind by a credential-kind retirement (e.g.
      # PR #75 removing github_pat/github_oauth) without a cleanup
      # migration having run yet: a raw SQL write, bypassing Ash, since
      # `String.to_existing_atom("github_pat")` no longer succeeds and
      # Ash's own `one_of`-validated write path would reject it outright.
      SQL.query!(
        Camelot.Repo,
        "UPDATE agents SET required_credential_kinds = $1 WHERE id = $2",
        [["claude_api_key", "github_pat"], Ecto.UUID.dump!(agent.id)]
      )

      reloaded = agent!("claude_code")

      assert reloaded.required_credential_kinds == [:claude_api_key]
    end
  end
end
