defmodule Camelot.Repo.Migrations.DropAgentProseParsingColumns do
  @moduledoc """
  Drops `agents.pr_url_pattern` and `agents.question_phrases`.

  Camelot no longer reads an agent's prose: every run ends with the
  result object of `Camelot.Runtime.OutputContract`, so the PR-URL
  regex and the clarifying-question phrases have nothing left to do.
  See `docs/agent-output-contract.md`.

  Generated with `mix ash.codegen`.
  """

  use Ecto.Migration

  def up do
    alter table(:agents) do
      remove :question_phrases
      remove :pr_url_pattern
    end
  end

  def down do
    alter table(:agents) do
      add :pr_url_pattern, :text, null: false, default: "https://github\\.com/[^\\s]+/pull/(\\d+)"
      add :question_phrases, {:array, :text}, null: false, default: []
    end
  end
end
