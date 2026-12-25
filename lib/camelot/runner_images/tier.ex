defmodule Camelot.RunnerImages.Tier do
  @moduledoc """
  Decides which build job a `runner-images/<stack>/Dockerfile`
  belongs to. Mirrors the `discover` job in
  `.github/workflows/runner-images.yml`; kept in its own module so
  `Camelot.RunnerImages` can call it while compiling.
  """

  @type t :: :base | :agent_cli | :language

  @doc """
  Build tier of the `stack` image whose Dockerfile is
  `dockerfile`, decided by which parent image it takes as a
  build arg:

    * `"base"` is built first, from Debian;
    * `ARG BASE_IMAGE` — an agent-CLI image built on base;
    * `ARG CLAUDE_IMAGE` — a language image built on claude.

  Anything else (neither arg, or both) is `:unbuildable`: the
  workflow's discover job would not put it in any build job.
  """
  @spec classify(String.t(), String.t()) :: t() | :unbuildable
  def classify("base", _dockerfile), do: :base

  def classify(_stack, dockerfile) do
    case {arg?(dockerfile, "BASE_IMAGE"), arg?(dockerfile, "CLAUDE_IMAGE")} do
      {true, false} -> :agent_cli
      {false, true} -> :language
      _ -> :unbuildable
    end
  end

  @spec arg?(String.t(), String.t()) :: boolean()
  defp arg?(dockerfile, name) do
    Regex.match?(~r/^ARG #{name}\b/m, dockerfile)
  end
end
