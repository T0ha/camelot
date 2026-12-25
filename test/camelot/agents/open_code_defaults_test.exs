defmodule Camelot.Agents.OpenCodeDefaultsTest do
  use ExUnit.Case, async: true

  alias Camelot.Agents.OpenCodeDefaults
  alias Camelot.Runtime.OutputContract

  @managed_config Path.join(File.cwd!(), "runner-images/opencode/opencode.json")

  describe "argv shape" do
    test "every run is a one-shot, standalone JSON run" do
      assert OpenCodeDefaults.base_args() == ["run", "--standalone", "--format", "json"]
      assert OpenCodeDefaults.prompt_flag() == nil
      assert OpenCodeDefaults.model_flag() == "--model"
      assert OpenCodeDefaults.executable() == "opencode"
      assert OpenCodeDefaults.parser() == :opencode_jsonl
    end

    test "planning selects the read-only agent; the other stages auto-approve" do
      assert OpenCodeDefaults.permission_args_by_stage() == %{
               "planning" => ["--agent", "camelot-plan"],
               "executing" => ["--auto"],
               "pr" => ["--auto"]
             }
    end

    test "no stage carries an output schema" do
      assert OpenCodeDefaults.output_schema_by_stage() == %{}
    end

    test "every stage gets an opencode system prompt placeholder" do
      assert OpenCodeDefaults.system_prompt_by_stage() == %{
               "planning" => "{{prompt:opencode_planning_system_prompt}}",
               "executing" => "{{prompt:opencode_execution_system_prompt}}",
               "pr" => "{{prompt:opencode_pr_system_prompt}}"
             }
    end

    test "the planning prompt spells out the JSON decision contract" do
      prompt = OpenCodeDefaults.planning_system_prompt()

      assert prompt =~ ~s("decision")
      assert prompt =~ ~s("plan")
      assert prompt =~ ~s("questions")
      assert prompt =~ "no code fences"
    end

    test "every stage prompt spells out its result object" do
      for {stage, prompt} <- [
            planning: OpenCodeDefaults.planning_system_prompt(),
            executing: OpenCodeDefaults.execution_system_prompt(),
            pr: OpenCodeDefaults.pr_system_prompt()
          ] do
        assert prompt =~ OutputContract.prompt_shape(stage)
        refute prompt =~ "last line"
      end
    end
  end

  describe "models" do
    test "the default is a free model, offered in the list" do
      assert OpenCodeDefaults.default_model() == "opencode/deepseek-v4.1-flash-free"
      assert OpenCodeDefaults.default_model() in OpenCodeDefaults.available_models()
    end

    test "only keyless opencode/* models are offered" do
      models = OpenCodeDefaults.available_models()

      assert Enum.all?(models, &String.starts_with?(&1, "opencode/"))
      assert Enum.all?(models, &(String.ends_with?(&1, "-free") or &1 == "opencode/big-pickle"))
      assert models == Enum.uniq(models)
    end

    test "there is no credential to probe models with" do
      assert OpenCodeDefaults.models_probe() == %{}
    end
  end

  describe "credentials and image" do
    test "requires no credential at all" do
      assert OpenCodeDefaults.required_credential_kinds() == []
    end

    test "runs in the dedicated opencode image" do
      assert OpenCodeDefaults.runner_image() ==
               "ghcr.io/t0ha/camelot-runner-opencode:latest"
    end

    test "env points at the managed config and ignores project config" do
      assert OpenCodeDefaults.env_vars() == %{
               "OPENCODE_CONFIG_DIR" => "/opt/agent-cli/opencode",
               "OPENCODE_DISABLE_PROJECT_CONFIG" => "1",
               "OPENCODE_DISABLE_AUTOUPDATE" => "1"
             }
    end
  end

  describe "the managed config baked into the image" do
    setup do
      %{config: @managed_config |> File.read!() |> Jason.decode!()}
    end

    test "denies questions for every agent", %{config: config} do
      assert config["permission"]["question"] == "deny"
      assert get_in(config, ["agent", "camelot-plan", "permission", "question"]) == "deny"
    end

    test "defines the planning agent the planning stage selects", %{config: config} do
      assert Map.has_key?(config["agent"], OpenCodeDefaults.planning_agent())
    end

    test "the planning agent denies by default and never edits", %{config: config} do
      permission = config["agent"]["camelot-plan"]["permission"]

      assert permission["*"] == "deny"
      assert permission["read"] == "allow"
      refute Map.has_key?(permission, "edit")
      refute Map.has_key?(permission, "subagent")
      assert permission["shell"]["*"] == "deny"
    end

    test "the planning shell allowlist blocks redirection", %{config: config} do
      shell = config["agent"]["camelot-plan"]["permission"]["shell"]

      assert shell["*>*"] == "deny"
      assert shell["*--output*"] == "deny"

      # OpenCode applies the last matching rule, so the denies must
      # come after every allow in the file.
      raw = File.read!(@managed_config)
      {last_allow, _len} = raw |> :binary.matches(~s(": "allow")) |> List.last()
      {redirect_deny, _len} = :binary.match(raw, ~s("*>*": "deny"))
      assert redirect_deny > last_allow

      refute Enum.any?(shell, fn {pattern, effect} ->
               effect == "allow" and
                 String.match?(pattern, ~r/^(rm|mv|cp|touch|tee|sed|git (push|commit|checkout|reset))\b/)
             end)
    end

    test "no permission is left on ask", %{config: config} do
      refute config |> Jason.encode!() |> String.contains?(~s("ask"))
    end
  end
end
