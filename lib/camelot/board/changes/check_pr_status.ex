defmodule Camelot.Board.Changes.CheckPrStatus do
  @moduledoc """
  Ash change that checks GitHub PR status and transitions
  the task accordingly.

  Transitions:
  - merged → done (via complete), after the issue's merge summary
    (`Camelot.Board.Changes.PostMergeSummary`) for issue-imported tasks
  - closed → cancelled (via cancel), after a closed-without-merge note
  - merge conflict → queued for agent fix (via request_pr_changes)
  - failing CI checks → queued for agent fix (via request_pr_changes)
  - changes_requested → queued for agent fix (via request_pr_changes)
  - new comments after last commit → queued for agent fix
  - new accepted comments on the task's issue → queued for agent fix
  - approved → PR merged on GitHub, then done (via complete)

  "Comments" covers three GitHub surfaces: top-level issue comments,
  inline review comments on the diff (`pulls/{n}/comments`), and the
  body of a `COMMENTED` review — a reviewer who leaves inline notes or
  a plain "Comment" review (not "Request changes") is acted on too.

  The task's GitHub issue (`issue_number`, when it is not the PR
  itself) is read too, but only while the task is waiting for input, so
  nothing is marked seen while the agent is still running. A project
  member's comment, or a stranger's comment a project owner 👍'd, that
  is newer than `issue_comments_seen_at` requests changes like a new PR
  comment (`/approve` does nothing at this stage). Camelot's own bot
  comments and anything up to the plan comment are skipped; see
  `Camelot.Board.IssueComments`. An approval on the PR still wins, and a
  failed issue read is logged and treated as no issue feedback.

  Merge-conflict and CI-failure auto-fixes fire whenever the PR is in
  that state, regardless of who authored the latest commit. (A previous
  "suppress while a human pushed last" guard was removed: the agent's
  own commit identity varies by deployment — e.g. the GitHub App bot's
  `<login>@users.noreply.github.com` — and was misclassified as human,
  which wedged the auto-fix indefinitely. See git history to restore it
  with a robust identity check.)

  A `CHANGES_REQUESTED` verdict is subject to the same staleness guards
  as comments: only a reviewer's *current* verdict counts (GitHub keeps
  every review ever submitted, forever), and it must be newer than the
  last commit and unseen. Without those guards one undismissed review
  re-dispatched the agent every two minutes for eight hours.

  Comments and reviews authored by Camelot's own GitHub App bots
  (`bot_authored?/1`) are dropped before any of the above runs. The
  runner posts its own status-update PR comments through the App
  installation token; reading one back as "new feedback" on the next
  poll re-dispatched the agent every couple of minutes for hours with
  no reviewer ever involved (found 2026-09-26, task `8193f1e6`: 28
  consecutive re-dispatches, ~$144, zero commits).

  Those automatic re-dispatches are capped at a configurable number of
  consecutive attempts (see `max_auto_fix_attempts/0`, default 2), so a
  task the agent cannot fix stops looping and is left for human review.
  The cap can be raised, or set to `:infinity` to disable it entirely
  (never removed — the counter is still tracked). The counter resets on
  explicit human feedback (changes requested / new comments).
  """
  use Ash.Resource.Change

  alias Camelot.Board.Changes.PostMergeSummary
  alias Camelot.Board.IssueComments
  alias Camelot.Board.PrApproval
  alias Camelot.Board.Task
  alias Camelot.Board.TaskLink
  alias Camelot.Board.TaskMessage
  alias Camelot.Github.Client
  alias Camelot.Github.Resolver

  require Ash.Query
  require Logger

  # Default cap on consecutive automatic PR fix re-dispatches (merge
  # conflict / CI failure) before a task is left for human review.
  # Prevents an unfixable PR from re-queuing the agent every poll
  # forever. Overridable via `config :camelot, :pr_auto_fix,
  # max_attempts: <pos_integer | :infinity>`.
  @default_max_auto_fix_attempts 2

  @impl true
  @spec change(
          Ash.Changeset.t(),
          keyword(),
          Ash.Resource.Change.context()
        ) :: Ash.Changeset.t()
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn _changeset, task ->
      task = Ash.load!(task, [:project, creator: [:github_installations]], authorize?: false)
      check_and_transition(task)
      {:ok, task}
    end)
  end

  defp check_and_transition(task) do
    case pr_target(task) do
      :none ->
        Logger.warning("Task #{task.id}: no PR target to check")

      target ->
        check_pr(task, target)
    end
  end

  defp check_pr(task, {owner, repo, pr}) do
    opts = [installation_id: installation_id(task)]

    with {:ok, pr_data} <-
           Client.get_pull_request(owner, repo, pr, opts),
         {:ok, reviews} <-
           Client.list_pull_request_reviews(owner, repo, pr, opts),
         {:ok, comments} <-
           Client.list_pull_request_comments(owner, repo, pr, opts),
         {:ok, commits} <-
           Client.list_pull_request_commits(owner, repo, pr, opts),
         {:ok, check_runs} <-
           fetch_check_runs(owner, repo, pr_data, opts) do
      review_comments = fetch_review_comments(owner, repo, pr, opts)
      reviews = reject_bot_authored(reviews)
      comments = reject_bot_authored(comments)
      review_comments = reject_bot_authored(review_comments)
      feedback = merge_review_feedback(comments, review_comments, reviews)
      apply_pr_state(task, pr_data, reviews, feedback, commits, check_runs)
    else
      {:error, reason} ->
        Logger.warning(
          "Failed to check PR for task #{task.id}: " <>
            "#{inspect(reason)}"
        )
    end
  end

  @doc """
  Resolves the GitHub App installation id from the task
  creator's connected installation, if any.
  """
  @spec installation_id(Task.t()) :: integer() | nil
  def installation_id(%{creator: %{github_installations: installations}} = task) do
    Resolver.installation_id(installations, github_owner(task))
  end

  def installation_id(_task), do: nil

  defp github_owner(task) do
    case pr_target(task) do
      {owner, _repo, _pr} -> owner
      :none -> project_owner(task)
    end
  end

  defp project_owner(%{project: %{github_owner: owner}}), do: owner
  defp project_owner(_task), do: nil

  @doc """
  The `{owner, repo, number}` of the task's PR.

  Taken from `pr_url` when it parses, because a skill may open the PR
  in a repo other than the project's linked one. Falls back to the
  project's repo plus `pr_number` only when there is no usable
  `pr_url`. `:none` when neither source identifies a PR.
  """
  @spec pr_target(Task.t()) ::
          {String.t(), String.t(), integer()} | :none
  def pr_target(task) do
    case Resolver.parse_pr_url(task.pr_url) do
      {:ok, target} -> target
      :error -> project_pr_target(task)
    end
  end

  defp project_pr_target(%{pr_number: pr, project: %{github_owner: owner, github_repo: repo}})
       when not is_nil(pr) and not is_nil(owner) and not is_nil(repo) do
    {owner, repo, pr}
  end

  defp project_pr_target(_task), do: :none

  @doc """
  Whether the fetched PR is the one the task recorded. A task without a
  parseable `pr_url` has nothing to compare against and matches.
  """
  @spec same_pr?(Task.t(), map()) :: boolean()
  def same_pr?(task, pr) do
    with {:ok, expected} <- Resolver.parse_pr_url(task.pr_url),
         {:ok, actual} <- Resolver.parse_pr_url(pr["html_url"]) do
      normalize_target(expected) == normalize_target(actual)
    else
      _ -> not is_binary(pr["html_url"]) or not is_binary(task.pr_url)
    end
  end

  defp normalize_target({owner, repo, number}) do
    {String.downcase(owner), String.downcase(repo), number}
  end

  defp fetch_check_runs(owner, repo, pr_data, opts) do
    case get_in(pr_data, ["head", "sha"]) do
      nil ->
        {:ok, []}

      sha ->
        owner
        |> Client.list_check_runs(repo, sha, opts)
        |> best_effort_check_runs()
    end
  end

  @doc """
  Coerces a check-runs fetch into an always-`{:ok, runs}` result.

  CI status only *enriches* PR reconciliation (a failing run queues an
  auto-fix); it must never block it. A missing **Checks** permission on
  the App installation 403s the check-runs endpoint — degrade that to
  "no checks" so merge-conflict, review, and comment handling still run,
  mirroring `fetch_review_comments/4`. The trade-off is intentional: CI
  failures simply go undetected until the permission is granted.
  """
  @spec best_effort_check_runs({:ok, [map()]} | {:error, term()}) ::
          {:ok, [map()]}
  def best_effort_check_runs({:ok, runs}), do: {:ok, runs}

  def best_effort_check_runs({:error, reason}) do
    Logger.warning(
      "check-runs unavailable (#{inspect(reason)}); treating as " <>
        "no checks"
    )

    {:ok, []}
  end

  # Best-effort: inline review comments enrich detection but must never
  # block the core transition flow, so a failure degrades to no comments.
  defp fetch_review_comments(owner, repo, pr, opts) do
    case Client.list_pull_request_review_comments(owner, repo, pr, opts) do
      {:ok, review_comments} -> review_comments
      {:error, _reason} -> []
    end
  end

  # Camelot's own GitHub App bots. The runner posts its PR comments
  # through whichever App installation this deployment is configured
  # with (`Camelot.Github.AppConfig`), so its own status updates must
  # never be read back as reviewer feedback — see `bot_authored?/1`.
  @bot_logins ~w(camelotai-test[bot] camelot-ai-board[bot])

  @doc """
  True if a comment or review was authored by one of Camelot's own
  GitHub App bots (test or prod), never a human.

  Matches on the exact `[bot]`-suffixed login GitHub assigns a App's
  own account (e.g. `camelotai-test[bot]`), so it only ever excludes
  Camelot's own automated activity — a human reviewer who happens to
  share the PR author's account (the runner opens PRs under the same
  installation) is a distinct, non-bot login and is never dropped.
  """
  @spec bot_authored?(map()) :: boolean()
  def bot_authored?(%{"user" => %{"login" => login}}), do: login in @bot_logins
  def bot_authored?(_entry), do: false

  defp reject_bot_authored(entries), do: Enum.reject(entries, &bot_authored?/1)

  @doc """
  Merges the three reviewer-feedback surfaces into one comment list.

  GitHub splits reviewer feedback across top-level issue comments,
  inline review comments on the diff, and review bodies. Inline
  comments already carry `created_at`; a review body is normalised to
  `created_at` from its `submitted_at`. Empty review bodies are dropped
  — an inline-only review has an empty body, and its content lives in
  the review comments instead.
  """
  @spec merge_review_feedback([map()], [map()], [map()]) :: [map()]
  def merge_review_feedback(comments, review_comments, reviews) do
    comments ++ review_comments ++ review_body_comments(reviews)
  end

  defp review_body_comments(reviews) do
    reviews
    |> Enum.filter(&review_has_body?/1)
    |> Enum.map(fn review ->
      %{
        "created_at" => review["submitted_at"],
        "user" => review["user"],
        "body" => review["body"]
      }
    end)
  end

  defp review_has_body?(%{"body" => ""}), do: false
  defp review_has_body?(%{"body" => nil}), do: false
  defp review_has_body?(%{"body" => _body}), do: true
  defp review_has_body?(_review), do: false

  @doc false
  @spec apply_pr_state(Task.t(), map(), list(), list(), list(), list()) :: :ok
  def apply_pr_state(task, pr, reviews, comments, commits, check_runs) do
    if same_pr?(task, pr) do
      do_apply_pr_state(task, pr, reviews, comments, commits, check_runs)
    else
      Logger.warning(
        "Task #{task.id}: fetched PR #{inspect(pr["html_url"])} does not " <>
          "match recorded pr_url #{inspect(task.pr_url)}; ignoring"
      )
    end
  end

  defp do_apply_pr_state(task, pr, reviews, comments, commits, check_runs) do
    cond do
      pr["merged"] == true ->
        PostMergeSummary.post(task, :merged, pr, commits, reviews)
        transition(task, :complete)

      pr["state"] == "closed" ->
        PostMergeSummary.post(task, :closed, pr, commits, reviews)
        transition(task, :cancel)

      task.state == :waiting_for_input ->
        apply_waiting_for_input(task, %{
          pr: pr,
          reviews: reviews,
          comments: comments,
          commits: commits,
          check_runs: check_runs,
          issue_comments: task |> IssueComments.fetch() |> issue_feedback(task.id)
        })

      true ->
        :ok
    end

    propagate_to_dependents(task, pr)
  end

  @doc """
  Notifies every same-repo `:blocks` dependent of `task` that the
  blocker's branch moved, so it can rebase, or that the blocker merged,
  so it can retarget its PR onto the default branch.

  Reuses the existing `check_pr_status` poll (every 2 minutes, only for
  `stage == :pr` tasks) rather than adding a new cron: this already
  reads `pr["head"]["sha"]`, so there is no new GitHub call either.
  Cross-repo dependents are skipped — cross-repo links still gate
  dispatch and inject context (`PromptBuilder.related_context_block/1`),
  but there is no git branch to share across repositories.

  Per same-repo dependent:

    * not yet `:executing`/`:pr` — no branch exists yet, so only the
      synced sha is recorded (nothing to rebase).
    * already synced to this sha — no-op.
    * `:in_progress` — message only; a live agent must not be clobbered,
      the message lands in conversation history for its next run.
    * `:waiting_for_input`/`:error` — message, then `Ash.update(dep, %{},
      action: :reset)` to re-queue (`:reset` already validates
      `stage in @resumable_stages`, sets `state: :queued` and clears
      `last_error` — exactly what's needed here).
    * `:queued` — message only; the pending dispatch tick picks it up.

  Always fires (bypassing the synced-sha no-op) when `task`'s PR just
  merged, since retargeting is needed regardless of whether the
  dependent already saw this sha.
  """
  @spec propagate_to_dependents(Task.t(), map()) :: :ok
  def propagate_to_dependents(task, pr) do
    task
    |> dependent_links()
    |> Enum.each(&sync_dependent(&1, task, pr))

    :ok
  end

  defp dependent_links(task) do
    TaskLink
    |> Ash.Query.filter(link_type == :blocks and source_task_id == ^task.id)
    |> Ash.Query.load(target_task: [:project])
    |> Ash.read!(authorize?: false)
  end

  defp sync_dependent(link, blocker, pr) do
    dependent = link.target_task

    if Resolver.same_repo?(blocker.project, dependent.project) do
      sync_same_repo_dependent(link, blocker, dependent, pr)
    else
      :ok
    end
  end

  @dependent_gated_stages [:executing, :pr]

  defp sync_same_repo_dependent(link, blocker, dependent, pr) do
    head_sha = get_in(pr, ["head", "sha"])
    merged? = pr["merged"] == true

    cond do
      not merged? and head_sha == link.base_synced_sha ->
        :ok

      dependent.stage not in @dependent_gated_stages ->
        stamp_sync(link, head_sha)

      true ->
        notify_dependent(blocker, dependent, pr, merged?)
        stamp_sync(link, head_sha)
    end
  end

  # `:user` is the only inbound role `Camelot.Board.TaskMessage`
  # has, and the notice has to reach the agent's conversation the same
  # way a human reply does. So attribution is carried in the body
  # instead: every notice opens with the same marker, which keeps the
  # message greppable for filtering without a schema change and a
  # migration of the existing `@roles`.
  defp notify_dependent(blocker, dependent, pr, merged?) do
    Ash.create!(TaskMessage, %{
      role: :user,
      content: rebase_message(blocker, pr, merged?),
      task_id: dependent.id
    })

    maybe_requeue(dependent)
  end

  @notice_prefix "Automated dependency notice — "

  defp rebase_message(blocker, pr, true) do
    branch = merged_into_branch(pr)

    @notice_prefix <>
      "the task you depend on (`#{blocker.title}`) merged its pull " <>
      "request. Run `git fetch origin && git rebase origin/#{branch}` " <>
      "on your branch, retarget your pull request's base to " <>
      "`#{branch}`, and `git push --force-with-lease`. Resolve any " <>
      "conflicts in favour of the newer base."
  end

  defp rebase_message(blocker, _pr, false) do
    @notice_prefix <>
      "the task you depend on (`#{blocker.title}`) pushed new commits " <>
      "to its branch `camelot/task-#{blocker.id}`. Run `git fetch " <>
      "origin && git rebase origin/camelot/task-#{blocker.id}` on your " <>
      "branch and `git push --force-with-lease`. Resolve any conflicts " <>
      "in favour of the newer base."
  end

  # Where the dependent should land now that its base branch is gone.
  # Normally that is whatever the blocker merged into — a release
  # branch stays a release branch. The exception is a blocker that was
  # itself stacked: its base is another task branch that GitHub will
  # delete on merge, so the dependent is sent to the repository
  # default branch instead.
  defp merged_into_branch(pr) do
    base_branch(get_in(pr, ["base", "ref"]), get_in(pr, ["base", "repo", "default_branch"]))
  end

  defp base_branch("camelot/task-" <> _id, nil), do: "the default branch"
  defp base_branch("camelot/task-" <> _id, default_branch), do: default_branch
  defp base_branch(nil, nil), do: "the default branch"
  defp base_branch(nil, default_branch), do: default_branch
  defp base_branch(base_ref, _default_branch), do: base_ref

  defp maybe_requeue(%{state: state} = dependent) when state in [:waiting_for_input, :error] do
    case Ash.update(dependent, %{}, action: :reset) do
      {:ok, updated} ->
        broadcast(updated)
        Logger.info("Task #{dependent.id} → reset (dependency rebase)")

      {:error, error} ->
        Logger.warning(
          "Failed to reset dependent task #{dependent.id} after a " <>
            "dependency rebase notice: #{inspect(error)}"
        )
    end
  end

  defp maybe_requeue(_dependent), do: :ok

  defp stamp_sync(link, head_sha) do
    attrs = %{base_synced_sha: head_sha, base_synced_at: DateTime.utc_now()}

    case Ash.update(link, attrs, action: :sync_base) do
      {:ok, _link} ->
        :ok

      {:error, error} ->
        Logger.warning("Failed to sync task link #{link.id}: #{inspect(error)}")
    end
  end

  @typedoc """
  What one poll read for a task whose PR awaits review:

    * `pr`, `reviews`, `commits`, `check_runs` — the PR as GitHub
      reports it.
    * `comments` — the PR's reviewer feedback
      (`merge_review_feedback/3`), bot comments already dropped.
    * `issue_comments` — the task issue's PR-phase window, annotated
      with `"acted_at"` (`Camelot.Board.IssueComments.fetch/1`).
  """
  @type waiting_state :: %{
          pr: map(),
          reviews: [map()],
          comments: [map()],
          commits: [map()],
          check_runs: [map()],
          issue_comments: [map()]
        }

  @doc """
  Acts on one poll of a PR awaiting review: queues an auto-fix,
  requests changes, or merges an approved PR.

  An unseen, accepted comment on the task's issue requests changes just
  like a new PR comment, ranked after an approval. Whichever branch
  re-dispatches the agent also marks the issue comments it surfaced as
  seen; PR and issue feedback keep separate seen markers.
  """
  @spec apply_waiting_for_input(Task.t(), waiting_state()) :: :ok
  def apply_waiting_for_input(task, state) do
    auto_fixable? = merge_conflict?(state.pr) or ci_failing?(state.check_runs)
    maybe_log_auto_fix_cap(task, auto_fixable?)
    commit_date = last_commit_date(state.commits)
    seen_at = task.pr_comments_seen_at
    issue_comments = IssueComments.new_since(state.issue_comments, task.issue_comments_seen_at)
    feedback = %{comments: state.comments, reviews: state.reviews, issue_comments: issue_comments}

    cond do
      auto_fixable? and auto_fix_available?(task) ->
        request_changes(task, feedback, task.pr_auto_fix_attempts + 1)

      changes_requested?(state.reviews, commit_date, seen_at) ->
        request_changes(task, feedback, 0)

      approved?(state.reviews) ->
        merge_approved(task)

      new_comments?(state.comments, commit_date, seen_at) or issue_comments != [] ->
        request_changes(task, feedback, 0)

      true ->
        :ok
    end

    :ok
  end

  @doc """
  Coerces an issue-comments fetch into a list. Issue comments only add
  feedback, so a failed fetch is logged and treated as none: the PR
  checks still run and the issue seen marker is left alone.
  """
  @spec issue_feedback({:ok, [map()]} | {:error, term()}, Ash.UUID.t()) :: [map()]
  def issue_feedback({:ok, comments}, _task_id), do: comments

  def issue_feedback({:error, reason}, task_id) do
    Logger.warning("Failed to read issue comments for task #{task_id}: #{inspect(reason)}")

    []
  end

  @doc """
  Merges a PR a reviewer approved on GitHub, then completes the task.

  An approval alone used to complete the task and leave the PR open
  forever. A refused merge (branch protection, failing required checks,
  a conflict) is logged and leaves the task in `:pr` — the PR really is
  still open, and the board must not claim otherwise. The refusal is
  also broadcast to the task's channel, so an open task page shows why
  the approval did not land instead of silently staying in `:pr`.
  Always returns `:ok`: PR polling reconciles state and never fails the
  action.
  """
  @spec merge_approved(Task.t()) :: :ok
  def merge_approved(task) do
    case PrApproval.approve_and_merge(task) do
      {:ok, updated} ->
        broadcast(updated)
        Logger.info("Task #{task.id} → complete (PR merged)")

      {:error, reason} ->
        Logger.warning(
          "Failed to merge approved PR for task #{task.id}: " <>
            "#{inspect(reason)}"
        )

        broadcast_merge_failure(task, reason)
    end
  end

  @doc """
  The configured cap on consecutive automatic PR fix re-dispatches.

  Reads `config :camelot, :pr_auto_fix, max_attempts: …`, falling back to
  `#{@default_max_auto_fix_attempts}`. A positive integer caps the number
  of attempts; `:infinity` disables the cap (attempts are still tracked,
  the auto-fixer just never gives up).
  """
  @spec max_auto_fix_attempts() :: pos_integer() | :infinity
  def max_auto_fix_attempts do
    :camelot
    |> Application.get_env(:pr_auto_fix, [])
    |> Keyword.get(:max_attempts, @default_max_auto_fix_attempts)
  end

  @doc """
  Whether the task still has automatic PR fix attempts left.

  Merge-conflict and CI-failure auto-fixes re-dispatch the agent, capped
  at `max_auto_fix_attempts/0` consecutive attempts so a PR the agent
  cannot fix stops looping. The counter resets on explicit human
  feedback (changes requested / new comments).
  """
  @spec auto_fix_available?(Task.t()) :: boolean()
  def auto_fix_available?(%{pr_auto_fix_attempts: attempts}) do
    under_cap?(attempts, max_auto_fix_attempts())
  end

  def auto_fix_available?(_task), do: true

  @doc """
  Whether `attempts` is still below the given cap.

  `:infinity` is never exceeded, so the auto-fixer keeps retrying.
  """
  @spec under_cap?(integer(), pos_integer() | :infinity) :: boolean()
  def under_cap?(_attempts, :infinity), do: true
  def under_cap?(attempts, max) when is_integer(max), do: attempts < max

  defp maybe_log_auto_fix_cap(task, true), do: log_auto_fix_cap(task, auto_fix_available?(task))
  defp maybe_log_auto_fix_cap(_task, false), do: :ok

  defp log_auto_fix_cap(_task, true), do: :ok

  defp log_auto_fix_cap(task, false) do
    Logger.info(
      "Task #{task.id}: PR issue persists after " <>
        "#{max_auto_fix_attempts()} auto-fix attempts; " <>
        "leaving for human review"
    )
  end

  @doc """
  True if GitHub reports an unresolved merge conflict.

  `mergeable` is `nil` while GitHub is still computing the merge —
  must not trigger. `mergeable_state == "blocked"` is a branch
  protection gate, not a git conflict, so only `"dirty"` counts.
  """
  @spec merge_conflict?(map()) :: boolean()
  def merge_conflict?(pr) do
    pr["mergeable"] == false and pr["mergeable_state"] == "dirty"
  end

  @failing_conclusions ~w(failure timed_out action_required)

  @doc """
  True if any completed check run failed.

  Only failed conclusions that give the agent something actionable are
  considered. Cancelled runs are ignored: they are commonly superseded
  by a later push, and retrying the task cannot repair a cancelled run.
  `in_progress`/`queued` runs have no conclusion and do not trigger.
  """
  @spec ci_failing?([map()]) :: boolean()
  def ci_failing?(check_runs) do
    Enum.any?(check_runs, fn run ->
      run["status"] == "completed" and
        run["conclusion"] in @failing_conclusions
    end)
  end

  @review_states ~w(APPROVED CHANGES_REQUESTED DISMISSED)

  @doc """
  Reduces a PR's review list to each reviewer's current verdict.

  GitHub returns every review ever submitted, forever, so scanning the
  raw list reports a verdict the reviewer has already superseded. Only
  the latest state-bearing review per reviewer counts; `COMMENTED` and
  `PENDING` reviews carry no verdict and never supersede one.
  """
  @spec latest_reviews([map()]) :: [map()]
  def latest_reviews(reviews) do
    reviews
    |> Enum.filter(&(&1["state"] in @review_states))
    |> Enum.group_by(&reviewer_login/1)
    |> Enum.map(fn {_login, submitted} ->
      Enum.max_by(submitted, &review_date/1)
    end)
  end

  @doc """
  True if a reviewer's current verdict is an unaddressed
  `CHANGES_REQUESTED`.

  A review never expires, so a bare state check re-fires on every poll
  forever. The guards the comment path uses apply here too: the verdict
  must be newer than the last commit — pushing a fix addresses it — and
  unseen since the last dispatch.
  """
  @spec changes_requested?([map()], String.t() | nil, DateTime.t() | nil) ::
          boolean()
  def changes_requested?(reviews, last_commit_date, seen_at) do
    reviews
    |> latest_reviews()
    |> Enum.any?(fn review ->
      review["state"] == "CHANGES_REQUESTED" and
        unaddressed?(review_date(review), last_commit_date, seen_at)
    end)
  end

  @doc """
  True if a reviewer's current verdict is `APPROVED`.

  Checked against current verdicts, so a reviewer who requested changes
  and later approved completes the task instead of being read as still
  blocking it.
  """
  @spec approved?([map()]) :: boolean()
  def approved?(reviews) do
    reviews
    |> latest_reviews()
    |> Enum.any?(&(&1["state"] == "APPROVED"))
  end

  defp reviewer_login(%{"user" => %{"login" => login}}), do: login
  defp reviewer_login(_review), do: nil

  defp review_date(%{"submitted_at" => submitted_at}), do: submitted_at
  defp review_date(_review), do: nil

  @doc """
  True if any comment is newer than the last commit AND unseen.

  Does not filter by author itself — a human reviewer can share the
  PR's own account, so an author-based filter here would silently drop
  real feedback. Callers are expected to have already dropped Camelot's
  own bot comments with `bot_authored?/1` before reaching this point;
  without that upstream filter, the runner's own status-update comments
  read back as "new" feedback and re-trigger this on every poll forever.
  """
  @spec new_comments?([map()], String.t() | nil, DateTime.t() | nil) :: boolean()
  def new_comments?(comments, last_commit_date, seen_at) do
    Enum.any?(comments, fn comment ->
      unaddressed?(comment["created_at"], last_commit_date, seen_at)
    end)
  end

  # Feedback is worth acting on only when the agent has not already
  # answered it: newer than the last commit, and past the seen marker.
  defp unaddressed?(created, last_commit_date, seen_at) do
    newer_than_commit?(created, last_commit_date) and unseen?(created, seen_at)
  end

  defp newer_than_commit?(_created, nil), do: true
  defp newer_than_commit?(nil, _commit_date), do: false
  defp newer_than_commit?(created, commit_date), do: created > commit_date

  defp unseen?(_created, nil), do: true
  defp unseen?(nil, _seen_at), do: false
  defp unseen?(created, seen_at), do: created > DateTime.to_iso8601(seen_at)

  defp last_commit_date(commits) do
    case List.last(commits) do
      nil -> nil
      commit -> get_in(commit, ["commit", "committer", "date"])
    end
  end

  @doc """
  The marker to record as "feedback seen up to here".

  Spans both feedback surfaces — comments and review verdicts — so a
  body-less `CHANGES_REQUESTED` review is marked seen too. Marking only
  the latest comment would leave a newer review permanently unseen, and
  re-dispatch it on every poll.
  """
  @spec feedback_seen_at([map()], [map()]) :: DateTime.t()
  def feedback_seen_at(comments, reviews) do
    dates =
      Enum.map(comments, & &1["created_at"]) ++
        Enum.map(reviews, &review_date/1)

    dates
    |> Enum.reject(&is_nil/1)
    |> Enum.max(fn -> nil end)
    |> parse_seen_at()
  end

  defp parse_seen_at(nil), do: DateTime.utc_now()
  defp parse_seen_at(iso), do: parse_github_datetime(iso)

  defp request_changes(task, feedback, attempts) do
    attrs =
      put_issue_comments_seen(
        %{
          pr_comments_seen_at: feedback_seen_at(feedback.comments, feedback.reviews),
          pr_auto_fix_attempts: attempts
        },
        feedback.issue_comments
      )

    case Ash.update(task, attrs, action: :request_pr_changes) do
      {:ok, updated} ->
        broadcast(updated)
        Logger.info("Task #{task.id} → request_pr_changes")

      {:error, error} ->
        Logger.warning(
          "Failed transition request_pr_changes for " <>
            "task #{task.id}: #{inspect(error)}"
        )
    end
  end

  # Only issue comments this dispatch surfaces move the issue marker,
  # so an empty list (or a failed fetch) never skips any.
  defp put_issue_comments_seen(attrs, []), do: attrs

  defp put_issue_comments_seen(attrs, issue_comments) do
    Map.put(attrs, :issue_comments_seen_at, IssueComments.seen_marker(issue_comments))
  end

  defp parse_github_datetime(iso_string) do
    case DateTime.from_iso8601(iso_string) do
      {:ok, dt, _offset} -> dt
      _ -> DateTime.utc_now()
    end
  end

  defp transition(task, action) do
    case Ash.update(task, %{}, action: action) do
      {:ok, updated} ->
        broadcast(updated)
        Logger.info("Task #{task.id} → #{action}")

      {:error, error} ->
        Logger.warning(
          "Failed transition #{action} for " <>
            "task #{task.id}: #{inspect(error)}"
        )
    end
  end

  # The poller runs outside any LiveView, and a refused merge changes
  # no attribute, so there is nothing for `broadcast/1` to carry. Send
  # the reason itself; `CamelotWeb.TaskLive` turns it into a flash.
  defp broadcast_merge_failure(task, reason) do
    Phoenix.PubSub.broadcast(
      Camelot.PubSub,
      "task:#{task.id}",
      {:pr_merge_failed, task.id, PrApproval.error_message(reason)}
    )
  end

  defp broadcast(task) do
    Phoenix.PubSub.broadcast(
      Camelot.PubSub,
      "board",
      {:task_updated, task}
    )

    Phoenix.PubSub.broadcast(
      Camelot.PubSub,
      "task:#{task.id}",
      {:task_updated, task}
    )
  end
end
