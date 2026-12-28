defmodule Camelot.Projects.ProjectTest do
  use Camelot.DataCase, async: true

  alias Ash.Resource.Info
  alias Camelot.Accounts.User
  alias Camelot.Projects.Membership
  alias Camelot.Projects.Project

  @valid_attrs %{
    name: "my-project",
    path: "/tmp/my-project"
  }

  describe "create" do
    test "creates a project with valid attributes" do
      assert {:ok, project} =
               Ash.create(Project, @valid_attrs)

      assert project.name == "my-project"
      assert project.path == "/tmp/my-project"
      assert project.status == :active
    end

    test "auto-adds the actor as an owner member" do
      require Ash.Query

      user = Ash.Seed.seed!(User, %{email: "member-#{System.unique_integer()}@x.com"})

      {:ok, project} =
        Ash.create(Project, %{name: "auto-mem-#{System.unique_integer()}", path: "/tmp/x"}, actor: user)

      memberships =
        Membership
        |> Ash.Query.filter(project_id == ^project.id)
        |> Ash.read!(authorize?: false)

      assert [%{user_id: uid, role: :owner}] = memberships
      assert uid == user.id
    end

    test "creates without membership when no actor" do
      require Ash.Query

      {:ok, project} =
        Ash.create(Project, %{name: "no-actor-#{System.unique_integer()}", path: "/tmp/y"})

      memberships =
        Membership
        |> Ash.Query.filter(project_id == ^project.id)
        |> Ash.read!(authorize?: false)

      assert memberships == []
    end

    test "creates a project with all fields" do
      attrs =
        Map.merge(@valid_attrs, %{
          description: "A test project",
          github_repo_url: "https://github.com/org/repo",
          github_owner: "org",
          github_repo: "repo"
        })

      assert {:ok, project} = Ash.create(Project, attrs)
      assert project.description == "A test project"
      assert project.github_owner == "org"
    end

    test "defaults runner_image_override to nil" do
      assert {:ok, project} = Ash.create(Project, @valid_attrs)
      assert project.runner_image_override == nil
    end

    test "accepts a runner_image_override" do
      attrs = Map.put(@valid_attrs, :runner_image_override, "ghcr.io/org/runner:1.0")

      assert {:ok, project} = Ash.create(Project, attrs)
      assert project.runner_image_override == "ghcr.io/org/runner:1.0"
    end

    test "defaults the agent CLI overrides to nil" do
      assert {:ok, project} = Ash.create(Project, @valid_attrs)

      assert project.command_prefix_override == nil
      assert project.executable_override == nil
      assert project.base_args_override == nil
      assert project.env_vars_override == nil
      assert project.permission_args_by_stage_override == nil
      assert project.internal_tools_override == nil
      assert project.base_retry_delay_ms_override == nil
    end

    test "accepts the agent CLI overrides" do
      attrs =
        Map.merge(@valid_attrs, %{
          command_prefix_override: "docker run --rm img",
          executable_override: "claude-canary",
          base_args_override: ["--verbose"],
          env_vars_override: %{"FOO" => "bar"},
          permission_args_by_stage_override: %{"planning" => ["--flag"]},
          internal_tools_override: ["SomeTool"],
          base_retry_delay_ms_override: 1_000
        })

      assert {:ok, project} = Ash.create(Project, attrs)

      assert project.command_prefix_override == "docker run --rm img"
      assert project.executable_override == "claude-canary"
      assert project.base_args_override == ["--verbose"]
      assert project.env_vars_override == %{"FOO" => "bar"}
      assert project.permission_args_by_stage_override == %{"planning" => ["--flag"]}
      assert project.internal_tools_override == ["SomeTool"]
      assert project.base_retry_delay_ms_override == 1_000
    end

    test "fails without required name" do
      assert {:error, _} =
               Ash.create(Project, %{path: "/tmp/test"})
    end

    test "allows a project without a host path (hosted mode)" do
      assert {:ok, project} =
               Ash.create(Project, %{
                 name: "hosted-only",
                 github_repo_url: "https://github.com/owner/repo"
               })

      assert project.path == nil
      assert project.github_repo_url == "https://github.com/owner/repo"
    end

    test "enforces unique name" do
      assert {:ok, _} = Ash.create(Project, @valid_attrs)

      assert {:error, _} =
               Ash.create(Project, %{
                 name: "my-project",
                 path: "/tmp/other"
               })
    end
  end

  describe "update" do
    test "updates project attributes" do
      {:ok, project} = Ash.create(Project, @valid_attrs)

      assert {:ok, updated} =
               Ash.update(project, %{
                 description: "Updated"
               })

      assert updated.description == "Updated"
    end

    test "sets and clears runner_image_override" do
      {:ok, project} = Ash.create(Project, @valid_attrs)

      assert {:ok, with_override} =
               Ash.update(project, %{runner_image_override: "ghcr.io/org/runner:2.0"})

      assert with_override.runner_image_override == "ghcr.io/org/runner:2.0"

      assert {:ok, cleared} =
               Ash.update(with_override, %{runner_image_override: nil})

      assert cleared.runner_image_override == nil
    end

    test "sets and clears the agent CLI overrides" do
      {:ok, project} = Ash.create(Project, @valid_attrs)

      assert {:ok, with_override} =
               Ash.update(project, %{
                 executable_override: "claude-canary",
                 base_retry_delay_ms_override: 1_000
               })

      assert with_override.executable_override == "claude-canary"
      assert with_override.base_retry_delay_ms_override == 1_000

      assert {:ok, cleared} =
               Ash.update(with_override, %{
                 executable_override: nil,
                 base_retry_delay_ms_override: nil
               })

      assert cleared.executable_override == nil
      assert cleared.base_retry_delay_ms_override == nil
    end
  end

  describe "owner_membership" do
    test "loads the owning user through the filtered relationship" do
      user = Ash.Seed.seed!(User, %{email: "owner-#{System.unique_integer()}@x.com"})

      {:ok, project} =
        Ash.create(Project, %{name: "owned-#{System.unique_integer()}", path: "/tmp/owned"}, actor: user)

      loaded = Ash.load!(project, [owner_membership: [:user]], authorize?: false)

      assert loaded.owner_membership.user.id == user.id
    end

    test "is nil for legacy projects without an owner membership" do
      {:ok, project} = Ash.create(Project, @valid_attrs)

      loaded = Ash.load!(project, [owner_membership: [:user]], authorize?: false)

      assert loaded.owner_membership == nil
    end
  end

  describe "set_swarm_node_label" do
    test "pins a project to a swarm node label" do
      {:ok, project} = Ash.create(Project, @valid_attrs)

      assert {:ok, updated} =
               Ash.update(project, %{swarm_node_label: "gpu-1"}, action: :set_swarm_node_label)

      assert updated.swarm_node_label == "gpu-1"
    end

    test "clears a project's pin by setting it back to nil" do
      {:ok, project} = Ash.create(Project, @valid_attrs)

      {:ok, pinned} =
        Ash.update(project, %{swarm_node_label: "gpu-1"}, action: :set_swarm_node_label)

      assert {:ok, cleared} =
               Ash.update(pinned, %{swarm_node_label: nil}, action: :set_swarm_node_label)

      assert cleared.swarm_node_label == nil
    end
  end

  describe "archive" do
    test "sets status to archived" do
      {:ok, project} = Ash.create(Project, @valid_attrs)
      assert project.status == :active

      assert {:ok, archived} =
               Ash.update(project, %{}, action: :archive)

      assert archived.status == :archived
    end
  end

  describe "read" do
    test "lists all projects" do
      {:ok, _} =
        Ash.create(Project, %{
          name: "p1",
          path: "/tmp/p1"
        })

      {:ok, _} =
        Ash.create(Project, %{
          name: "p2",
          path: "/tmp/p2"
        })

      assert {:ok, projects} = Ash.read(Project)
      assert length(projects) == 2
    end
  end

  describe "soft delete" do
    test "archives the project and keeps its related rows" do
      require Ash.Query

      user =
        Ash.Seed.seed!(User, %{
          email: "soft-delete-#{System.unique_integer()}@x.com"
        })

      {:ok, project} =
        Ash.create(
          Project,
          %{
            name: "soft-delete-#{System.unique_integer()}",
            path: "/tmp/soft-delete"
          },
          actor: user
        )

      assert {:ok, archived} =
               Ash.update(project, %{}, action: :archive)

      assert archived.status == :archived

      reloaded = Ash.get!(Project, project.id)
      assert reloaded.status == :archived

      memberships =
        Membership
        |> Ash.Query.filter(project_id == ^project.id)
        |> Ash.read!(authorize?: false)

      assert [%{user_id: user_id, role: :owner}] = memberships
      assert user_id == user.id
    end

    test "allows reusing the name of an archived project" do
      name = "reusable-#{System.unique_integer([:positive])}"

      {:ok, project} =
        Ash.create(Project, %{name: name, path: "/tmp/reusable-old"})

      assert {:ok, _archived} = Ash.update(project, %{}, action: :archive)

      assert {:ok, replacement} =
               Ash.create(Project, %{name: name, path: "/tmp/reusable-new"})

      assert replacement.name == name
      assert replacement.status == :active
    end

    test "does not expose the hard destroy action" do
      refute Info.action(Project, :destroy)
    end
  end

  describe "active?/1" do
    test "a freshly created project is active" do
      {:ok, project} = Ash.create(Project, @valid_attrs)
      assert Project.active?(project)
    end

    test "an archived project is not active" do
      {:ok, project} = Ash.create(Project, @valid_attrs)
      {:ok, archived} = Ash.update(project, %{}, action: :archive)

      refute Project.active?(archived)
    end

    test "a nil project is not active" do
      refute Project.active?(nil)
    end
  end
end
