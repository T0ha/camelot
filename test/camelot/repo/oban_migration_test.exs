defmodule Camelot.Repo.ObanMigrationTest do
  @moduledoc """
  Guards against bumping Oban without a migration for its new schema
  version. A fresh test database always migrates to the latest
  version, so only a migration pinning it keeps existing databases in
  step.
  """

  use ExUnit.Case, async: true

  @migrations_glob "priv/repo/migrations/*.exs"
  @pinned_version ~r/Oban\.Migration\.up\(version: (\d+)\)/

  test "a migration pins the Oban schema version the dependency needs" do
    pinned =
      @migrations_glob
      |> Path.wildcard()
      |> Enum.flat_map(&pinned_versions/1)
      |> Enum.max(fn -> 0 end)

    assert pinned == Oban.Migrations.Postgres.current_version()
  end

  defp pinned_versions(path) do
    @pinned_version
    |> Regex.scan(File.read!(path), capture: :all_but_first)
    |> Enum.map(fn [version] -> String.to_integer(version) end)
  end
end
