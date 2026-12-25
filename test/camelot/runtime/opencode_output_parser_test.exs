defmodule Camelot.Runtime.OpenCodeOutputParserTest do
  @moduledoc """
  `:opencode_jsonl` against `opencode run --format json` output captured
  from OpenCode CLI 2.5.1 (`test/fixtures/opencode/`). `rate_limit.jsonl`
  is built from the CLI's `APIError` shape, since a free-tier 429 can't
  be triggered on demand.
  """
  use ExUnit.Case, async: true

  alias Camelot.Runtime.OutputParser

  @fixtures Path.expand("../../fixtures/opencode", __DIR__)

  defp fixture(name), do: File.read!(Path.join(@fixtures, name <> ".jsonl"))

  defp parse(buffer), do: OutputParser.parse(:opencode_jsonl, buffer)

  describe "a plain text answer" do
    test "is the result, with cost and tokens from step_finish" do
      assert {:ok, parsed} = parse(fixture("text"))

      assert parsed.result_text == "hello"
      refute Map.has_key?(parsed, :assistant_texts)
      assert parsed.cost_usd == 0.0
      assert parsed.num_turns == 1
      assert parsed.structured == nil
      assert parsed.permission_denials == []

      assert parsed.usage == %{
               "input_tokens" => 3604,
               "output_tokens" => 3,
               "reasoning_tokens" => 7,
               "cache_read_input_tokens" => 1280,
               "cache_creation_input_tokens" => 0
             }
    end

    test "duration spans the first to the last event" do
      assert {:ok, %{duration_ms: 129}} = parse(fixture("text"))
    end
  end

  describe "a multi-step run with tool use" do
    test "aggregates cost and tokens across every step" do
      assert {:ok, parsed} = parse(fixture("tool_use"))

      assert parsed.num_turns == 6
      assert parsed.cost_usd == 0.0

      assert parsed.usage == %{
               "input_tokens" => 2946,
               "output_tokens" => 441,
               "reasoning_tokens" => 295,
               "cache_read_input_tokens" => 12_032,
               "cache_creation_input_tokens" => 0
             }
    end

    test "the final text is the result; tool output is not" do
      assert {:ok, parsed} = parse(fixture("tool_use"))

      assert parsed.result_text =~ "Permission denied"
      refute parsed.result_text =~ "\"tool\""
    end

    test "sums a non-zero cost as a float" do
      buffer =
        Enum.map_join([0.0125, 0.5], "\n", fn cost ->
          step_finish(cost, %{"input" => 10, "output" => 2})
        end)

      assert {:ok, %{cost_usd: cost, num_turns: 2}} = parse(text("done") <> "\n" <> buffer)
      assert_in_delta cost, 0.5125, 1.0e-9
    end

    test "answers with the last assistant turn" do
      buffer = Enum.join([text("Looking at the repo.", "p1"), text("All done.", "p2")], "\n")

      assert {:ok, parsed} = parse(buffer)
      assert parsed.result_text == "All done."
    end

    test "a text part streamed twice counts once, as its final version" do
      buffer = Enum.join([text("Draft", "p1"), text("Draft, finished.", "p1")], "\n")

      assert {:ok, %{result_text: "Draft, finished."}} = parse(buffer)
    end
  end

  describe "a planning run" do
    test "surfaces the bare JSON decision as structured" do
      assert {:ok, parsed} = parse(fixture("planning"))

      assert %{"decision" => "plan", "plan" => plan} = parsed.structured
      assert plan =~ "CONTRIBUTING.md"
      assert parsed.num_turns == 3
    end

    test "unwraps a fenced decision" do
      answer = "```json\n" <> ~s({"decision":"question","plan":null,"questions":["Which branch?"]}) <> "\n```"

      assert {:ok, %{structured: %{"decision" => "question", "questions" => ["Which branch?"]}}} =
               parse(text(answer))
    end

    test "leaves prose without a decision unstructured" do
      assert {:ok, %{structured: nil}} = parse(text(~s(Here is {"foo": 1})))
    end
  end

  describe "an executing run" do
    test "surfaces the pr result object as structured" do
      object = %{
        "decision" => "pr",
        "pr_url" => "https://github.com/acme/app/pull/7",
        "summary" => "Fixed it.",
        "questions" => nil,
        "reason" => nil
      }

      buffer = Enum.join([text("Opening the PR.", "p1"), text(Jason.encode!(object), "p2")], "\n")

      assert {:ok, %{structured: ^object}} = parse(buffer)
    end

    test "never reads a PR URL out of prose" do
      prose = "Opened https://github.com/acme/app/pull/7 for you."

      assert {:ok, %{structured: nil, result_text: ^prose}} = parse(text(prose))
    end
  end

  describe "errors" do
    test "a terminal error event fails the run" do
      assert {:error, "opencode error: Model unavailable: opencode/does-not-exist-free"} =
               parse(fixture("error"))
    end

    test "a free-model rate limit fails with its status code" do
      assert {:error, message} = parse(fixture("rate_limit"))

      assert message ==
               "opencode error: APIError (429): Rate limit exceeded for free " <>
                 "model opencode/deepseek-v4.1-flash-free. Please try again later."
    end

    test "an error after interim text still fails" do
      error = ~s({"type":"error","error":{"name":"UnknownError","data":{"message":"boom"}}})

      assert {:error, "opencode error: UnknownError: boom"} =
               parse(text("Working on it") <> "\n" <> error)
    end

    test "an error event with no message names its type" do
      assert {:error, "opencode error: provider.no-route"} =
               parse(~s({"type":"error","error":{"type":"provider.no-route"}}))
    end
  end

  describe "noise and empty output" do
    test "tolerates runner log lines and non-JSON around the events" do
      buffer =
        "[entrypoint] cloning https://github.com/acme/app\n" <>
          "\e[32mINFO\e[0m starting opencode\n" <>
          fixture("text") <>
          "\nnot json {\n[entrypoint] exit 0\n"

      assert {:ok, %{result_text: "hello", num_turns: 1}} = parse(buffer)
    end

    test "empty output is an error" do
      assert {:error, "no JSON object found in output"} = parse("")
    end

    test "output with no events at all is an error" do
      assert {:error, "no JSON object found in output"} =
               parse("bash: opencode: command not found\n")
    end

    test "a run with steps but no text has an empty result" do
      assert {:ok, %{result_text: "", structured: nil, num_turns: 1}} =
               parse(step_finish(0, %{"input" => 1, "output" => 0}))
    end
  end

  defp text(body, id \\ "prt_text") do
    Jason.encode!(%{
      "type" => "text",
      "timestamp" => 1_798_126_275_111,
      "part" => %{"id" => id, "type" => "text", "text" => body}
    })
  end

  defp step_finish(cost, tokens) do
    Jason.encode!(%{
      "type" => "step_finish",
      "timestamp" => 1_798_126_275_148,
      "part" => %{"type" => "step-finish", "reason" => "stop", "cost" => cost, "tokens" => tokens}
    })
  end
end
