defmodule CamelotWeb.OnboardingLiveTest do
  use CamelotWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Camelot.Accounts.Credential
  alias Camelot.Accounts.User
  alias Camelot.Board.Task
  alias Camelot.Projects.Project
  alias CamelotWeb.Onboarding.AgentKeyForm

  require Ash.Query

  setup :register_and_log_in_user

  @modal "#onboarding-welcome-modal"
  @open_modal "#onboarding-welcome-modal[open]"

  describe "welcome modal" do
    test "greets a brand new user on the board", %{conn: conn, user: user} do
      seed_project(user)

      {:ok, view, html} = live(conn, ~p"/")

      assert html =~ "Welcome to Camelot"
      assert has_element?(view, @open_modal)
    end

    test "greets a brand new user on any authenticated screen", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/projects")

      assert has_element?(view, @open_modal)
    end

    test "dismissing it persists and survives a remount", %{conn: conn, user: user} do
      seed_project(user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_click(view, "onboarding_dismiss")
      refute has_element?(view, @open_modal)

      assert %{onboarding_dismissed_at: %DateTime{}} = reload(user)

      {:ok, view, html} = live(conn, ~p"/")
      refute has_element?(view, @open_modal)
      assert has_element?(view, @modal)
      assert html =~ "onboarding-setup-bar"
    end

    test "can be re-opened from the setup bar", %{conn: conn, user: user} do
      seed_project(user)

      {:ok, view, _html} = live(conn, ~p"/")

      render_click(view, "onboarding_dismiss")
      render_click(view, "onboarding_open")

      assert has_element?(view, @open_modal)
    end

    test "onboarding_go dismisses and navigates to the step", %{conn: conn, user: user} do
      seed_project(user)

      {:ok, view, _html} = live(conn, ~p"/")

      assert {:error, {:live_redirect, %{to: "/projects/new"}}} =
               render_click(view, "onboarding_go", %{"step" => "project"})

      assert %{onboarding_dismissed_at: %DateTime{}} = reload(user)
    end

    test "onboarding_go ignores a step it never rendered", %{conn: conn, user: user} do
      seed_project(user)

      {:ok, view, _html} = live(conn, ~p"/")

      assert render_click(view, "onboarding_go", %{"step" => "../../admin"})

      assert has_element?(view, @open_modal)
      assert %{onboarding_dismissed_at: nil} = reload(user)
    end
  end

  describe "setup bar" do
    test "renders the pending steps while setup is incomplete", %{conn: conn, user: user} do
      seed_project(user)

      {:ok, _view, html} = live(conn, ~p"/")

      assert html =~ "onboarding-setup-bar"
      assert html =~ "Add an agent key"
      assert html =~ "Create a project"
      assert html =~ "Create a task"
    end

    test "is gone once every applicable step is done", %{conn: conn, user: user} do
      complete_setup(user)

      {:ok, _view, html} = live(conn, ~p"/")

      refute html =~ "onboarding-setup-bar"
      refute html =~ "onboarding-welcome-modal"
    end

    test "first mount of a fully set up user stamps onboarding_completed_at", %{
      conn: conn,
      user: user
    } do
      complete_setup(user)

      {:ok, _view, _html} = live(conn, ~p"/")

      assert %{onboarding_completed_at: %DateTime{}} = reload(user)
    end

    test "a user who already completed onboarding sees neither", %{conn: conn, user: user} do
      seed_project(user)
      Ash.update!(user, %{}, action: :complete_onboarding, actor: user)

      {:ok, _view, html} = live(conn, ~p"/")

      refute html =~ "onboarding-setup-bar"
      refute html =~ "onboarding-welcome-modal"
    end

    test "ticks a step on the next navigation that completed it", %{
      conn: conn,
      user: user
    } do
      {:ok, view, html} = live(conn, ~p"/projects")
      assert html =~ "onboarding-step-project-pending"

      seed_project(user)

      assert render_patch(view, ~p"/projects") =~ "onboarding-step-project-done"
    end
  end

  describe "task step hand-off" do
    test "?onboarding=task opens the New Task modal", %{conn: conn, user: user} do
      seed_project(user)

      {:ok, _view, html} = live(conn, ~p"/?onboarding=task")

      assert html =~ "new-task-modal"
      assert html =~ "phx-mounted"
    end

    test "creating a task completes onboarding without a reload", %{conn: conn, user: user} do
      seed_claude_token(user)
      project = seed_project(user)

      {:ok, view, html} = live(conn, ~p"/?onboarding=task")
      assert html =~ "onboarding-setup-bar"

      view
      |> form("#new-task-form", %{
        "task" => %{
          "title" => "First task",
          "description" => "kick the tyres",
          "project_id" => project.id,
          "agent_id" => agent!("claude_code").id
        }
      })
      |> render_submit()

      html = render(view)
      refute html =~ "onboarding-setup-bar"
      refute html =~ "onboarding-welcome-modal"
      assert %{onboarding_completed_at: %DateTime{}} = reload(user)
    end
  end

  describe "agent key form in the guide" do
    @key_form "#onboarding-credential-form"

    # The form only shows while the agent-key step is pending, which an
    # install offering the keyless `opencode` agent never is.
    setup do
      Ash.destroy!(agent!("opencode"))
      :ok
    end

    test "renders the key type select and value field", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/projects")

      assert has_element?(view, "#{@open_modal} #{@key_form}")

      for kind <- AgentKeyForm.kind_values() do
        assert has_element?(view, "#{@key_form} select option[value=#{kind}]")
        assert has_element?(view, "#onboarding-key-hint-#{kind}")
      end

      refute has_element?(view, "#{@key_form} option[value=ssh_private_key]")
      assert has_element?(view, "#{@key_form} input[type=password]")
    end

    test "keeps the full API keys screen as a secondary option", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/projects")

      assert view
             |> element("button[phx-click=onboarding_go]")
             |> render() =~ "More options"
    end

    test "saving a Claude key ticks the step without leaving the guide", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = live(conn, ~p"/projects")

      html = submit_key(view, "claude_api_key", "sk-ant-test")

      assert html =~ "onboarding-step-claude_token-done"
      assert has_element?(view, @open_modal)
      refute has_element?(view, @key_form)
      assert [%{kind: :claude_api_key}] = credentials(user)
    end

    test "an OpenAI key counts as the agent key", %{conn: conn, user: user} do
      {:ok, view, _html} = live(conn, ~p"/projects")

      assert submit_key(view, "openai_api_key", "sk-openai") =~
               "onboarding-step-claude_token-done"

      assert [%{kind: :openai_api_key}] = credentials(user)
    end

    test "a rejected key keeps the form open with the error", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = live(conn, ~p"/projects")

      submit_key(view, "claude_api_key", "")

      assert has_element?(view, "#{@open_modal} #{@key_form}")
      assert has_element?(view, "#onboarding-credential-errors")
      assert has_element?(view, "#onboarding-step-claude_token-pending")
      assert credentials(user) == []
    end

    # A second tab still showing the step open must replace the key,
    # not add a row: the runner reads the oldest of a kind while
    # `/profile/api-keys` shows the newest.
    test "a stale tab replaces the key instead of adding a second", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = live(conn, ~p"/projects")
      seed_claude_token(user)

      submit_key(view, "claude_api_key", "sk-ant-corrected")

      assert [%{kind: :claude_api_key}] = credentials(user)

      assert %{value: "sk-ant-corrected"} =
               Credential.for_user_and_kind(user.id, :claude_api_key, load_value?: true)
    end

    # The create action accepts every kind, including the SSH key the
    # account generates for itself. The guide offers agent keys only,
    # so a forged kind must not slip through it.
    test "refuses a kind the guide does not offer", %{conn: conn, user: user} do
      {:ok, view, _html} = live(conn, ~p"/projects")

      render_submit(view, "onboarding_credential_save", %{
        "credential" => %{"kind" => "generic", "value" => "x"}
      })

      assert has_element?(view, "#onboarding-credential-errors")
      assert credentials(user) == []
    end
  end

  defp submit_key(view, kind, value) do
    view
    |> form("#onboarding-credential-form", %{
      "credential" => %{"kind" => kind, "value" => value}
    })
    |> render_submit()
  end

  defp credentials(user) do
    Credential
    |> Ash.Query.filter(user_id == ^user.id)
    |> Ash.read!()
  end

  defp reload(user), do: Ash.get!(User, user.id, authorize?: false)

  defp seed_claude_token(user) do
    Ash.create!(
      Credential,
      %{kind: :claude_api_key, value: "sk-ant-test", user_id: user.id}
    )
  end

  defp seed_project(user) do
    Ash.create!(
      Project,
      %{name: "onboarding-#{System.unique_integer([:positive])}", path: "/tmp/onboarding"},
      actor: user
    )
  end

  defp complete_setup(user) do
    seed_claude_token(user)
    project = seed_project(user)

    Ash.create!(Task, %{
      title: "First task",
      project_id: project.id,
      creator_id: user.id,
      agent_id: agent!("claude_code").id
    })
  end
end
