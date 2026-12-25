defmodule Camelot.Runtime.UsageLimitTest do
  use ExUnit.Case, async: true

  alias Camelot.Runtime.UsageLimit

  @now ~U[2026-10-08 12:00:00.000000Z]

  describe "claude_code_json" do
    test "a rejected rate_limit_event wins over free text" do
      resets_at = DateTime.to_unix(~U[2026-10-08 17:00:00Z])

      buffer =
        Enum.join(
          [
            Jason.encode!(%{"type" => "system"}),
            Jason.encode!(%{
              "type" => "rate_limit_event",
              "rate_limit_info" => %{"status" => "rejected", "resetsAt" => resets_at, "rateLimitType" => "5h"}
            }),
            Jason.encode!(%{"type" => "assistant", "message" => %{"content" => [%{"type" => "text", "text" => "error"}]}})
          ],
          "\n"
        )

      parsed = {:error, "claude error: You've hit your 5h limit"}

      assert {:limited, %{reset_at: reset_at, window: "5h"}} =
               UsageLimit.detect(:claude_code_json, parsed, buffer, @now)

      # The margin nudges the reset time a couple of minutes later
      # than the raw `resetsAt` so a dispatch tick landing right on
      # the boundary doesn't immediately get rejected again.
      assert DateTime.after?(reset_at, ~U[2026-10-08 17:00:00Z])
      assert DateTime.diff(reset_at, ~U[2026-10-08 17:00:00Z]) == 120
    end

    test "only the last rate_limit_event counts" do
      buffer =
        Enum.join(
          [
            Jason.encode!(%{
              "type" => "rate_limit_event",
              "rate_limit_info" => %{"status" => "rejected", "resetsAt" => 1_000, "rateLimitType" => "5h"}
            }),
            Jason.encode!(%{"type" => "rate_limit_event", "rate_limit_info" => %{"status" => "allowed"}})
          ],
          "\n"
        )

      parsed = {:error, "claude error: boom"}

      assert UsageLimit.detect(:claude_code_json, parsed, buffer, @now) == :none
    end

    test "falls back to free-text wording when no rate_limit_event is present" do
      parsed = {:error, "claude error: You've hit your usage limit for this plan"}

      assert {:limited, %{reset_at: reset_at, window: nil}} =
               UsageLimit.detect(:claude_code_json, parsed, "", @now)

      assert DateTime.after?(reset_at, @now)
    end

    test "an unknown reset time falls back to the configured number of minutes" do
      previous = Application.get_env(:camelot, :runner, [])
      Application.put_env(:camelot, :runner, Keyword.put(previous, :usage_limit_fallback_minutes, 30))
      on_exit(fn -> Application.put_env(:camelot, :runner, previous) end)

      parsed = {:error, "claude error: limit reached, try again later"}

      assert {:limited, %{reset_at: reset_at}} =
               UsageLimit.detect(:claude_code_json, parsed, "", @now)

      assert DateTime.diff(reset_at, @now) == 30 * 60
    end

    test "a plain error with no limit wording is not a pause" do
      parsed = {:error, "claude error: something else went wrong"}

      assert UsageLimit.detect(:claude_code_json, parsed, "", @now) == :none
    end

    test "a successful run is never flagged" do
      parsed = {:ok, %{result_text: "all good"}}

      assert UsageLimit.detect(:claude_code_json, parsed, "", @now) == :none
    end
  end

  describe "codex_jsonl" do
    test "detects usage-limit wording in the turn.failed error" do
      parsed = {:error, "codex error: You have hit your usage limit. Try again in 2 hours 30 minutes."}

      assert {:limited, %{reset_at: reset_at, window: nil}} =
               UsageLimit.detect(:codex_jsonl, parsed, "", @now)

      assert DateTime.diff(reset_at, @now) == 2 * 3600 + 30 * 60 + 120
    end

    test "falls back when the wait can't be parsed" do
      parsed = {:error, "codex error: usage limit reached"}

      assert {:limited, %{reset_at: reset_at}} =
               UsageLimit.detect(:codex_jsonl, parsed, "", @now)

      assert DateTime.diff(reset_at, @now) == UsageLimit.fallback_minutes() * 60
    end

    test "a plain 429 with no limit wording is not a pause" do
      parsed = {:error, "codex error: request failed with status 429"}

      assert UsageLimit.detect(:codex_jsonl, parsed, "", @now) == :none
    end
  end

  describe "antigravity_json" do
    test "a quota-exhausted result is a pause" do
      parsed = {:error, "antigravity error: quota exhausted"}

      assert {:limited, %{reset_at: reset_at}} =
               UsageLimit.detect(:antigravity_json, parsed, "", @now)

      assert DateTime.diff(reset_at, @now) == UsageLimit.fallback_minutes() * 60
    end

    test "a Gemini RESOURCE_EXHAUSTED error is a pause" do
      parsed =
        {:error, "antigravity error: 429 RESOURCE_EXHAUSTED: You exceeded your current quota"}

      assert {:limited, _info} = UsageLimit.detect(:antigravity_json, parsed, "", @now)
    end

    test "an unrelated failure is not a pause" do
      parsed = {:error, "antigravity error: tool call failed"}

      assert UsageLimit.detect(:antigravity_json, parsed, "", @now) == :none
    end
  end

  describe "kimi_jsonl" do
    # The CLI already retried the 429 internally, so one reaching
    # Camelot means the retries are exhausted.
    test "a provider.rate_limit error is a pause" do
      parsed = {:error, "kimi error: provider.rate_limit: 429 Too Many Requests"}

      assert {:limited, %{reset_at: reset_at, window: nil}} =
               UsageLimit.detect(:kimi_jsonl, parsed, "", @now)

      assert DateTime.diff(reset_at, @now) == UsageLimit.fallback_minutes() * 60
    end

    test "quota exhaustion is a pause" do
      parsed =
        {:error,
         "kimi error: provider.api_error: 429 You exceeded your current " <>
           "token quota, please check your account balance"}

      assert {:limited, _info} = UsageLimit.detect(:kimi_jsonl, parsed, "", @now)
    end

    test "an account in arrears is a pause" do
      parsed = {:error, "kimi error: provider.api_error: 403 Your account is in arrears"}

      assert {:limited, _info} = UsageLimit.detect(:kimi_jsonl, parsed, "", @now)
    end

    # Verbatim kimi-code output for a Kimi Code plan quota rejection.
    @subscription "https://www.kimi.com/settings/subscription?tab=quota"

    defp kimi_429(text) do
      {:error, "kimi error: provider.api_error: 429 " <> text <> " " <> @subscription}
    end

    test "the 5-hour limit pauses for the default fallback" do
      parsed =
        kimi_429(
          "You've reached your 5-hour usage limit. Your quota will reset " <>
            "when the current 5-hour window ends. To continue now, purchase " <>
            "extra usage or upgrade your plan:"
        )

      assert {:limited, %{reset_at: reset_at, window: "5-hour", estimated?: true}} =
               UsageLimit.detect(:kimi_jsonl, parsed, "", @now)

      assert DateTime.diff(reset_at, @now) == UsageLimit.fallback_minutes() * 60
    end

    test "the monthly limit pauses for a day" do
      parsed =
        kimi_429(
          "You've reached your monthly usage limit for this billing cycle. " <>
            "Your quota will be refreshed in the next cycle."
        )

      assert {:limited, %{reset_at: reset_at, window: "monthly", estimated?: true}} =
               UsageLimit.detect(:kimi_jsonl, parsed, "", @now)

      assert DateTime.diff(reset_at, @now) == 24 * 3600
    end

    test "the legacy weekly limit pauses for a day" do
      parsed = kimi_429("You've reached your weekly (7-day) usage limit.")

      assert {:limited, %{reset_at: reset_at, window: "weekly"}} =
               UsageLimit.detect(:kimi_jsonl, parsed, "", @now)

      assert DateTime.diff(reset_at, @now) == 24 * 3600
    end

    test "an empty credit or Extra Usage balance pauses for a day" do
      for text <- [
            "Your credit balance is insufficient.",
            "Your organization's Extra Usage balance has run out.",
            "You've reached the Extra Usage limit set for your account by your organization."
          ] do
        assert {:limited, %{reset_at: reset_at, window: nil}} =
                 UsageLimit.detect(:kimi_jsonl, kimi_429(text), "", @now)

        assert DateTime.diff(reset_at, @now) == 24 * 3600
      end
    end

    # A risk-control limit, not a quota: the normal retry path handles it.
    test "the concurrent request limit is not a pause" do
      parsed = kimi_429("You've reached your concurrent request limit.")

      assert UsageLimit.detect(:kimi_jsonl, parsed, "", @now) == :none
    end

    test "an auth error is not a pause" do
      parsed =
        {:error,
         "kimi error: provider.auth_error: 401 The API Key appears to be " <>
           "invalid or may have expired."}

      assert UsageLimit.detect(:kimi_jsonl, parsed, "", @now) == :none
    end
  end

  describe "opencode_jsonl" do
    # Keyless free models have no credential row to pause, so a free-tier
    # 429 goes through the normal task retry path instead.
    test "a free-model rate limit is never a credential pause" do
      buffer = File.read!("test/fixtures/opencode/rate_limit.jsonl")
      parsed = Camelot.Runtime.OutputParser.parse(:opencode_jsonl, buffer)

      assert {:error, "opencode error: APIError (429): " <> _rest} = parsed
      assert UsageLimit.detect(:opencode_jsonl, parsed, buffer, @now) == :none
    end

    test "neither is any other opencode error" do
      parsed = {:error, "opencode error: You have hit your usage limit"}

      assert UsageLimit.detect(:opencode_jsonl, parsed, "", @now) == :none
    end
  end

  test "an unrecognised parser is never a pause" do
    assert UsageLimit.detect(:raw_text, {:error, "boom"}, "", @now) == :none
  end
end
