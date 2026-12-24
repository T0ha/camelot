defmodule Camelot.Runtime.OutputParser do
  @moduledoc """
  Parses CLI output based on the parser strategy
  recorded on the agent's template.

  - `:claude_code_json` expects a single JSON object with a
    `result` field plus optional `is_error`, `cost_usd`,
    `duration_ms`, `duration_api_ms`, `num_turns`, `usage`,
    and `permission_denials`.
  - `:codex_jsonl` expects the `codex exec --json` event
    stream: one JSON object per line, with the agent's own
    messages arriving as `item.completed` events whose item
    `type` is `agent_message`. Under `--output-schema` that
    final message is a JSON object, surfaced as `structured`.
  - `:antigravity_json` expects the `agy --output-format stream-json`
    event stream, reading the run from its final
    `{"event": "result", "result": {...}}` object.
  - `:kimi_jsonl` expects the `kimi --output-format stream-json`
    event stream: `role`-tagged JSON lines (`meta`, `assistant`,
    `tool`), interleaved with whatever the CLI and its `Bash` tool
    wrote to stderr. The last assistant `content` is the result; a
    JSON decision object in it is surfaced as `structured`.
  - `:opencode_jsonl` expects the `opencode run --format json` event
    stream: `type`-tagged JSON lines (`step_start`, `text`,
    `tool_use`, `step_finish`, `error`), possibly surrounded by runner
    log lines. Every `text` part is an assistant turn and the last one
    is the result; a JSON decision object in it is surfaced as
    `structured`. Cost and tokens are summed across `step_finish`
    events, and any `error` event fails the run.
  - `:raw_text` passes the buffer through unchanged.
  """

  @type parser ::
          :claude_code_json
          | :codex_jsonl
          | :kimi_jsonl
          | :opencode_jsonl
          | :antigravity_json
          | :raw_text

  @type permission_denial :: %{
          tool_name: String.t(),
          tool_use_id: String.t(),
          tool_input: map()
        }

  @type parsed :: %{
          result_text: String.t(),
          cost_usd: float() | nil,
          duration_ms: integer() | nil,
          duration_api_ms: integer() | nil,
          num_turns: integer() | nil,
          usage: map() | nil,
          permission_denials: [permission_denial()],
          structured: map() | nil,
          assistant_texts: [String.t()]
        }

  @spec parse(parser(), String.t()) ::
          {:ok, parsed()} | {:error, String.t()}
  def parse(:raw_text, buffer) do
    {:ok,
     %{
       result_text: buffer,
       cost_usd: nil,
       duration_ms: nil,
       duration_api_ms: nil,
       num_turns: nil,
       usage: nil,
       permission_denials: [],
       structured: nil,
       assistant_texts: []
     }}
  end

  def parse(:codex_jsonl, buffer) do
    case decode_lines(buffer) do
      [] -> {:error, "no JSON object found in output"}
      events -> from_codex_events(events)
    end
  end

  def parse(:antigravity_json, buffer) do
    case decode_lines(buffer) do
      [] -> {:error, "no JSON object found in output"}
      events -> events |> last_agy_result() |> from_agy_result()
    end
  end

  def parse(:kimi_jsonl, buffer) do
    events = decode_lines(buffer)

    case {kimi_assistant_texts(events), kimi_error(buffer)} do
      {_texts, {:fatal, message}} -> {:error, "kimi error: " <> message}
      {[], {:usage, message}} -> {:error, "kimi error: " <> message}
      {[], :none} when events == [] -> {:error, "no JSON object found in output"}
      {texts, _error} -> {:ok, kimi_result(texts)}
    end
  end

  def parse(:opencode_jsonl, buffer) do
    case decode_lines(buffer) do
      [] -> {:error, "no JSON object found in output"}
      events -> from_opencode_events(events)
    end
  end

  def parse(:claude_code_json, "") do
    {:error, "empty output"}
  end

  def parse(:claude_code_json, buffer) do
    case extract_json(buffer) do
      {result, objects} -> from_result(result, objects)
      :error -> {:error, "no JSON object found in output"}
    end
  end

  defp from_result(%{"is_error" => true, "result" => message}, _objects) when is_binary(message) do
    {:error, "claude error: " <> message}
  end

  defp from_result(%{"result" => result} = data, objects) do
    denials = parse_denials(data["permission_denials"])
    {result_text, denials} = maybe_extract_plan(result, denials)

    {:ok,
     %{
       result_text: result_text,
       cost_usd: data["cost_usd"] || data["total_cost_usd"],
       duration_ms: data["duration_ms"],
       duration_api_ms: data["duration_api_ms"],
       num_turns: data["num_turns"],
       usage: data["usage"],
       permission_denials: denials,
       structured: structured_output(data),
       assistant_texts: assistant_texts(objects)
     }}
  end

  defp from_result(_data, _objects), do: {:error, "unexpected JSON structure"}

  @doc """
  Every decodable JSON object in `buffer`, in stream order. Exposed so
  `Camelot.Runtime.UsageLimit` can rescan a `:claude_code_json` run's
  raw JSONL for a `rate_limit_event` line after `parse/2` has already
  reduced the buffer to a single `{:error, _}` result.
  """
  @spec jsonl_events(String.t()) :: [map()]
  def jsonl_events(buffer), do: decode_lines(buffer)

  # `--json-schema` runs force a `StructuredOutput` tool call; the result
  # event then carries the validated object under `structured_output`
  # (the `result` field holds the same payload as a JSON string).
  defp structured_output(%{"structured_output" => %{} = s}), do: s
  defp structured_output(_), do: nil

  # Every top-level assistant text block, in stream order. The final
  # `result` field is only the LAST assistant turn — often a trailing
  # meta-sentence — so callers that need the full picture (e.g. a plan or
  # a question emitted in an earlier turn) read these instead. Sub-agent
  # turns (non-nil `parent_tool_use_id`) are skipped.
  defp assistant_texts(objects) do
    objects
    |> Enum.filter(&(assistant_event?(&1) and top_level?(&1)))
    |> Enum.flat_map(&text_blocks/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp assistant_event?(%{"type" => "assistant"}), do: true
  defp assistant_event?(_), do: false

  defp text_blocks(%{"message" => %{"content" => content}}) when is_list(content) do
    for %{"type" => "text", "text" => text} <- content, is_binary(text), do: text
  end

  defp text_blocks(_), do: []

  # Tries the whole buffer first (fast path for a single-object
  # `--output-format json` result), then falls back to scanning the
  # per-line objects. Container runners emit entrypoint log lines
  # before the CLI output and terminal escape codes after, so a
  # whole-buffer decode often fails even though valid JSON lines are
  # in there.
  #
  # Returns `{result_object, all_objects}` so callers can read both the
  # chosen result event and every decoded event (for `assistant_texts`).
  defp extract_json(buffer) do
    case Jason.decode(String.trim(buffer)) do
      {:ok, data} -> {data, [data]}
      {:error, _} -> extract_json_from_lines(buffer)
    end
  end

  # `--output-format stream-json` emits one JSON object per line:
  # a system/init event, assistant/tool events, then a final
  # `type: "result"` event carrying the same fields the single-object
  # format uses. Prefer that result event; fall back to the last
  # decodable object so a single-object buffer wrapped in log/terminal
  # noise still parses.
  defp extract_json_from_lines(buffer) do
    objects = decode_lines(buffer)

    pick_object(last_result_event(objects), objects)
  end

  # Every decodable JSON object in the buffer, in stream order.
  # Container runners emit entrypoint log lines around the CLI output
  # and Codex writes its own progress notes to stderr, which the runner
  # merges into the same buffer — undecodable lines are simply dropped.
  defp decode_lines(buffer) do
    buffer
    |> String.split(~r/\r?\n/)
    |> Enum.flat_map(&decode_line_to_list/1)
  end

  # Pair the chosen result object with the full object list; `:error`
  # (no decodable object at all) propagates unchanged.
  defp pick_object(nil, []), do: :error
  defp pick_object(nil, objects), do: {List.last(objects), objects}
  defp pick_object(result, objects), do: {result, objects}

  # A resumed session — the agent yields to a background sub-agent, then
  # wakes on a task-notification — runs as several `claude` invocations
  # concatenated into one log, each emitting its own `type: "result"`
  # event. Every result event is a cumulative snapshot of the session, so
  # the last top-level one is the terminal state (its cost and turn count
  # already include the earlier invocations). Sub-agent streams are inlined
  # with a non-nil `parent_tool_use_id`; skip them so a sub-agent result can
  # never masquerade as the session result.
  #
  # Prefer the last top-level result event with a non-blank `result`: a
  # resumed session's final invocation is sometimes a wake/yield turn that
  # emits an empty result, which would otherwise discard the real answer
  # produced by an earlier invocation (still present in the log). Fall back
  # to the plain last event when every result is blank.
  defp last_result_event(objects) do
    top_level = Enum.filter(objects, &(result_event?(&1) and top_level?(&1)))

    top_level
    |> Enum.reverse()
    |> Enum.find(&result_present?/1)
    |> case do
      nil -> List.last(top_level)
      event -> event
    end
  end

  defp result_event?(%{"type" => "result"}), do: true
  defp result_event?(_), do: false

  defp result_present?(%{"result" => result}) when is_binary(result) do
    String.trim(result) != ""
  end

  defp result_present?(_), do: false

  defp top_level?(%{"parent_tool_use_id" => nil}), do: true
  defp top_level?(%{"parent_tool_use_id" => _id}), do: false
  defp top_level?(_), do: true

  defp decode_line_to_list(line) do
    case decode_line(line) do
      {:ok, data} -> [data]
      _ -> []
    end
  end

  defp decode_line(line) do
    cleaned = line |> strip_terminal_codes() |> String.trim()

    if String.starts_with?(cleaned, "{") and String.ends_with?(cleaned, "}") do
      case Jason.decode(cleaned) do
        {:ok, data} -> {:ok, data}
        _ -> nil
      end
    end
  end

  defp strip_terminal_codes(line) do
    Regex.replace(~r/\e\[[0-9;?]*[a-zA-Z]/, line, "")
  end

  defp maybe_extract_plan(result, denials) when result in [nil, ""] do
    case denials do
      [%{"tool_name" => "ExitPlanMode", "tool_input" => input}] ->
        plan = input["plan"] || ""
        {plan, []}

      _ ->
        {result || "", denials}
    end
  end

  defp maybe_extract_plan(result, denials), do: {result, denials}

  defp parse_denials(nil), do: []

  defp parse_denials(denials) when is_list(denials) do
    Enum.map(denials, fn d ->
      %{
        "tool_name" => d["tool_name"] || "unknown",
        "tool_use_id" => d["tool_use_id"] || "",
        "tool_input" => d["tool_input"] || %{}
      }
    end)
  end

  defp parse_denials(_), do: []

  # `codex exec --json` emits `turn.failed` instead of a non-zero exit
  # when the model or the harness gives up mid-turn, so a buffer full of
  # otherwise-valid events can still be a failed run.
  defp from_codex_events(events) do
    case Enum.find(events, &codex_event?(&1, "turn.failed")) do
      nil -> {:ok, codex_result(events)}
      failed -> {:error, "codex error: " <> codex_error_message(failed)}
    end
  end

  # Only the LAST agent message is the run's answer. Unlike Claude
  # Code — where `assistant_texts` collects every turn because the plan
  # may sit in one before the final result field — Codex emits its
  # progress narration ("I'll trace the config path first…") as its own
  # `agent_message` items ahead of the answer. Joining those would put
  # two paragraphs of throat-clearing in front of every plan, and would
  # push a clarifying question past the 500-character ceiling
  # `TaskRunner.planning_action/2` uses to recognise one. The full
  # transcript stays in `session.output_log` either way.
  defp codex_result(events) do
    final = List.last(codex_agent_messages(events)) || ""

    %{
      result_text: final,
      cost_usd: nil,
      duration_ms: nil,
      duration_api_ms: nil,
      num_turns: codex_num_turns(events),
      usage: codex_usage(events),
      permission_denials: [],
      structured: codex_structured(final),
      assistant_texts: codex_assistant_texts(final)
    }
  end

  # Under `--output-schema` the final message is the schema-validated
  # object itself, so it lands in `structured` and reaches
  # `TaskRunner.planning_action/2` through the same path Claude Code's
  # `--json-schema` output does. Without a schema it is prose, which
  # simply doesn't decode — no need to know which mode the run used.
  defp codex_structured(final) do
    case Jason.decode(final) do
      {:ok, %{} = object} -> object
      _other -> nil
    end
  end

  defp codex_assistant_texts(""), do: []
  defp codex_assistant_texts(final), do: [final]

  # Every message the agent addressed to the user, in stream order.
  # The reasoning, command_execution, and file_change items carry the
  # run's working noise and are dropped — they are what made an
  # unparsed run unreadable.
  defp codex_agent_messages(events) do
    events
    |> Enum.filter(&codex_event?(&1, "item.completed"))
    |> Enum.map(&get_in(&1, ["item"]))
    |> Enum.filter(&codex_agent_message?/1)
    |> Enum.map(&String.trim(&1["text"]))
    |> Enum.reject(&(&1 == ""))
  end

  defp codex_agent_message?(%{"type" => "agent_message", "text" => text}), do: is_binary(text)
  defp codex_agent_message?(_item), do: false

  # Token counts live on the last `turn.completed`; a resumed thread
  # emits one per turn and each is that turn's own tally.
  defp codex_usage(events) do
    events
    |> Enum.filter(&codex_event?(&1, "turn.completed"))
    |> List.last()
    |> case do
      %{"usage" => %{} = usage} -> usage
      _ -> nil
    end
  end

  defp codex_num_turns(events) do
    case Enum.count(events, &codex_event?(&1, "turn.completed")) do
      0 -> nil
      count -> count
    end
  end

  defp codex_error_message(%{"error" => %{"message" => message}}) when is_binary(message) do
    message
  end

  defp codex_error_message(%{"error" => error}) when is_binary(error), do: error
  defp codex_error_message(_event), do: "the turn failed without a reason"

  defp codex_event?(%{"type" => type}, type), do: true
  defp codex_event?(_event, _type), do: false

  # `agy` writes progress events (init, messages, tool calls) ahead of a
  # single closing result event; only that one describes the run.
  defp last_agy_result(events) do
    events
    |> Enum.filter(&agy_result_event?/1)
    |> List.last()
  end

  defp agy_result_event?(%{"event" => "result", "result" => %{}}), do: true
  defp agy_result_event?(_event), do: false

  # A run that hit a quota or a bad model id still exits through a result
  # event, so its `status` — not the exit code — says whether it worked.
  defp from_agy_result(nil), do: {:error, "no result event found in output"}

  defp from_agy_result(%{"result" => %{"status" => "SUCCESS"} = result}) do
    response = agy_response(result["response"])

    {:ok,
     %{
       result_text: response,
       cost_usd: nil,
       duration_ms: agy_duration_ms(result["duration_seconds"]),
       duration_api_ms: nil,
       num_turns: result["num_turns"],
       usage: result["usage"],
       permission_denials: [],
       structured: structured_output(result),
       assistant_texts: codex_assistant_texts(response)
     }}
  end

  defp from_agy_result(%{"result" => result}) do
    {:error, "antigravity error: " <> agy_error_message(result)}
  end

  defp agy_response(response) when is_binary(response), do: String.trim(response)
  defp agy_response(_response), do: ""

  defp agy_duration_ms(seconds) when is_number(seconds), do: round(seconds * 1000)
  defp agy_duration_ms(_seconds), do: nil

  defp agy_error_message(%{"error" => %{"message" => "" <> message}}), do: message
  defp agy_error_message(%{"error" => "" <> message}) when message != "", do: message
  defp agy_error_message(%{"response" => "" <> message}) when message != "", do: message
  defp agy_error_message(result), do: "status #{inspect_status(result["status"])}"

  defp inspect_status("" <> status), do: status
  defp inspect_status(status), do: inspect(status)

  # kimi-code 2.3.0 reports a failed run on stderr only — stdout carries
  # just the `system.version` event — as
  #
  #   error: failed to run prompt: <message>
  #
  # which ends the run whatever came before it, so it wins even over
  # interim narration. Any other `error: …` line (a usage error such as
  # `Cannot combine --prompt with --plan.`) only counts when the run
  # produced no answer at all: a `Bash` tool's own stderr is echoed into
  # the same buffer and may well contain `error:` lines of its own.
  @kimi_fatal ~r/^error: failed to run prompt: (.+)$/m
  @kimi_usage ~r/^error: (.+)$/m

  defp kimi_error(buffer) do
    cleaned = strip_terminal_codes(buffer)

    case Regex.run(@kimi_fatal, cleaned, capture: :all_but_first) do
      [message] -> {:fatal, String.trim(message)}
      nil -> kimi_usage_error(cleaned)
    end
  end

  defp kimi_usage_error(buffer) do
    case Regex.run(@kimi_usage, buffer, capture: :all_but_first) do
      [message] -> {:usage, String.trim(message)}
      nil -> :none
    end
  end

  # Every non-blank `content` the assistant produced, in stream order.
  # An assistant event may carry `content` alongside `tool_calls`
  # (interim narration), or only `tool_calls`.
  defp kimi_assistant_texts(events) do
    events
    |> Enum.flat_map(&kimi_content/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp kimi_content(%{"role" => "assistant", "content" => "" <> content}), do: [content]
  defp kimi_content(_event), do: []

  # The stream carries no usage, cost or turn events — those stay nil.
  # A run that only made tool calls has no answer: an empty result, the
  # same as Codex with no agent message.
  defp kimi_result(texts) do
    final = List.last(texts) || ""

    %{
      result_text: final,
      cost_usd: nil,
      duration_ms: nil,
      duration_api_ms: nil,
      num_turns: nil,
      usage: nil,
      permission_denials: [],
      structured: bare_decision(final),
      assistant_texts: texts
    }
  end

  # OpenCode stops the run at the first `error` event, so any error
  # fails it, even after interim text.
  defp from_opencode_events(events) do
    case Enum.find(events, &opencode_event?(&1, "error")) do
      nil -> {:ok, opencode_result(events)}
      error -> {:error, "opencode error: " <> opencode_error_message(error["error"])}
    end
  end

  defp opencode_result(events) do
    texts = opencode_texts(events)
    steps = Enum.filter(events, &opencode_event?(&1, "step_finish"))
    final = List.last(texts) || ""

    %{
      result_text: final,
      cost_usd: opencode_cost(steps),
      duration_ms: opencode_duration_ms(events),
      duration_api_ms: nil,
      num_turns: opencode_num_turns(steps),
      usage: opencode_usage(steps),
      permission_denials: [],
      structured: bare_decision(final),
      assistant_texts: texts
    }
  end

  # A text part may be re-emitted as it streams; keep each part once,
  # in its final form, at the place it last appeared.
  defp opencode_texts(events) do
    events
    |> Enum.filter(&opencode_event?(&1, "text"))
    |> Enum.flat_map(&opencode_text_part/1)
    |> Enum.reverse()
    |> Enum.uniq_by(fn {id, _text} -> id end)
    |> Enum.reverse()
    |> Enum.map(fn {_id, text} -> String.trim(text) end)
    |> Enum.reject(&(&1 == ""))
  end

  defp opencode_text_part(%{"part" => %{"synthetic" => true}}), do: []

  defp opencode_text_part(%{"part" => %{"text" => "" <> text} = part}) do
    [{Map.get(part, "id", make_ref()), text}]
  end

  defp opencode_text_part(_event), do: []

  defp opencode_cost([]), do: nil

  defp opencode_cost(steps) do
    Enum.reduce(steps, 0.0, fn step, sum -> sum + number_or_zero(get_in(step, ["part", "cost"])) end)
  end

  defp opencode_num_turns([]), do: nil
  defp opencode_num_turns(steps), do: length(steps)

  @opencode_token_keys [
    {"input_tokens", ["input"]},
    {"output_tokens", ["output"]},
    {"reasoning_tokens", ["reasoning"]},
    {"cache_read_input_tokens", ["cache", "read"]},
    {"cache_creation_input_tokens", ["cache", "write"]}
  ]

  # Named like Claude Code's usage map, so the task page's token line
  # reads it unchanged.
  defp opencode_usage([]), do: nil

  defp opencode_usage(steps) do
    tokens = Enum.map(steps, &(get_in(&1, ["part", "tokens"]) || %{}))

    Map.new(@opencode_token_keys, fn {key, path} ->
      {key, Enum.reduce(tokens, 0, &(number_or_zero(get_in(&1, path)) + &2))}
    end)
  end

  defp opencode_duration_ms(events) do
    case Enum.flat_map(events, &opencode_timestamp/1) do
      [] -> nil
      stamps -> Enum.max(stamps) - Enum.min(stamps)
    end
  end

  defp opencode_timestamp(%{"timestamp" => stamp}) when is_integer(stamp), do: [stamp]
  defp opencode_timestamp(_event), do: []

  defp number_or_zero(value) when is_number(value), do: value
  defp number_or_zero(_value), do: 0

  # 2.5.1 writes `{"type": …, "message": …}` for its own errors (an
  # unknown model or agent) and the provider's
  # `{"name": …, "data": {"message": …, "statusCode": …}}` for an API
  # failure such as a free-tier 429.
  defp opencode_error_message(%{"name" => name, "data" => %{"message" => "" <> message} = data}) do
    "#{name}#{opencode_status(data["statusCode"])}: #{message}"
  end

  defp opencode_error_message(%{"message" => "" <> message}) when message != "", do: message
  defp opencode_error_message(%{"name" => "" <> name}), do: name
  defp opencode_error_message(%{"type" => "" <> type}), do: type
  defp opencode_error_message(_error), do: "the run failed without a reason"

  defp opencode_status(code) when is_integer(code), do: " (#{code})"
  defp opencode_status(_code), do: ""

  defp opencode_event?(%{"type" => type}, type), do: true
  defp opencode_event?(_event, _type), do: false

  # Kimi and OpenCode have no schema flag, so the planning prompt asks for a bare JSON
  # object. Models still sometimes fence it or lead with a sentence, so
  # the answer is tried as-is, unfenced, then as its outermost `{…}`;
  # only an object carrying `decision` counts, anything else is left to
  # the question-phrase fallback.
  defp bare_decision(text) do
    Enum.find_value([text, unfence(text), outermost_object(text)], &decision_object/1)
  end

  defp unfence(text) do
    Regex.replace(~r/\A```(?:json)?\s*(.*?)\s*```\z/s, text, "\\1")
  end

  defp outermost_object(text) do
    case Regex.run(~r/\{.*\}/s, text) do
      [object] -> object
      nil -> ""
    end
  end

  defp decision_object(candidate) do
    case Jason.decode(candidate) do
      {:ok, %{"decision" => _decision} = object} -> object
      _other -> nil
    end
  end
end
