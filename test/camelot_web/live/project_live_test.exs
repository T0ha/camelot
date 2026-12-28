defmodule CamelotWeb.ProjectLiveTest do
  use CamelotWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Camelot.Accounts.User
  alias Camelot.Projects.Project

  require Ash.Query

  setup :register_and_log_in_user

  describe "Index" do
    test "lists projects", %{conn: conn, user: user} do
      {:ok, _project} =
        Ash.create(
          Project,
          %{name: "test-project", path: "/tmp/test"},
          actor: user
        )

      {:ok, _view, html} = live(conn, ~p"/projects")
      assert html =~ "Projects"
      assert html =~ "test-project"
    end

    test "redirects unauthenticated users" do
      conn = build_conn()

      assert {:error,
              {
                :redirect,
                %{to: "/sign-in"}
              }} = live(conn, ~p"/projects")
    end
  end

  describe "Show" do
    test "displays project details", %{conn: conn, user: user} do
      {:ok, project} =
        Ash.create(
          Project,
          %{
            name: "show-project",
            path: "/tmp/show",
            description: "A test project"
          },
          actor: user
        )

      {:ok, _view, html} =
        live(conn, ~p"/projects/#{project.id}")

      assert html =~ "show-project"
      assert html =~ "A test project"
    end

    test "redirects non-member from another user's project", %{conn: conn} do
      other = Ash.Seed.seed!(User, %{email: "other-#{System.unique_integer()}@x.com"})

      {:ok, project} =
        Ash.create(Project, %{name: "private-#{System.unique_integer()}", path: "/tmp/p"}, actor: other)

      assert {:error, {kind, %{to: "/projects"}}} =
               live(conn, ~p"/projects/#{project.id}")

      assert kind in [:redirect, :live_redirect]
    end
  end

  describe "validation" do
    test "submitting the new form with a blank name shows an inline error and creates nothing", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/projects/new")

      html =
        view
        |> form("#project-form", %{"project" => %{"name" => ""}})
        |> render_submit()

      assert html =~ "is required"
      assert html =~ "Couldn&#39;t save project"
      refute Ash.read_one!(Ash.Query.filter(Project, name == ""))
    end

    test "typing into the name field after a failed submit live-validates it", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/projects/new")

      view
      |> form("#project-form", %{"project" => %{"name" => ""}})
      |> render_submit()

      html =
        view
        |> form("#project-form", %{"project" => %{"name" => ""}})
        |> render_change()

      assert html =~ "is required"
    end

    test "a valid submit still creates the project and navigates away", %{conn: conn} do
      name = "valid-#{System.unique_integer([:positive])}"

      {:ok, view, _html} = live(conn, ~p"/projects/new")

      {:error, {:live_redirect, %{to: "/projects"}}} =
        view
        |> form("#project-form", %{"project" => %{"name" => name}})
        |> render_submit()

      assert Ash.read_one!(Ash.Query.filter(Project, name == ^name))
    end

    test "malformed override JSON still shows the custom flash, not an Ash error", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/projects/new")

      html =
        view
        |> form("#project-form", %{
          "project" => %{
            "name" => "override-#{System.unique_integer([:positive])}",
            "env_vars_override" => "not json"
          }
        })
        |> render_submit()

      assert html =~ "env_vars_override is not valid JSON"
    end
  end

  describe "advanced settings" do
    test "the new form shows only the four essential fields up front", %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/projects/new")

      assert html =~ "Advanced settings"
      assert has_element?(view, "#project-advanced.hidden")

      assert has_element?(view, "#project-form input[name='project[name]']")
      assert has_element?(view, "#project-form textarea[name='project[description]']")
      assert has_element?(view, "#github-repo-picker-container")
      assert has_element?(view, "#runner-image-picker-container")
    end

    test "toggling reveals the advanced fields", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/projects/new")

      view |> element("button", "Advanced settings") |> render_click()

      refute has_element?(view, "#project-advanced.hidden")
    end

    test "collapsed advanced fields still round-trip through submit", %{conn: conn} do
      name = "advanced-#{System.unique_integer([:positive])}"

      {:ok, view, _html} = live(conn, ~p"/projects/new")

      # Typing the name derives the path into the collapsed
      # folder picker, exactly as it does in the browser.
      view |> form("#project-form", %{"project" => %{"name" => name}}) |> render_change()

      view
      |> form("#project-form", %{
        "project" => %{
          "github_owner" => "acme",
          "github_repo" => "widgets",
          "executable_override" => "claude-next"
        }
      })
      |> render_submit()

      project = Ash.read_one!(Ash.Query.filter(Project, name == ^name))

      assert project.github_owner == "acme"
      assert project.github_repo == "widgets"
      assert project.executable_override == "claude-next"
      assert project.path =~ name
    end

    test "the edit form starts expanded when an advanced field is set", %{
      conn: conn,
      user: user
    } do
      {:ok, project} =
        Ash.create(
          Project,
          %{
            name: "expanded-#{System.unique_integer()}",
            path: "/tmp/expanded",
            executable_override: "claude-next"
          },
          actor: user
        )

      {:ok, view, _html} = live(conn, ~p"/projects/#{project.id}/edit")

      refute has_element?(view, "#project-advanced.hidden")
    end

    test "the edit form starts collapsed with no advanced field set", %{
      conn: conn,
      user: user
    } do
      {:ok, project} =
        Ash.create(
          Project,
          %{name: "collapsed-#{System.unique_integer()}", path: "/tmp/collapsed"},
          actor: user
        )

      {:ok, view, _html} = live(conn, ~p"/projects/#{project.id}/edit")

      assert has_element?(view, "#project-advanced.hidden")
    end

    test "the edit form stays collapsed for a project with a repository", %{
      conn: conn,
      user: user
    } do
      {:ok, project} =
        Ash.create(
          Project,
          %{
            name: "repo-backed-#{System.unique_integer()}",
            path: "/tmp/repo-backed",
            github_repo_url: "https://github.com/acme/widgets",
            github_owner: "acme",
            github_repo: "widgets"
          },
          actor: user
        )

      {:ok, view, _html} = live(conn, ~p"/projects/#{project.id}/edit")

      # Owner and repo are derived from the URL, so counting them
      # as advanced would expand the section for every project.
      assert has_element?(view, "#project-advanced.hidden")
    end
  end

  describe "runner image override" do
    test "sets the override via the edit form and shows it on the show page", %{
      conn: conn,
      user: user
    } do
      {:ok, project} =
        Ash.create(
          Project,
          %{name: "runner-image-#{System.unique_integer()}", path: "/tmp/runner"},
          actor: user
        )

      {:ok, view, _html} = live(conn, ~p"/projects/#{project.id}/edit")

      view
      |> form("#project-form", %{
        "project" => %{
          "name" => project.name,
          "runner_image_override" => "ghcr.io/t0ha/camelot-runner-elixir:1.19"
        }
      })
      |> render_submit()

      {:ok, _view, html} = live(conn, ~p"/projects/#{project.id}")

      assert html =~ "ghcr.io/t0ha/camelot-runner-elixir:1.19"
    end
  end

  describe "runner image picker" do
    test "suggests Camelot's built runner images and fills the field on selection", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/projects/new")

      html =
        view
        |> element("#runner-image-picker-container button[phx-click=toggle_browser]")
        |> render_click()

      assert html =~ "ghcr.io/t0ha/camelot-runner-elixir:latest"

      view
      |> element(~s(#runner-image-picker-container button[phx-value-image="ghcr.io/t0ha/camelot-runner-elixir:latest"]))
      |> render_click()

      assert render(view) =~ ~s(value="ghcr.io/t0ha/camelot-runner-elixir:latest")
    end
  end

  describe "github repo picker" do
    test "shows an empty state when the user has no GitHub App installations", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/projects/new")

      html =
        view
        |> element("#github-repo-picker-container button[phx-click=toggle_browser]")
        |> render_click()

      assert html =~ "No repositories found"
    end

    test "selecting a repo fills owner/repo/url on the form", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/projects/new")

      repo = %{
        owner: "acme",
        repo: "widget",
        full_name: "acme/widget",
        html_url: "https://github.com/acme/widget"
      }

      send(view.pid, {:github_repo_selected, repo})

      html = render(view)
      assert html =~ ~s(value="acme")
      assert html =~ ~s(value="widget")
      assert html =~ ~s(value="https://github.com/acme/widget")
    end
  end

  describe "environment variables" do
    setup %{user: user} do
      {:ok, project} =
        Ash.create(Project, %{name: "env-#{System.unique_integer()}", path: "/tmp/env"}, actor: user)

      %{project: project}
    end

    test "adds a plain env var and lists its value", %{conn: conn, project: project} do
      {:ok, view, _html} = live(conn, ~p"/projects/#{project.id}")

      html =
        view
        |> form("#env-var-form-project-env-vars", %{
          "key" => "DATABASE_URL",
          "value" => "postgres://demo",
          "secret" => "false"
        })
        |> render_submit()

      assert html =~ "DATABASE_URL"
      assert html =~ "postgres://demo"
    end

    test "masks a secret env var's value", %{conn: conn, project: project} do
      {:ok, view, _html} = live(conn, ~p"/projects/#{project.id}")

      html =
        view
        |> form("#env-var-form-project-env-vars", %{
          "key" => "NATS_URL",
          "value" => "nats://user:pw@host",
          "secret" => "true"
        })
        |> render_submit()

      assert html =~ "NATS_URL"
      refute html =~ "nats://user:pw@host"
      assert html =~ "••••"
    end

    test "deletes an env var", %{conn: conn, project: project} do
      {:ok, _} =
        Ash.create(Camelot.Projects.EnvVar, %{
          key: "GONE",
          value: "x",
          project_id: project.id
        })

      {:ok, view, html} = live(conn, ~p"/projects/#{project.id}")
      assert html =~ "GONE"

      html =
        view
        |> element(~s(button[phx-click="delete_env_var"]))
        |> render_click()

      refute html =~ "GONE"
    end
  end

  describe "team" do
    setup %{user: user} do
      {:ok, project} =
        Ash.create(Project, %{name: "team-#{System.unique_integer()}", path: "/tmp/team"}, actor: user)

      %{project: project}
    end

    test "the owner sees the invite form and can invite a new member by email", %{
      conn: conn,
      project: project
    } do
      {:ok, view, html} = live(conn, ~p"/projects/#{project.id}")
      assert html =~ "invite-form-project-members"

      html =
        view
        |> form("#invite-form-project-members", %{"email" => "teammate@e.com", "role" => "member"})
        |> render_submit()

      assert html =~ "teammate@e.com"
    end

    test "shows an error and does not add a duplicate row when inviting an existing member", %{
      conn: conn,
      project: project,
      user: user
    } do
      {:ok, view, _html} = live(conn, ~p"/projects/#{project.id}")

      html =
        view
        |> form("#invite-form-project-members", %{
          "email" => to_string(user.email),
          "role" => "member"
        })
        |> render_submit()

      assert html =~ "already a member"
    end

    test "invite form is hidden for a plain member", %{conn: conn} do
      owner = Ash.Seed.seed!(User, %{email: "team-owner-#{System.unique_integer()}@x.com"})

      {:ok, project} =
        Ash.create(Project, %{name: "team-member-#{System.unique_integer()}", path: "/tmp/tm"}, actor: owner)

      member = Ash.Seed.seed!(User, %{email: "team-plain-#{System.unique_integer()}@x.com"})

      Camelot.Projects.Membership
      |> Ash.Changeset.for_create(
        :create,
        %{project_id: project.id, user_id: member.id, role: :member},
        authorize?: false
      )
      |> Ash.create!()

      %{conn: conn} = log_in_user(conn, member)

      {:ok, _view, html} = live(conn, ~p"/projects/#{project.id}")

      refute html =~ "invite-form-project-members"
    end
  end

  describe "delete" do
    test "archives the project instead of hard-deleting it", %{
      conn: conn,
      user: user
    } do
      {:ok, project} =
        Ash.create(
          Project,
          %{
            name: "delete-#{System.unique_integer([:positive])}",
            path: "/tmp/delete"
          },
          actor: user
        )

      {:ok, view, _html} = live(conn, ~p"/projects")

      html =
        view
        |> element("#delete-project-#{project.id}")
        |> render_click()

      assert html =~ "Project deleted"

      reloaded = Ash.get!(Project, project.id)
      assert reloaded.status == :archived
      refute html =~ project.name
      refute has_element?(view, "#delete-project-#{project.id}")

      view |> element("#toggle-archived") |> render_click()
      assert has_element?(view, "#delete-project-#{project.id}")
      assert has_element?(view, "#projects .badge-ghost", "archived")
    end

    test "allows re-creating a deleted project with the same name", %{
      conn: conn,
      user: user
    } do
      name = "readd-#{System.unique_integer([:positive])}"

      {:ok, project} =
        Ash.create(Project, %{name: name, path: "/tmp/readd-old"}, actor: user)

      {:ok, view, _html} = live(conn, ~p"/projects")

      view
      |> element("#delete-project-#{project.id}")
      |> render_click()

      {:ok, new_view, _html} = live(conn, ~p"/projects/new")

      {:error, {:live_redirect, %{to: "/projects"}}} =
        new_view
        |> form("#project-form", %{"project" => %{"name" => name}})
        |> render_submit()

      statuses =
        Project
        |> Ash.Query.filter(name == ^name)
        |> Ash.read!(authorize?: false)
        |> Enum.map(& &1.status)
        |> Enum.sort()

      assert statuses == [:active, :archived]
    end

    test "archived projects can be restored from the edit form", %{
      conn: conn,
      user: user
    } do
      {:ok, project} =
        Ash.create(
          Project,
          %{
            name: "restore-#{System.unique_integer([:positive])}",
            path: "/tmp/restore"
          },
          actor: user
        )

      Ash.update!(project, %{}, action: :archive)

      {:ok, view, _html} = live(conn, ~p"/projects")
      refute render(view) =~ project.name
      view |> element("#toggle-archived") |> render_click()
      assert render(view) =~ project.name

      {:ok, edit_view, _html} = live(conn, ~p"/projects/#{project.id}/edit")

      edit_view
      |> form("#project-form", %{"project" => %{"status" => "active"}})
      |> render_submit()

      assert Ash.get!(Project, project.id).status == :active
    end

    test "does not archive a project outside the user's scope", %{conn: conn} do
      other =
        Ash.Seed.seed!(User, %{
          email: "delete-other-#{System.unique_integer()}@x.com"
        })

      {:ok, project} =
        Ash.create(
          Project,
          %{
            name: "other-delete-#{System.unique_integer([:positive])}",
            path: "/tmp/other-delete"
          },
          actor: other
        )

      {:ok, view, _html} = live(conn, ~p"/projects")

      html = render_click(view, "delete", %{"id" => project.id})

      assert html =~ "Project not found"
      assert Ash.get!(Project, project.id).status == :active
    end

    test "shows a flash for a missing project instead of crashing", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/projects")

      html = render_click(view, "delete", %{"id" => Ecto.UUID.generate()})

      assert html =~ "Project not found"
    end
  end

  describe "scoping" do
    test "non-admin sees only memberships", %{conn: conn, user: user} do
      {:ok, _mine} =
        Ash.create(Project, %{name: "mine-#{System.unique_integer()}", path: "/tmp/mine"}, actor: user)

      other = Ash.Seed.seed!(User, %{email: "other-#{System.unique_integer()}@x.com"})

      {:ok, _theirs} =
        Ash.create(Project, %{name: "theirs-#{System.unique_integer()}", path: "/tmp/theirs"}, actor: other)

      {:ok, _view, html} = live(conn, ~p"/projects")
      assert html =~ "mine-"
      refute html =~ "theirs-"
    end
  end

  describe "admin swarm node pin" do
    setup :register_and_log_in_admin

    test "admin can pin a project to a swarm node", %{conn: conn, user: admin} do
      {:ok, project} =
        Ash.create(Project, %{name: "pin-#{System.unique_integer()}", path: "/tmp/pin"}, actor: admin)

      {:ok, view, html} = live(conn, ~p"/projects/#{project.id}")
      assert html =~ "Swarm node pin"

      html =
        view
        |> form("#project-node-label-form", %{"swarm_node_label" => "gpu-1"})
        |> render_change()

      assert html =~ "gpu-1"
      assert Ash.get!(Project, project.id).swarm_node_label == "gpu-1"
    end
  end

  describe "non-admin cannot see the swarm node pin control" do
    test "hidden for a regular member", %{conn: conn, user: user} do
      {:ok, project} =
        Ash.create(Project, %{name: "nopin-#{System.unique_integer()}", path: "/tmp/nopin"}, actor: user)

      {:ok, _view, html} = live(conn, ~p"/projects/#{project.id}")
      refute html =~ "Swarm node pin"
    end
  end

  describe "admin toggle" do
    setup :register_and_log_in_admin

    test "admin defaults to mine; can toggle to see all", %{conn: conn, user: admin} do
      other = Ash.Seed.seed!(User, %{email: "user-#{System.unique_integer()}@x.com"})

      {:ok, _mine} =
        Ash.create(Project, %{name: "admin-own-#{System.unique_integer()}", path: "/tmp/a"}, actor: admin)

      {:ok, _theirs} =
        Ash.create(Project, %{name: "user-own-#{System.unique_integer()}", path: "/tmp/b"}, actor: other)

      {:ok, view, html} = live(conn, ~p"/projects")
      assert html =~ "admin-own-"
      refute html =~ "user-own-"

      html = view |> element("button", "Showing:") |> render_click()
      assert html =~ "admin-own-"
      assert html =~ "user-own-"
    end
  end
end
