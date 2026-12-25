defmodule Camelot.Agents.OpenCodeSeedTest do
  @moduledoc """
  The `opencode` row and its prompt templates, as both the data
  migration and `priv/repo/seeds.exs` write them.
  """
  use Camelot.DataCase, async: false

  import ExUnit.CaptureIO

  alias Camelot.Agents.OpenCodeDefaults
  alias Camelot.Board.Task
  alias Camelot.Projects.Project
  alias Camelot.Repo
  alias Camelot.Repo.Migrations.AddOpenCodeAgent
  alias Camelot.Repo.Migrations.OpenCodeOutputContract
  alias Ecto.Adapters.SQL

  @migration "priv/repo/migrations/20261224120000_add_opencode_agent.exs"
  @contract_migration "priv/repo/migrations/20261225120000_opencode_output_contract.exs"

  @slugs [
    "opencode_planning_system_prompt",
    "opencode_execution_system_prompt",
    "opencode_pr_system_prompt"
  ]

  setup_all do
    Code.ensure_loaded?(AddOpenCodeAgent) || Code.require_file(@migration)

    Code.ensure_loaded?(OpenCodeOutputContract) ||
      Code.require_file(@contract_migration)

    :ok
  end

  # Rolls both migrations back, newest first: `unseed/1` only deletes
  # templates still holding the bodies `seed/1` wrote.
  defp unseed_all do
    OpenCodeOutputContract.revert(Repo)
    AddOpenCodeAgent.unseed(Repo)
  end

  defp agent_rows, do: count("SELECT 1 FROM agents WHERE slug = 'opencode'", [])

  defp template_rows do
    count(
      "SELECT 1 FROM prompt_templates WHERE slug = ANY($1) AND project_id IS NULL AND user_id IS NULL",
      [@slugs]
    )
  end

  defp count(sql, params), do: SQL.query!(Repo, sql, params).num_rows

  defp body(slug) do
    %{rows: [[body]]} =
      SQL.query!(
        Repo,
        "SELECT body FROM prompt_templates WHERE slug = $1 AND project_id IS NULL AND user_id IS NULL",
        [slug]
      )

    body
  end

  describe "the migrated row" do
    test "matches OpenCodeDefaults" do
      agent = agent!("opencode")

      assert agent.name == "OpenCode"
      assert agent.executable == OpenCodeDefaults.executable()
      assert agent.base_args == OpenCodeDefaults.base_args()
      assert agent.prompt_flag == OpenCodeDefaults.prompt_flag()
      assert agent.model_flag == OpenCodeDefaults.model_flag()
      assert agent.parser == OpenCodeDefaults.parser()
      assert agent.available_models == OpenCodeDefaults.available_models()
      assert agent.default_model == OpenCodeDefaults.default_model()
      assert agent.models_probe == OpenCodeDefaults.models_probe()
      assert agent.permission_args_by_stage == OpenCodeDefaults.permission_args_by_stage()
      assert agent.system_prompt_by_stage == OpenCodeDefaults.system_prompt_by_stage()
      assert agent.output_schema_by_stage == OpenCodeDefaults.output_schema_by_stage()
      assert agent.env_vars == OpenCodeDefaults.env_vars()
      assert agent.runner_image == OpenCodeDefaults.runner_image()
      assert agent.required_credential_kinds == []
    end

    test "seeds the three prompt templates with the literal defaults" do
      for {slug, body} <- [
            {OpenCodeDefaults.planning_system_prompt_slug(), OpenCodeDefaults.planning_system_prompt()},
            {OpenCodeDefaults.execution_system_prompt_slug(), OpenCodeDefaults.execution_system_prompt()},
            {OpenCodeDefaults.pr_system_prompt_slug(), OpenCodeDefaults.pr_system_prompt()}
          ] do
        assert %{rows: [[^body]]} =
                 SQL.query!(
                   Repo,
                   "SELECT body FROM prompt_templates WHERE slug = $1 AND project_id IS NULL AND user_id IS NULL",
                   [slug]
                 )
      end
    end
  end

  describe "the migration" do
    test "moves the prompts onto the result-object contract" do
      unseed_all()
      AddOpenCodeAgent.seed(Repo)

      refute body(OpenCodeDefaults.execution_system_prompt_slug()) ==
               OpenCodeDefaults.execution_system_prompt()

      OpenCodeOutputContract.migrate(Repo)

      assert body(OpenCodeDefaults.planning_system_prompt_slug()) ==
               OpenCodeDefaults.planning_system_prompt()

      assert body(OpenCodeDefaults.execution_system_prompt_slug()) ==
               OpenCodeDefaults.execution_system_prompt()

      assert body(OpenCodeDefaults.pr_system_prompt_slug()) ==
               OpenCodeDefaults.pr_system_prompt()
    end

    test "leaves a hand-edited prompt alone" do
      SQL.query!(
        Repo,
        "UPDATE prompt_templates SET body = 'mine' WHERE slug = $1 AND project_id IS NULL",
        ["opencode_pr_system_prompt"]
      )

      OpenCodeOutputContract.revert(Repo)
      OpenCodeOutputContract.migrate(Repo)

      assert body("opencode_pr_system_prompt") == "mine"
    end

    test "is idempotent" do
      assert :ok = AddOpenCodeAgent.seed(Repo)
      assert :ok = AddOpenCodeAgent.seed(Repo)

      assert agent_rows() == 1
      assert template_rows() == 3
    end

    test "rolls back, and re-applies after a rollback" do
      unseed_all()

      assert agent_rows() == 0
      assert template_rows() == 0

      AddOpenCodeAgent.seed(Repo)
      OpenCodeOutputContract.migrate(Repo)

      assert agent_rows() == 1
      assert template_rows() == 3
    end

    test "rollback keeps a row tasks reference and customised templates" do
      {:ok, project} = Ash.create(Project, %{name: "oc-#{System.unique_integer()}", path: "/tmp/oc"})

      {:ok, _task} =
        Ash.create(Task, %{
          title: "keyless",
          project_id: project.id,
          creator_id: user!().id,
          agent_id: agent!("opencode").id
        })

      SQL.query!(
        Repo,
        "UPDATE prompt_templates SET body = 'mine' WHERE slug = $1 AND project_id IS NULL",
        ["opencode_pr_system_prompt"]
      )

      unseed_all()

      assert agent_rows() == 1
      assert template_rows() == 1
    end
  end

  describe "priv/repo/seeds.exs" do
    test "creates the row and templates once, however often it runs" do
      unseed_all()

      capture_io(fn ->
        Code.eval_file("priv/repo/seeds.exs")
        Code.eval_file("priv/repo/seeds.exs")
      end)

      assert agent_rows() == 1
      assert template_rows() == 3
      assert agent!("opencode").required_credential_kinds == []
    end
  end
end
