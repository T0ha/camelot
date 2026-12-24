defmodule CamelotWeb.BoardView do
  @moduledoc """
  The board's sort, filters and Done page size, as kept in the URL.

  This module only parses and builds URL params and the arguments of
  the `Camelot.Board.Task` `:board` read action. It never filters or
  sorts cards itself: Postgres does that.

  Params, all optional (a default value is left out of the URL, so the
  default board stays at a plain `/`):

    * `sort` — `updated_at` (default), `start`, `project`, `title`,
      `agent` or `model`
    * `dir` — `asc` or `desc`; defaults to the sort key's natural
      direction (newest first for dates, A→Z otherwise)
    * `project`, `agent` — uuids
    * `model` — a model id, matched against the card's effective model
    * `q` — part of a title, case-insensitive
    * `done` — how many Done cards to show: a positive number
      (default 10) or `all`
    * `scope` — `all` for the admin "Showing: All" toggle
  """

  alias Camelot.Board.Task

  @done_page 10
  @done_max Task.board_max_page()

  @sorts %{
    "updated_at" => :updated_at,
    "start" => :start,
    "project" => :project,
    "title" => :title,
    "agent" => :agent,
    "model" => :model
  }

  @dirs %{"asc" => :asc, "desc" => :desc}

  @type sort :: :updated_at | :start | :project | :title | :agent | :model
  @type dir :: :asc | :desc
  @type done_limit :: pos_integer() | :all

  @typedoc "One URL param: a list or a map when crafted as `?q[]=x`."
  @type param :: String.t() | [param()] | %{optional(String.t()) => param()} | nil

  @type t :: %__MODULE__{
          sort: sort(),
          dir: dir(),
          project_id: Ecto.UUID.t() | nil,
          agent_id: Ecto.UUID.t() | nil,
          model: String.t() | nil,
          query: String.t() | nil,
          done_limit: done_limit(),
          see_all?: boolean()
        }

  defstruct sort: :updated_at,
            dir: :desc,
            project_id: nil,
            agent_id: nil,
            model: nil,
            query: nil,
            done_limit: @done_page,
            see_all?: false

  @typedoc "Arguments of the `:board` read action."
  @type action_args :: %{
          sort: sort(),
          dir: dir(),
          project_id: Ecto.UUID.t() | nil,
          agent_id: Ecto.UUID.t() | nil,
          model: String.t() | nil,
          query: String.t() | nil,
          done?: boolean()
        }

  @doc "How many Done cards one page shows."
  @spec done_page() :: pos_integer()
  def done_page, do: @done_page

  @doc """
  Whether "Show more" can add a page: some Done cards are hidden and
  the next page stays within what the `:board` action serves. Past
  that, only "Show all" is offered.
  """
  @spec more_done?(t(), non_neg_integer()) :: boolean()
  def more_done?(%__MODULE__{done_limit: :all}, _total), do: false

  def more_done?(%__MODULE__{done_limit: limit}, total) do
    total > limit and limit < @done_max
  end

  @doc """
  Reads a view from URL params. Unknown or malformed values fall back
  to their default.
  """
  @spec from_params(%{optional(String.t()) => param()}) :: t()
  def from_params(params) do
    sort = parse_sort(params["sort"])

    %__MODULE__{
      sort: sort,
      dir: parse_dir(params["dir"], sort),
      project_id: parse_uuid(params["project"]),
      agent_id: parse_uuid(params["agent"]),
      model: parse_text(params["model"]),
      query: parse_text(params["q"]),
      done_limit: parse_done_limit(params["done"]),
      see_all?: params["scope"] == "all"
    }
  end

  @doc """
  The URL params for `view`, leaving out every default value.
  """
  @spec to_params(t()) :: %{optional(String.t()) => String.t()}
  def to_params(%__MODULE__{} = view) do
    [
      {"sort", sort_param(view.sort)},
      {"dir", dir_param(view.dir, view.sort)},
      {"project", view.project_id},
      {"agent", view.agent_id},
      {"model", view.model},
      {"q", view.query},
      {"done", done_param(view.done_limit)},
      {"scope", scope_param(view.see_all?)}
    ]
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new()
  end

  @doc """
  The values of the board toolbar form, one string per input.
  """
  @spec form_params(t()) :: %{String.t() => String.t()}
  def form_params(%__MODULE__{} = view) do
    %{
      "sort" => Atom.to_string(view.sort),
      "project" => view.project_id || "",
      "agent" => view.agent_id || "",
      "model" => view.model || "",
      "q" => view.query || ""
    }
  end

  @doc """
  Applies a change of the toolbar form.

  The form carries the sort key and the filters only, so the scope is
  kept. The direction is kept while the sort key stays the same, and
  reset to the new key's natural direction otherwise. Any change goes
  back to the first page of Done.
  """
  @spec update(t(), %{optional(String.t()) => param()}) :: t()
  def update(%__MODULE__{} = view, params) do
    changed = from_params(params)

    %{
      changed
      | dir: keep_dir(view, changed.sort),
        see_all?: view.see_all?
    }
  end

  @doc "Flips the sort direction."
  @spec toggle_dir(t()) :: t()
  def toggle_dir(%__MODULE__{dir: :asc} = view), do: %{view | dir: :desc}
  def toggle_dir(%__MODULE__{} = view), do: %{view | dir: :asc}

  @doc "Shows one more page of Done cards."
  @spec show_more_done(t()) :: t()
  def show_more_done(%__MODULE__{done_limit: :all} = view), do: view

  def show_more_done(%__MODULE__{done_limit: limit} = view) do
    %{view | done_limit: min(limit + @done_page, @done_max)}
  end

  @doc "Shows every Done card."
  @spec show_all_done(t()) :: t()
  def show_all_done(%__MODULE__{} = view), do: %{view | done_limit: :all}

  @doc "Goes back to the first page of Done cards."
  @spec show_less_done(t()) :: t()
  def show_less_done(%__MODULE__{} = view), do: %{view | done_limit: @done_page}

  @doc "The default view, keeping only the scope."
  @spec clear(t()) :: t()
  def clear(%__MODULE__{see_all?: see_all?}), do: %__MODULE__{see_all?: see_all?}

  @doc """
  Whether the sort and filters are the defaults. The scope and the
  Done page size are not part of it.
  """
  @spec default?(t()) :: boolean()
  def default?(%__MODULE__{} = view) do
    clear(view) == %{view | done_limit: @done_page}
  end

  @doc """
  The arguments of the `:board` read action: the active columns when
  `done?` is false, the Done column when it is true.
  """
  @spec to_action_args(t(), boolean()) :: action_args()
  def to_action_args(%__MODULE__{} = view, done?) do
    view
    |> Map.take([:sort, :dir, :project_id, :agent_id, :model, :query])
    |> Map.put(:done?, done?)
  end

  @spec parse_sort(param()) :: sort()
  defp parse_sort(value), do: Map.get(@sorts, value, :updated_at)

  @spec parse_dir(param(), sort()) :: dir()
  defp parse_dir(value, sort), do: Map.get(@dirs, value, natural_dir(sort))

  @spec natural_dir(sort()) :: dir()
  defp natural_dir(:updated_at), do: :desc
  defp natural_dir(:start), do: :desc
  defp natural_dir(_sort), do: :asc

  @spec keep_dir(t(), sort()) :: dir()
  defp keep_dir(%__MODULE__{sort: sort, dir: dir}, sort), do: dir
  defp keep_dir(_view, sort), do: natural_dir(sort)

  @spec parse_uuid(param()) :: Ecto.UUID.t() | nil
  defp parse_uuid(nil), do: nil

  defp parse_uuid(value) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> uuid
      :error -> nil
    end
  end

  @spec parse_text(param()) :: String.t() | nil
  defp parse_text(<<_::binary>> = value) do
    case String.trim(value) do
      "" -> nil
      text -> text
    end
  end

  # Absent, or a crafted `?q[]=x` that arrives as a list or a map.
  defp parse_text(_other), do: nil

  @spec parse_done_limit(param()) :: done_limit()
  defp parse_done_limit("all"), do: :all

  defp parse_done_limit(<<_::binary>> = value) do
    case Integer.parse(value) do
      {limit, ""} when limit > 0 -> min(limit, @done_max)
      _invalid -> @done_page
    end
  end

  defp parse_done_limit(_other), do: @done_page

  defp sort_param(:updated_at), do: nil
  defp sort_param(sort), do: Atom.to_string(sort)

  defp dir_param(dir, sort) do
    case natural_dir(sort) do
      ^dir -> nil
      _other -> Atom.to_string(dir)
    end
  end

  defp done_param(@done_page), do: nil
  defp done_param(limit), do: to_string(limit)

  defp scope_param(true), do: "all"
  defp scope_param(false), do: nil
end
