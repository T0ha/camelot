defmodule CamelotWeb.ProjectLive.Index do
  @moduledoc """
  LiveView for listing and managing projects.
  """
  use CamelotWeb, :live_view

  import CamelotWeb.OnboardingComponents

  alias AshPhoenix.Form
  alias Camelot.Accounts.User
  alias Camelot.Github.RepositoryCatalog
  alias Camelot.Github.Resolver
  alias Camelot.Projects.Project
  alias Camelot.Runtime.Runner
  alias Camelot.Telemetry.Capture
  alias Camelot.Telemetry.Reason
  alias CamelotWeb.Components.FolderPicker
  alias CamelotWeb.Components.GithubRepoPicker
  alias CamelotWeb.Components.RunnerImagePicker
  alias CamelotWeb.Scope
  alias Phoenix.LiveView.Socket

  require Ash.Query
  require Logger

  @impl true
  @spec mount(map(), map(), Socket.t()) ::
          {:ok, Socket.t()}
  def mount(params, _session, socket) do
    socket =
      socket
      |> assign(
        see_all: params["scope"] == "all",
        show_archived: false,
        advanced_open?: false,
        cloud?: Runner.cloud?()
      )
      |> load_projects()

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _url, socket) do
    {:noreply, apply_action(socket, socket.assigns.live_action, params)}
  end

  defp apply_action(socket, :index, _params) do
    assign(socket,
      page_title: "Projects",
      project: nil
    )
  end

  defp apply_action(socket, :new, _params) do
    form =
      Project
      |> Form.for_create(:create,
        as: "project",
        actor: socket.assigns.current_user,
        params: project_create_params()
      )
      |> to_form()

    assign(socket,
      page_title: "New Project",
      project: nil,
      advanced_open?: false,
      form: form
    )
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    project = Ash.get!(Project, id)
    params = project_update_params(project)

    form =
      project
      |> Form.for_update(:update,
        as: "project",
        actor: socket.assigns.current_user,
        params: params
      )
      |> to_form()

    assign(socket,
      page_title: "Edit Project",
      project: project,
      # A project that already leans on the advanced fields
      # shouldn't hide them behind a click on every edit.
      advanced_open?: advanced_filled?(params),
      form: form
    )
  end

  @impl true
  def handle_event("delete", %{"id" => id}, socket) do
    case fetch_scoped_project(socket, id) do
      {:ok, %Project{} = project} ->
        archive_project(socket, project)

      {:ok, nil} ->
        {:noreply, put_flash(socket, :error, "Project not found")}

      {:error, error} ->
        Logger.error("Failed to load project for deletion",
          project_id: id,
          reason: inspect(error)
        )

        {:noreply, put_flash(socket, :error, "Couldn't delete project")}
    end
  end

  def handle_event("toggle_archived", _params, socket) do
    {:noreply,
     socket
     |> assign(show_archived: !socket.assigns.show_archived)
     |> load_projects()}
  end

  def handle_event("validate", %{"project" => raw_params} = params, socket) do
    target = params["_target"] |> List.wrap() |> List.last()

    project_params =
      raw_params
      |> maybe_update_path_from_name(socket)
      |> detect_github_fields(target)

    {:noreply, assign(socket, form: Form.validate(socket.assigns.form, project_params))}
  end

  def handle_event("save", %{"project" => raw_params}, socket) do
    case build_override_attrs(raw_params) do
      {:ok, attrs} ->
        save_project(socket, socket.assigns.live_action, attrs)

      {:error, {field, code}} ->
        capture_create_failed(socket, %{error_fields: [to_string(field)], error_codes: [to_string(code)]})

        {:noreply,
         socket
         |> put_flash(:error, override_error_message(field, code))
         |> assign(form: Form.validate(socket.assigns.form, raw_params))}
    end
  end

  def handle_event("toggle_scope", _params, socket) do
    {:noreply, socket |> assign(see_all: !socket.assigns.see_all) |> load_projects()}
  end

  def handle_event("toggle_advanced", _params, socket) do
    {:noreply, assign(socket, advanced_open?: !socket.assigns.advanced_open?)}
  end

  @impl true
  def handle_info({:folder_selected, path}, socket) do
    form_params =
      socket.assigns.form.params
      |> Map.put("path", path)
      |> detect_github_from_git(path)

    {:noreply, assign(socket, form: Form.validate(socket.assigns.form, form_params))}
  end

  def handle_info({:github_repo_selected, repo}, socket) do
    form_params =
      socket.assigns.form.params
      |> Map.put("github_owner", repo.owner)
      |> Map.put("github_repo", repo.repo)
      |> Map.put("github_repo_url", repo.html_url)

    {:noreply, assign(socket, form: Form.validate(socket.assigns.form, form_params), picked_repo: repo)}
  end

  def handle_info({:runner_image_selected, image}, socket) do
    form_params = Map.put(socket.assigns.form.params, "runner_image_override", image)

    {:noreply, assign(socket, form: Form.validate(socket.assigns.form, form_params))}
  end

  defp save_project(socket, :new, params) do
    set_repo_visibility(socket, params)

    case Form.submit(socket.assigns.form, params: params) do
      {:ok, project} ->
        report_repo_resolution(socket, project)

        {:noreply,
         socket
         |> put_flash(:info, "Project created")
         |> push_navigate(to: ~p"/projects")}

      {:error, form} ->
        capture_create_failed(socket, Reason.changeset_summary(Form.raw_errors(form)))

        {:noreply,
         socket
         |> put_flash(:error, "Couldn't save project")
         |> assign(form: form)}
    end
  end

  defp save_project(socket, :edit, params) do
    case Form.submit(socket.assigns.form, params: params) do
      {:ok, project} ->
        report_repo_resolution(socket, project)

        {:noreply,
         socket
         |> put_flash(:info, "Project updated")
         |> push_navigate(to: ~p"/projects")}

      {:error, form} ->
        {:noreply,
         socket
         |> put_flash(:error, "Couldn't save project")
         |> assign(form: form)}
    end
  end

  defp archive_project(socket, project) do
    actor = socket.assigns.current_user

    case Ash.update(project, %{}, action: :archive, actor: actor) do
      {:ok, _project} ->
        {:noreply,
         socket
         |> put_flash(:info, "Project deleted")
         |> load_projects()}

      {:error, error} ->
        Logger.error("Failed to archive project",
          project_id: project.id,
          reason: inspect(error)
        )

        {:noreply, put_flash(socket, :error, "Couldn't delete project")}
    end
  end

  defp fetch_scoped_project(socket, id) do
    Project
    |> Scope.maybe_scope(
      socket.assigns.current_user,
      socket.assigns.see_all,
      &Scope.scope_projects/2
    )
    |> Ash.Query.filter(id == ^id)
    |> Ash.read_one()
  end

  defp load_projects(socket) do
    projects =
      Project
      |> Scope.maybe_scope(
        socket.assigns.current_user,
        socket.assigns.see_all,
        &Scope.scope_projects/2
      )
      |> maybe_include_archived(socket.assigns.show_archived)
      |> Ash.read!()

    assign(socket, projects: projects)
  end

  defp maybe_include_archived(projects, true), do: projects

  defp maybe_include_archived(projects, false) do
    Scope.active_projects(projects)
  end

  defp archived_toggle_label(true), do: "Hide archived"
  defp archived_toggle_label(false), do: "Show archived"

  defp project_create_params do
    %{
      "name" => "",
      "path" => "",
      "description" => "",
      "github_repo_url" => "",
      "github_owner" => "",
      "github_repo" => "",
      "runner_image_override" => "",
      "command_prefix_override" => "",
      "executable_override" => "",
      "base_args_override" => "",
      "env_vars_override" => "",
      "permission_args_by_stage_override" => "",
      "internal_tools_override" => "",
      "base_retry_delay_ms_override" => ""
    }
  end

  defp project_update_params(project) do
    %{
      "name" => project.name || "",
      "description" => project.description || "",
      "github_repo_url" => project.github_repo_url || "",
      "github_owner" => project.github_owner || "",
      "github_repo" => project.github_repo || "",
      "runner_image_override" => project.runner_image_override || "",
      "command_prefix_override" => project.command_prefix_override || "",
      "executable_override" => project.executable_override || "",
      "base_args_override" => lines(project.base_args_override),
      "env_vars_override" => json_or_blank(project.env_vars_override),
      "permission_args_by_stage_override" => json_or_blank(project.permission_args_by_stage_override),
      "internal_tools_override" => lines(project.internal_tools_override),
      "base_retry_delay_ms_override" => int_or_blank(project.base_retry_delay_ms_override),
      "status" => to_string(project.status)
    }
  end

  # The advanced fields whose presence means the user actually
  # went in and set something, so the section is worth opening
  # on `:edit`.
  #
  # The three derived fields are deliberately absent. `path` is
  # filled in from the name for new projects, and
  # `github_owner`/`github_repo` are split out of
  # `github_repo_url` by `detect_github_fields/2` — so every
  # project with a repository would come back with them set and
  # the section would be permanently expanded, which is exactly
  # what hiding it was meant to avoid.
  @advanced_fields ~w(command_prefix_override executable_override
                      base_args_override env_vars_override
                      permission_args_by_stage_override
                      internal_tools_override base_retry_delay_ms_override)

  defp advanced_filled?(params) do
    Enum.any?(@advanced_fields, &filled?(params[&1]))
  end

  defp filled?(nil), do: false
  defp filled?(""), do: false
  defp filled?(_value), do: true

  # The 7 project-level overrides mirror the array/map/integer field
  # editing conventions already used in `CamelotWeb.AgentLive.Index` for
  # the same underlying types on the agent CLI resource.
  defp build_override_attrs(params) do
    with {:ok, base_args} <- parse_optional_lines(params["base_args_override"]),
         {:ok, internal_tools} <- parse_optional_lines(params["internal_tools_override"]),
         {:ok, env_vars} <- parse_optional_json_map(params, "env_vars_override"),
         {:ok, permission_args} <- parse_optional_json_map(params, "permission_args_by_stage_override"),
         {:ok, retry_ms} <- parse_optional_int(params, "base_retry_delay_ms_override") do
      {:ok,
       params
       |> Map.put("command_prefix_override", nilify(params["command_prefix_override"]))
       |> Map.put("executable_override", nilify(params["executable_override"]))
       |> Map.put("base_args_override", base_args)
       |> Map.put("internal_tools_override", internal_tools)
       |> Map.put("env_vars_override", env_vars)
       |> Map.put("permission_args_by_stage_override", permission_args)
       |> Map.put("base_retry_delay_ms_override", retry_ms)}
    end
  end

  # Whether the repository is private is what separates a project the
  # App can clone from one whose first task dies on `Authentication
  # failed`, so `project_created` carries it. The Project record does
  # not store it and the resource's notifier is what captures the
  # event, so the picker's answer is handed over in the event's own
  # PostHog context.
  #
  # Scoped to this one event, and written on *every* create including
  # when it is unknown: `PostHog.Context` only ever merges, so a
  # project submitted after a rejected one would otherwise inherit
  # whatever repository was picked before it.
  @spec set_repo_visibility(Socket.t(), map()) :: :ok
  defp set_repo_visibility(socket, params) do
    PostHog.set_event_context("project_created", %{
      repo_visibility: picked_visibility(socket.assigns[:picked_repo], params)
    })
  end

  # The owner/repo fields stay editable after a pick, so the picker's
  # answer only describes the repository actually submitted.
  @spec picked_visibility(RepositoryCatalog.repo() | nil, map()) :: String.t() | nil
  defp picked_visibility(%{full_name: full_name, visibility: visibility}, %{
         "github_owner" => owner,
         "github_repo" => repo
       }) do
    visibility_for(
      String.downcase(to_string(full_name)),
      String.downcase("#{owner}/#{repo}"),
      visibility
    )
  end

  defp picked_visibility(_picked, _params), do: nil

  @spec visibility_for(String.t(), String.t(), String.t() | nil) :: String.t() | nil
  defp visibility_for(submitted, submitted, visibility), do: visibility
  defp visibility_for(_picked, _submitted, _visibility), do: nil

  # Project creation is where the funnel actually dies — PostHog's
  # dead clicks pile up on this form's repository field — so both
  # failure branches report which fields failed and how, and never
  # the messages, which would carry whatever the user typed.
  @spec capture_create_failed(Socket.t(), %{
          error_fields: [String.t()],
          error_codes: [String.t()]
        }) :: :ok
  defp capture_create_failed(%Socket{assigns: %{live_action: :new}} = socket, summary) do
    Capture.capture("project_create_failed", socket.assigns.current_user, summary)
  end

  defp capture_create_failed(_socket, _summary), do: :ok

  # The form accepts a repository whose owner the user never installed
  # the App on, and nothing notices until the runner reaches `git
  # clone` and GitHub answers `Authentication failed` — because
  # `Camelot.Github.Resolver.installation_id/2` falls back to the sole
  # installation and mints a token for the wrong account. This is the
  # last point at which that failure is still attributable to the
  # field PostHog's dead clicks pile up on, so it is reported here
  # rather than left to be guessed from a task's error alert.
  @spec report_repo_resolution(Socket.t(), Project.t()) :: :ok
  defp report_repo_resolution(_socket, %Project{github_owner: nil}), do: :ok

  defp report_repo_resolution(socket, project) do
    user = socket.assigns.current_user

    case Ash.load(user, :github_installations, actor: user) do
      {:ok, %User{github_installations: installations}} ->
        installations
        |> Enum.filter(&is_nil(&1.suspended_at))
        |> Resolver.owner_coverage(project.github_owner)
        |> capture_repo_resolution(user, project)

      # A load that failed says nothing about coverage, and reporting
      # it anyway would invent a drop-off.
      {:error, _reason} ->
        :ok
    end
  end

  @spec capture_repo_resolution(Resolver.coverage(), User.t(), Project.t()) :: :ok
  defp capture_repo_resolution(:ok, _user, _project), do: :ok

  defp capture_repo_resolution({:error, reason}, user, project) do
    log_repo_resolution(reason, user, project)

    Capture.capture("project_repo_resolve_failed", user, %{
      reason: reason,
      http_status: nil
    })
  end

  # Same split as `Camelot.Github.RepositoryCatalog`: not having
  # connected the App is the ordinary state of a user who has not
  # reached that step, while a repository outside every installation
  # is a clone failure already scheduled.
  @spec log_repo_resolution(Resolver.unresolved(), User.t(), Project.t()) :: :ok
  defp log_repo_resolution(:no_installation, user, project) do
    Logger.info("Project saved before any GitHub installation",
      user_id: user.id,
      project_id: project.id,
      reason: :no_installation
    )
  end

  defp log_repo_resolution(reason, user, project) do
    Logger.warning("Project repository is outside every installation",
      user_id: user.id,
      project_id: project.id,
      reason: reason
    )
  end

  @spec override_error_message(String.t(), atom()) :: String.t()
  defp override_error_message(field, :not_json_object), do: "#{field} must be a JSON object"
  defp override_error_message(field, :invalid_json), do: "#{field} is not valid JSON"

  defp override_error_message(field, :invalid_integer) do
    "#{field} must be a positive integer"
  end

  defp parse_optional_lines(nil), do: {:ok, nil}
  defp parse_optional_lines(""), do: {:ok, nil}

  defp parse_optional_lines(text) do
    case text |> String.split(~r/\R/, trim: true) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "")) do
      [] -> {:ok, nil}
      list -> {:ok, list}
    end
  end

  defp parse_optional_json_map(params, key) do
    case params[key] do
      nil ->
        {:ok, nil}

      "" ->
        {:ok, nil}

      text ->
        case Jason.decode(text) do
          {:ok, %{} = map} -> {:ok, map}
          {:ok, _other} -> {:error, {key, :not_json_object}}
          {:error, _reason} -> {:error, {key, :invalid_json}}
        end
    end
  end

  defp parse_optional_int(params, key) do
    case params[key] do
      nil ->
        {:ok, nil}

      "" ->
        {:ok, nil}

      text ->
        case Integer.parse(text) do
          {n, ""} when n > 0 -> {:ok, n}
          _not_a_positive_integer -> {:error, {key, :invalid_integer}}
        end
    end
  end

  defp nilify(""), do: nil
  defp nilify(nil), do: nil
  defp nilify(s), do: s

  defp lines(list) when is_list(list), do: Enum.join(list, "\n")
  defp lines(_), do: ""

  defp json_or_blank(nil), do: ""
  defp json_or_blank(map) when is_map(map), do: Jason.encode!(map, pretty: true)

  defp int_or_blank(nil), do: ""
  defp int_or_blank(n) when is_integer(n), do: to_string(n)

  defp maybe_update_path_from_name(params, %{assigns: %{cloud?: true}}), do: params
  defp maybe_update_path_from_name(params, socket), do: update_path_from_name(params, socket)

  defp update_path_from_name(params, socket) do
    name = Map.get(params, "name", "")
    current_path = Map.get(params, "path", "")
    old_name = socket.assigns.form.params["name"] || ""

    expected_old_path = default_project_path(old_name)

    if current_path == "" or current_path == expected_old_path do
      Map.put(params, "path", default_project_path(name))
    else
      params
    end
  end

  defp detect_github_fields(params, "github_repo_url") do
    case parse_github_url(params["github_repo_url"]) do
      {owner, repo} ->
        params
        |> Map.put("github_owner", owner)
        |> Map.put("github_repo", repo)

      nil ->
        params
    end
  end

  defp detect_github_fields(params, target) when target in ["github_owner", "github_repo"] do
    owner = params["github_owner"] || ""
    repo = params["github_repo"] || ""

    if owner != "" and repo != "" do
      Map.put(params, "github_repo_url", "https://github.com/#{owner}/#{repo}")
    else
      params
    end
  end

  defp detect_github_fields(params, "path") do
    detect_github_from_git(params, params["path"])
  end

  defp detect_github_fields(params, _target), do: params

  @github_url_pattern ~r{github\.com[/:]([^/]+)/([^/.]+)}

  defp parse_github_url(nil), do: nil
  defp parse_github_url(""), do: nil

  defp parse_github_url(url) do
    case Regex.run(@github_url_pattern, url) do
      [_, owner, repo] -> {owner, repo}
      _ -> nil
    end
  end

  defp detect_github_from_git(params, nil), do: params
  defp detect_github_from_git(params, ""), do: params

  defp detect_github_from_git(params, path) do
    has_github? =
      (params["github_repo_url"] || "") != "" or
        (params["github_owner"] || "") != ""

    if has_github? do
      params
    else
      apply_git_remote(params, read_git_remote(path))
    end
  end

  defp apply_git_remote(params, {:ok, url}) do
    case parse_github_url(url) do
      {owner, repo} ->
        params
        |> Map.put("github_repo_url", "https://github.com/#{owner}/#{repo}")
        |> Map.put("github_owner", owner)
        |> Map.put("github_repo", repo)

      nil ->
        params
    end
  end

  defp apply_git_remote(params, :error), do: params

  defp read_git_remote(path) do
    git_config = Path.join([path, ".git", "config"])

    with true <- File.exists?(git_config),
         {:ok, content} <- File.read(git_config),
         [_, url] <-
           Regex.run(
             ~r/\[remote "origin"\][^\[]*url\s*=\s*(.+)/s,
             content
           ) do
      {:ok, String.trim(url)}
    else
      _ -> :error
    end
  end

  defp github_repo_label(true), do: "GitHub Repository (required)"
  defp github_repo_label(false), do: "GitHub Repository"

  defp github_repo_errors(field) do
    if Phoenix.Component.used_input?(field) do
      Enum.map(field.errors, &translate_error/1)
    else
      []
    end
  end

  defp default_project_path(""), do: ""

  defp default_project_path(name) do
    slug =
      name
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "-")
      |> String.trim("-")

    base_dir =
      :camelot
      |> Application.get_env(:default_projects_dir, "~/projects")
      |> Path.expand()

    Path.join(base_dir, slug)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div class="flex items-center justify-between">
        <h1 class="text-2xl font-bold">Projects</h1>
        <div class="flex items-center gap-2">
          <button
            :if={@current_user.role == :admin}
            phx-click="toggle_scope"
            class="btn btn-ghost btn-sm"
          >
            Showing: <span class="font-bold">{if @see_all, do: "All", else: "Mine"}</span>
          </button>
          <button
            id="toggle-archived"
            phx-click="toggle_archived"
            class="btn btn-ghost btn-sm"
          >
            {archived_toggle_label(@show_archived)}
          </button>
          <.link
            navigate={~p"/projects/new"}
            class="btn btn-primary"
          >
            New Project
          </.link>
        </div>
      </div>

      <%= if @live_action in [:new, :edit] do %>
        <.modal
          id="project-modal"
          show
          on_cancel={JS.navigate(~p"/projects")}
        >
          <.header>
            {@page_title}
          </.header>

          <.step_hint_callout onboarding={assigns[:onboarding]} step={:project}>
            Give the project a name and pick the GitHub repository you want
            Camelot to work in — the rest already has sensible defaults.
          </.step_hint_callout>

          <.simple_form
            for={@form}
            id="project-form"
            phx-change="validate"
            phx-submit="save"
          >
            <.input
              field={@form[:name]}
              type="text"
              label="Name"
            />
            <.input
              field={@form[:description]}
              type="textarea"
              label="Description"
            />
            <.live_component
              module={GithubRepoPicker}
              id="github-repo-picker"
              name={@form[:github_repo_url].name}
              value={@form[:github_repo_url].value}
              label={github_repo_label(@cloud?)}
              current_user={@current_user}
            />
            <p
              :for={msg <- github_repo_errors(@form[:github_repo_url])}
              class="mt-1.5 flex gap-2 items-center text-sm text-error"
            >
              <.icon name="hero-exclamation-circle" class="size-5" />
              {msg}
            </p>
            <.live_component
              module={RunnerImagePicker}
              id="runner-image-picker"
              name={@form[:runner_image_override].name}
              value={@form[:runner_image_override].value}
              label="Runner Image"
            />
            <p class="text-xs text-base-content/50 -mt-2">
              Leave blank to use the deployment's default runner image.
            </p>

            <button
              type="button"
              class="btn btn-ghost btn-sm gap-1 px-0"
              phx-click="toggle_advanced"
            >
              <.icon
                name={if @advanced_open?, do: "hero-chevron-down", else: "hero-chevron-right"}
                class="size-4"
              /> Advanced settings
            </button>

            <%!--
              Hidden rather than removed: `save` reads whatever the
              DOM serializes. A `display: none` input still submits;
              a missing one would silently drop the field. Collapsed
              state is server-side because `phx-change="validate"`
              re-renders on every keystroke and would strip a
              browser-set `open` attribute.
            --%>
            <div id="project-advanced" class={["space-y-4", !@advanced_open? && "hidden"]}>
              <%= if @live_action == :new and not @cloud? do %>
                <.live_component
                  module={FolderPicker}
                  id="path-picker"
                  name={@form[:path].name}
                  value={@form[:path].value}
                  label="Path"
                />
              <% end %>
              <.input
                field={@form[:github_owner]}
                type="text"
                label="GitHub Owner"
              />
              <.input
                field={@form[:github_repo]}
                type="text"
                label="GitHub Repo"
              />

              <hr class="my-2 border-base-content/20" />
              <p class="text-sm font-semibold">
                Agent CLI overrides
              </p>
              <p class="text-xs text-base-content/50 -mt-2">
                Applied to every task in this project, on top of the chosen
                agent CLI's defaults. Leave blank to use the agent CLI default.
              </p>

              <.input
                field={@form[:command_prefix_override]}
                type="text"
                label="Command prefix override"
              />
              <.input
                field={@form[:executable_override]}
                type="text"
                label="Executable override"
              />
              <.input
                field={@form[:base_args_override]}
                type="textarea"
                label="Base args override (one per line)"
                rows="3"
              />
              <.input
                field={@form[:env_vars_override]}
                type="textarea"
                label="Environment variables override (JSON object)"
                rows="3"
              />
              <.input
                field={@form[:permission_args_by_stage_override]}
                type="textarea"
                label="Permission args by stage override (JSON)"
                rows="3"
              />
              <.input
                field={@form[:internal_tools_override]}
                type="textarea"
                label="Internal tools override (one per line)"
                rows="3"
              />
              <.input
                field={@form[:base_retry_delay_ms_override]}
                type="number"
                label="Base retry delay override (ms)"
              />

              <%= if @live_action == :edit do %>
                <.input
                  field={@form[:status]}
                  type="select"
                  label="Status"
                  options={[
                    {"Active", "active"},
                    {"Archived", "archived"}
                  ]}
                />
              <% end %>
            </div>
            <:actions>
              <.button
                phx-disable-with="Saving..."
                class="btn btn-primary"
              >
                Save
              </.button>
            </:actions>
          </.simple_form>
        </.modal>
      <% end %>

      <div class="overflow-x-auto">
        <.table
          id="projects"
          rows={@projects}
          row_click={
            fn project ->
              JS.navigate(~p"/projects/#{project.id}")
            end
          }
        >
          <:col :let={project} label="Name">
            {project.name}
          </:col>
          <:col :let={project} :if={!@cloud?} label="Path">
            <code class="text-xs">{project.path}</code>
          </:col>
          <:col :let={project} label="Status">
            <span class={[
              "badge",
              project.status == :active && "badge-success",
              project.status == :archived && "badge-ghost"
            ]}>
              {project.status}
            </span>
          </:col>
          <:action :let={project}>
            <.link navigate={~p"/projects/#{project.id}/edit"}>
              Edit
            </.link>
          </:action>
          <:action :let={project}>
            <.link
              id={"delete-project-#{project.id}"}
              phx-click={JS.push("delete", value: %{id: project.id})}
              data-confirm="Are you sure?"
            >
              Delete
            </.link>
          </:action>
        </.table>
      </div>
    </div>
    """
  end
end
