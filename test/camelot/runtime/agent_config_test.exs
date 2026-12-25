defmodule Camelot.Runtime.AgentConfigTest do
  @moduledoc """
  Regression guard: the args produced from the seeded
  `claude_code` and `codex` agent CLIs must match exactly
  what the pre-migration hardcoded `TaskRunner.build_cli_args/4`
  emitted (now `build_cli_args/5`, with an added `model` argument).
  """
  use Camelot.DataCase, async: true

  import ExUnit.CaptureLog

  alias Camelot.Accounts.User
  alias Camelot.Agents.AntigravityDefaults
  alias Camelot.Agents.ClaudeCodeDefaults
  alias Camelot.Agents.CodexDefaults
  alias Camelot.Agents.KimiDefaults
  alias Camelot.Agents.OpenCodeDefaults
  alias Camelot.Projects.Project
  alias Camelot.Prompts.PromptTemplate
  alias Camelot.Runtime.AgentConfig
  alias Camelot.Runtime.OutputContract

  require Ash.Query

  setup do
    %{
      claude: build_config("claude_code"),
      codex: build_config("codex"),
      agy: build_config("antigravity")
    }
  end

  describe "build_cli_args/5 — claude_code parity with hardcoded logic" do
    test "planning stage emits the structured-output contract", ctx do
      args =
        AgentConfig.build_cli_args(
          ctx.claude,
          "do the thing",
          ["Read", "Write"],
          :planning,
          nil
        )

      planning_args = ClaudeCodeDefaults.permission_args_by_stage()["planning"]

      assert args ==
               ["--output-format", "stream-json", "--verbose"] ++
                 planning_args ++
                 ["--allowedTools", "Read,Write", "-p", "do the thing"]

      # Guard the contract shape explicitly.
      assert "--permission-mode" in args
      assert "plan" in args
      assert "--json-schema" in args
    end

    test "executing stage emits acceptEdits + the execution system prompt", ctx do
      args =
        AgentConfig.build_cli_args(
          ctx.claude,
          "do it",
          ["Read"],
          :executing,
          nil
        )

      executing_args = ClaudeCodeDefaults.permission_args_by_stage()["executing"]

      assert args ==
               ["--output-format", "stream-json", "--verbose"] ++
                 executing_args ++
                 ["--allowedTools", "Read", "-p", "do it"]

      # Guard the contract shape explicitly.
      assert "--permission-mode" in args
      assert "acceptEdits" in args
      assert "--append-system-prompt" in args
    end

    test "filters EnterPlanMode / ExitPlanMode from allowed_tools", ctx do
      args =
        AgentConfig.build_cli_args(
          ctx.claude,
          "p",
          ["Read", "EnterPlanMode", "ExitPlanMode", "Write"],
          :executing,
          nil
        )

      assert "--allowedTools" in args
      assert "Read,Write" in args
    end

    test "omits --allowedTools when filtered list is empty", ctx do
      args =
        AgentConfig.build_cli_args(
          ctx.claude,
          "p",
          ["EnterPlanMode"],
          :executing,
          nil
        )

      refute "--allowedTools" in args
    end

    test "filters parameterized tool names by base name", ctx do
      args =
        AgentConfig.build_cli_args(
          ctx.claude,
          "p",
          ["Read(foo)", "ExitPlanMode(bar)"],
          :executing,
          nil
        )

      assert "Read(foo)" in args
      refute Enum.any?(args, &String.contains?(&1, "ExitPlanMode"))
    end
  end

  describe "build_cli_args/5 — codex against the modern CLI" do
    test "runs the exec subcommand with a positional prompt", ctx do
      args =
        AgentConfig.build_cli_args(
          ctx.codex,
          "hello",
          ["any", "tools"],
          :executing,
          nil
        )

      assert Enum.take(args, length(CodexDefaults.base_args())) == CodexDefaults.base_args()
      assert List.first(args) == "exec"
      assert List.last(args) =~ "hello"

      # The flag the original seed shipped, which the modern CLI
      # rejects with exit 2 before any model call.
      refute "--quiet" in args
    end

    test "the planning stage names the schema file", ctx do
      args = AgentConfig.build_cli_args(ctx.codex, "p", [], :planning, nil)

      assert "--output-schema" in args
    end

    test "each stage carries its sandbox posture", ctx do
      planning = AgentConfig.build_cli_args(ctx.codex, "p", [], :planning, nil)
      executing = AgentConfig.build_cli_args(ctx.codex, "p", [], :executing, nil)
      pr = AgentConfig.build_cli_args(ctx.codex, "p", [], :pr, nil)

      assert ["--sandbox", "read-only"] ==
               Enum.filter(planning, &(&1 in ["--sandbox", "read-only"]))

      assert "--dangerously-bypass-approvals-and-sandbox" in executing
      assert "--dangerously-bypass-approvals-and-sandbox" in pr
      refute "--dangerously-bypass-approvals-and-sandbox" in planning
    end

    test "omits --allowedTools entirely (the CLI has no such flag)", ctx do
      args = AgentConfig.build_cli_args(ctx.codex, "p", ["Read", "Write"], :executing, nil)

      refute "--allowedTools" in args
      refute "Read,Write" in args
    end
  end

  describe "output_schema/2 and resolve_output_schema_path/2" do
    test "every stage carries its strict result-object schema", ctx do
      for stage <- OutputContract.stages() do
        assert AgentConfig.output_schema(ctx.codex, stage) ==
                 OutputContract.strict_json_schema(stage)
      end

      assert is_nil(AgentConfig.output_schema(ctx.claude, :planning))
    end

    test "the planning schema satisfies OpenAI strict structured-output mode" do
      schema = Jason.decode!(CodexDefaults.output_schema(:planning))

      # Codex forwards the schema verbatim; strict mode 400s the turn
      # before the model runs unless both of these hold.
      assert schema["additionalProperties"] == false
      assert Enum.sort(schema["required"]) == ~w(decision plan plan_file questions)

      # …so an "optional" field is a nullable union instead.
      assert schema["properties"]["plan"]["type"] == ["string", "null"]
      assert schema["properties"]["questions"]["type"] == ["array", "null"]
    end

    test "substitutes the path placeholder in every stage's args", ctx do
      resolved = AgentConfig.resolve_output_schema_path(ctx.codex, "/tmp/schema-1.json")

      assert resolved.permission_args_by_stage["planning"] ==
               ["--sandbox", "read-only", "--output-schema", "/tmp/schema-1.json"]

      for stage <- ["executing", "pr"] do
        assert resolved.permission_args_by_stage[stage] == [
                 "--dangerously-bypass-approvals-and-sandbox",
                 "--output-schema",
                 "/tmp/schema-1.json"
               ]
      end
    end

    test "args without the placeholder are untouched", ctx do
      resolved = AgentConfig.resolve_output_schema_path(ctx.claude, "/tmp/schema-1.json")

      assert resolved.permission_args_by_stage == ctx.claude.permission_args_by_stage
    end

    test "the resolved path reaches argv", ctx do
      args =
        ctx.codex
        |> AgentConfig.resolve_output_schema_path("/tmp/schema-1.json")
        |> AgentConfig.build_cli_args("p", [], :planning, nil)

      assert "--output-schema" in args
      assert "/tmp/schema-1.json" in args
      refute Enum.any?(args, &String.contains?(&1, "{{output_schema_path}}"))
    end

    test "a blank schema reads as no schema", ctx do
      config = %{ctx.codex | output_schema_by_stage: %{"planning" => "   "}}

      assert is_nil(AgentConfig.output_schema(config, :planning))
    end
  end

  describe "build_cli_args/5 — kimi" do
    setup do
      %{kimi: build_config("kimi")}
    end

    test "planning runs headless under the read-only agent file", ctx do
      args = AgentConfig.build_cli_args(ctx.kimi, "p", [], :planning, "kimi-code/k3")

      assert Enum.take(args, 2) == KimiDefaults.base_args()

      assert ["--agent-file", "/opt/agent-cli/kimi/planning-agent.md"] ==
               Enum.filter(args, &(&1 in ["--agent-file", "/opt/agent-cli/kimi/planning-agent.md"]))

      assert ["-m", "kimi-code/k3"] ==
               Enum.filter(args, &(&1 in ["-m", "kimi-code/k3"]))

      assert Enum.at(args, -2) == "-p"
      refute "--plan" in args
    end

    test "no stage writes a schema file", ctx do
      assert is_nil(AgentConfig.output_schema(ctx.kimi, :planning))
    end

    test "system prompts render to the kimi defaults", ctx do
      rendered = AgentConfig.render_system_prompts(ctx.kimi, nil, nil)

      assert rendered.system_prompt_by_stage["planning"] ==
               KimiDefaults.planning_system_prompt()

      assert rendered.system_prompt_by_stage["executing"] ==
               KimiDefaults.execution_system_prompt()

      assert rendered.system_prompt_by_stage["pr"] == KimiDefaults.pr_system_prompt()
    end

    test "the agent env reaches the port", ctx do
      assert {~c"KIMI_CODE_TRUST_WORKSPACE", ~c"1"} in AgentConfig.env_for_port(ctx.kimi)
    end
  end

  describe "build_cli_args/5 — opencode" do
    setup do
      %{opencode: build_config("opencode")}
    end

    test "planning selects the read-only agent and a positional prompt", ctx do
      args =
        AgentConfig.build_cli_args(
          ctx.opencode,
          "plan it",
          ["Read"],
          :planning,
          "opencode/deepseek-v4.1-flash-free"
        )

      assert args ==
               ["run", "--standalone", "--format", "json"] ++
                 ["--agent", "camelot-plan"] ++
                 ["--model", "opencode/deepseek-v4.1-flash-free"] ++
                 ["{{prompt:opencode_planning_system_prompt}}\n\nplan it"]

      refute "--auto" in args
    end

    test "executing and pr auto-approve under the default agent", ctx do
      for stage <- [:executing, :pr] do
        args = AgentConfig.build_cli_args(ctx.opencode, "do it", [], stage, nil)

        assert Enum.take(args, 5) == OpenCodeDefaults.base_args() ++ ["--auto"]
        refute "--agent" in args
        refute "--model" in args
      end
    end

    test "rendered system prompts are prepended to the prompt", ctx do
      config = AgentConfig.render_system_prompts(ctx.opencode, nil, nil)

      for {stage, prompt} <- [
            planning: OpenCodeDefaults.planning_system_prompt(),
            executing: OpenCodeDefaults.execution_system_prompt(),
            pr: OpenCodeDefaults.pr_system_prompt()
          ] do
        args = AgentConfig.build_cli_args(config, "do it", [], stage, nil)

        assert List.last(args) == prompt <> "\n\ndo it"
      end
    end

    test "no stage writes a schema file", ctx do
      assert is_nil(AgentConfig.output_schema(ctx.opencode, :planning))
    end

    test "needs no credential", ctx do
      assert ctx.opencode.required_credential_kinds == []
    end

    test "the managed-config env reaches the port", ctx do
      env = AgentConfig.env_for_port(ctx.opencode)

      assert {~c"OPENCODE_CONFIG_DIR", ~c"/opt/agent-cli/opencode"} in env
      assert {~c"OPENCODE_DISABLE_PROJECT_CONFIG", ~c"1"} in env
    end

    test "every stage falls back to its literal default and logs" do
      config = %AgentConfig{
        executable: "opencode",
        parser: :opencode_jsonl,
        system_prompt_by_stage: OpenCodeDefaults.system_prompt_by_stage()
      }

      PromptTemplate
      |> Ash.Query.filter(
        slug in [
          ^OpenCodeDefaults.planning_system_prompt_slug(),
          ^OpenCodeDefaults.execution_system_prompt_slug(),
          ^OpenCodeDefaults.pr_system_prompt_slug()
        ] and is_nil(project_id) and is_nil(user_id)
      )
      |> Ash.read!()
      |> Enum.each(&Ash.destroy!/1)

      {rendered, log} =
        with_log(fn -> AgentConfig.render_system_prompts(config, nil, nil) end)

      assert rendered.system_prompt_by_stage == %{
               "planning" => OpenCodeDefaults.planning_system_prompt(),
               "executing" => OpenCodeDefaults.execution_system_prompt(),
               "pr" => OpenCodeDefaults.pr_system_prompt()
             }

      assert log =~ "Missing PromptTemplate opencode_planning_system_prompt"
      assert log =~ "Missing PromptTemplate opencode_execution_system_prompt"
      assert log =~ "Missing PromptTemplate opencode_pr_system_prompt"
    end
  end

  describe "build_cli_args/5 — system_prompt_by_stage" do
    test "prepends the stage system prompt to a positional prompt", ctx do
      config = %{
        ctx.codex
        | system_prompt_by_stage: %{"executing" => "SYSTEM TEXT"}
      }

      args = AgentConfig.build_cli_args(config, "do it", [], :executing, nil)

      assert List.last(args) == "SYSTEM TEXT\n\ndo it"
    end

    test "prepends to a flag-passed prompt too, leaving the flag last-but-one", ctx do
      config = %{
        ctx.claude
        | system_prompt_by_stage: %{"executing" => "SYSTEM TEXT"}
      }

      args = AgentConfig.build_cli_args(config, "do it", [], :executing, nil)

      assert Enum.take(args, -2) == ["-p", "SYSTEM TEXT\n\ndo it"]
    end

    test "leaves the prompt untouched for a stage with no entry", ctx do
      config = %{ctx.codex | system_prompt_by_stage: %{"planning" => "PLAN TEXT"}}

      args = AgentConfig.build_cli_args(config, "do it", [], :executing, nil)

      assert List.last(args) == "do it"
    end

    test "leaves the prompt untouched when the resolved text is blank", ctx do
      config = %{ctx.codex | system_prompt_by_stage: %{"executing" => "   "}}

      args = AgentConfig.build_cli_args(config, "do it", [], :executing, nil)

      assert List.last(args) == "do it"
    end

    test "the seeded claude_code template carries no system_prompt_by_stage", ctx do
      # Claude Code takes its system prompt as a flag, in
      # permission_args_by_stage — a row carrying both would send it twice.
      assert ctx.claude.system_prompt_by_stage == %{}
    end
  end

  describe "render_system_prompts/3" do
    test "substitutes every stage's placeholder with the seeded body text", ctx do
      rendered = AgentConfig.render_system_prompts(ctx.codex, nil, nil)

      assert rendered.system_prompt_by_stage["planning"] ==
               CodexDefaults.planning_system_prompt()

      assert rendered.system_prompt_by_stage["executing"] ==
               CodexDefaults.execution_system_prompt()

      assert rendered.system_prompt_by_stage["pr"] == CodexDefaults.pr_system_prompt()
    end

    test "a project-scoped PromptTemplate wins over the system-global one", ctx do
      {:ok, project} =
        Ash.create(Project, %{
          name: "rsp-proj-#{System.unique_integer()}",
          path: "/tmp/rsp"
        })

      {:ok, _override} =
        Ash.create(PromptTemplate, %{
          slug: CodexDefaults.execution_system_prompt_slug(),
          name: "Project Codex Execution Override",
          body: "CUSTOM PROJECT EXECUTION PROMPT",
          project_id: project.id
        })

      rendered = AgentConfig.render_system_prompts(ctx.codex, project.id, nil)

      assert rendered.system_prompt_by_stage["executing"] ==
               "CUSTOM PROJECT EXECUTION PROMPT"
    end

    test "a missing template falls back to the literal CodexDefaults text and logs", ctx do
      PromptTemplate
      |> Ash.Query.filter(
        slug == ^CodexDefaults.execution_system_prompt_slug() and
          is_nil(project_id) and is_nil(user_id)
      )
      |> Ash.read_one!()
      |> Ash.destroy!()

      {rendered, log} =
        with_log(fn -> AgentConfig.render_system_prompts(ctx.codex, nil, nil) end)

      assert rendered.system_prompt_by_stage["executing"] ==
               CodexDefaults.execution_system_prompt()

      assert log =~ "Missing PromptTemplate codex_execution_system_prompt"
    end

    test "literal text with no placeholder passes through unchanged", ctx do
      config = %{ctx.codex | system_prompt_by_stage: %{"executing" => "Literal text"}}

      rendered = AgentConfig.render_system_prompts(config, nil, nil)

      assert rendered.system_prompt_by_stage["executing"] == "Literal text"
    end
  end

  describe "build_cli_args/5 — antigravity" do
    test "planning passes plan mode, the schema and a -p prompt", ctx do
      args = AgentConfig.build_cli_args(ctx.agy, "plan it", [], :planning, nil)

      assert args ==
               AntigravityDefaults.base_args() ++
                 AntigravityDefaults.permission_args_by_stage()["planning"] ++
                 ["-p", "{{prompt:agy_planning_system_prompt}}\n\nplan it"]
    end

    test "executing accepts edits and pins the chosen model", ctx do
      args =
        AgentConfig.build_cli_args(
          ctx.agy,
          "do it",
          [],
          :executing,
          "gemini-4-hydrogen-high"
        )

      assert ["--mode", "accept-edits", "--dangerously-skip-permissions"] --
               args == []

      assert ["--model", "gemini-4-hydrogen-high"] ==
               args |> Enum.drop_while(&(&1 != "--model")) |> Enum.take(2)

      assert List.last(args) =~ "do it"
    end

    test "rendered system prompts are prepended to the prompt", ctx do
      config = AgentConfig.render_system_prompts(ctx.agy, nil, nil)

      args = AgentConfig.build_cli_args(config, "do it", [], :executing, nil)

      assert List.last(args) ==
               AntigravityDefaults.execution_system_prompt() <> "\n\ndo it"
    end

    test "a missing template falls back to the literal default and logs", ctx do
      PromptTemplate
      |> Ash.Query.filter(
        slug == ^AntigravityDefaults.pr_system_prompt_slug() and
          is_nil(project_id) and is_nil(user_id)
      )
      |> Ash.read_one!()
      |> Ash.destroy!()

      {rendered, log} =
        with_log(fn -> AgentConfig.render_system_prompts(ctx.agy, nil, nil) end)

      assert rendered.system_prompt_by_stage["pr"] ==
               AntigravityDefaults.pr_system_prompt()

      assert log =~ "Missing PromptTemplate agy_pr_system_prompt"
    end

    test "every stage falls back to its literal default" do
      config = %AgentConfig{
        executable: "agy",
        parser: :antigravity_json,
        system_prompt_by_stage: %{
          "planning" => "{{prompt:agy_planning_system_prompt}}",
          "executing" => "{{prompt:agy_execution_system_prompt}}",
          "pr" => "{{prompt:agy_pr_system_prompt}}"
        }
      }

      PromptTemplate
      |> Ash.Query.filter(
        slug in [
          "agy_planning_system_prompt",
          "agy_execution_system_prompt",
          "agy_pr_system_prompt"
        ] and is_nil(project_id) and is_nil(user_id)
      )
      |> Ash.read!()
      |> Enum.each(&Ash.destroy!/1)

      {rendered, _log} =
        with_log(fn -> AgentConfig.render_system_prompts(config, nil, nil) end)

      assert rendered.system_prompt_by_stage == %{
               "planning" => AntigravityDefaults.planning_system_prompt(),
               "executing" => AntigravityDefaults.execution_system_prompt(),
               "pr" => AntigravityDefaults.pr_system_prompt()
             }
    end

    test "carries the agy runner image, parser and credential", ctx do
      assert ctx.agy.runner_image == AntigravityDefaults.runner_image()
      assert ctx.agy.parser == :antigravity_json
      assert ctx.agy.required_credential_kinds == [:gemini_api_key]
    end
  end

  describe "the seeded codex template" do
    test "points at an image that actually carries the CLI", ctx do
      assert ctx.codex.runner_image == CodexDefaults.runner_image()
    end

    test "declares the credential that becomes OPENAI_API_KEY", ctx do
      assert ctx.codex.required_credential_kinds == [:openai_api_key]
    end
  end

  describe "render_permission_args/3" do
    test "substitutes all three stages' placeholders with the seeded body text", ctx do
      rendered = AgentConfig.render_permission_args(ctx.claude, nil, nil)

      assert ClaudeCodeDefaults.planning_system_prompt() in rendered.permission_args_by_stage["planning"]
      assert ClaudeCodeDefaults.execution_system_prompt() in rendered.permission_args_by_stage["executing"]

      assert rendered.permission_args_by_stage["pr"] == [
               "--append-system-prompt",
               ClaudeCodeDefaults.pr_system_prompt(),
               "--json-schema",
               OutputContract.json_schema(:pr)
             ]
    end

    test "a project-scoped PromptTemplate with the same slug wins over the system-global one",
         ctx do
      {:ok, project} =
        Ash.create(Project, %{
          name: "arp-proj-#{System.unique_integer()}",
          path: "/tmp/arp"
        })

      {:ok, _override} =
        Ash.create(PromptTemplate, %{
          slug: "claude_planning_system_prompt",
          name: "Project Planning Override",
          body: "CUSTOM PROJECT PLANNING PROMPT",
          project_id: project.id
        })

      rendered = AgentConfig.render_permission_args(ctx.claude, project.id, nil)

      assert "CUSTOM PROJECT PLANNING PROMPT" in rendered.permission_args_by_stage["planning"]

      refute ClaudeCodeDefaults.planning_system_prompt() in rendered.permission_args_by_stage["planning"]
    end

    # Mirrors the real call site (`TaskRunner.start_runner/1`), where
    # `project_id` always comes from `task.project_id` — a required
    # (`allow_nil?(false)`) attribute — so `project_id` here is always
    # a real project, never `nil`.
    test "a user-scoped PromptTemplate wins over the system-global one but loses to a project-scoped one",
         ctx do
      {:ok, project} =
        Ash.create(Project, %{
          name: "arp-user-proj-#{System.unique_integer()}",
          path: "/tmp/arp-user"
        })

      user = Ash.Seed.seed!(User, %{email: "arp-user-#{System.unique_integer()}@x.com"})
      user_id = user.id

      {:ok, _user_override} =
        Ash.create(PromptTemplate, %{
          slug: "claude_planning_system_prompt",
          name: "User Planning Override",
          body: "CUSTOM USER PLANNING PROMPT",
          user_id: user_id
        })

      no_project_override_rendered =
        AgentConfig.render_permission_args(ctx.claude, project.id, user_id)

      assert "CUSTOM USER PLANNING PROMPT" in no_project_override_rendered.permission_args_by_stage["planning"]

      {:ok, _project_override} =
        Ash.create(PromptTemplate, %{
          slug: "claude_planning_system_prompt",
          name: "Project Planning Override",
          body: "CUSTOM PROJECT PLANNING PROMPT",
          project_id: project.id
        })

      with_project_override_rendered =
        AgentConfig.render_permission_args(ctx.claude, project.id, user_id)

      assert "CUSTOM PROJECT PLANNING PROMPT" in with_project_override_rendered.permission_args_by_stage["planning"]

      refute "CUSTOM USER PLANNING PROMPT" in with_project_override_rendered.permission_args_by_stage["planning"]
    end

    test "missing template falls back to the literal ClaudeCodeDefaults text and logs a warning",
         ctx do
      Enum.each(
        ~w(claude_planning_system_prompt claude_execution_system_prompt claude_pr_system_prompt),
        fn slug ->
          PromptTemplate
          |> Ash.Query.filter(slug == ^slug and is_nil(project_id) and is_nil(user_id))
          |> Ash.read_one!()
          |> Ash.destroy!()
        end
      )

      {rendered, log} =
        with_log(fn -> AgentConfig.render_permission_args(ctx.claude, nil, nil) end)

      assert ClaudeCodeDefaults.planning_system_prompt() in rendered.permission_args_by_stage["planning"]
      assert ClaudeCodeDefaults.execution_system_prompt() in rendered.permission_args_by_stage["executing"]
      assert ClaudeCodeDefaults.pr_system_prompt() in rendered.permission_args_by_stage["pr"]
      assert log =~ "Missing PromptTemplate"
    end

    test "non-placeholder strings pass through unchanged", ctx do
      rendered = AgentConfig.render_permission_args(ctx.claude, nil, nil)

      assert "--permission-mode" in rendered.permission_args_by_stage["planning"]
      assert "plan" in rendered.permission_args_by_stage["planning"]
      assert "--permission-mode" in rendered.permission_args_by_stage["executing"]
      assert "acceptEdits" in rendered.permission_args_by_stage["executing"]
    end

    test "an arbitrary user-created slug (not one of the three built-in stages) renders too" do
      {:ok, _custom} =
        Ash.create(PromptTemplate, %{
          slug: "my_experimental_planning_prompt",
          name: "Experimental Planning Prompt",
          body: "EXPERIMENTAL PLANNING PROMPT"
        })

      agent = agent_struct()

      project = %Project{
        path: "/p",
        permission_args_by_stage_override: %{
          "planning" => [
            "--append-system-prompt",
            "{{prompt:my_experimental_planning_prompt}}"
          ]
        }
      }

      config = AgentConfig.resolve(agent, project)
      rendered = AgentConfig.render_permission_args(config, nil, nil)

      assert rendered.permission_args_by_stage["planning"] == [
               "--append-system-prompt",
               "EXPERIMENTAL PLANNING PROMPT"
             ]
    end

    test "a missing arbitrary slug (no built-in default) falls back to an empty string and logs a warning" do
      agent = agent_struct()

      project = %Project{
        path: "/p",
        permission_args_by_stage_override: %{
          "planning" => [
            "--append-system-prompt",
            "{{prompt:never_seeded_slug}}"
          ]
        }
      }

      config = AgentConfig.resolve(agent, project)

      {rendered, log} =
        with_log(fn -> AgentConfig.render_permission_args(config, nil, nil) end)

      assert rendered.permission_args_by_stage["planning"] == [
               "--append-system-prompt",
               ""
             ]

      assert log =~ "Missing PromptTemplate never_seeded_slug"
    end

    test "a permission_args_by_stage_override with literal text (no placeholder) passes through untouched" do
      agent = agent_struct()

      project = %Project{
        path: "/p",
        permission_args_by_stage_override: %{
          "executing" => [
            "--permission-mode",
            "acceptEdits",
            "--append-system-prompt",
            "Old literal text"
          ]
        }
      }

      config = AgentConfig.resolve(agent, project)
      rendered = AgentConfig.render_permission_args(config, nil, nil)

      assert rendered.permission_args_by_stage["executing"] == [
               "--permission-mode",
               "acceptEdits",
               "--append-system-prompt",
               "Old literal text"
             ]
    end
  end

  describe "build_cli_args/5 — model flag" do
    test "appends the model flag and value when both are set", ctx do
      config = %{ctx.claude | model_flag: "--model"}

      args =
        AgentConfig.build_cli_args(
          config,
          "do it",
          [],
          :executing,
          "claude-opus-5"
        )

      assert Enum.take(args, -4) == ["--model", "claude-opus-5", "-p", "do it"]
    end

    test "omits the flag when model_flag is nil", ctx do
      config = %{ctx.claude | model_flag: nil}

      args =
        AgentConfig.build_cli_args(config, "do it", [], :executing, "claude-opus-5")

      refute "--model" in args
      refute "claude-opus-5" in args
    end

    test "omits the flag when model is nil", ctx do
      config = %{ctx.claude | model_flag: "--model"}

      args = AgentConfig.build_cli_args(config, "do it", [], :executing, nil)

      refute "--model" in args
    end
  end

  describe "prefix_tokens/2" do
    test "returns [] when command_prefix is nil", ctx do
      assert AgentConfig.prefix_tokens(ctx.claude, "/tmp/x") == []
    end

    test "tokenizes on whitespace and substitutes {{project_path}}", ctx do
      config = %{
        ctx.claude
        | command_prefix: "docker run --rm -v {{project_path}}:/w -w /w img"
      }

      assert AgentConfig.prefix_tokens(config, "/tmp/proj") == [
               "docker",
               "run",
               "--rm",
               "-v",
               "/tmp/proj:/w",
               "-w",
               "/w",
               "img"
             ]
    end
  end

  describe "ClaudeCodeDefaults.execution_system_prompt/0" do
    test "forbids background tasks and mandates opening a PR" do
      prompt = ClaudeCodeDefaults.execution_system_prompt()

      assert prompt =~ "background task"
      assert prompt =~ "gh pr create"
    end

    test "ends with the result object, not a trailing PR URL" do
      prompt = ClaudeCodeDefaults.execution_system_prompt()

      assert prompt =~ "StructuredOutput"
      assert prompt =~ ~s(decision="pr")
      assert prompt =~ ~s(decision="blocked")
      refute prompt =~ "last line"
    end
  end

  describe "resolve/2 — per-project overrides" do
    test "non-nil override wins over agent CLI default" do
      agent = agent_struct()

      project = %Project{
        path: "/p",
        base_retry_delay_ms_override: 500,
        executable_override: "claude-canary",
        env_vars_override: %{"FOO" => "bar"}
      }

      resolved = AgentConfig.resolve(agent, project)

      assert resolved.base_retry_delay_ms == 500
      assert resolved.executable == "claude-canary"
      assert resolved.env_vars == %{"FOO" => "bar"}
      assert resolved.base_args == agent.base_args
    end

    test "nil overrides fall back to agent CLI values" do
      resolved = AgentConfig.resolve(agent_struct(), %Project{path: "/p"})

      assert resolved.executable == "claude"
      assert resolved.base_retry_delay_ms == 5_000
      assert resolved.parser == :claude_code_json
    end

    test "carries the agent CLI's model_flag through (no project override exists)" do
      resolved = AgentConfig.resolve(agent_struct(), %Project{path: "/p"})

      assert resolved.model_flag == "--model"
    end
  end

  describe "resolve/2 — project-level runner_image override" do
    test "project override wins over agent CLI default" do
      agent = %{agent_struct() | runner_image: "ghcr.io/org/default:1.0"}
      project = %Project{path: "/p", runner_image_override: "ghcr.io/org/canary:1.0"}

      resolved = AgentConfig.resolve(agent, project)

      assert resolved.runner_image == "ghcr.io/org/canary:1.0"
    end

    test "nil project override falls back to the agent CLI's runner_image" do
      agent = %{agent_struct() | runner_image: "ghcr.io/org/default:1.0"}
      project = %Project{path: "/p", runner_image_override: nil}

      resolved = AgentConfig.resolve(agent, project)

      assert resolved.runner_image == "ghcr.io/org/default:1.0"
    end
  end

  describe "env_for_port/1" do
    test "renders env_vars as charlist tuples for Port", ctx do
      env = AgentConfig.env_for_port(ctx.claude)
      assert {~c"CLAUDECODE", ~c"false"} in env
    end
  end

  defp build_config(slug) do
    AgentConfig.resolve(agent!(slug), %Project{path: "/tmp/test"})
  end

  defp agent_struct do
    %Camelot.Agents.Agent{
      command_prefix: nil,
      executable: "claude",
      base_args: ["--output-format", "stream-json", "--verbose"],
      prompt_flag: "-p",
      tools_flag: "--allowedTools",
      model_flag: "--model",
      tools_separator: ",",
      permission_args_by_stage: %{
        "planning" => ["--permission-mode", "plan"],
        "executing" => ["--permission-mode", "acceptEdits"]
      },
      internal_tools: ["EnterPlanMode", "ExitPlanMode"],
      env_vars: %{"CLAUDECODE" => "false"},
      parser: :claude_code_json,
      base_retry_delay_ms: 5_000
    }
  end
end
