defmodule CamelotWeb.BoardLiveTest do
  use CamelotWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Camelot.Accounts.Credential
  alias Camelot.Accounts.User
  alias Camelot.Agents.Session
  alias Camelot.Board.Task
  alias Camelot.Projects.Project

  require Ash.Query

  setup :register_and_log_in_user

  # Every test here is about a user who *can* run a task: without a
  # project the board redirects to `/projects`, and without the
  # `claude_api_key` the Claude Code option is disabled and the submit
  # refused (see `CamelotWeb.BoardGatingTest`).
  setup %{user: user} do
    Ash.create!(
      Credential,
      %{kind: :claude_api_key, value: "sk-ant-board", user_id: user.id}
    )

    %{
      home_project:
        Ash.create!(
          Project,
          %{name: "home-#{System.unique_integer([:positive])}", path: "/tmp/home"},
          actor: user
        )
    }
  end

  test "renders board page", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/")
    assert html =~ "Board"
    assert html =~ "Todo"
    assert html =~ "Planning"
    assert html =~ "Executing"
    assert html =~ "Done"
    refute html =~ "Draft"
  end

  test "ignores unrelated PubSub messages without crashing", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    send(view.pid, {:some_unexpected_message, :payload})

    assert render(view) =~ "Board"
  end

  test "New Task form clears fields after successful creation", %{conn: conn, user: user} do
    {:ok, project} =
      Ash.create(
        Project,
        %{name: "p-#{System.unique_integer()}", path: "/tmp/z"},
        actor: user
      )

    {:ok, view, _html} = live(conn, ~p"/")

    render_click(view, "open_new_task")

    task_form =
      form(view, "#new-task-form", %{
        "task" => %{
          "title" => "Write the plan",
          "description" => "some details",
          "project_id" => project.id,
          "agent_id" => agent!("claude_code").id
        }
      })

    render_change(task_form)
    html = render_submit(task_form)

    form_html = view |> element("#new-task-form") |> render()
    refute form_html =~ "Write the plan"
    refute form_html =~ "some details"
    refute html =~ ~r/<dialog[^>]*id="new-task-modal"[^>]*\sopen/
  end

  test "New Task form reports missing project and agent inline", %{conn: conn} do
    title = "missing-selects-#{System.unique_integer()}"
    {:ok, view, _html} = live(conn, ~p"/")

    render_click(view, "open_new_task")

    html =
      view
      |> form("#new-task-form", %{
        "task" => %{
          "title" => title,
          "description" => "some details",
          "project_id" => "",
          "agent_id" => ""
        }
      })
      |> render_submit()

    assert html =~ "is required"
    assert html =~ ~r/<dialog[^>]*id="new-task-modal"[^>]*\sopen/
    refute Task |> Ash.Query.filter(title == ^title) |> Ash.read_one!()
  end

  test "New Task form defaults priority since the field is hidden", %{
    conn: conn,
    user: user
  } do
    title = "hidden-priority-#{System.unique_integer()}"

    {:ok, project} =
      Ash.create(
        Project,
        %{name: "p-#{System.unique_integer()}", path: "/tmp/prio"},
        actor: user
      )

    {:ok, view, _html} = live(conn, ~p"/")

    render_click(view, "open_new_task")

    view
    |> form("#new-task-form", %{
      "task" => %{
        "title" => title,
        "description" => "some details",
        "project_id" => project.id,
        "agent_id" => agent!("claude_code").id
      }
    })
    |> render_submit()

    task = Task |> Ash.Query.filter(title == ^title) |> Ash.read_one!()
    assert task.priority == 0
  end

  describe "New Task skip planning" do
    test "the checkbox starts the task in executing with the description as plan", %{
      conn: conn,
      home_project: project
    } do
      title = "skip-plan-#{System.unique_integer([:positive])}"
      {:ok, view, _html} = live(conn, ~p"/")

      render_click(view, "open_new_task")

      assert view |> element("#new-task-form input[name='task[skip_planning]']") |> has_element?()

      view
      |> form("#new-task-form", %{
        "task" => %{
          "title" => title,
          "description" => "Exact steps to follow",
          "project_id" => project.id,
          "agent_id" => agent!("claude_code").id,
          "skip_planning" => "true"
        }
      })
      |> render_submit()

      task = Task |> Ash.Query.filter(title == ^title) |> Ash.read_one!()
      assert task.stage == :executing
      assert task.state == :queued
      assert task.plan == "Exact steps to follow"
    end

    test "left unchecked, the task is planned as usual", %{conn: conn, home_project: project} do
      title = "plan-as-usual-#{System.unique_integer([:positive])}"
      {:ok, view, _html} = live(conn, ~p"/")

      render_click(view, "open_new_task")

      view
      |> form("#new-task-form", %{
        "task" => %{
          "title" => title,
          "description" => "details",
          "project_id" => project.id,
          "agent_id" => agent!("claude_code").id,
          "skip_planning" => "false"
        }
      })
      |> render_submit()

      task = Task |> Ash.Query.filter(title == ^title) |> Ash.read_one!()
      assert task.stage == :todo
    end
  end

  describe "New Task model picker" do
    test "is disabled with a placeholder before an agent is selected", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      render_click(view, "open_new_task")

      html = view |> element("#new-task-form") |> render()

      assert html =~ "Select a CLI agent first"
      assert html =~ ~r/<select[^>]*id="task_next_model"[^>]*\sdisabled/
    end

    test "shows humanized, agent-scoped options once an agent is picked", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      render_click(view, "open_new_task")

      html =
        view
        |> form("#new-task-form", %{
          "task" => %{"agent_id" => agent!("claude_code").id}
        })
        |> render_change()

      assert html =~ "Use agent default"
      assert html =~ "Claude Opus 5"
      refute html =~ ~r/<select[^>]*id="task_next_model"[^>]*\sdisabled/
    end

    test "persists the chosen model on the created task", %{conn: conn, user: user} do
      title = "with-model-#{System.unique_integer()}"

      {:ok, project} =
        Ash.create(
          Project,
          %{name: "p-#{System.unique_integer()}", path: "/tmp/model"},
          actor: user
        )

      {:ok, view, _html} = live(conn, ~p"/")

      render_click(view, "open_new_task")

      view
      |> form("#new-task-form", %{
        "task" => %{
          "title" => title,
          "project_id" => project.id,
          "agent_id" => agent!("claude_code").id
        }
      })
      |> render_change()

      view
      |> form("#new-task-form", %{
        "task" => %{
          "title" => title,
          "project_id" => project.id,
          "agent_id" => agent!("claude_code").id,
          "next_model" => "claude-opus-5"
        }
      })
      |> render_submit()

      task = Task |> Ash.Query.filter(title == ^title) |> Ash.read_one!()
      assert task.next_model == "claude-opus-5"
    end
  end

  test "restart_task resets an errored task back to queued", %{conn: conn, user: user} do
    {:ok, project} =
      Ash.create(
        Project,
        %{name: "p-#{System.unique_integer()}", path: "/tmp/r"},
        actor: user
      )

    task =
      Ash.Seed.seed!(Task, %{
        title: "stuck-task-#{System.unique_integer()}",
        project_id: project.id,
        creator_id: user.id,
        stage: :executing,
        state: :error
      })

    {:ok, view, _html} = live(conn, ~p"/")

    render_click(view, "restart_task", %{"id" => task.id})

    assert Ash.get!(Task, task.id).state == :queued
  end

  test "cancel_task and restart_task ignore a task outside the user's projects",
       %{conn: conn} do
    stranger =
      Ash.Seed.seed!(User, %{
        email: "stranger-#{System.unique_integer([:positive])}@example.com",
        role: :user
      })

    {:ok, project} =
      Ash.create(
        Project,
        %{name: "foreign-#{System.unique_integer()}", path: "/tmp/f"},
        actor: stranger
      )

    task =
      Ash.Seed.seed!(Task, %{
        title: "foreign-task-#{System.unique_integer()}",
        project_id: project.id,
        creator_id: stranger.id,
        stage: :executing,
        state: :error
      })

    {:ok, view, _html} = live(conn, ~p"/")

    assert render_click(view, "restart_task", %{"id" => task.id}) =~ "Cannot restart task"
    assert render_click(view, "cancel_task", %{"id" => task.id}) =~ "Cannot cancel task"
    assert Ash.get!(Task, task.id).state == :error
  end

  describe "attachments" do
    setup %{user: user} do
      {:ok, project} =
        Ash.create(
          Project,
          %{name: "attach-board-#{System.unique_integer()}", path: "/tmp/a"},
          actor: user
        )

      on_exit(fn ->
        System.tmp_dir!()
        |> Path.join("camelot-attachments")
        |> File.rm_rf()
      end)

      %{project: project}
    end

    test "uploading a file on the New Task form attaches it to the created task", %{
      conn: conn,
      project: project
    } do
      title = "New task with attachment #{System.unique_integer()}"
      {:ok, view, _html} = live(conn, ~p"/")

      file =
        file_input(view, "#new-task-form", :attachment, [
          %{name: "spec.txt", content: "some spec", type: "text/plain"}
        ])

      render_upload(file, "spec.txt")

      task_form =
        form(view, "#new-task-form", %{
          "task" => %{
            "title" => title,
            "description" => "some details",
            "project_id" => project.id,
            "agent_id" => agent!("claude_code").id
          }
        })

      render_submit(task_form)

      task =
        Task
        |> Ash.Query.filter(title == ^title)
        |> Ash.read_one!(load: :attachments)

      assert [%{filename: "spec.txt"}] = task.attachments
    end

    test "failed task creation does not attach the staged file", %{conn: conn} do
      title = "Failed task with attachment #{System.unique_integer()}"
      {:ok, view, _html} = live(conn, ~p"/")

      file =
        file_input(view, "#new-task-form", :attachment, [
          %{name: "spec.txt", content: "some spec", type: "text/plain"}
        ])

      render_upload(file, "spec.txt")

      task_form =
        form(view, "#new-task-form", %{
          "task" => %{
            "title" => title,
            "description" => "some details",
            "project_id" => "",
            "agent_id" => ""
          }
        })

      render_submit(task_form)

      refute Task |> Ash.Query.filter(title == ^title) |> Ash.read_one!()
    end
  end

  describe "runner slot badge" do
    setup %{user: user} do
      {:ok, project} =
        Ash.create(
          Project,
          %{name: "slot-#{System.unique_integer()}", path: "/tmp/slot"},
          actor: user
        )

      %{project: project}
    end

    test "a dispatched task waiting on a runner slot shows the waiting badge", %{
      conn: conn,
      user: user,
      project: project
    } do
      task =
        Ash.Seed.seed!(Task, %{
          title: "waiting-task-#{System.unique_integer()}",
          project_id: project.id,
          creator_id: user.id,
          agent_id: agent!("claude_code").id,
          stage: :executing,
          state: :in_progress
        })

      {:ok, _session} =
        Ash.create(Session, %{agent_id: task.agent_id, task_id: task.id})

      {:ok, _view, html} = live(conn, ~p"/")

      assert html =~ "Waiting for a runner slot"
    end

    test "a task whose session is running shows the in progress badge", %{
      conn: conn,
      user: user,
      project: project
    } do
      task =
        Ash.Seed.seed!(Task, %{
          title: "running-task-#{System.unique_integer()}",
          project_id: project.id,
          creator_id: user.id,
          agent_id: agent!("claude_code").id,
          stage: :executing,
          state: :in_progress
        })

      Ash.Seed.seed!(Session, %{
        agent_id: task.agent_id,
        task_id: task.id,
        status: :running
      })

      {:ok, _view, html} = live(conn, ~p"/")

      refute html =~ "Waiting for a runner slot"
      assert html =~ ~s(title="In progress")
    end
  end

  describe "New Task project select" do
    test "lists active projects but not archived ones", %{
      conn: conn,
      user: user,
      home_project: home
    } do
      archived =
        Ash.create!(
          Project,
          %{name: "gone-#{System.unique_integer([:positive])}", path: "/tmp/gone"},
          actor: user
        )

      Ash.update!(archived, %{}, action: :archive)

      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(
               view,
               "#new-task-form select option[value='#{home.id}']"
             )

      refute has_element?(
               view,
               "#new-task-form select option[value='#{archived.id}']"
             )
    end
  end

  describe "scoping" do
    test "non-admin sees only tasks from member projects", %{conn: conn, user: user} do
      {:ok, mine} =
        Ash.create(
          Project,
          %{name: "mine-board-#{System.unique_integer()}", path: "/tmp/x"},
          actor: user
        )

      {:ok, _mine_task} =
        Ash.create(Task, %{
          title: "mine-task-#{System.unique_integer()}",
          project_id: mine.id,
          creator_id: user.id,
          agent_id: agent!("claude_code").id
        })

      other = Ash.Seed.seed!(User, %{email: "o-#{System.unique_integer()}@x.com"})

      {:ok, theirs} =
        Ash.create(
          Project,
          %{name: "theirs-board-#{System.unique_integer()}", path: "/tmp/y"},
          actor: other
        )

      {:ok, _theirs_task} =
        Ash.create(Task, %{
          title: "theirs-task-#{System.unique_integer()}",
          project_id: theirs.id,
          creator_id: other.id,
          agent_id: agent!("claude_code").id
        })

      {:ok, _view, html} = live(conn, ~p"/")
      assert html =~ "mine-task-"
      refute html =~ "theirs-task-"
    end
  end

  describe "linked task creation" do
    alias Camelot.Board.TaskLink

    test "picking a parent task creates the task and a parent_of link", %{conn: conn, user: user} do
      {:ok, project} =
        Ash.create(
          Project,
          %{name: "link-board-#{System.unique_integer()}", path: "/tmp/link-board"},
          actor: user
        )

      {:ok, parent} =
        Ash.create(Task, %{
          title: "Umbrella task",
          project_id: project.id,
          creator_id: user.id,
          agent_id: agent!("claude_code").id
        })

      {:ok, view, _html} = live(conn, ~p"/")

      render_click(view, "open_new_task")

      view
      |> element("#new-task-parent-picker input[name=query]")
      |> render_change(%{"query" => "Umbrella"})

      view
      |> element(~s(button[phx-value-id="#{parent.id}"]))
      |> render_click()

      title = "child-task-#{System.unique_integer()}"

      view
      |> form("#new-task-form", %{
        "task" => %{
          "title" => title,
          "project_id" => project.id,
          "agent_id" => agent!("claude_code").id
        }
      })
      |> render_submit()

      child = Task |> Ash.Query.filter(title == ^title) |> Ash.read_one!()

      assert [%TaskLink{link_type: :parent_of, source_task_id: source_id, target_task_id: target_id}] =
               Ash.read!(TaskLink)

      assert source_id == parent.id
      assert target_id == child.id
    end

    test "the parent picker excludes a task from a project the user doesn't belong to", %{
      conn: conn,
      user: user
    } do
      {:ok, project} =
        Ash.create(
          Project,
          %{name: "member-board-#{System.unique_integer()}", path: "/tmp/member-board"},
          actor: user
        )

      other = Ash.Seed.seed!(User, %{email: "picker-other-#{System.unique_integer()}@x.com"})

      {:ok, other_project} =
        Ash.create(
          Project,
          %{name: "non-member-board-#{System.unique_integer()}", path: "/tmp/non-member-board"},
          actor: other
        )

      {:ok, _out_of_scope} =
        Ash.create(Task, %{
          title: "Out of scope task",
          project_id: other_project.id,
          creator_id: other.id,
          agent_id: agent!("claude_code").id
        })

      {:ok, _in_scope} =
        Ash.create(Task, %{
          title: "Out of scope but visible",
          project_id: project.id,
          creator_id: user.id,
          agent_id: agent!("claude_code").id
        })

      {:ok, view, _html} = live(conn, ~p"/")

      render_click(view, "open_new_task")

      html =
        view
        |> element("#new-task-parent-picker input[name=query]")
        |> render_change(%{"query" => "Out of scope"})

      assert html =~ "Out of scope but visible"
      refute html =~ "Out of scope task"
    end

    test "a search treats LIKE metacharacters as literal text", %{conn: conn, user: user} do
      {:ok, project} =
        Ash.create(
          Project,
          %{name: "wildcard-board-#{System.unique_integer()}", path: "/tmp/wildcard-board"},
          actor: user
        )

      [literal, wildcard_match] =
        for title <- ["Discount 50% banner", "Discount 5012 banner"] do
          Ash.create!(Task, %{
            title: title,
            project_id: project.id,
            creator_id: user.id,
            agent_id: agent!("claude_code").id
          })
        end

      {:ok, view, _html} = live(conn, ~p"/")

      render_click(view, "open_new_task")

      view
      |> element("#new-task-parent-picker input[name=query]")
      |> render_change(%{"query" => "50%"})

      # Both titles also appear on the board behind the modal, so the
      # assertion is on the picker's own result buttons.
      assert has_element?(view, ~s(#new-task-parent-picker button[phx-value-id="#{literal.id}"]))
      refute has_element?(view, ~s(#new-task-parent-picker button[phx-value-id="#{wildcard_match.id}"]))
    end

    test "a rejected link is reported instead of silently dropped", %{conn: conn, user: user} do
      {:ok, project} =
        Ash.create(
          Project,
          %{name: "reject-board-#{System.unique_integer()}", path: "/tmp/reject-board"},
          actor: user
        )

      {:ok, parent} =
        Ash.create(Task, %{
          title: "Doomed umbrella",
          project_id: project.id,
          creator_id: user.id,
          agent_id: agent!("claude_code").id
        })

      {:ok, view, _html} = live(conn, ~p"/")

      render_click(view, "open_new_task")

      view
      |> element("#new-task-parent-picker input[name=query]")
      |> render_change(%{"query" => "Doomed"})

      view
      |> element(~s(button[phx-value-id="#{parent.id}"]))
      |> render_click()

      # The picked parent disappears between the pick and the submit,
      # so the link create fails while the task itself succeeds.
      Ash.destroy!(parent)

      title = "orphan-task-#{System.unique_integer()}"

      html =
        view
        |> form("#new-task-form", %{
          "task" => %{
            "title" => title,
            "project_id" => project.id,
            "agent_id" => agent!("claude_code").id
          }
        })
        |> render_submit()

      assert html =~ "Task created, but these links were rejected"
      assert html =~ "Doomed umbrella"
      assert Ash.read!(TaskLink) == []
      assert Task |> Ash.Query.filter(title == ^title) |> Ash.read_one!()
    end
  end

  describe "cards waiting for their start time" do
    setup %{user: user, home_project: project} do
      %{user: user, project: project}
    end

    defp waiting_card!(ctx, attrs) do
      Ash.Seed.seed!(
        Task,
        Map.merge(
          %{
            title: "waiting-#{System.unique_integer([:positive])}",
            project_id: ctx.project.id,
            creator_id: ctx.user.id,
            stage: :executing,
            state: :queued,
            start_at: DateTime.shift(DateTime.utc_now(), hour: 1)
          },
          attrs
        )
      )
    end

    test "a queued executing card with a future start renders in To Do", ctx do
      task = waiting_card!(ctx, %{})
      {:ok, view, _html} = live(ctx.conn, ~p"/")

      assert has_element?(view, "#column-todo #task-#{task.id}-schedule")
      refute has_element?(view, "#column-executing #task-#{task.id}-schedule")
    end

    test "a queued planning card with a future start renders in To Do", ctx do
      task = waiting_card!(ctx, %{stage: :planning})
      {:ok, view, _html} = live(ctx.conn, ~p"/")

      assert has_element?(view, "#column-todo #task-#{task.id}-schedule")
      refute has_element?(view, "#column-planning #task-#{task.id}-schedule")
    end

    test "returns to its real column once the start has passed", ctx do
      task = waiting_card!(ctx, %{})
      {:ok, view, _html} = live(ctx.conn, ~p"/")
      assert has_element?(view, "#column-todo", task.title)

      Ash.Seed.update!(task, %{start_at: DateTime.shift(DateTime.utc_now(), minute: -1)})
      send(view.pid, {:task_updated, task})

      assert has_element?(view, "#column-executing", task.title)
      refute has_element?(view, "#column-todo", task.title)
    end

    test "re-reads the board when the nearest start time arrives", ctx do
      task =
        waiting_card!(ctx, %{start_at: DateTime.shift(DateTime.utc_now(), second: 1)})

      {:ok, view, _html} = live(ctx.conn, ~p"/")
      assert has_element?(view, "#column-todo", task.title)

      Process.sleep(1_300)

      assert has_element?(view, "#column-executing", task.title)
    end
  end

  describe "sorting and filtering" do
    setup %{user: user, home_project: project} do
      other =
        Ash.create!(
          Project,
          %{name: "other-#{System.unique_integer([:positive])}", path: "/tmp/other"},
          actor: user
        )

      %{project: project, other: other}
    end

    defp board_card!(ctx, attrs) do
      Ash.Seed.seed!(
        Task,
        Map.merge(
          %{
            title: "card-#{System.unique_integer([:positive])}",
            project_id: ctx.project.id,
            creator_id: ctx.user.id,
            stage: :todo,
            state: :queued
          },
          attrs
        )
      )
    end

    defp minutes_ago(n), do: DateTime.shift(DateTime.utc_now(), minute: -n)

    defp column_titles(view, stage) do
      view
      |> element("#column-#{stage}")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("h3.card-title .task-title")
      |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
    end

    test "defaults to the newest update first", ctx do
      board_card!(ctx, %{title: "older", updated_at: minutes_ago(10)})
      board_card!(ctx, %{title: "newer", updated_at: minutes_ago(1)})

      {:ok, view, _html} = live(ctx.conn, ~p"/")

      assert column_titles(view, :todo) == ["newer", "older"]
    end

    test "sorting by title updates the URL", ctx do
      board_card!(ctx, %{title: "Bravo", updated_at: minutes_ago(1)})
      board_card!(ctx, %{title: "alpha", updated_at: minutes_ago(10)})

      {:ok, view, _html} = live(ctx.conn, ~p"/")

      view
      |> form("#board-view-form", %{"view" => %{"sort" => "title"}})
      |> render_change()

      assert_patch(view, ~p"/?sort=title")
      assert column_titles(view, :todo) == ["alpha", "Bravo"]

      render_click(view, "toggle_sort_dir")
      assert_patch(view, ~p"/?dir=desc&sort=title")
      assert column_titles(view, :todo) == ["Bravo", "alpha"]
    end

    test "filters by project", ctx do
      board_card!(ctx, %{title: "home-card"})
      board_card!(ctx, %{title: "other-card", project_id: ctx.other.id})

      {:ok, view, _html} = live(ctx.conn, ~p"/")

      view
      |> form("#board-view-form", %{"view" => %{"project" => ctx.other.id}})
      |> render_change()

      assert column_titles(view, :todo) == ["other-card"]
    end

    test "filters by agent and model", ctx do
      claude = agent!("claude_code")
      codex = agent!("codex")

      board_card!(ctx, %{title: "claude-card", agent_id: claude.id, next_model: "m-one"})
      board_card!(ctx, %{title: "codex-card", agent_id: codex.id, next_model: "m-two"})

      {:ok, view, _html} = live(ctx.conn, ~p"/")

      view
      |> form("#board-view-form", %{"view" => %{"agent" => codex.id}})
      |> render_change()

      assert column_titles(view, :todo) == ["codex-card"]

      {:ok, view, _html} = live(ctx.conn, ~p"/?model=m-one")
      assert column_titles(view, :todo) == ["claude-card"]
    end

    test "searches titles ignoring case and can be cleared", ctx do
      board_card!(ctx, %{title: "Fix the Login page"})
      board_card!(ctx, %{title: "Write docs"})

      {:ok, view, _html} = live(ctx.conn, ~p"/")

      view
      |> form("#board-view-form", %{"view" => %{"q" => "login"}})
      |> render_change()

      assert column_titles(view, :todo) == ["Fix the Login page"]

      view |> element("#clear-board-view") |> render_click()
      assert_patch(view, ~p"/")
      assert length(column_titles(view, :todo)) == 2
    end

    test "the view is restored from the URL", ctx do
      board_card!(ctx, %{title: "Bravo"})
      board_card!(ctx, %{title: "alpha"})

      {:ok, view, _html} = live(ctx.conn, ~p"/?sort=title&dir=desc")

      assert column_titles(view, :todo) == ["Bravo", "alpha"]
    end

    test "a PubSub update keeps the active filter", ctx do
      board_card!(ctx, %{title: "home-card"})
      board_card!(ctx, %{title: "other-card", project_id: ctx.other.id})

      {:ok, view, _html} = live(ctx.conn, ~p"/?project=#{ctx.other.id}")
      assert column_titles(view, :todo) == ["other-card"]

      added = board_card!(ctx, %{title: "late-home-card"})
      send(view.pid, {:task_updated, added})

      assert column_titles(view, :todo) == ["other-card"]
    end

    test "crafted list params do not crash the board", ctx do
      assert {:ok, _view, _html} = live(ctx.conn, "/?q[]=x&model[a]=1&done[]=1")
    end

    test "Done shows the last 10 cards with show more, all and less", ctx do
      for n <- 1..12 do
        board_card!(ctx, %{
          title: "done-#{n}",
          stage: :done,
          state: nil,
          updated_at: minutes_ago(100 - n)
        })
      end

      {:ok, view, _html} = live(ctx.conn, ~p"/")

      assert length(column_titles(view, :done)) == 10
      assert hd(column_titles(view, :done)) == "done-12"
      assert view |> element("#column-done-count") |> render() =~ "10 / 12"

      view |> element("#done-show-all") |> render_click()
      assert_patch(view, ~p"/?done=all")
      assert length(column_titles(view, :done)) == 12
      refute has_element?(view, "#done-show-all")

      view |> element("#done-show-less") |> render_click()
      assert_patch(view, ~p"/")
      assert length(column_titles(view, :done)) == 10

      view |> element("#done-show-more") |> render_click()
      assert_patch(view, ~p"/?done=20")
      assert length(column_titles(view, :done)) == 12
    end
  end
end
