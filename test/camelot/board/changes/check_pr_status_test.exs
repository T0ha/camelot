defmodule Camelot.Board.Changes.CheckPrStatusTest do
  use Camelot.DataCase, async: true

  alias Camelot.Accounts.User
  alias Camelot.Board.Changes.CheckPrStatus
  alias Camelot.Board.IssueComments
  alias Camelot.Board.Task
  alias Camelot.Board.TaskLink
  alias Camelot.Github.Installation
  alias Camelot.Projects.Membership
  alias Camelot.Projects.Project

  @commit "2026-07-09T13:42:09Z"

  defp comment(created, login \\ "T0ha") do
    %{"created_at" => created, "user" => %{"login" => login}}
  end

  defp review(state, submitted_at, login \\ "T0ha") do
    %{
      "state" => state,
      "submitted_at" => submitted_at,
      "user" => %{"login" => login}
    }
  end

  describe "new_comments?/3" do
    test "a comment newer than the last commit and unseen triggers" do
      comments = [comment("2026-07-10T05:19:45Z")]

      assert CheckPrStatus.new_comments?(comments, @commit, nil)
    end

    test "reviewer sharing the PR author account still counts (no author filter)" do
      # Regression: runner opens the PR with the user's token, so the
      # reviewer's login equals the PR author's — must NOT be dropped.
      comments = [comment("2026-07-10T05:19:45Z", "T0ha")]

      assert CheckPrStatus.new_comments?(comments, @commit, nil)
    end

    test "a comment older than the last commit does not trigger" do
      comments = [comment("2026-07-09T10:00:00Z")]

      refute CheckPrStatus.new_comments?(comments, @commit, nil)
    end

    test "an already-seen comment does not trigger" do
      created = "2026-07-10T05:19:45Z"
      {:ok, seen_at, _} = DateTime.from_iso8601(created)

      refute CheckPrStatus.new_comments?([comment(created)], @commit, seen_at)
    end

    test "a comment after the seen marker triggers again" do
      {:ok, seen_at, _} = DateTime.from_iso8601("2026-07-10T05:19:45Z")
      comments = [comment("2026-07-10T06:00:00Z")]

      assert CheckPrStatus.new_comments?(comments, @commit, seen_at)
    end

    test "no commits treats any unseen comment as new" do
      assert CheckPrStatus.new_comments?([comment("2026-07-10T05:19:45Z")], nil, nil)
    end

    test "no comments is never new" do
      refute CheckPrStatus.new_comments?([], @commit, nil)
    end
  end

  describe "latest_reviews/1" do
    test "keeps only each reviewer's most recent verdict" do
      reviews = [
        review("CHANGES_REQUESTED", "2026-07-09T10:00:00Z"),
        review("APPROVED", "2026-07-10T05:19:45Z")
      ]

      assert [%{"state" => "APPROVED"}] = CheckPrStatus.latest_reviews(reviews)
    end

    test "keeps one verdict per reviewer" do
      reviews = [
        review("APPROVED", "2026-07-10T05:19:45Z", "T0ha"),
        review("CHANGES_REQUESTED", "2026-07-10T06:00:00Z", "someone")
      ]

      states =
        reviews
        |> CheckPrStatus.latest_reviews()
        |> Enum.map(& &1["state"])
        |> Enum.sort()

      assert states == ["APPROVED", "CHANGES_REQUESTED"]
    end

    test "stateless COMMENTED reviews never supersede a verdict" do
      reviews = [
        review("CHANGES_REQUESTED", "2026-07-10T05:19:45Z"),
        review("COMMENTED", "2026-07-10T06:00:00Z")
      ]

      assert [%{"state" => "CHANGES_REQUESTED"}] =
               CheckPrStatus.latest_reviews(reviews)
    end
  end

  describe "changes_requested?/3" do
    test "an unaddressed verdict newer than the last commit triggers" do
      reviews = [review("CHANGES_REQUESTED", "2026-07-10T05:19:45Z")]

      assert CheckPrStatus.changes_requested?(reviews, @commit, nil)
    end

    test "a verdict older than the last commit does not trigger" do
      # Regression: one undismissed review re-dispatched the agent every
      # two minutes for eight hours. Pushing a fix addresses the review.
      reviews = [review("CHANGES_REQUESTED", "2026-07-09T10:00:00Z")]

      refute CheckPrStatus.changes_requested?(reviews, @commit, nil)
    end

    test "an already-seen verdict does not trigger" do
      submitted = "2026-07-10T05:19:45Z"
      {:ok, seen_at, _} = DateTime.from_iso8601(submitted)
      reviews = [review("CHANGES_REQUESTED", submitted)]

      refute CheckPrStatus.changes_requested?(reviews, @commit, seen_at)
    end

    test "a verdict superseded by an approval does not trigger" do
      reviews = [
        review("CHANGES_REQUESTED", "2026-07-10T05:19:45Z"),
        review("APPROVED", "2026-07-10T06:00:00Z")
      ]

      refute CheckPrStatus.changes_requested?(reviews, @commit, nil)
    end

    test "a dismissed verdict does not trigger" do
      reviews = [
        review("CHANGES_REQUESTED", "2026-07-10T05:19:45Z"),
        review("DISMISSED", "2026-07-10T06:00:00Z")
      ]

      refute CheckPrStatus.changes_requested?(reviews, @commit, nil)
    end

    test "no reviews never triggers" do
      refute CheckPrStatus.changes_requested?([], @commit, nil)
    end
  end

  describe "approved?/1" do
    test "a current approval completes the task" do
      assert CheckPrStatus.approved?([review("APPROVED", "2026-07-10T05:19:45Z")])
    end

    test "an approval following requested changes still counts" do
      reviews = [
        review("CHANGES_REQUESTED", "2026-07-10T05:19:45Z"),
        review("APPROVED", "2026-07-10T06:00:00Z")
      ]

      assert CheckPrStatus.approved?(reviews)
    end

    test "an approval superseded by requested changes does not count" do
      reviews = [
        review("APPROVED", "2026-07-10T05:19:45Z"),
        review("CHANGES_REQUESTED", "2026-07-10T06:00:00Z")
      ]

      refute CheckPrStatus.approved?(reviews)
    end
  end

  describe "feedback_seen_at/2" do
    test "spans both comments and review verdicts" do
      comments = [comment("2026-07-10T05:19:45Z")]
      reviews = [review("CHANGES_REQUESTED", "2026-07-10T06:00:00Z")]

      seen_at = CheckPrStatus.feedback_seen_at(comments, reviews)

      # A body-less review leaves no comment; marking only the latest
      # comment would leave the review unseen and re-dispatch forever.
      refute CheckPrStatus.changes_requested?(reviews, @commit, seen_at)
    end

    test "takes the newest marker across both surfaces" do
      comments = [comment("2026-07-10T07:00:00Z")]
      reviews = [review("CHANGES_REQUESTED", "2026-07-10T06:00:00Z")]

      assert CheckPrStatus.feedback_seen_at(comments, reviews) ==
               ~U[2026-07-10 07:00:00Z]
    end

    test "no feedback at all falls back to now" do
      before = DateTime.utc_now()

      assert DateTime.compare(CheckPrStatus.feedback_seen_at([], []), before) in [
               :gt,
               :eq
             ]
    end
  end

  describe "merge_conflict?/1" do
    test "mergeable false and state dirty is a conflict" do
      pr = %{"mergeable" => false, "mergeable_state" => "dirty"}

      assert CheckPrStatus.merge_conflict?(pr)
    end

    test "mergeable nil (still computing) is not a conflict" do
      pr = %{"mergeable" => nil, "mergeable_state" => "unknown"}

      refute CheckPrStatus.merge_conflict?(pr)
    end

    test "mergeable true is not a conflict" do
      pr = %{"mergeable" => true, "mergeable_state" => "clean"}

      refute CheckPrStatus.merge_conflict?(pr)
    end

    test "mergeable false but state blocked (branch protection) is not a conflict" do
      pr = %{"mergeable" => false, "mergeable_state" => "blocked"}

      refute CheckPrStatus.merge_conflict?(pr)
    end

    test "mergeable false but state behind is not a conflict" do
      pr = %{"mergeable" => false, "mergeable_state" => "behind"}

      refute CheckPrStatus.merge_conflict?(pr)
    end

    test "empty map is not a conflict" do
      refute CheckPrStatus.merge_conflict?(%{})
    end

    test "mergeable false with nil state is not a conflict" do
      pr = %{"mergeable" => false, "mergeable_state" => nil}

      refute CheckPrStatus.merge_conflict?(pr)
    end
  end

  describe "ci_failing?/1" do
    defp check_run(status, conclusion) do
      %{"status" => status, "conclusion" => conclusion}
    end

    test "no check runs is not failing" do
      refute CheckPrStatus.ci_failing?([])
    end

    test "single completed success is not failing" do
      refute CheckPrStatus.ci_failing?([check_run("completed", "success")])
    end

    test "single completed failure is failing" do
      assert CheckPrStatus.ci_failing?([check_run("completed", "failure")])
    end

    test "in_progress run with nil conclusion is not failing" do
      refute CheckPrStatus.ci_failing?([check_run("in_progress", nil)])
    end

    test "queued run with nil conclusion is not failing" do
      refute CheckPrStatus.ci_failing?([check_run("queued", nil)])
    end

    test "mix of success and failure is failing" do
      runs = [check_run("completed", "success"), check_run("completed", "failure")]

      assert CheckPrStatus.ci_failing?(runs)
    end

    test "completed neutral is not failing" do
      refute CheckPrStatus.ci_failing?([check_run("completed", "neutral")])
    end

    test "completed skipped is not failing" do
      refute CheckPrStatus.ci_failing?([check_run("completed", "skipped")])
    end

    test "completed cancelled is not failing" do
      refute CheckPrStatus.ci_failing?([check_run("completed", "cancelled")])
    end

    test "completed timed_out is failing" do
      assert CheckPrStatus.ci_failing?([check_run("completed", "timed_out")])
    end

    test "completed action_required is failing" do
      assert CheckPrStatus.ci_failing?([check_run("completed", "action_required")])
    end

    test "completed stale is not failing" do
      refute CheckPrStatus.ci_failing?([check_run("completed", "stale")])
    end
  end

  describe "merge_review_feedback/3" do
    test "folds inline review comments into the comment set" do
      review_comment = %{
        "created_at" => "2026-07-10T05:19:45Z",
        "user" => %{"login" => "T0ha"},
        "body" => "is_list is not needed here.",
        "path" => "lib/foo.ex",
        "line" => 12
      }

      assert [%{"body" => "is_list is not needed here."}] =
               CheckPrStatus.merge_review_feedback([], [review_comment], [])
    end

    test "folds a COMMENTED review body into the comment set" do
      review = %{
        "state" => "COMMENTED",
        "submitted_at" => "2026-07-10T05:19:45Z",
        "user" => %{"login" => "T0ha"},
        "body" => "Please tidy this up."
      }

      assert [%{"created_at" => "2026-07-10T05:19:45Z", "body" => "Please tidy this up."}] =
               CheckPrStatus.merge_review_feedback([], [], [review])
    end

    test "drops empty-body reviews (inline-only reviews carry no body)" do
      review = %{
        "state" => "COMMENTED",
        "submitted_at" => "2026-07-10T05:19:45Z",
        "user" => %{"login" => "T0ha"},
        "body" => ""
      }

      assert CheckPrStatus.merge_review_feedback([], [], [review]) == []
    end

    test "keeps existing issue comments alongside review feedback" do
      issue = comment("2026-07-10T05:00:00Z")
      review_comment = %{"created_at" => "2026-07-10T05:19:45Z", "user" => %{}, "body" => "x"}

      merged = CheckPrStatus.merge_review_feedback([issue], [review_comment], [])

      assert length(merged) == 2
    end

    test "an inline review comment newer than the last commit triggers detection" do
      review_comment = %{"created_at" => "2026-07-10T05:19:45Z", "user" => %{}, "body" => "x"}
      merged = CheckPrStatus.merge_review_feedback([], [review_comment], [])

      assert CheckPrStatus.new_comments?(merged, @commit, nil)
    end
  end

  describe "bot_authored?/1" do
    test "the test-environment App bot is a bot" do
      assert CheckPrStatus.bot_authored?(comment("2026-07-10T05:19:45Z", "camelotai-test[bot]"))
    end

    test "the prod App bot is a bot" do
      assert CheckPrStatus.bot_authored?(comment("2026-07-10T05:19:45Z", "camelot-ai-board[bot]"))
    end

    test "a human reviewer sharing the PR author's account is not a bot" do
      # Regression: the runner opens PRs under the same installation as
      # the human reviewer, so login alone must not exclude a human.
      refute CheckPrStatus.bot_authored?(comment("2026-07-10T05:19:45Z", "T0ha"))
    end

    test "a review authored by the bot is a bot" do
      assert CheckPrStatus.bot_authored?(review("COMMENTED", "2026-07-10T05:19:45Z", "camelotai-test[bot]"))
    end

    test "an entry with no user is not a bot" do
      refute CheckPrStatus.bot_authored?(%{"created_at" => "2026-07-10T05:19:45Z"})
    end
  end

  describe "auto_fix_available?/1" do
    test "allows fixes below the default cap of 2" do
      assert CheckPrStatus.auto_fix_available?(%Task{pr_auto_fix_attempts: 0})
      assert CheckPrStatus.auto_fix_available?(%Task{pr_auto_fix_attempts: 1})
    end

    test "stops once the default cap of 2 is reached" do
      refute CheckPrStatus.auto_fix_available?(%Task{pr_auto_fix_attempts: 2})
      refute CheckPrStatus.auto_fix_available?(%Task{pr_auto_fix_attempts: 3})
    end
  end

  describe "under_cap?/2" do
    test "an integer cap stops at the configured number of attempts" do
      assert CheckPrStatus.under_cap?(0, 3)
      assert CheckPrStatus.under_cap?(2, 3)
      refute CheckPrStatus.under_cap?(3, 3)
      refute CheckPrStatus.under_cap?(4, 3)
    end

    test ":infinity never gives up, no matter how many attempts" do
      assert CheckPrStatus.under_cap?(0, :infinity)
      assert CheckPrStatus.under_cap?(99, :infinity)
    end
  end

  describe "max_auto_fix_attempts/0" do
    test "defaults to 2 when unconfigured" do
      assert CheckPrStatus.max_auto_fix_attempts() == 2
    end
  end

  describe "best_effort_check_runs/1" do
    test "passes a successful fetch through unchanged" do
      runs = [%{"status" => "completed", "conclusion" => "success"}]

      assert CheckPrStatus.best_effort_check_runs({:ok, runs}) == {:ok, runs}
    end

    test "degrades an error to no checks so the poll never aborts" do
      # Regression: a missing Checks permission 403s the check-runs
      # endpoint; that must not take down the whole PR reconciliation.
      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert CheckPrStatus.best_effort_check_runs({:error, {:http_error, 403, %{"message" => "no"}}}) == {:ok, []}
        end)

      assert log =~ "check-runs unavailable"
    end
  end

  describe "installation_id/1" do
    test "resolves the task creator's connected installation id" do
      task = %Task{creator: %User{github_installations: [%Installation{installation_id: 42, account_login: "acme-org"}]}}
      assert CheckPrStatus.installation_id(task) == 42
    end

    test "is nil when the creator has no connected installation" do
      task = %Task{creator: %User{github_installations: []}}
      assert is_nil(CheckPrStatus.installation_id(task))
    end

    test "resolves the installation matching the task's project github_owner when the creator has several" do
      task = %Task{
        project: %Project{github_owner: "other-org"},
        creator: %User{
          github_installations: [
            %Installation{installation_id: 1, account_login: "acme-org"},
            %Installation{installation_id: 2, account_login: "other-org"}
          ]
        }
      }

      assert CheckPrStatus.installation_id(task) == 2
    end
  end

  describe "propagate_to_dependents/2" do
    setup do
      {:ok, project} =
        Ash.create(Project, %{
          name: "propagate-proj-#{System.unique_integer()}",
          path: "/tmp/propagate-proj-#{System.unique_integer()}",
          github_owner: "acme",
          github_repo: "core"
        })

      {:ok, other_project} =
        Ash.create(Project, %{
          name: "propagate-other-#{System.unique_integer()}",
          path: "/tmp/propagate-other-#{System.unique_integer()}",
          github_owner: "acme",
          github_repo: "other"
        })

      {:ok, hashed} = AshAuthentication.BcryptProvider.hash("Hello world!123")

      user =
        Ash.Seed.seed!(User, %{
          email: "propagate-#{System.unique_integer()}@example.com",
          hashed_password: hashed
        })

      %{project: project, other_project: other_project, user: user}
    end

    defp create_task(project, ctx, attrs \\ %{}) do
      defaults = %{
        title: "task-#{System.unique_integer([:positive])}",
        project_id: project.id,
        creator_id: ctx.user.id,
        agent_id: agent!("claude_code").id
      }

      {:ok, task} = Ash.create(Task, Map.merge(defaults, attrs))
      Ash.load!(task, :project)
    end

    defp link!(blocker, dependent) do
      {:ok, link} =
        Ash.create(TaskLink, %{
          source_task_id: blocker.id,
          target_task_id: dependent.id,
          link_type: :blocks
        })

      link
    end

    defp pr(sha, opts \\ []) do
      %{
        "head" => %{"sha" => sha},
        "base" => %{
          "ref" => Keyword.get(opts, :base_ref, "main"),
          "repo" => %{"default_branch" => "main"}
        },
        "merged" => Keyword.get(opts, :merged, false)
      }
    end

    defp messages(task) do
      task |> Ash.load!(:messages) |> Map.fetch!(:messages)
    end

    test "a dependent not yet branched only records the synced sha", ctx do
      blocker = create_task(ctx.project, ctx)
      dependent = create_task(ctx.project, ctx)
      link = link!(blocker, dependent)

      CheckPrStatus.propagate_to_dependents(blocker, pr("sha1"))

      assert messages(dependent) == []
      assert Ash.get!(TaskLink, link.id).base_synced_sha == "sha1"
    end

    test "an unchanged sha is a no-op", ctx do
      blocker = create_task(ctx.project, ctx)
      dependent = ctx.project |> create_task(ctx) |> Ash.Seed.update!(%{stage: :executing})
      link = link!(blocker, dependent)
      Ash.update!(link, %{base_synced_sha: "sha1", base_synced_at: DateTime.utc_now()}, action: :sync_base)

      CheckPrStatus.propagate_to_dependents(blocker, pr("sha1"))

      assert messages(dependent) == []
    end

    test "a moved sha posts a rebase message and re-queues a :waiting_for_input dependent", ctx do
      blocker = create_task(ctx.project, ctx)

      dependent =
        ctx.project
        |> create_task(ctx)
        |> Ash.Seed.update!(%{stage: :executing, state: :waiting_for_input})

      link = link!(blocker, dependent)
      Ash.update!(link, %{base_synced_sha: "old-sha", base_synced_at: DateTime.utc_now()}, action: :sync_base)

      CheckPrStatus.propagate_to_dependents(blocker, pr("new-sha"))

      [message] = messages(dependent)
      assert message.role == :user
      assert message.content =~ "camelot/task-#{blocker.id}"
      assert message.content =~ "rebase"

      reloaded = Ash.get!(Task, dependent.id)
      assert reloaded.state == :queued
      assert Ash.get!(TaskLink, link.id).base_synced_sha == "new-sha"
    end

    test "re-queues an :error dependent the same way", ctx do
      blocker = create_task(ctx.project, ctx)
      dependent = ctx.project |> create_task(ctx) |> Ash.Seed.update!(%{stage: :pr, state: :error})
      link!(blocker, dependent)

      CheckPrStatus.propagate_to_dependents(blocker, pr("new-sha"))

      assert Ash.get!(Task, dependent.id).state == :queued
      assert [_message] = messages(dependent)
    end

    test "an :in_progress dependent is messaged but not reset", ctx do
      blocker = create_task(ctx.project, ctx)
      dependent = ctx.project |> create_task(ctx) |> Ash.Seed.update!(%{stage: :executing, state: :in_progress})
      link!(blocker, dependent)

      CheckPrStatus.propagate_to_dependents(blocker, pr("new-sha"))

      assert Ash.get!(Task, dependent.id).state == :in_progress
      assert [_message] = messages(dependent)
    end

    test "a :queued dependent is messaged and left queued", ctx do
      blocker = create_task(ctx.project, ctx)
      dependent = ctx.project |> create_task(ctx) |> Ash.Seed.update!(%{stage: :executing, state: :queued})
      link!(blocker, dependent)

      CheckPrStatus.propagate_to_dependents(blocker, pr("new-sha"))

      assert Ash.get!(Task, dependent.id).state == :queued
      assert [_message] = messages(dependent)
    end

    test "a merged blocker messages dependents to retarget, bypassing the synced-sha no-op", ctx do
      blocker = create_task(ctx.project, ctx)
      dependent = ctx.project |> create_task(ctx) |> Ash.Seed.update!(%{stage: :pr, state: :waiting_for_input})
      link = link!(blocker, dependent)
      Ash.update!(link, %{base_synced_sha: "sha1", base_synced_at: DateTime.utc_now()}, action: :sync_base)

      CheckPrStatus.propagate_to_dependents(blocker, pr("sha1", merged: true))

      [message] = messages(dependent)
      assert message.content =~ "merged"
      assert message.content =~ "main"
      assert Ash.get!(Task, dependent.id).state == :queued
    end

    test "a merged blocker that was itself stacked retargets to the default branch", ctx do
      blocker = create_task(ctx.project, ctx)
      dependent = ctx.project |> create_task(ctx) |> Ash.Seed.update!(%{stage: :pr, state: :queued})
      link!(blocker, dependent)

      CheckPrStatus.propagate_to_dependents(
        blocker,
        pr("sha1", merged: true, base_ref: "camelot/task-#{Ash.UUID.generate()}")
      )

      [message] = messages(dependent)
      assert message.content =~ "origin/main"
      refute message.content =~ "camelot/task-"
    end

    test "a merged blocker keeps a non-default merge base", ctx do
      blocker = create_task(ctx.project, ctx)
      dependent = ctx.project |> create_task(ctx) |> Ash.Seed.update!(%{stage: :pr, state: :queued})
      link!(blocker, dependent)

      CheckPrStatus.propagate_to_dependents(blocker, pr("sha1", merged: true, base_ref: "release/2.0"))

      [message] = messages(dependent)
      assert message.content =~ "origin/release/2.0"
    end

    test "a cross-repo dependent is skipped entirely", ctx do
      blocker = create_task(ctx.project, ctx)
      dependent = ctx.other_project |> create_task(ctx) |> Ash.Seed.update!(%{stage: :executing})
      link = link!(blocker, dependent)

      CheckPrStatus.propagate_to_dependents(blocker, pr("new-sha"))

      assert messages(dependent) == []
      assert Ash.get!(TaskLink, link.id).base_synced_sha == nil
    end
  end

  describe "apply_waiting_for_input/2 — issue comments" do
    @member_gh 2002
    @stranger_gh 2003
    @owner_gh 2001

    setup do
      owner = user!(%{github_user_id: "#{@owner_gh}"})
      member = user!(%{github_user_id: "#{@member_gh}"})

      project =
        Ash.create!(
          Project,
          %{
            name: "pr-issue-#{System.unique_integer([:positive])}",
            path: "/tmp/pr-issue",
            github_owner: "acme",
            github_repo: "landing"
          },
          actor: owner
        )

      Ash.Seed.seed!(Membership, %{
        project_id: project.id,
        user_id: member.id,
        role: :member
      })

      task =
        Ash.Seed.seed!(Task, %{
          title: "GH#1: Branding",
          project_id: project.id,
          creator_id: owner.id,
          agent_id: agent!("claude_code").id,
          stage: :pr,
          state: :waiting_for_input,
          issue_number: 1,
          pr_number: 2,
          plan_comment_id: 500,
          inserted_at: ~U[2026-09-30 00:00:00.000000Z]
        })

      %{task: task}
    end

    defp issue_comment(id, author, created \\ "2026-10-01T10:00:00Z") do
      %{
        "id" => id,
        "body" => "Branding is wrong",
        "user" => %{"id" => author, "login" => "user-#{author}"},
        "created_at" => created,
        "updated_at" => created
      }
    end

    defp waiting(attrs) do
      Map.merge(
        %{
          pr: %{"mergeable" => true, "mergeable_state" => "clean"},
          reviews: [],
          comments: [],
          commits: [],
          check_runs: [],
          issue_comments: []
        },
        attrs
      )
    end

    defp annotate(task, comments, reactions \\ %{}) do
      IssueComments.annotate(task, comments, reactions)
    end

    test "a member's issue comment requests changes and is marked seen", %{task: task} do
      issue = annotate(task, [issue_comment(501, @member_gh)])

      CheckPrStatus.apply_waiting_for_input(task, waiting(%{issue_comments: issue}))

      reloaded = Ash.get!(Task, task.id)
      assert reloaded.state == :queued
      assert reloaded.issue_comments_seen_at == ~U[2026-10-01 10:00:00.000000Z]
      assert reloaded.pr_auto_fix_attempts == 0
    end

    test "a stranger's issue comment is ignored", %{task: task} do
      issue = annotate(task, [issue_comment(501, @stranger_gh)])

      CheckPrStatus.apply_waiting_for_input(task, waiting(%{issue_comments: issue}))

      assert Ash.get!(Task, task.id).state == :waiting_for_input
    end

    test "an owner's 👍 lets a stranger's issue comment through", %{task: task} do
      thumbs = %{"content" => "+1", "user" => %{"id" => @owner_gh}, "created_at" => "2026-10-01T11:00:00Z"}
      issue = annotate(task, [issue_comment(501, @stranger_gh)], %{501 => [thumbs]})

      CheckPrStatus.apply_waiting_for_input(task, waiting(%{issue_comments: issue}))

      reloaded = Ash.get!(Task, task.id)
      assert reloaded.state == :queued
      assert reloaded.issue_comments_seen_at == ~U[2026-10-01 11:00:00.000000Z]
    end

    test "an already-seen issue comment does not re-dispatch", %{task: task} do
      task = Ash.Seed.update!(task, %{issue_comments_seen_at: ~U[2026-10-01 10:00:00.000000Z]})
      issue = annotate(task, [issue_comment(501, @member_gh)])

      CheckPrStatus.apply_waiting_for_input(task, waiting(%{issue_comments: issue}))

      assert Ash.get!(Task, task.id).state == :waiting_for_input
    end

    test "a PR comment alone leaves the issue marker untouched", %{task: task} do
      seen = ~U[2026-09-30 12:00:00.000000Z]
      task = Ash.Seed.update!(task, %{issue_comments_seen_at: seen})

      CheckPrStatus.apply_waiting_for_input(
        task,
        waiting(%{comments: [comment("2026-10-01T10:00:00Z")]})
      )

      reloaded = Ash.get!(Task, task.id)
      assert reloaded.state == :queued
      assert reloaded.issue_comments_seen_at == seen
    end

    test "a merge-conflict auto-fix also marks surfaced issue comments seen", %{task: task} do
      issue = annotate(task, [issue_comment(501, @member_gh)])
      pr = %{"mergeable" => false, "mergeable_state" => "dirty"}

      CheckPrStatus.apply_waiting_for_input(task, waiting(%{pr: pr, issue_comments: issue}))

      reloaded = Ash.get!(Task, task.id)
      assert reloaded.state == :queued
      assert reloaded.pr_auto_fix_attempts == 1
      assert reloaded.issue_comments_seen_at == ~U[2026-10-01 10:00:00.000000Z]
    end

    test "nothing new leaves the task waiting", %{task: task} do
      CheckPrStatus.apply_waiting_for_input(task, waiting(%{}))

      assert Ash.get!(Task, task.id).state == :waiting_for_input
    end
  end

  describe "issue_feedback/2" do
    test "passes fetched comments through" do
      assert CheckPrStatus.issue_feedback({:ok, [%{"id" => 1}]}, "t") == [%{"id" => 1}]
    end

    test "degrades a failed fetch to no issue feedback" do
      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert CheckPrStatus.issue_feedback({:error, :boom}, "t") == []
        end)

      assert log =~ "Failed to read issue comments"
    end
  end

  describe "pr_target/1 and same_pr?/2" do
    @project %Project{github_owner: "acme-org", github_repo: "widgets"}

    test "prefers the repo in pr_url over the project's" do
      task = %Task{
        project: @project,
        pr_number: 6,
        pr_url: "https://github.com/T0ha/t0ha.github.io/pull/6"
      }

      assert {"T0ha", "t0ha.github.io", 6} = CheckPrStatus.pr_target(task)
    end

    test "falls back to the project's repo and pr_number without a pr_url" do
      task = %Task{project: @project, pr_number: 11, pr_url: nil}
      assert {"acme-org", "widgets", 11} = CheckPrStatus.pr_target(task)

      task = %Task{project: @project, pr_number: 11, pr_url: "garbage"}
      assert {"acme-org", "widgets", 11} = CheckPrStatus.pr_target(task)
    end

    test "is :none when nothing identifies a PR" do
      assert :none = CheckPrStatus.pr_target(%Task{project: %Project{}, pr_number: nil})
    end

    test "installation is resolved against the pr_url owner" do
      task = %Task{
        project: @project,
        pr_url: "https://github.com/other-org/x/pull/1",
        creator: %User{
          github_installations: [
            %Installation{installation_id: 1, account_login: "acme-org"},
            %Installation{installation_id: 2, account_login: "other-org"}
          ]
        }
      }

      assert CheckPrStatus.installation_id(task) == 2
    end

    test "same_pr?/2 compares normalized urls" do
      task = %Task{pr_url: "https://github.com/Acme/Widgets/pull/6/"}

      assert CheckPrStatus.same_pr?(task, %{"html_url" => "https://github.com/acme/widgets/pull/6"})
      refute CheckPrStatus.same_pr?(task, %{"html_url" => "https://github.com/acme/widgets/pull/7"})
      refute CheckPrStatus.same_pr?(task, %{"html_url" => "https://github.com/acme/other/pull/6"})
    end

    test "same_pr?/2 matches when the task has no pr_url" do
      assert CheckPrStatus.same_pr?(%Task{pr_url: nil}, %{"html_url" => "https://github.com/a/b/pull/1"})
    end
  end

  describe "apply_pr_state/6" do
    setup do
      user = user!()

      {:ok, project} =
        Ash.create(
          Project,
          %{
            name: "apply-#{System.unique_integer([:positive])}",
            path: "/tmp/apply",
            github_owner: "acme-org",
            github_repo: "widgets"
          },
          actor: user
        )

      task =
        Ash.Seed.seed!(Task, %{
          title: "Cross-repo PR",
          project_id: project.id,
          creator_id: user.id,
          agent_id: agent!("claude_code").id,
          stage: :pr,
          state: :waiting_for_input,
          pr_number: 6,
          pr_url: "https://github.com/T0ha/t0ha.github.io/pull/6"
        })

      %{task: Ash.load!(task, [:project], authorize?: false)}
    end

    test "a merged PR with a different html_url leaves the task alone", %{task: task} do
      pr = %{"merged" => true, "state" => "closed", "html_url" => "https://github.com/acme-org/widgets/pull/6"}

      ExUnit.CaptureLog.capture_log(fn -> CheckPrStatus.apply_pr_state(task, pr, [], [], [], []) end)

      reloaded = Ash.get!(Task, task.id)
      assert reloaded.stage == :pr
      assert reloaded.state == :waiting_for_input
    end

    test "a merged PR matching pr_url completes the task", %{task: task} do
      pr = %{"merged" => true, "state" => "closed", "html_url" => task.pr_url}

      CheckPrStatus.apply_pr_state(task, pr, [], [], [], [])

      assert Ash.get!(Task, task.id).stage == :done
    end
  end
end
