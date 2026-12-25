defmodule Camelot.Runtime.OutputContract do
  @moduledoc """
  The result object every agent run ends with, per task stage.

  Camelot routes a finished run **only** on this object — never on the
  agent's prose. Every run must end with one JSON object whose
  `decision` is one of the stage's `decisions/1`:

  | Stage | `decision` | Fields |
  |---|---|---|
  | planning | `plan` \\| `question` | `plan`, `plan_file`, `questions` |
  | executing | `pr` \\| `question` \\| `blocked` | `pr_url`, `summary`, `questions`, `reason` |
  | pr | `done` \\| `question` \\| `blocked` | `summary`, `questions`, `reason` |

  This module is the single source of those schemas, rendered in the
  form each CLI takes:

    * `json_schema/1` — Claude Code and Antigravity, inline via
      `--json-schema`;
    * `strict_json_schema/1` — Codex's `--output-schema` file, which
      OpenAI validates in *strict* mode;
    * `prompt_shape/1` — a one-line description for CLIs with no schema
      flag (Kimi, custom `raw_text` agents), spelled out in the stage
      system prompt.

  `decide/2` turns a parsed object into a routing decision, and
  `pull_request_ref/1` reads owner, repo and number off a PR URL. See
  `docs/agent-output-contract.md`.
  """

  @type stage :: :planning | :executing | :pr

  @type decision ::
          {:plan, String.t(), String.t() | nil}
          | {:question, String.t()}
          | {:pr, String.t() | nil, String.t() | nil}
          | {:blocked, String.t()}
          | {:done, String.t() | nil}
          | :invalid

  @type field_type :: :string | :string_list

  @decision_description %{
    planning:
      ~s(Use "plan" when you have a complete implementation plan ) <>
        ~s(ready for approval. Use "question" when you need input, a ) <>
        ~s(decision, or clarification from the user before the plan ) <>
        ~s(can be finalized.),
    executing:
      ~s(Use "pr" once the pull request is open. Use "question" when ) <>
        ~s(you need input or a decision from the user to continue. Use ) <>
        ~s("blocked" when you cannot finish and the user must act.),
    pr:
      ~s(Use "done" once your fixes are pushed to the pull request's ) <>
        ~s(branch. Use "question" when you need input or a decision ) <>
        ~s(from the user. Use "blocked" when you cannot finish and the ) <>
        ~s(user must act.)
  }

  @questions {"questions", :string_list,
              ~s(One clarifying question per item. Required when decision ) <>
                ~s(is "question".)}

  @reason {"reason", :string,
           ~s(Why you cannot finish and what the user must do. ) <>
             ~s(Required when decision is "blocked".)}

  @fields %{
    planning: [
      {"plan", :string,
       ~s(The full implementation plan in Markdown. Required when ) <>
         ~s(decision is "plan".)},
      {"plan_file", :string,
       ~s(Absolute path of a file you wrote the complete plan to, if ) <>
         ~s(any, e.g. a plan-mode file under ~/.claude/plans/.)},
      @questions
    ],
    executing: [
      {"pr_url", :string,
       ~s(The URL of the pull request you opened in this task's ) <>
         ~s(repository. Required when decision is "pr".)},
      {"summary", :string, "A short summary of what you changed."},
      @questions,
      @reason
    ],
    pr: [
      {"summary", :string,
       ~s(A short summary of what you changed or found. Required ) <>
         ~s(when decision is "done".)},
      @questions,
      @reason
    ]
  }

  @decisions %{
    planning: ["plan", "question"],
    executing: ["pr", "question", "blocked"],
    pr: ["done", "question", "blocked"]
  }

  @doc """
  How to fill in the result object for `stage`, for a system prompt:
  which `decision` to pick when, and which field carries what.
  """
  @spec decision_guide(stage()) :: String.t()
  def decision_guide(:planning) do
    ~s(Set decision="plan" with the complete implementation plan in ) <>
      ~s(Markdown under plan when you are ready for approval \(and ) <>
      ~s(plan_file set to the absolute path of any file you wrote the ) <>
      ~s(full plan to\), or decision="question" with specific questions ) <>
      ~s(under questions when you need input or a decision before ) <>
      ~s(planning can complete.)
  end

  def decision_guide(:executing) do
    ~s(Set decision="pr" with the pull request's URL under pr_url and ) <>
      ~s(a short summary under summary once the pull request is open; ) <>
      ~s(decision="question" with specific questions under questions ) <>
      ~s(when you need input or a decision to continue; or ) <>
      ~s(decision="blocked" with the reason under reason when you ) <>
      ~s(cannot finish and the user must act.)
  end

  def decision_guide(:pr) do
    ~s(Set decision="done" with a short summary under summary once ) <>
      ~s(your fixes are pushed; decision="question" with specific ) <>
      ~s(questions under questions when you need input or a decision to ) <>
      ~s(continue; or decision="blocked" with the reason under reason ) <>
      ~s(when you cannot finish and the user must act.)
  end

  @doc "The stages that end with a result object."
  @spec stages() :: [stage()]
  def stages, do: [:planning, :executing, :pr]

  @doc "The `decision` values allowed for `stage`."
  @spec decisions(stage()) :: [String.t()]
  def decisions(stage), do: Map.fetch!(@decisions, stage)

  @doc """
  The stage's schema for CLIs with a lenient structured-output mode
  (Claude Code, Antigravity): only `decision` is required.
  """
  @spec schema(stage()) :: map()
  def schema(stage) do
    %{
      "type" => "object",
      "properties" => properties(stage, &lenient_type/1),
      "required" => ["decision"]
    }
  end

  @doc "`schema/1`, JSON-encoded for `--json-schema`."
  @spec json_schema(stage()) :: String.t()
  def json_schema(stage), do: stage |> schema() |> Jason.encode!()

  @doc """
  The stage's schema for OpenAI strict mode (Codex `--output-schema`).

  Strict mode requires `additionalProperties: false` and **every**
  property in `required`, so an optional field is a nullable union
  instead — the agent sends `null` for the fields it does not use. A
  schema breaking those rules fails the turn with a 400 before the
  model runs.
  """
  @spec strict_schema(stage()) :: map()
  def strict_schema(stage) do
    properties = properties(stage, &nullable_type/1)

    %{
      "type" => "object",
      "additionalProperties" => false,
      "properties" => properties,
      "required" => ["decision" | Enum.map(fields(stage), &elem(&1, 0))]
    }
  end

  @doc "`strict_schema/1`, JSON-encoded for the `--output-schema` file."
  @spec strict_json_schema(stage()) :: String.t()
  def strict_json_schema(stage), do: stage |> strict_schema() |> Jason.encode!()

  @doc """
  A one-line rendering of the object for a system prompt, for CLIs with
  no schema flag, e.g.
  `{"decision": "done" | "question" | "blocked", "summary": string | null, …}`.
  """
  @spec prompt_shape(stage()) :: String.t()
  def prompt_shape(stage) do
    decision =
      stage
      |> decisions()
      |> Enum.map_join(" | ", &~s("#{&1}"))

    fields =
      Enum.map(fields(stage), fn {name, type, _description} ->
        ~s("#{name}": #{prompt_type(type)} | null)
      end)

    "{" <> Enum.join([~s("decision": #{decision}) | fields], ", ") <> "}"
  end

  @doc """
  The result-object instructions for a CLI with no schema flag (Kimi,
  OpenCode): answer with one bare JSON object of `prompt_shape/1`,
  filled in per `decision_guide/1`.
  """
  @spec bare_object_instructions(stage()) :: String.t()
  def bare_object_instructions(stage) do
    "Answer with ONLY a JSON object as your final message — no prose, " <>
      "no code fences. Its shape is " <>
      prompt_shape(stage) <>
      ". " <> decision_guide(stage) <> " Set the fields you are not using to null."
  end

  @doc """
  Turns a parsed result object into the stage's routing decision.

  Returns `:invalid` for anything that is not a well-formed object for
  `stage`: a missing or foreign `decision`, a blank plan, a question
  without questions, a `blocked` without a reason.
  """
  @spec decide(stage(), map() | nil) :: decision()
  def decide(stage, %{"decision" => decision} = object) do
    if decision in decisions(stage) do
      decide_known(decision, object)
    else
      :invalid
    end
  end

  def decide(_stage, _object), do: :invalid

  @doc """
  Reads `{owner, repo, number}` off a `https://github.com/<owner>/<repo>/pull/<n>`
  URL. Anything after the number (`/files`, a fragment) is ignored.
  """
  @spec pull_request_ref(String.t() | nil) ::
          {:ok, {String.t(), String.t(), pos_integer()}} | :error
  def pull_request_ref("" <> url) do
    case URI.parse(String.trim(url)) do
      %URI{scheme: "https", host: "github.com", path: "" <> path} ->
        path |> String.split("/", trim: true) |> pull_path()

      _other ->
        :error
    end
  end

  def pull_request_ref(_url), do: :error

  defp pull_path([owner, repo, "pull", number | _rest]) do
    case Integer.parse(number) do
      {n, ""} when n > 0 -> {:ok, {owner, repo, n}}
      _other -> :error
    end
  end

  defp pull_path(_segments), do: :error

  defp decide_known("plan", object) do
    case present(object["plan"]) do
      nil -> :invalid
      plan -> {:plan, plan, present(object["plan_file"])}
    end
  end

  defp decide_known("question", object) do
    case questions(object["questions"]) do
      nil -> :invalid
      text -> {:question, text}
    end
  end

  defp decide_known("blocked", object) do
    case present(object["reason"]) do
      nil -> :invalid
      reason -> {:blocked, reason}
    end
  end

  defp decide_known("pr", object) do
    {:pr, present(object["pr_url"]), present(object["summary"])}
  end

  defp decide_known("done", object), do: {:done, present(object["summary"])}

  defp questions([_ | _] = items) do
    items
    |> Enum.map(&present(to_string(&1)))
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> nil
      kept -> Enum.map_join(kept, "\n", &("- " <> &1))
    end
  end

  defp questions(_items), do: nil

  defp present("" <> text) do
    case String.trim(text) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp present(_value), do: nil

  defp fields(stage), do: Map.fetch!(@fields, stage)

  defp properties(stage, type_fun) do
    decision = %{
      "type" => "string",
      "enum" => decisions(stage),
      "description" => Map.fetch!(@decision_description, stage)
    }

    stage
    |> fields()
    |> Map.new(fn {name, type, description} ->
      {name, Map.put(type_fun.(type), "description", description)}
    end)
    |> Map.put("decision", decision)
  end

  defp lenient_type(:string), do: %{"type" => "string"}
  defp lenient_type(:string_list), do: %{"type" => "array", "items" => %{"type" => "string"}}

  defp nullable_type(:string), do: %{"type" => ["string", "null"]}

  defp nullable_type(:string_list) do
    %{"type" => ["array", "null"], "items" => %{"type" => "string"}}
  end

  defp prompt_type(:string), do: "string"
  defp prompt_type(:string_list), do: "[string]"
end
