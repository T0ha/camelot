defmodule CamelotWeb.BoardViewTest do
  use ExUnit.Case, async: true

  alias Camelot.Board.Task
  alias CamelotWeb.BoardView

  @project_id "6f1c1f5e-7f4b-4a4e-9a55-0d3f0c4c7a10"
  @agent_id "0b6b6c8e-2f1d-4d61-8c1e-1f0c9b5f4e22"

  describe "from_params/1" do
    test "an empty map is the default view" do
      assert BoardView.from_params(%{}) == %BoardView{}

      assert %BoardView{sort: :updated_at, dir: :desc, done_limit: 10, see_all?: false} =
               BoardView.from_params(%{})
    end

    test "reads every known value" do
      view =
        BoardView.from_params(%{
          "sort" => "title",
          "dir" => "desc",
          "project" => @project_id,
          "agent" => @agent_id,
          "model" => "claude-sonnet-5",
          "q" => "  login ",
          "done" => "30",
          "scope" => "all"
        })

      assert view == %BoardView{
               sort: :title,
               dir: :desc,
               project_id: @project_id,
               agent_id: @agent_id,
               model: "claude-sonnet-5",
               query: "login",
               done_limit: 30,
               see_all?: true
             }
    end

    test "each sort key gets its natural direction" do
      assert %BoardView{dir: :asc} = BoardView.from_params(%{"sort" => "title"})
      assert %BoardView{dir: :asc} = BoardView.from_params(%{"sort" => "project"})
      assert %BoardView{dir: :asc} = BoardView.from_params(%{"sort" => "agent"})
      assert %BoardView{dir: :asc} = BoardView.from_params(%{"sort" => "model"})
      assert %BoardView{dir: :desc} = BoardView.from_params(%{"sort" => "start"})
      assert %BoardView{dir: :desc} = BoardView.from_params(%{"sort" => "updated_at"})
    end

    test "unknown or malformed values fall back to the default" do
      assert BoardView.from_params(%{
               "sort" => "drop table",
               "dir" => "sideways",
               "project" => "not-a-uuid",
               "agent" => "",
               "model" => "",
               "q" => "   ",
               "done" => "-3",
               "scope" => "mine"
             }) == %BoardView{}

      assert %BoardView{done_limit: 10} = BoardView.from_params(%{"done" => "abc"})
      assert %BoardView{done_limit: :all} = BoardView.from_params(%{"done" => "all"})
    end
  end

  describe "from_params/1 with crafted params" do
    test "lists and maps fall back to the default" do
      params = %{
        "q" => ["x"],
        "model" => %{"a" => "1"},
        "done" => ["1"],
        "sort" => ["title"],
        "dir" => %{"x" => "asc"},
        "project" => ["id"],
        "agent" => %{}
      }

      assert BoardView.from_params(params) == %BoardView{}
    end
  end

  describe "to_params/1" do
    test "the default view has no params" do
      assert BoardView.to_params(%BoardView{}) == %{}
    end

    test "leaves out the natural direction of the sort key" do
      assert BoardView.to_params(%BoardView{sort: :title, dir: :asc}) == %{"sort" => "title"}

      assert BoardView.to_params(%BoardView{sort: :title, dir: :desc}) ==
               %{"sort" => "title", "dir" => "desc"}
    end

    test "keeps the scope=all param" do
      assert BoardView.to_params(%BoardView{see_all?: true}) == %{"scope" => "all"}
    end

    test "round-trips through from_params/1" do
      view = %BoardView{
        sort: :model,
        dir: :desc,
        project_id: @project_id,
        agent_id: @agent_id,
        model: "gpt-5",
        query: "login",
        done_limit: :all,
        see_all?: true
      }

      assert view |> BoardView.to_params() |> BoardView.from_params() == view
    end
  end

  describe "default?/1" do
    test "ignores the scope and the Done limit" do
      assert BoardView.default?(%BoardView{see_all?: true, done_limit: :all})
      refute BoardView.default?(%BoardView{query: "x"})
      refute BoardView.default?(%BoardView{sort: :title, dir: :asc})
    end
  end

  describe "to_action_args/2" do
    test "builds the :board action arguments" do
      view = %BoardView{sort: :agent, dir: :asc, agent_id: @agent_id, query: "x"}

      assert BoardView.to_action_args(view, true) == %{
               sort: :agent,
               dir: :asc,
               project_id: nil,
               agent_id: @agent_id,
               model: nil,
               query: "x",
               done?: true
             }
    end
  end

  describe "done paging" do
    test "show more adds ten" do
      assert %BoardView{done_limit: 20} = BoardView.show_more_done(%BoardView{})
      assert %BoardView{done_limit: :all} = BoardView.show_more_done(%BoardView{done_limit: :all})
    end

    test "show more and the URL stop at the :board action's page cap" do
      max = Task.board_max_page()

      assert %BoardView{done_limit: ^max} =
               BoardView.show_more_done(%BoardView{done_limit: max - 5})

      assert %BoardView{done_limit: ^max} =
               BoardView.from_params(%{"done" => "100000"})
    end

    test "more_done?/2 offers another page only below the cap" do
      max = Task.board_max_page()

      assert BoardView.more_done?(%BoardView{}, 11)
      refute BoardView.more_done?(%BoardView{}, 10)
      refute BoardView.more_done?(%BoardView{done_limit: max}, max + 1)
      refute BoardView.more_done?(%BoardView{done_limit: :all}, 1)
    end

    test "changing a filter resets the Done limit" do
      view = %BoardView{done_limit: 40}

      assert %BoardView{done_limit: 10, query: "x"} =
               BoardView.update(view, %{"q" => "x"})
    end

    test "update/2 keeps the scope" do
      assert %BoardView{see_all?: true, sort: :title} =
               BoardView.update(%BoardView{see_all?: true}, %{"sort" => "title"})
    end

    test "update/2 resets dir to the new sort's natural direction" do
      view = %BoardView{sort: :updated_at, dir: :desc}

      assert %BoardView{sort: :title, dir: :asc} =
               BoardView.update(view, %{"sort" => "title", "dir" => "desc"})
    end

    test "update/2 keeps dir when the sort is unchanged" do
      view = %BoardView{sort: :title, dir: :desc}

      assert %BoardView{sort: :title, dir: :desc} =
               BoardView.update(view, %{"sort" => "title"})
    end
  end
end
