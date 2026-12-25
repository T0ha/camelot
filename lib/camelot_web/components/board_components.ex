defmodule CamelotWeb.BoardComponents do
  @moduledoc """
  Components for the kanban board: columns, task cards.
  """
  use Phoenix.Component

  import CamelotWeb.CoreComponents, only: [icon: 1]

  alias CamelotWeb.UsageScheduling
  alias Phoenix.LiveView.Rendered

  attr :stage, :atom, required: true
  attr :tasks, :list, required: true

  attr :total, :integer,
    default: nil,
    doc: "how many cards match in all; the header shows `shown / total` when more"

  slot :inner_block
  slot :footer, doc: "rendered under the cards, e.g. Done's paging buttons"

  @spec column(map()) :: Rendered.t()
  def column(assigns) do
    ~H"""
    <div
      id={"column-#{@stage}"}
      class="flex flex-col min-w-[220px] max-w-[280px] flex-1"
    >
      <div class="flex items-center gap-2 mb-3 px-2">
        <span class={[
          "badge badge-sm",
          stage_badge_class(@stage)
        ]}>
          {format_stage(@stage)}
        </span>
        <span id={"column-#{@stage}-count"} class="text-xs text-base-content/50">
          {count_label(length(@tasks), @total)}
        </span>
      </div>
      <div class="flex flex-col gap-2 min-h-[200px] p-2 bg-base-200 rounded-lg">
        {render_slot(@inner_block)}
        <div
          :if={@tasks == []}
          class="text-xs text-base-content/40 text-center py-8"
        >
          No tasks
        </div>
        {render_slot(@footer)}
      </div>
    </div>
    """
  end

  # A column cut short by paging shows how many cards it holds in all.
  @spec count_label(non_neg_integer(), non_neg_integer() | nil) :: String.t()
  defp count_label(shown, nil), do: to_string(shown)
  defp count_label(shown, total) when total > shown, do: "#{shown} / #{total}"
  defp count_label(shown, _total), do: to_string(shown)

  attr :task, :map, required: true
  attr :on_click, :any, default: nil
  attr :time_zone, :string, default: "Etc/UTC", doc: "zone the schedule badge is shown in"

  @spec task_card(map()) :: Rendered.t()
  def task_card(assigns) do
    assigns = assign(assigns, :schedule_badge, schedule_badge(assigns.task, assigns.time_zone))

    ~H"""
    <div
      class={[
        "card bg-base-100 shadow-sm cursor-pointer",
        "hover:shadow-md transition-shadow",
        @task.state == :error && "border border-error/40"
      ]}
      phx-click={@on_click}
    >
      <div class="card-body p-3">
        <h3 class="card-title text-sm">
          <span
            :if={@task.state}
            title={format_state(display_state(@task))}
          >
            {state_emoji(display_state(@task))}
          </span>
          <span class="task-title">{@task.title}</span>
          <span :if={recurring?(@task)} title="Recurring">
            <.icon name="hero-arrow-path-rounded-square" class="size-3 text-base-content/60" />
          </span>
        </h3>
        <p class="text-xs text-base-content/60 line-clamp-1">
          {@task.project.name}
        </p>
        <div class="flex items-center gap-2 mt-1">
          <span
            :if={@task.pr_url}
            class="badge badge-xs badge-outline"
          >
            <.icon name="hero-code-bracket" class="size-3" /> PR #{@task.pr_number}
          </span>
          <button
            :if={@task.state in [:error, :in_progress]}
            phx-click="restart_task"
            phx-value-id={@task.id}
            data-confirm="Restart this task?"
            class="btn btn-xs btn-warning ml-auto"
            title="Restart this task"
          >
            <.icon name="hero-arrow-path" class="size-3" />
          </button>
          <button
            :if={@task.state == :paused}
            phx-click="resume_now"
            phx-value-id={@task.id}
            class="btn btn-xs btn-warning ml-auto"
            title="Resume now"
          >
            <.icon name="hero-play" class="size-3" />
          </button>
        </div>
        <p
          :if={@task.state == :error && @task.last_error}
          class="mt-1 text-xs text-error whitespace-pre-line line-clamp-3"
          title={@task.last_error}
        >
          {@task.last_error}
        </p>
        <p :if={@schedule_badge} id={"task-#{@task.id}-schedule"} class="mt-1">
          <span class={["badge badge-xs h-auto py-0.5", elem(@schedule_badge, 1)]}>
            <.icon name="hero-clock" class="size-3" />
            {elem(@schedule_badge, 0)}
          </span>
        </p>
        <p
          :if={@task.state == :paused && @task.pause_reason}
          class="mt-1 text-xs text-warning whitespace-pre-line line-clamp-3"
          title={@task.pause_reason}
        >
          {@task.pause_reason}
        </p>
      </div>
    </div>
    """
  end

  attr :state, :atom, required: true

  @spec state_badge(map()) :: Rendered.t()
  def state_badge(assigns) do
    ~H"""
    <span
      class={["badge badge-xs", state_badge_class(@state)]}
      title={format_state(@state)}
    >
      {state_emoji(@state)}
    </span>
    """
  end

  # A plain map (as in the component tests) may carry no rule id.
  defp recurring?(%{recurrence_rule_id: id}), do: not is_nil(id)
  defp recurring?(_task), do: false

  # Only the board loads `:scheduled_wait`; elsewhere the card has no
  # badge rather than a crash.
  defp schedule_badge(%{scheduled_wait: %{} = wait} = task, zone) do
    case UsageScheduling.badge_text(wait, task, zone) do
      nil -> nil
      text -> {text, UsageScheduling.badge_class(wait)}
    end
  end

  defp schedule_badge(_task, _zone), do: nil

  # A task is flipped to :in_progress at dispatch, before its session
  # is granted a runner slot, so :in_progress alone would report a
  # task as running while it is still queued in the RunnerPool.
  defp display_state(%{state: :in_progress, waiting_for_slot?: true}) do
    :waiting_for_slot
  end

  defp display_state(%{state: :queued, blocked?: true}), do: :blocked
  defp display_state(%{state: state}), do: state

  defp format_stage(stage) do
    stage
    |> Atom.to_string()
    |> String.replace("_", " ")
    |> String.capitalize()
  end

  defp format_state(:waiting_for_slot), do: "Waiting for a runner slot"
  defp format_state(:blocked), do: "Blocked by an incomplete dependency"

  defp format_state(state) do
    state
    |> Atom.to_string()
    |> String.replace("_", " ")
    |> String.capitalize()
  end

  defp stage_badge_class(:draft), do: "badge-ghost"
  defp stage_badge_class(:todo), do: "badge-ghost"
  defp stage_badge_class(:planning), do: "badge-info"
  defp stage_badge_class(:executing), do: "badge-primary"
  defp stage_badge_class(:pr), do: "badge-secondary"
  defp stage_badge_class(:done), do: "badge-success"
  defp stage_badge_class(_stage), do: "badge-ghost"

  defp state_badge_class(:queued), do: "badge-ghost"
  defp state_badge_class(:waiting_for_slot), do: "badge-ghost"
  defp state_badge_class(:blocked), do: "badge-ghost"
  defp state_badge_class(:in_progress), do: "badge-primary"
  defp state_badge_class(:waiting_for_input), do: "badge-warning"
  defp state_badge_class(:error), do: "badge-error"
  defp state_badge_class(:paused), do: "badge-warning"
  defp state_badge_class(_state), do: "badge-ghost"

  defp state_emoji(:queued), do: "⏳"
  defp state_emoji(:waiting_for_slot), do: "⏳"
  defp state_emoji(:blocked), do: "⛔"
  defp state_emoji(:in_progress), do: "🔃"
  defp state_emoji(:waiting_for_input), do: "💬"
  defp state_emoji(:error), do: "⚠️"
  defp state_emoji(:paused), do: "⏸️"
  defp state_emoji(_state), do: "❓"
end
