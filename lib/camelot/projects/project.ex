defmodule Camelot.Projects.Project do
  @moduledoc """
  A project representing a local git repository that
  can be managed by AI agents.
  """
  use Ash.Resource,
    domain: Camelot.Projects,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshOban],
    authorizers: [],
    simple_notifiers: [Camelot.Telemetry.Notifier]

  alias Camelot.Projects.Membership
  alias Camelot.Projects.Project.Validations.RepoRequiredForCloudRunner

  oban do
    scheduled_actions do
      schedule :sync_github_issues, "*/5 * * * *" do
        action(:sync_github_issues)
        queue(:github)

        worker_module_name(Camelot.Projects.Project.AshOban.ActionWorker.SyncGithubIssues)
      end
    end
  end

  postgres do
    table("projects")
    repo(Camelot.Repo)

    identity_wheres_to_sql(unique_name: "status = 'active'")
  end

  attributes do
    uuid_primary_key(:id)

    attribute :name, :string do
      allow_nil?(false)
      public?(true)
    end

    attribute :path, :string do
      allow_nil?(true)
      public?(true)

      description(
        "Filesystem path to the git repository on the Camelot " <>
          "host. Used only by the LocalPort runner backend, which " <>
          "`cd`s into it. Container backends (DockerEngine, Swarm) " <>
          "ignore it and clone `github_repo_url` instead."
      )
    end

    attribute :description, :string do
      allow_nil?(true)
      public?(true)
    end

    attribute :github_repo_url, :string do
      allow_nil?(true)
      public?(true)

      description(
        "Canonical git remote URL. Required on create when the " <>
          "configured runner backend is a container backend " <>
          "(DockerEngine, Swarm) — they always clone it into the " <>
          "task's ephemeral workspace, regardless of `path`."
      )
    end

    attribute :github_owner, :string do
      allow_nil?(true)
      public?(true)
    end

    attribute :github_repo, :string do
      allow_nil?(true)
      public?(true)
    end

    attribute :runner_image_override, :string do
      allow_nil?(true)
      public?(true)

      description(
        "Per-project override of the runner OCI image, e.g. " <>
          "`ghcr.io/t0ha/camelot-runner-elixir:1.19`. Wins over the " <>
          "agent CLI's `Agent.runner_image` when non-nil; " <>
          "nil falls back to the agent CLI default."
      )
    end

    attribute :command_prefix_override, :string do
      allow_nil?(true)
      public?(true)
      description("Per-project override of the agent CLI's command_prefix")
    end

    attribute :executable_override, :string do
      allow_nil?(true)
      public?(true)
      description("Per-project override of the agent CLI's executable")
    end

    attribute :base_args_override, {:array, :string} do
      allow_nil?(true)
      public?(true)
      description("Per-project override of the agent CLI's base_args")
    end

    attribute :env_vars_override, :map do
      allow_nil?(true)
      public?(true)
      description("Per-project override of the agent CLI's env_vars")
    end

    attribute :permission_args_by_stage_override, :map do
      allow_nil?(true)
      public?(true)
      description("Per-project override of the agent CLI's permission_args_by_stage")
    end

    attribute :internal_tools_override, {:array, :string} do
      allow_nil?(true)
      public?(true)
      description("Per-project override of the agent CLI's internal_tools")
    end

    attribute :base_retry_delay_ms_override, :integer do
      allow_nil?(true)
      public?(true)
      description("Per-project override of the agent CLI's base_retry_delay_ms")
    end

    attribute :status, :atom do
      allow_nil?(false)
      public?(true)
      default(:active)
      constraints(one_of: [:active, :archived])
    end

    attribute :swarm_node_label, :string do
      allow_nil?(true)
      public?(true)

      description(
        "Swarm node label pinning this project's runners. " <>
          "Containers run only on nodes matching " <>
          "`node.labels.camelot-home == <value>`."
      )
    end

    timestamps()
  end

  relationships do
    many_to_many :users, Camelot.Accounts.User do
      through(Membership)
      source_attribute_on_join_resource(:project_id)
      destination_attribute_on_join_resource(:user_id)
    end

    has_many :memberships, Membership do
      destination_attribute(:project_id)
    end

    has_one :owner_membership, Membership do
      filter(expr(role == :owner))
    end

    has_many :mcps, Camelot.Projects.Mcp do
      destination_attribute(:project_id)
    end
  end

  identities do
    identity :unique_name, [:name] do
      where(expr(status == :active))
    end
  end

  actions do
    defaults([:read])

    create :create do
      primary?(true)

      accept([
        :name,
        :path,
        :description,
        :github_repo_url,
        :github_owner,
        :github_repo,
        :runner_image_override,
        :command_prefix_override,
        :executable_override,
        :base_args_override,
        :env_vars_override,
        :permission_args_by_stage_override,
        :internal_tools_override,
        :base_retry_delay_ms_override
      ])

      validate(RepoRequiredForCloudRunner)

      change(Camelot.Projects.Project.Changes.AddActorAsMember)
    end

    update :update do
      primary?(true)

      accept([
        :name,
        :path,
        :description,
        :github_repo_url,
        :github_owner,
        :github_repo,
        :runner_image_override,
        :command_prefix_override,
        :executable_override,
        :base_args_override,
        :env_vars_override,
        :permission_args_by_stage_override,
        :internal_tools_override,
        :base_retry_delay_ms_override,
        :status
      ])
    end

    update :set_swarm_node_label do
      accept([:swarm_node_label])
    end

    update :archive do
      description(
        "Soft-deletes the project by archiving it. Used for project " <>
          "deletion so related rows such as memberships remain intact."
      )

      change(set_attribute(:status, :archived))
    end

    action :sync_github_issues do
      run(Camelot.Projects.Changes.SyncGithubIssues)
    end
  end

  @doc """
  True when the project has not been archived.

  Archiving is the switch that takes a project out of every background
  loop — issue sync, task dispatch and PR polling all consult this.

  Matching the bare map rather than `%__MODULE__{}` is deliberate: Ash
  defines the struct in a transformer that has not run yet at this
  point in the module body.

  Anything that is not a project carrying `status: :active` — `nil`, an
  unloaded relationship, a record read with `status` deselected — is
  reported as inactive. Failing closed is the safe direction here: the
  cost is a background loop skipping a project, not one running against
  an archived board.
  """
  @spec active?(t() | nil) :: boolean()
  def active?(%{status: :active}), do: true
  def active?(_project), do: false
end
