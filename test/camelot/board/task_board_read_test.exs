defmodule Camelot.Board.TaskBoardReadTest do
  @moduledoc """
  The `:board` read action: every sort, filter, the active/Done split
  and the Done page run in Postgres, so these go through the database.
  """
  use Camelot.DataCase, async: true

  alias Camelot.Board
  alias Camelot.Board.Column
  alias Camelot.Board.Task
  alias Camelot.Projects.Project

  setup do
    user = user!()
    claude = agent!("claude_code")
    codex = agent!("codex")

    claude = Ash.Seed.update!(claude, %{default_model: "default-claude"})
    codex = Ash.Seed.update!(codex, %{default_model: "default-codex"})

    alpha = project!("alpha")
    beta = project!("beta")

    %{user: user, claude: claude, codex: codex, alpha: alpha, beta: beta}
  end

  defp project!(prefix) do
    Ash.create!(Project, %{
      name: "#{prefix}-#{System.unique_integer([:positive])}",
      path: "/tmp/#{prefix}"
    })
  end

  defp card!(ctx, attrs) do
    Ash.Seed.seed!(
      Task,
      Map.merge(
        %{
          title: "card-#{System.unique_integer([:positive])}",
          project_id: ctx.alpha.id,
          creator_id: ctx.user.id,
          stage: :todo,
          state: :queued
        },
        attrs
      )
    )
  end

  defp at(minutes), do: DateTime.shift(~U[2026-06-01 12:00:00.000000Z], minute: minutes)

  defp titles(args, opts \\ []) do
    args
    |> Board.board_tasks!(opts)
    |> Enum.map(& &1.title)
  end

  describe "sorting" do
    setup ctx do
      a =
        card!(ctx, %{
          title: "Bravo",
          updated_at: at(2),
          start_at: at(30),
          inserted_at: at(0),
          agent_id: ctx.codex.id,
          next_model: "m-zeta",
          project_id: ctx.beta.id
        })

      b =
        card!(ctx, %{
          title: "alpha",
          updated_at: at(3),
          inserted_at: at(10),
          agent_id: ctx.claude.id,
          next_model: "m-alpha",
          project_id: ctx.alpha.id
        })

      c =
        card!(ctx, %{
          title: "Charlie",
          updated_at: at(1),
          inserted_at: at(20),
          agent_id: nil,
          next_model: nil,
          project_id: ctx.alpha.id
        })

      %{a: a, b: b, c: c}
    end

    test "defaults to the newest update first" do
      assert titles(%{}) == ["alpha", "Bravo", "Charlie"]
    end

    test "by update date ascending" do
      assert titles(%{sort: :updated_at, dir: :asc}) ==
               ["Charlie", "Bravo", "alpha"]
    end

    test "by start date uses start_at, else the creation time" do
      assert titles(%{sort: :start, dir: :asc}) == ["alpha", "Charlie", "Bravo"]
      assert titles(%{sort: :start, dir: :desc}) == ["Bravo", "Charlie", "alpha"]
    end

    test "by title ignores case" do
      assert titles(%{sort: :title, dir: :asc}) == ["alpha", "Bravo", "Charlie"]
      assert titles(%{sort: :title, dir: :desc}) == ["Charlie", "Bravo", "alpha"]
    end

    test "by project name" do
      assert titles(%{sort: :project, dir: :asc}) == ["alpha", "Charlie", "Bravo"]
      assert titles(%{sort: :project, dir: :desc}) == ["Bravo", "alpha", "Charlie"]
    end

    test "by agent name puts cards with no agent last", ctx do
      [first, second] =
        Enum.sort_by([{"Bravo", ctx.codex.name}, {"alpha", ctx.claude.name}], &elem(&1, 1))

      assert titles(%{sort: :agent, dir: :asc}) ==
               [elem(first, 0), elem(second, 0), "Charlie"]

      assert titles(%{sort: :agent, dir: :desc}) ==
               [elem(second, 0), elem(first, 0), "Charlie"]
    end

    test "by effective model puts cards with no model last" do
      assert titles(%{sort: :model, dir: :asc}) == ["alpha", "Bravo", "Charlie"]
      assert titles(%{sort: :model, dir: :desc}) == ["Bravo", "alpha", "Charlie"]
    end
  end

  describe "filters" do
    test "by project", ctx do
      card!(ctx, %{title: "in-alpha"})
      card!(ctx, %{title: "in-beta", project_id: ctx.beta.id})

      assert titles(%{project_id: ctx.beta.id}) == ["in-beta"]
    end

    test "by agent", ctx do
      card!(ctx, %{title: "on-claude", agent_id: ctx.claude.id})
      card!(ctx, %{title: "on-codex", agent_id: ctx.codex.id})

      assert titles(%{agent_id: ctx.codex.id}) == ["on-codex"]
    end

    test "by model matches the pick or the agent's default", ctx do
      card!(ctx, %{title: "picked", agent_id: ctx.codex.id, next_model: "default-claude"})
      card!(ctx, %{title: "default", agent_id: ctx.claude.id})
      card!(ctx, %{title: "other", agent_id: ctx.claude.id, next_model: "m-other"})

      assert Enum.sort(titles(%{model: "default-claude"})) == ["default", "picked"]
    end

    test "by title ignores case", ctx do
      card!(ctx, %{title: "Fix the Login page"})
      card!(ctx, %{title: "Write docs"})

      assert titles(%{query: "LOGIN"}) == ["Fix the Login page"]
    end

    test "blank filters are ignored", ctx do
      card!(ctx, %{title: "one"})
      card!(ctx, %{title: "two"})

      assert length(titles(%{project_id: nil, agent_id: nil, model: nil, query: nil})) == 2
    end
  end

  describe "active and Done" do
    setup ctx do
      for stage <- [:todo, :planning, :executing, :pr] do
        card!(ctx, %{title: "active-#{stage}", stage: stage})
      end

      card!(ctx, %{title: "draft", stage: :draft})
      card!(ctx, %{title: "cancelled", stage: :cancelled, state: nil})

      for n <- 1..12 do
        card!(ctx, %{title: "done-#{n}", stage: :done, state: nil, updated_at: at(n)})
      end

      :ok
    end

    test "active cards exclude Done, drafts and cancelled cards" do
      assert Enum.sort(titles(%{done?: false})) ==
               ["active-executing", "active-planning", "active-pr", "active-todo"]
    end

    test "Done is limited and counted by the database" do
      page = Board.board_tasks!(%{done?: true}, page: [limit: 10, count: true])

      assert %Ash.Page.Offset{count: 12, results: results} = page
      assert length(results) == 10
      assert hd(results).title == "done-12"
    end

    test "Done without a page returns every card" do
      assert length(titles(%{done?: true})) == 12
    end
  end

  describe "board_column" do
    test "matches Column.stage_for/2", ctx do
      future = DateTime.shift(DateTime.utc_now(), hour: 1)
      past = DateTime.shift(DateTime.utc_now(), hour: -1)

      cards = [
        card!(ctx, %{stage: :executing, state: :queued, start_at: future}),
        card!(ctx, %{stage: :planning, state: :queued, start_at: future}),
        card!(ctx, %{stage: :executing, state: :queued, start_at: past}),
        card!(ctx, %{stage: :executing, state: :in_progress, start_at: future}),
        card!(ctx, %{stage: :pr, state: :queued, start_at: future}),
        card!(ctx, %{stage: :todo, state: :queued})
      ]

      loaded = Board.board_tasks!(%{done?: false}, load: [:board_column])
      by_id = Map.new(loaded, &{&1.id, &1.board_column})

      for card <- cards do
        assert by_id[card.id] == Column.stage_for(card), inspect(card.stage)
      end
    end
  end
end
