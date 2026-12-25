defmodule Camelot.Runtime.OutputContractTest do
  use ExUnit.Case, async: true

  alias Camelot.Runtime.OutputContract

  @stages [:planning, :executing, :pr]

  describe "decisions/1" do
    test "lists each stage's allowed decisions" do
      assert OutputContract.decisions(:planning) == ["plan", "question"]
      assert OutputContract.decisions(:executing) == ["pr", "question", "blocked"]
      assert OutputContract.decisions(:pr) == ["done", "question", "blocked"]
    end
  end

  describe "schema/1 (Claude Code, Antigravity)" do
    for stage <- @stages do
      test "#{stage} is an object schema keyed on decision" do
        schema = OutputContract.schema(unquote(stage))

        assert schema["type"] == "object"
        assert schema["required"] == ["decision"]

        assert schema["properties"]["decision"]["enum"] ==
                 OutputContract.decisions(unquote(stage))

        assert schema == Jason.decode!(OutputContract.json_schema(unquote(stage)))
      end
    end

    test "planning carries plan, plan_file and questions" do
      assert :planning |> OutputContract.schema() |> property_names() ==
               ~w(decision plan plan_file questions)
    end

    test "executing carries pr_url, summary, questions and reason" do
      assert :executing |> OutputContract.schema() |> property_names() ==
               ~w(decision pr_url questions reason summary)
    end

    test "pr carries summary, questions and reason" do
      assert :pr |> OutputContract.schema() |> property_names() ==
               ~w(decision questions reason summary)
    end
  end

  describe "strict_schema/1 (Codex)" do
    for stage <- @stages do
      test "#{stage} meets OpenAI strict-mode rules" do
        schema = OutputContract.strict_schema(unquote(stage))
        properties = schema["properties"]

        assert schema["additionalProperties"] == false
        assert Enum.sort(schema["required"]) == Enum.sort(Map.keys(properties))
        assert properties["decision"]["type"] == "string"

        for {name, property} <- properties, name != "decision" do
          assert is_list(property["type"]), "#{name} must be a nullable union"
          assert "null" in property["type"]
        end

        assert schema ==
                 Jason.decode!(OutputContract.strict_json_schema(unquote(stage)))
      end
    end
  end

  describe "prompt_shape/1 (Kimi, raw_text)" do
    test "spells out every field with its decisions" do
      shape = OutputContract.prompt_shape(:executing)

      assert shape =~ ~s("decision": "pr" | "question" | "blocked")
      assert shape =~ ~s("pr_url": string | null)
      assert shape =~ ~s("questions": [string] | null)
      assert shape =~ ~s("reason": string | null)
    end
  end

  describe "decide/2" do
    test "planning plan, with and without a plan file" do
      assert {:plan, "Step 1", nil} =
               OutputContract.decide(:planning, %{"decision" => "plan", "plan" => " Step 1 "})

      assert {:plan, "Summary", "/home/agent/.claude/plans/p.md"} =
               OutputContract.decide(:planning, %{
                 "decision" => "plan",
                 "plan" => "Summary",
                 "plan_file" => "/home/agent/.claude/plans/p.md"
               })
    end

    test "a blank plan is not a valid object" do
      assert :invalid = OutputContract.decide(:planning, %{"decision" => "plan", "plan" => " "})
    end

    test "questions render as a bulleted list on every stage" do
      for stage <- @stages do
        assert {:question, "- Which DB?\n- Which env?"} =
                 OutputContract.decide(stage, %{
                   "decision" => "question",
                   "questions" => ["Which DB?", "Which env?"]
                 })
      end
    end

    test "a question decision without questions is not valid" do
      assert :invalid =
               OutputContract.decide(:executing, %{"decision" => "question", "questions" => []})
    end

    test "executing pr carries the URL and summary" do
      assert {:pr, "https://github.com/o/r/pull/1", "Done"} =
               OutputContract.decide(:executing, %{
                 "decision" => "pr",
                 "pr_url" => "https://github.com/o/r/pull/1",
                 "summary" => "Done"
               })
    end

    test "executing pr with a null URL is still a pr decision" do
      assert {:pr, nil, nil} =
               OutputContract.decide(:executing, %{"decision" => "pr", "pr_url" => nil})
    end

    test "blocked carries its reason on executing and pr" do
      for stage <- [:executing, :pr] do
        assert {:blocked, "No push access"} =
                 OutputContract.decide(stage, %{
                   "decision" => "blocked",
                   "reason" => "No push access"
                 })
      end
    end

    test "pr done carries the summary" do
      assert {:done, "Fixed CI"} =
               OutputContract.decide(:pr, %{"decision" => "done", "summary" => "Fixed CI"})
    end

    test "a decision that does not belong to the stage is invalid" do
      assert :invalid = OutputContract.decide(:planning, %{"decision" => "pr"})
      assert :invalid = OutputContract.decide(:pr, %{"decision" => "pr"})
      assert :invalid = OutputContract.decide(:executing, %{"decision" => "done"})
    end

    test "nil or a decision-less map is invalid" do
      assert :invalid = OutputContract.decide(:executing, nil)
      assert :invalid = OutputContract.decide(:executing, %{"pr_url" => "x"})
    end
  end

  describe "pull_request_ref/1" do
    test "reads owner, repo and number from a PR URL" do
      assert {:ok, {"T0ha", "content_vault", 66}} =
               OutputContract.pull_request_ref("https://github.com/T0ha/content_vault/pull/66")
    end

    test "tolerates a trailing path or fragment" do
      assert {:ok, {"o", "r", 7}} =
               OutputContract.pull_request_ref("https://github.com/o/r/pull/7/files#diff")
    end

    test "rejects anything that is not a github.com PR URL" do
      assert :error = OutputContract.pull_request_ref("https://gitlab.com/o/r/pull/7")
      assert :error = OutputContract.pull_request_ref("https://github.com/o/r/issues/7")
      assert :error = OutputContract.pull_request_ref("not a url")
      assert :error = OutputContract.pull_request_ref(nil)
    end
  end

  defp property_names(schema), do: schema["properties"] |> Map.keys() |> Enum.sort()
end
