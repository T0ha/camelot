defmodule Camelot.Repo.Migrations.FixAntigravityGeminiApiKeyProvider do
  @moduledoc """
  Updates the seeded `antigravity` agent row so headless runs with
  `GEMINI_API_KEY` authenticate directly against the Gemini API instead
  of hanging on interactive Google OAuth sign-in, and replaces the
  non-Gemini models in `available_models` (which `agy` rejects under
  `modelProvider: "gemini"`) with the Gemini models `agy` 1.5.28
  supports.

  Values are frozen literals rather than calls into
  `Camelot.Agents.AntigravityDefaults`, so this migration's effect
  cannot change if those defaults are edited later. Each column update
  is guarded by the exact prior seeded value so hand-customised rows at
  `/agents` are preserved.
  """

  use Ecto.Migration

  @old_base_args ["--output-format", "stream-json"]
  @new_base_args [
    "--output-format",
    "stream-json",
    "--settings",
    ~s({"modelProvider":"gemini"})
  ]

  @old_models [
    "gemini-3.8-flash-high",
    "gemini-3.8-flash-medium",
    "gemini-3.8-flash-low",
    "claude-sonnet-4-6",
    "claude-opus-4-6-thinking",
    "gpt-oss-120b-medium"
  ]

  @new_models [
    "gemini-4-neon-high",
    "gemini-4-neon-xhigh",
    "gemini-4-neon-medium",
    "gemini-4-neon-low",
    "gemini-4-carbon-high",
    "gemini-4-carbon-medium",
    "gemini-4-carbon-low",
    "gemini-4-hydrogen-high",
    "gemini-4-hydrogen-xhigh",
    "gemini-4-hydrogen-medium",
    "gemini-4-hydrogen-low",
    "gemini-4-argon-high",
    "gemini-4-argon-medium",
    "gemini-4-argon-low",
    "gemini-3.8-flash-high",
    "gemini-3.8-flash-medium",
    "gemini-3.8-flash-low",
    "gemini-3.7-flash-high",
    "gemini-3.7-flash-medium",
    "gemini-3.7-flash-low",
    "gemini-3.6-flash-high",
    "gemini-3.6-flash-medium",
    "gemini-3.6-flash-low",
    "gemini-3.1-pro-high",
    "gemini-3.1-pro-low"
  ]

  def up do
    update_column(:base_args, @new_base_args, @old_base_args)
    update_column(:available_models, @new_models, @old_models)
  end

  def down do
    update_column(:base_args, @old_base_args, @new_base_args)
    update_column(:available_models, @old_models, @new_models)
  end

  defp update_column(column, value, guard_value) do
    col = Atom.to_string(column)

    repo().query!(
      """
      UPDATE agents
         SET #{col} = $1::text[]
       WHERE slug = 'antigravity'
         AND #{col} = $2::text[]
      """,
      [value, guard_value]
    )
  end
end
