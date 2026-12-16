defmodule Camelot.Repo.Migrations.UpgradeObanJobsToV14 do
  @moduledoc """
  Upgrades the Oban schema to v14 (Oban 2.24), which adds the
  `suspended` value to `oban_job_state`.

  `AddOban` ran `Oban.Migration.up/0` when it was at v13, so existing
  databases never got v14. Without it, `Oban.Cron` fails every insert
  and no scheduled job (task dispatch included) runs.
  """

  use Ecto.Migration

  def up, do: Oban.Migration.up(version: 14)

  def down, do: Oban.Migration.down(version: 14)
end
