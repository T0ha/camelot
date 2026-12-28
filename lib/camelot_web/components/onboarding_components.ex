defmodule CamelotWeb.OnboardingComponents do
  @moduledoc """
  The first-login setup guide: a one-shot welcome modal and
  the checklist strip that carries progress afterwards.

  This module owns everything presentational about the
  guide — step labels, hints, icons and the screen each step
  hands off to. `CamelotWeb.Onboarding` owns the facts.

  Both are plain function components: the events they emit
  are picked up by the hooks `CamelotWeb.OnboardingHook`
  attaches to the host LiveView.
  """
  use CamelotWeb, :html

  alias CamelotWeb.Layouts
  alias CamelotWeb.Onboarding
  alias CamelotWeb.Onboarding.AgentKeyForm
  alias CamelotWeb.Onboarding.Status
  alias Phoenix.HTML.Form

  @labels [
    github: "Connect the GitHub App",
    claude_token: "Add an agent key",
    project: "Create a project",
    task: "Create a task"
  ]

  @hints [
    github: """
    Lets Camelot read your repositories and push branches for you,
    without an SSH key or a pasted token.
    """,
    claude_token: """
    The key your agents use: a Claude, OpenAI or Kimi key. It's
    encrypted at rest and only ever shipped to the cluster as a secret.
    OpenCode's free models need no key at all.
    """,
    project: """
    Point Camelot at a GitHub repository. Name and repository are all
    you need — everything else has a sensible default.
    """,
    task: """
    Describe what you want done and drop the card on the board. Camelot
    takes it from there.
    """
  ]

  @ctas [
    github: "Connect GitHub",
    claude_token: "More options",
    project: "New project",
    task: "New task"
  ]

  @doc """
  Human label for a setup step.
  """
  @spec step_label(Status.step()) :: String.t()
  def step_label(step), do: Keyword.fetch!(@labels, step)

  @steps Keyword.keys(@labels)

  @doc """
  Screen a setup step hands off to.
  """
  @spec step_path(Status.step()) :: String.t()
  # The Connect button on /profile/github re-signs a short-lived
  # state token on render, so the strip links to the screen
  # rather than carrying a token of its own.
  def step_path(:github), do: ~p"/profile/github"
  def step_path(:claude_token), do: ~p"/profile/api-keys"
  def step_path(:project), do: ~p"/projects/new"
  def step_path(:task), do: ~p"/?onboarding=task"

  @doc """
  Resolves the wire form of a step name to its screen.

  `phx-value-step` comes back as a string the client controls,
  so anything that isn't one of the steps this module renders
  gets `:error` — never `String.to_atom/1`, and never a
  fallback destination the user didn't ask for.
  """
  @spec fetch_step_path(String.t()) :: {:ok, String.t()} | :error
  def fetch_step_path(step) do
    case Enum.find(@steps, &(to_string(&1) == step)) do
      nil -> :error
      found -> {:ok, step_path(found)}
    end
  end

  @doc """
  Greeting modal shown once, on the first authenticated page
  a brand new user lands on.

  Every exit path — the call to action, "I'll do this
  later", the close button and the backdrop — pushes
  `"onboarding_dismiss"`, so the dismissal is persisted
  server-side before anything navigates.
  """
  attr :onboarding, Status, required: true
  attr :show, :boolean, default: false

  attr :credential_form, Form,
    default: nil,
    doc: "the agent key form (`CamelotWeb.Onboarding.AgentKeyForm`)"

  def welcome_modal(assigns) do
    ~H"""
    <.modal
      id="onboarding-welcome-modal"
      show={@show}
      on_cancel={JS.push("onboarding_dismiss")}
    >
      <h3 class="text-lg font-bold">Welcome to Camelot 🏰</h3>

      <p class="mt-2 text-sm text-base-content/70">
        Camelot runs coding agents on your repositories and brings the
        work back as pull requests. Four short steps and your first
        task is on the board.
      </p>

      <ol class="steps steps-vertical my-4 w-full">
        <li
          :for={{step, done?} <- @onboarding.steps}
          id={"onboarding-modal-step-#{step}"}
          class={["step text-left", done? && "step-primary"]}
        >
          <div class="ml-2 py-1">
            <p class={["font-medium", done? && "text-base-content/50 line-through"]}>
              {step_label(step)}
            </p>
            <p class="text-xs text-base-content/60">{step_hint(step)}</p>
            <.agent_key_form
              :if={step == :claude_token and not done? and @credential_form != nil}
              form={@credential_form}
            />
          </div>
        </li>
      </ol>

      <div class="modal-action">
        <button class="btn btn-ghost btn-sm" phx-click="onboarding_dismiss">
          I'll do this later
        </button>
        <button
          :if={@onboarding.next}
          class={["btn btn-sm", step_cta_class(@onboarding.next)]}
          phx-click="onboarding_go"
          phx-value-step={@onboarding.next}
        >
          {step_cta(@onboarding.next)}
        </button>
      </div>
    </.modal>
    """
  end

  # The key step's own form, so a new user never has to leave the
  # guide for /profile/api-keys — the screen they used to reach and
  # abandon. Submitting is served by `CamelotWeb.OnboardingHook`.
  #
  # The value input never echoes what was typed back, even after a
  # rejected submit: a secret should not round-trip through the DOM.
  attr :form, Form, required: true

  defp agent_key_form(assigns) do
    assigns =
      assign(assigns, errors: AgentKeyForm.error_messages(assigns.form))

    ~H"""
    <.form
      for={@form}
      id="onboarding-credential-form"
      phx-submit="onboarding_credential_save"
      class="mt-2 space-y-1"
    >
      <div class="flex flex-wrap items-start gap-2">
        <.input
          type="select"
          id={@form[:kind].id}
          name={@form[:kind].name}
          value={@form[:kind].value}
          options={kind_options()}
          aria-label="Key type"
          class="select select-sm w-auto"
        />
        <.input
          type="password"
          id={@form[:value].id}
          name={@form[:value].name}
          value=""
          required
          autocomplete="off"
          placeholder="Paste your key"
          aria-label="Agent key"
          class="input input-sm flex-1"
        />
        <button type="submit" class="btn btn-primary btn-sm">Save key</button>
      </div>

      <ul
        :if={@errors != []}
        id="onboarding-credential-errors"
        role="alert"
        class="text-xs text-error"
      >
        <li :for={{field, message} <- @errors}>
          {error_field_label(field)} {message}
        </li>
      </ul>

      <p
        :for={kind <- AgentKeyForm.kind_values()}
        id={"onboarding-key-hint-#{kind}"}
        class="text-xs text-base-content/60"
      >
        {key_hint(kind)}
        <a
          href={key_docs_url(kind)}
          target="_blank"
          rel="noopener"
          class="link"
        >
          How to get one
        </a>
      </p>
    </.form>
    """
  end

  # Label, docs path and hint for every kind the step accepts,
  # keyed by the kind string the form posts. Built from
  # `Onboarding.agent_key_kinds/0` so the select and the hints
  # can never offer a kind the other side does not know.
  @key_kind_copy %{
    claude_api_key:
      {"Claude", "agents/claude-code",
       "Claude: a subscription token (run claude setup-token) or an " <>
         "Anthropic Console API key."},
    openai_api_key: {"OpenAI", "agents/codex", "OpenAI: an API key from the OpenAI platform, for Codex."},
    kimi_api_key:
      {"Kimi", "agents/kimi-code",
       "Kimi: a Kimi Code Console or Kimi Open Platform key — we " <>
         "detect which."}
  }

  @key_kinds Enum.map(Onboarding.agent_key_kinds(), fn kind ->
               case Map.fetch(@key_kind_copy, kind) do
                 {:ok, {label, docs, hint}} ->
                   {Atom.to_string(kind), {label, docs, hint}}

                 :error ->
                   raise CompileError,
                     description:
                       "#{inspect(__MODULE__)} has no label, docs " <>
                         "path or hint for agent key kind " <>
                         "#{inspect(kind)}; add it to @key_kind_copy"
               end
             end)

  @key_kind_map Map.new(@key_kinds)

  defp kind_options do
    Enum.map(@key_kinds, fn {kind, {label, _docs, _hint}} -> {label, kind} end)
  end

  defp key_hint(kind), do: kind |> key_kind() |> elem(2)

  defp key_docs_url(kind) do
    Layouts.docs_url() <> "/" <> (kind |> key_kind() |> elem(1))
  end

  defp key_kind(kind), do: Map.fetch!(@key_kind_map, kind)

  defp error_field_label(:kind), do: "Key type"
  defp error_field_label(:value), do: "Key"
  defp error_field_label(field), do: Phoenix.Naming.humanize(field)

  @doc """
  Compact progress strip kept in the app layout until every
  applicable step is done.
  """
  attr :onboarding, Status, required: true

  def setup_bar(assigns) do
    ~H"""
    <div
      id="onboarding-setup-bar"
      class="mx-auto mt-4 flex max-w-6xl flex-wrap items-center gap-2 rounded border border-base-300 bg-base-200 px-4 py-2 text-sm"
    >
      <span class="font-semibold">
        Setup {Status.done_count(@onboarding)} of {Status.total_count(@onboarding)}
      </span>

      <.step_badge :for={{step, done?} <- @onboarding.steps} step={step} done?={done?} />

      <button class="btn btn-ghost btn-xs ml-auto" phx-click="onboarding_open">
        Show guide
      </button>
    </div>
    """
  end

  # A finished step is shown as plain text, not a link: there
  # is nothing left to do there, and an inviting badge would
  # send the user back to a screen they're done with.
  attr :step, :atom, required: true
  attr :done?, :boolean, required: true

  defp step_badge(%{done?: true} = assigns) do
    ~H"""
    <span
      id={"onboarding-step-#{@step}-done"}
      class="badge badge-sm badge-success gap-1 opacity-60"
    >
      <.icon name={step_icon(true)} class="size-3" />
      <span class="line-through">{step_label(@step)}</span>
    </span>
    """
  end

  defp step_badge(assigns) do
    ~H"""
    <.link
      id={"onboarding-step-#{@step}-pending"}
      navigate={step_path(@step)}
      class="badge badge-sm badge-ghost gap-1"
    >
      <.icon name={step_icon(false)} class="size-3" />
      {step_label(@step)}
    </.link>
    """
  end

  @doc """
  Inline nudge for a screen that completes a step, rendered
  only while that step is still outstanding.
  """
  attr :onboarding, Status, default: nil
  attr :step, :atom, required: true
  slot :inner_block, required: true

  def step_hint_callout(assigns) do
    assigns = assign(assigns, pending?: pending?(assigns[:onboarding], assigns.step))

    ~H"""
    <div :if={@pending?} id={"onboarding-hint-#{@step}"} class="alert alert-info text-sm">
      <.icon name="hero-light-bulb" class="size-4" />
      <span>{render_slot(@inner_block)}</span>
    </div>
    """
  end

  defp pending?(%Status{} = status, step), do: Status.pending?(status, step)
  defp pending?(_absent, _step), do: false

  defp step_hint(step), do: Keyword.fetch!(@hints, step)

  defp step_cta(step), do: Keyword.fetch!(@ctas, step)

  # The key step is finished in the guide itself, so its hand-off to
  # /profile/api-keys is only the secondary way through.
  defp step_cta_class(:claude_token), do: "btn-ghost"
  defp step_cta_class(_step), do: "btn-primary"

  defp step_icon(true), do: "hero-check-circle"
  defp step_icon(false), do: "hero-arrow-right-circle"
end
