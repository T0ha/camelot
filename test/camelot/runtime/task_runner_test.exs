defmodule Camelot.Runtime.TaskRunnerTest do
  use Camelot.DataCase, async: false

  alias Camelot.Accounts.Credential
  alias Camelot.Accounts.User
  alias Camelot.Agents.Agent
  alias Camelot.Agents.CodexDefaults
  alias Camelot.Agents.Session
  alias Camelot.Agents.UsageSnapshot
  alias Camelot.Board.AttachmentStore
  alias Camelot.Board.Task
  alias Camelot.Board.TaskAttachment
  alias Camelot.Github.Installation
  alias Camelot.Projects.Membership
  alias Camelot.Projects.Project
  alias Camelot.Runtime.AgentConfig
  alias Camelot.Runtime.Runner.SecretEnv
  alias Camelot.Runtime.TaskRegistry
  alias Camelot.Runtime.TaskRunner
  alias Camelot.Settings.SystemSetting

  require Ash.Query

  setup do
    {:ok, project} =
      Ash.create(Project, %{
        name: "proc-proj-#{System.unique_integer()}",
        path: "/tmp/proc-proj-#{System.unique_integer()}"
      })

    {:ok, hashed} =
      AshAuthentication.BcryptProvider.hash("Hello world!123")

    user =
      Ash.Seed.seed!(User, %{
        email: "proc-#{System.unique_integer()}@example.com",
        hashed_password: hashed
      })

    {:ok, task} =
      Ash.create(Task, %{
        title: "Process task",
        project_id: project.id,
        creator_id: user.id,
        agent_id: agent!("claude_code").id
      })

    %{task: task, user: user}
  end

  describe "build_secrets/2" do
    test "always mounts the creator's default SSH key, even when " <>
           "the agent CLI does not list :ssh_private_key",
         ctx do
      seed_default_ssh_key!(ctx.task.creator_id, "PRIV-default")

      config = build_config(required_credential_kinds: [])

      assert [
               %{kind: :ssh_private_key, value: "PRIV-default"}
             ] = TaskRunner.build_secrets(ctx.task, config)
    end

    test "appends the default SSH key alongside other agent CLI kinds",
         ctx do
      seed_default_ssh_key!(ctx.task.creator_id, "PRIV-default")

      {:ok, _claude} =
        Ash.create(Credential, %{
          user_id: ctx.task.creator_id,
          kind: :claude_api_key,
          value: "CLAUDE-KEY"
        })

      config = build_config(required_credential_kinds: [:claude_api_key])

      secrets = TaskRunner.build_secrets(ctx.task, config)
      kinds = secrets |> Enum.map(& &1.kind) |> Enum.sort()

      assert kinds == [:claude_api_key, :ssh_private_key]
    end

    test "is a no-op when the creator has no default SSH key " <>
           "and the agent CLI doesn't require one",
         ctx do
      config = build_config(required_credential_kinds: [])
      assert TaskRunner.build_secrets(ctx.task, config) == []
    end

    test "dedupes when the agent CLI also lists :ssh_private_key " <>
           "(agent-fetched credential wins)",
         ctx do
      # Manually-added SSH key (without name="default") — emulates a
      # user who pasted their own pre-feature key.
      {:ok, _manual} =
        Ash.create(Credential, %{
          user_id: ctx.task.creator_id,
          kind: :ssh_private_key,
          name: "my-pasted",
          value: "PRIV-manual"
        })

      seed_default_ssh_key!(ctx.task.creator_id, "PRIV-default")

      config = build_config(required_credential_kinds: [:ssh_private_key])

      secrets = TaskRunner.build_secrets(ctx.task, config)
      assert [%{kind: :ssh_private_key, value: value}] = secrets
      # First-match dedupe preserves the agent-fetched credential.
      assert value in ["PRIV-manual", "PRIV-default"]
    end

    # Driven off the *seeded* row rather than a hand-built config:
    # `required_credential_kinds` was empty in every deployment, so
    # this path mounted nothing and Claude Code 401'd minutes into the
    # run — a config built by hand could never have caught it.
    test "the seeded claude_code row mounts the creator's Anthropic key", ctx do
      {:ok, _claude} =
        Ash.create(Credential, %{
          user_id: ctx.task.creator_id,
          kind: :claude_api_key,
          value: "sk-ant-seeded"
        })

      project = Ash.get!(Project, ctx.task.project_id)
      config = AgentConfig.resolve(agent!("claude_code"), project)

      assert config.required_credential_kinds == [:claude_api_key]

      assert ctx.task
             |> TaskRunner.build_secrets(config)
             |> Enum.flat_map(&SecretEnv.to_env/1)
             |> Enum.member?("ANTHROPIC_API_KEY=sk-ant-seeded")
    end

    test "an openai_api_key satisfies the codex CLI", ctx do
      # The case that broke the first real Codex run on the test
      # cluster: the row required the since-retired :codex_api_key, the
      # user had stored the obvious :openai_api_key, so no key was
      # mounted and the CLI failed with a bare 401.
      {:ok, _openai} =
        Ash.create(Credential, %{
          user_id: ctx.task.creator_id,
          kind: :openai_api_key,
          value: "OPENAI-KEY"
        })

      config =
        build_config(required_credential_kinds: CodexDefaults.required_credential_kinds())

      assert [%{kind: :openai_api_key, value: "OPENAI-KEY"}] =
               TaskRunner.build_secrets(ctx.task, config)
    end

    test "it mounts exactly one OPENAI_API_KEY", ctx do
      {:ok, _openai} =
        Ash.create(Credential, %{
          user_id: ctx.task.creator_id,
          kind: :openai_api_key,
          value: "OPENAI-KEY"
        })

      config =
        build_config(required_credential_kinds: CodexDefaults.required_credential_kinds())

      assert ctx.task
             |> TaskRunner.build_secrets(config)
             |> Enum.flat_map(&SecretEnv.to_env/1)
             |> Enum.filter(&String.starts_with?(&1, "OPENAI_API_KEY="))
             |> length() == 1
    end

    defp build_config(overrides) do
      Map.merge(
        struct(AgentConfig, parser: :raw_text, executable: "noop"),
        Map.new(overrides)
      )
    end

    defp seed_default_ssh_key!(user_id, value) do
      {:ok, cred} =
        Ash.create(Credential, %{
          user_id: user_id,
          kind: :ssh_private_key,
          name: "default",
          value: value,
          metadata: %{
            "public_key" => "ssh-ed25519 ZZZ test",
            "fingerprint" => "SHA256:test",
            "algorithm" => "ed25519",
            "source" => "server_generated"
          }
        })

      cred
    end
  end

  describe "node_label_for/1" do
    defp task_with(project_label, owner_label) do
      owner_membership =
        owner_label &&
          %Membership{role: :owner, user: %User{swarm_node_label: owner_label}}

      %Task{project: %Project{swarm_node_label: project_label, owner_membership: owner_membership}}
    end

    test "a project pin wins over the owner's and the global default" do
      Ash.Seed.seed!(SystemSetting, %{default_swarm_node_label: "global"})

      assert TaskRunner.node_label_for(task_with("project-pin", "owner-pin")) ==
               "project-pin"
    end

    test "the owner's pin wins when the project has none" do
      Ash.Seed.seed!(SystemSetting, %{default_swarm_node_label: "global"})

      assert TaskRunner.node_label_for(task_with(nil, "owner-pin")) ==
               "owner-pin"
    end

    test "falls back to the global default when neither is set" do
      Ash.Seed.seed!(SystemSetting, %{default_swarm_node_label: "global"})

      assert TaskRunner.node_label_for(task_with(nil, nil)) == "global"
    end

    test "returns nil when nothing is pinned anywhere" do
      assert TaskRunner.node_label_for(task_with(nil, nil)) == nil
    end
  end

  describe "resolve_model/1" do
    test "an explicit next_model wins over the agent's default_model" do
      task = %Task{
        next_model: "claude-opus-5",
        agent: %Agent{default_model: "claude-sonnet-5"}
      }

      assert TaskRunner.resolve_model(task) == "claude-opus-5"
    end

    test "falls back to the agent's default_model when next_model is nil" do
      task = %Task{next_model: nil, agent: %Agent{default_model: "claude-sonnet-5"}}

      assert TaskRunner.resolve_model(task) == "claude-sonnet-5"
    end

    test "is nil when neither next_model nor the agent's default_model is set" do
      task = %Task{next_model: nil, agent: %Agent{default_model: nil}}

      assert TaskRunner.resolve_model(task) == nil
    end

    test "is nil when the agent isn't loaded and next_model is nil" do
      assert TaskRunner.resolve_model(%Task{next_model: nil, agent: nil}) == nil
    end
  end

  describe "maybe_append_github_app_token/3" do
    setup do
      previous = Application.get_env(:camelot, :github_app)
      on_exit(fn -> Application.put_env(:camelot, :github_app, previous) end)
      :ok
    end

    defp put_app_configured do
      Application.put_env(:camelot, :github_app,
        app_id: "123",
        slug: "camelot-dev",
        client_id: "Iv1.abc",
        client_secret: "secret",
        private_key: Base.encode64("not-a-real-key"),
        webhook_secret: "whsecret"
      )
    end

    defp task_with_installation(installation_id) do
      installations =
        if installation_id,
          do: [%Installation{installation_id: installation_id, account_login: "acme-org"}],
          else: []

      %Task{creator: %User{github_installations: installations}}
    end

    # The runner's GitHub token is force-minted fresh per session (never
    # served from the shared cache) so a revoked-but-unexpired cached
    # token can't reach the container. With a fake signing key the mint
    # can't succeed here, so these tests exercise the failure branch: a
    # `:github_token_clear` marker that blanks GH_TOKEN in the runner
    # rather than letting it fall back to a stale token baked into the
    # container. The mint success path is covered by the
    # InstallationTokenCache tests.

    test "clears GH_TOKEN when a fresh token can't be minted for a linked installation" do
      put_app_configured()
      id = System.unique_integer([:positive])

      assert [%{kind: :github_token_clear}] =
               TaskRunner.maybe_append_github_app_token([], task_with_installation(id), "task-1")
    end

    test "appends the clear marker after already-built secrets, preserving them" do
      put_app_configured()
      id = System.unique_integer([:positive])

      existing = [%{kind: :ssh_private_key, name: "n", value: "v"}]

      assert [
               %{kind: :ssh_private_key},
               %{kind: :github_token_clear}
             ] = TaskRunner.maybe_append_github_app_token(existing, task_with_installation(id), "task-1")
    end

    test "flows a multi-installation task through resolution without crashing" do
      # Selection correctness lives in Camelot.Github.ResolverTest; here we
      # only assert the multi-installation path reaches a single decision.
      put_app_configured()
      matching_id = System.unique_integer([:positive])
      other_id = System.unique_integer([:positive])

      task = %Task{
        project: %Project{github_owner: "other-org"},
        creator: %User{
          github_installations: [
            %Installation{installation_id: other_id, account_login: "acme-org"},
            %Installation{installation_id: matching_id, account_login: "other-org"}
          ]
        }
      }

      assert [%{kind: :github_token_clear}] =
               TaskRunner.maybe_append_github_app_token([], task, "task-1")
    end

    test "is a no-op when the creator has no linked installation" do
      put_app_configured()
      assert TaskRunner.maybe_append_github_app_token([], task_with_installation(nil), "task-1") == []
    end

    test "is a no-op when there is no task" do
      put_app_configured()
      assert TaskRunner.maybe_append_github_app_token([], nil, "task-1") == []
    end

    test "leaves GH_TOKEN untouched when the App isn't configured (PAT path)" do
      # No App means we're not on the App-token path at all, so GH_TOKEN
      # must not be cleared — the project may authenticate with a PAT.
      Application.put_env(:camelot, :github_app, [])
      id = System.unique_integer([:positive])

      assert TaskRunner.maybe_append_github_app_token([], task_with_installation(id), "task-1") == []
    end
  end

  describe "start_link/1" do
    test "starts and registers process", ctx do
      {:ok, pid} =
        TaskRunner.start_link(task_id: ctx.task.id)

      assert is_pid(pid)
      assert TaskRegistry.lookup(ctx.task.id) == pid
    end
  end

  describe "dispatch/3" do
    test "returns not_found for an undispatched task" do
      assert {:error, :not_found} =
               TaskRunner.dispatch(
                 "nonexistent",
                 "prompt"
               )
    end
  end

  describe "runner_died_message/1" do
    test "surfaces the transport reason instead of an empty-output guess" do
      reason = %Req.TransportError{reason: :ehostunreach}
      msg = TaskRunner.runner_died_message(reason)

      assert msg =~ "runner exited before producing output"
      assert msg =~ "ehostunreach"
    end
  end

  describe "runner_died_message/2" do
    test "prepends the runner log tail so the real cause leads" do
      reason = {:bad_status, 409, %{"message" => "container is not running"}}
      logs = "cloning git@github.com:acme/repo\nERROR: Repository not found."

      msg = TaskRunner.runner_died_message(reason, logs)

      assert String.starts_with?(msg, logs)
      assert msg =~ "runtime detail: runner exited before producing output"
      assert msg =~ "Repository not found"
    end

    test "falls back to the summary when the log tail is nil or blank" do
      reason = %Req.TransportError{reason: :ehostunreach}
      summary = TaskRunner.runner_died_message(reason)

      assert TaskRunner.runner_died_message(reason, nil) == summary
      assert TaskRunner.runner_died_message(reason, "   \n ") == summary
    end
  end

  describe "result_action/3" do
    defp action_state do
      %TaskRunner{
        task_id: "t",
        config: %AgentConfig{
          parser: :claude_code_json,
          executable: "claude",
          internal_tools: ["ExitPlanMode", "EnterPlanMode"]
        }
      }
    end

    defp result(overrides) do
      Map.merge(%{text: "", structured: nil, denials: []}, Map.new(overrides))
    end

    defp action(stage, overrides) do
      TaskRunner.result_action(action_state(), stage, result(overrides))
    end

    test "planning plan submits the plan and its plan file" do
      structured = %{
        "decision" => "plan",
        "plan" => "Step 1\nStep 2",
        "plan_file" => "/home/agent/.claude/plans/p.md"
      }

      assert {:submit_plan, "Step 1\nStep 2", "/home/agent/.claude/plans/p.md"} =
               action(:planning, structured: structured)
    end

    test "planning question routes to input with rendered questions" do
      structured = %{"decision" => "question", "questions" => ["Which DB?", "Which env?"]}

      assert {:request_input, "- Which DB?\n- Which env?"} =
               action(:planning, structured: structured)
    end

    test "the object wins over a trailing result sentence" do
      structured = %{"decision" => "question", "questions" => ["Which DB?"]}

      assert {:request_input, "- Which DB?"} =
               action(:planning,
                 structured: structured,
                 text: "I'll wait for your decision before finalizing."
               )
    end

    test "prose is never parsed, not even a question or a plan" do
      for stage <- [:planning, :executing, :pr],
          text <- ["Could you confirm the database name?", "## Plan\n1. Do it"] do
        assert {:no_result, ^text} = action(stage, text: text)
      end
    end

    test "executing pr hands the URL on for verification" do
      structured = %{"decision" => "pr", "pr_url" => "https://github.com/o/r/pull/4"}

      assert {:pr, "https://github.com/o/r/pull/4"} =
               action(:executing, structured: structured)
    end

    test "executing and pr questions route to input" do
      structured = %{"decision" => "question", "questions" => ["Squash?"]}

      assert {:request_input, "- Squash?"} = action(:executing, structured: structured)
      assert {:request_input, "- Squash?"} = action(:pr, structured: structured)
    end

    test "blocked carries the agent's reason" do
      structured = %{"decision" => "blocked", "reason" => "No push access to the repo."}

      assert {:blocked, "No push access to the repo."} =
               action(:executing, structured: structured)

      assert {:blocked, "No push access to the repo."} = action(:pr, structured: structured)
    end

    test "pr done posts the summary, or a default when it is blank" do
      assert {:request_input, "Fixed the flaky test."} =
               action(:pr, structured: %{"decision" => "done", "summary" => "Fixed the flaky test."})

      assert {:request_input, default} = action(:pr, structured: %{"decision" => "done"})
      assert default =~ "finished"
    end

    test "a decision from another stage is not a valid object" do
      assert {:no_result, ""} = action(:planning, structured: %{"decision" => "pr"})
      assert {:no_result, ""} = action(:pr, structured: %{"decision" => "pr"})
    end

    test "a non-internal permission denial routes to input" do
      denials = [%{"tool_name" => "Bash", "tool_input" => %{}}]

      for stage <- [:planning, :executing, :pr] do
        assert {:request_input, "Agent needs tool permissions"} =
                 action(stage, denials: denials)

        assert {:request_input, "Need Bash"} = action(stage, denials: denials, text: "Need Bash")
      end
    end

    test "internal-tool denials are ignored" do
      denials = [%{"tool_name" => "ExitPlanMode", "tool_input" => %{"plan" => "P"}}]

      assert {:no_result, ""} = action(:planning, denials: denials)
    end
  end

  describe "pr_outcome/2" do
    setup ctx do
      project = Ash.get!(Project, ctx.task.project_id)

      {:ok, _project} =
        Ash.update(project, %{github_owner: "T0ha", github_repo: "content_vault"})

      task =
        Ash.load!(ctx.task, [:project, creator: [:github_installations]], authorize?: false)

      %{task: task}
    end

    test "accepts a PR in the project's own repository", ctx do
      url = "https://github.com/T0ha/content_vault/pull/66"
      assert {:pr, ^url, 66} = TaskRunner.pr_outcome(ctx.task, url)
    end

    test "matches owner and repo case-insensitively", ctx do
      url = "https://github.com/t0ha/Content_Vault/pull/66"
      assert {:pr, ^url, 66} = TaskRunner.pr_outcome(ctx.task, url)
    end

    test "a PR in another repository falls back to the branch lookup", ctx do
      stub_open_prs([pr_payload("T0ha", "content_vault", 66)])

      assert {:pr, "https://github.com/T0ha/content_vault/pull/66", 66} =
               TaskRunner.pr_outcome(ctx.task, "https://github.com/T0ha/camelot/pull/237")

      assert_received {:pr_lookup, "/repos/T0ha/content_vault/pulls", query}

      assert query =~ "head=T0ha%3Acamelot%2Ftask-#{ctx.task.id}" or
               query =~ "head=T0ha:camelot/task-#{ctx.task.id}"
    end

    test ":no_pr when the URL is foreign and the branch has no open PR", ctx do
      stub_open_prs([])

      assert :no_pr =
               TaskRunner.pr_outcome(ctx.task, "https://github.com/T0ha/camelot/pull/237")
    end

    test "a missing URL goes straight to the branch lookup", ctx do
      stub_open_prs([pr_payload("T0ha", "content_vault", 66)])

      assert {:pr, _url, 66} = TaskRunner.pr_outcome(ctx.task, nil)
    end

    test ":no_pr when the project has no GitHub repository", %{task: task} do
      project = %{task.project | github_owner: nil, github_repo: nil}

      assert :no_pr =
               TaskRunner.pr_outcome(
                 %{task | project: project},
                 "https://github.com/T0ha/content_vault/pull/66"
               )
    end
  end

  describe "handle_info({:runner_exit, ...}) result routing" do
    setup ctx do
      project = Ash.get!(Project, ctx.task.project_id)

      {:ok, _project} =
        Ash.update(project, %{github_owner: "T0ha", github_repo: "content_vault"})

      :ok
    end

    # The final message of task 6c093a57 ("Weekly plan", project
    # Content → T0ha/content_vault). It names camelot#237 under "Things
    # to know" before its own PR on the last line; scraping the first
    # PR URL recorded camelot#237 against the wrong repository.
    @weekly_plan_final_message """
    Weekly plan for W50 is drafted in `plans/2026-W50.md`.

    ## Things to know
    - Monday's post builds on the agy runner fix that shipped in
      https://github.com/T0ha/camelot/pull/237, so it should go out
      after that release is tagged.
    - Wednesday is covered, per the weekday-only rule.

    https://github.com/T0ha/content_vault/pull/66
    """

    test "task 6c093a57's prose output never records camelot#237", ctx do
      stub_open_prs([pr_payload("T0ha", "content_vault", 66)])
      task = put_in_stage(ctx.task, :executing)

      run_to_exit(task, ctx.user, claude_buffer(@weekly_plan_final_message))

      reloaded = Ash.get!(Task, task.id)
      assert reloaded.stage == :pr
      assert reloaded.pr_number == 66
      assert reloaded.pr_url == "https://github.com/T0ha/content_vault/pull/66"
    end

    test "a pr_url in another repository is replaced by the branch lookup", ctx do
      stub_open_prs([pr_payload("T0ha", "content_vault", 66)])
      task = put_in_stage(ctx.task, :executing)

      object = %{
        "decision" => "pr",
        "pr_url" => "https://github.com/T0ha/camelot/pull/237",
        "summary" => @weekly_plan_final_message
      }

      run_to_exit(task, ctx.user, claude_buffer("", object))

      reloaded = Ash.get!(Task, task.id)
      assert reloaded.pr_number == 66
      refute reloaded.pr_url =~ "camelot/pull/237"
    end

    test "a pr_url in the project's repository is recorded", ctx do
      task = put_in_stage(ctx.task, :executing)
      url = "https://github.com/T0ha/content_vault/pull/70"

      run_to_exit(task, ctx.user, claude_buffer("", %{"decision" => "pr", "pr_url" => url}))

      reloaded = Ash.get!(Task, task.id)
      assert reloaded.stage == :pr
      assert reloaded.pr_url == url
      assert reloaded.pr_number == 70
    end

    test "a foreign pr_url with no branch PR asks for input", ctx do
      stub_open_prs([])
      task = put_in_stage(ctx.task, :executing)

      object = %{"decision" => "pr", "pr_url" => "https://github.com/T0ha/camelot/pull/237"}
      run_to_exit(task, ctx.user, claude_buffer("", object))

      reloaded = Ash.get!(Task, task.id, load: [:messages])
      assert reloaded.stage == :executing
      assert reloaded.state == :waiting_for_input
      assert is_nil(reloaded.pr_url)
      assert [%{content: content}] = reloaded.messages
      assert content =~ "no pull request was opened"
    end

    test "no valid object and no branch PR asks for input, showing the text", ctx do
      stub_open_prs([])
      task = put_in_stage(ctx.task, :executing)

      run_to_exit(task, ctx.user, claude_buffer("All done, see above."))

      reloaded = Ash.get!(Task, task.id, load: [:messages])
      assert reloaded.state == :waiting_for_input
      assert [%{content: content}] = reloaded.messages
      assert content =~ "Agent finished without a valid result object."
      assert content =~ "All done, see above."
    end

    test "blocked asks for input with the agent's reason", ctx do
      task = put_in_stage(ctx.task, :executing)

      object = %{"decision" => "blocked", "reason" => "The deploy key is read-only."}
      run_to_exit(task, ctx.user, claude_buffer("", object))

      reloaded = Ash.get!(Task, task.id, load: [:messages])
      assert reloaded.state == :waiting_for_input
      assert [%{content: "The deploy key is read-only."}] = reloaded.messages
    end

    test "planning with no valid object asks for input instead of guessing", ctx do
      task = put_in_stage(ctx.task, :planning)

      run_to_exit(task, ctx.user, claude_buffer("## Plan\n1. Do it"))

      reloaded = Ash.get!(Task, task.id, load: [:messages])
      assert reloaded.stage == :planning
      assert reloaded.state == :waiting_for_input
      assert is_nil(reloaded.plan)
      assert [%{content: content}] = reloaded.messages
      assert content =~ "Agent finished without a valid result object."
    end

    test "pr done posts the summary", ctx do
      task = put_in_stage(ctx.task, :pr)

      object = %{"decision" => "done", "summary" => "Pushed the CI fix."}
      run_to_exit(task, ctx.user, claude_buffer("", object))

      reloaded = Ash.get!(Task, task.id, load: [:messages])
      assert reloaded.stage == :pr
      assert reloaded.state == :waiting_for_input
      assert [%{content: "Pushed the CI fix."}] = reloaded.messages
    end

    defp put_in_stage(task, stage) do
      Ash.Seed.update!(task, %{stage: stage, state: :in_progress})
    end

    defp run_to_exit(task, user, buffer) do
      {:ok, session} =
        Ash.create(Session, %{agent_id: task.agent_id, task_id: task.id, user_id: user.id})

      runner = self()

      state = %TaskRunner{
        task_id: task.id,
        current_session_id: session.id,
        runner: runner,
        user_id: user.id,
        config: %AgentConfig{parser: :claude_code_json, executable: "claude"},
        output_buffer: buffer
      }

      assert {:noreply, _state} = TaskRunner.handle_info({:runner_exit, runner, 0}, state)
    end

    defp claude_buffer(text, object \\ nil) do
      %{"type" => "result", "is_error" => false, "result" => text}
      |> maybe_put_object(object)
      |> Jason.encode!()
    end

    defp maybe_put_object(event, nil), do: event
    defp maybe_put_object(event, object), do: Map.put(event, "structured_output", object)
  end

  describe "empty_result?/1" do
    defp parsed(overrides) do
      base = %{result_text: "", structured: nil, permission_denials: []}
      {:ok, Map.merge(base, Map.new(overrides))}
    end

    test "true when there is no result, structured object, or denial" do
      assert TaskRunner.empty_result?(parsed([]))
      assert TaskRunner.empty_result?(parsed(result_text: "  \n"))
    end

    test "false when there is result text" do
      refute TaskRunner.empty_result?(parsed(result_text: "done"))
    end

    test "false when there is a structured payload" do
      refute TaskRunner.empty_result?(parsed(structured: %{"decision" => "plan"}))
    end

    test "false when there are permission denials" do
      refute TaskRunner.empty_result?(parsed(permission_denials: [%{"tool_name" => "Bash"}]))
    end

    test "false for a runner-death/error parse" do
      refute TaskRunner.empty_result?({:error, "runner died"})
    end
  end

  # `Camelot.Github.Client` calls `Req.request/1`, so the only seam is
  # Req's own global default options — safe because this case is
  # `async: false`.
  defp stub_open_prs(prs) do
    previous = Application.get_env(:req, :default_options, [])
    Req.default_options(plug: {Req.Test, __MODULE__}, retry: false)
    on_exit(fn -> Application.put_env(:req, :default_options, previous) end)
    test_pid = self()

    Req.Test.stub(__MODULE__, fn conn ->
      send(test_pid, {:pr_lookup, conn.request_path, conn.query_string})
      Req.Test.json(conn, prs)
    end)
  end

  defp pr_payload(owner, repo, number) do
    %{
      "html_url" => "https://github.com/#{owner}/#{repo}/pull/#{number}",
      "number" => number
    }
  end

  describe "finish_session/4" do
    test "is a no-op when there is no current session" do
      state = %TaskRunner{task_id: "a", current_session_id: nil, output_buffer: ""}
      assert :ok = TaskRunner.finish_session(state, 0, nil, [])
    end

    test "does not crash when the session row is missing" do
      state = %TaskRunner{
        task_id: "a",
        current_session_id: Ecto.UUID.generate(),
        output_buffer: "some output"
      }

      # Ash.get! raises for the missing row; the rescue must swallow it
      # so TaskRunner survives instead of stranding the session.
      assert :ok = TaskRunner.finish_session(state, 1, {:error, "boom"}, [])
    end

    test "persists cost/duration/usage parsed from a successful result", ctx do
      {:ok, session} =
        Ash.create(Session, %{
          agent_id: ctx.task.agent_id,
          task_id: ctx.task.id
        })

      state = %TaskRunner{
        task_id: ctx.task.id,
        current_session_id: session.id,
        output_buffer: "done"
      }

      parsed =
        {:ok,
         %{
           result_text: "done",
           cost_usd: 0.42,
           duration_ms: 6000,
           duration_api_ms: 5000,
           num_turns: 7,
           usage: %{"input_tokens" => 200, "output_tokens" => 80},
           permission_denials: [],
           structured: nil
         }}

      assert :ok = TaskRunner.finish_session(state, 0, parsed, [])

      reloaded = Ash.get!(Session, session.id)
      assert reloaded.status == :completed
      assert reloaded.cost_usd == 0.42
      assert reloaded.duration_ms == 6000
      assert reloaded.duration_api_ms == 5000
      assert reloaded.num_turns == 7
      assert reloaded.usage == %{"input_tokens" => 200, "output_tokens" => 80}
      assert is_nil(reloaded.error_message)
    end

    test "leaves no error message on a clean exit with an unparsable buffer", ctx do
      {:ok, session} =
        Ash.create(Session, %{
          agent_id: ctx.task.agent_id,
          task_id: ctx.task.id
        })

      state = %TaskRunner{
        task_id: ctx.task.id,
        current_session_id: session.id,
        output_buffer: ""
      }

      assert :ok = TaskRunner.finish_session(state, 0, {:error, "empty output"}, [])

      reloaded = Ash.get!(Session, session.id)
      assert reloaded.status == :completed
      assert is_nil(reloaded.error_message)
    end

    test "records the parsed reason on a non-zero exit", ctx do
      {:ok, session} =
        Ash.create(Session, %{
          agent_id: ctx.task.agent_id,
          task_id: ctx.task.id
        })

      state = %TaskRunner{
        task_id: ctx.task.id,
        current_session_id: session.id,
        output_buffer: "boom"
      }

      assert :ok = TaskRunner.finish_session(state, 1, {:error, "runner died"}, [])

      reloaded = Ash.get!(Session, session.id)
      assert reloaded.status == :failed
      assert reloaded.error_message == "runner died"
    end

    test "falls back to a generic reason on a non-zero exit with no parsed error", ctx do
      {:ok, session} =
        Ash.create(Session, %{
          agent_id: ctx.task.agent_id,
          task_id: ctx.task.id
        })

      state = %TaskRunner{
        task_id: ctx.task.id,
        current_session_id: session.id,
        output_buffer: "partial"
      }

      assert :ok = TaskRunner.finish_session(state, 1, nil, [])

      reloaded = Ash.get!(Session, session.id)
      assert reloaded.status == :failed
      assert reloaded.error_message =~ "non-zero status"
    end
  end

  describe "handle_info({:task_updated, ...}) with a terminal stage" do
    setup %{task: task} do
      base_dir = Path.join(System.tmp_dir!(), "camelot-attachments-test-#{System.unique_integer([:positive])}")
      previous = Application.get_env(:camelot, :attachments_dir)
      Application.put_env(:camelot, :attachments_dir, base_dir)

      on_exit(fn ->
        File.rm_rf(base_dir)

        if previous do
          Application.put_env(:camelot, :attachments_dir, previous)
        else
          Application.delete_env(:camelot, :attachments_dir)
        end
      end)

      tmp_path = Path.join(base_dir, "src.txt")
      File.mkdir_p!(base_dir)
      File.write!(tmp_path, "bytes")

      {:ok, storage_key, byte_size} = AttachmentStore.put(task.id, tmp_path, "notes.txt")

      {:ok, attachment} =
        Ash.create(TaskAttachment, %{
          filename: "notes.txt",
          byte_size: byte_size,
          storage_key: storage_key,
          task_id: task.id
        })

      %{attachment: attachment}
    end

    test "purges the task's attachments on :done", %{task: task, attachment: attachment} do
      state = %TaskRunner{task_id: task.id}

      assert {:noreply, ^state} =
               TaskRunner.handle_info({:task_updated, %{id: task.id, stage: :done}}, state)

      assert {:error, _} = Ash.get(TaskAttachment, attachment.id)
    end

    test "purges the task's attachments on :cancelled", %{task: task, attachment: attachment} do
      state = %TaskRunner{task_id: task.id}

      assert {:noreply, ^state} =
               TaskRunner.handle_info({:task_updated, %{id: task.id, stage: :cancelled}}, state)

      assert {:error, _} = Ash.get(TaskAttachment, attachment.id)
    end

    test "does nothing for a different task", %{task: task, attachment: attachment} do
      state = %TaskRunner{task_id: "other-task"}

      assert {:noreply, ^state} =
               TaskRunner.handle_info({:task_updated, %{id: task.id, stage: :done}}, state)

      assert {:ok, _} = Ash.get(TaskAttachment, attachment.id)
    end
  end

  describe "handle_info({:runner_interrupted, ...})" do
    test "re-queues the task instead of erroring it", %{task: task, user: user} do
      {:ok, task} = Ash.update(task, %{}, action: :begin_work)
      {:ok, task} = Ash.update(task, %{runner_handle: "svc-1"}, action: :set_runner_handle)

      {:ok, session} =
        Ash.create(Session, %{agent_id: task.agent_id, task_id: task.id, user_id: user.id})

      runner = self()

      state = %TaskRunner{
        task_id: task.id,
        current_session_id: session.id,
        runner: runner,
        # The buffer an adoption reloads is the *previous* run's output.
        # It must not be parsed and re-applied as a result.
        output_buffer: ~s({"type":"result","result":"a plan"})
      }

      assert {:noreply, reset} =
               TaskRunner.handle_info({:runner_interrupted, runner, :container_replaced}, state)

      assert reset.runner == nil
      assert reset.current_session_id == nil

      reloaded = Ash.get!(Task, task.id)
      assert reloaded.state == :queued
      assert reloaded.stage == :planning
      assert reloaded.interrupt_requeues == 1
      # The healthy service is reused rather than rebuilt.
      assert reloaded.runner_handle == "svc-1"

      failed = Ash.get!(Session, session.id)
      assert failed.status == :failed
      assert failed.error_message =~ "interrupted"
    end

    test "ignores a message from a stale runner", %{task: task} do
      state = %TaskRunner{task_id: task.id, runner: self()}
      other = spawn(fn -> :ok end)

      assert {:noreply, ^state} =
               TaskRunner.handle_info({:runner_interrupted, other, :timeout}, state)

      assert Ash.get!(Task, task.id).state == :queued
      assert Ash.get!(Task, task.id).interrupt_requeues == 0
    end
  end

  describe "handle_info({:runner_exit, ...}) with a usage-limit rejection" do
    defp usage_limit_state(task, session, config) do
      %TaskRunner{
        task_id: task.id,
        current_session_id: session.id,
        runner: self(),
        user_id: task.creator_id,
        config: config,
        max_retries: 3,
        retry_count: 0,
        output_buffer: ~s({"type":"result","is_error":true,"result":"claude error: You've hit your 5h limit"})
      }
    end

    test "pauses the task without retrying, instead of erroring it", %{task: task, user: user} do
      {:ok, task} = Ash.update(task, %{}, action: :begin_work)

      {:ok, session} =
        Ash.create(Session, %{agent_id: task.agent_id, task_id: task.id, user_id: user.id})

      config = build_config(parser: :claude_code_json, required_credential_kinds: [:claude_api_key])
      runner = self()
      state = usage_limit_state(task, session, config)

      assert {:noreply, reset} =
               TaskRunner.handle_info({:runner_exit, runner, 1}, state)

      assert reset.runner == nil
      assert reset.current_session_id == nil
      assert reset.retry_count == 0

      reloaded = Ash.get!(Task, task.id)
      assert reloaded.state == :paused
      assert reloaded.paused_until
      assert reloaded.pause_reason =~ "usage limit"
      assert reloaded.last_error == nil
    end

    test "pauses every other queued sibling on the same credential", %{task: task, user: user} do
      {:ok, _credential} =
        Ash.create(Credential, %{user_id: user.id, kind: :claude_api_key, value: "sk-ant-test"})

      {:ok, task} = Ash.update(task, %{}, action: :begin_work)

      {:ok, sibling} =
        Ash.create(Task, %{
          title: "Sibling task",
          project_id: task.project_id,
          creator_id: user.id,
          agent_id: task.agent_id
        })

      {:ok, session} =
        Ash.create(Session, %{agent_id: task.agent_id, task_id: task.id, user_id: user.id})

      config = build_config(parser: :claude_code_json, required_credential_kinds: [:claude_api_key])
      runner = self()
      state = usage_limit_state(task, session, config)

      assert {:noreply, _reset} = TaskRunner.handle_info({:runner_exit, runner, 1}, state)

      assert Ash.get!(Task, sibling.id).state == :paused
    end
  end

  describe "handle_info({:runner_exit, ...}) for a keyless OpenCode run" do
    test "a free-model 429 takes the normal retry path, pausing nothing", %{task: base, user: user} do
      opencode = agent!("opencode")

      {:ok, task} =
        Ash.create(Task, %{
          title: "Keyless task",
          project_id: base.project_id,
          creator_id: user.id,
          agent_id: opencode.id
        })

      {:ok, task} = Ash.update(task, %{}, action: :begin_work)

      {:ok, session} =
        Ash.create(Session, %{agent_id: opencode.id, task_id: task.id, user_id: user.id})

      state = %TaskRunner{
        task_id: task.id,
        current_session_id: session.id,
        runner: self(),
        user_id: user.id,
        config: build_config(parser: :opencode_jsonl, required_credential_kinds: []),
        max_retries: 3,
        retry_count: 0,
        output_buffer: File.read!("test/fixtures/opencode/rate_limit.jsonl")
      }

      assert {:noreply, retrying} = TaskRunner.handle_info({:runner_exit, self(), 1}, state)

      assert retrying.runner == nil
      assert retrying.config
      refute Ash.get!(Task, task.id).state == :paused

      assert Ash.get!(Session, session.id).error_message =~ "opencode error: APIError (429)"

      assert Credential
             |> Ash.Query.filter(user_id == ^user.id)
             |> Ash.read!(authorize?: false) == []
    end
  end

  describe "finish_session/5 usage capture" do
    defp rate_limit_buffer do
      Enum.map_join(
        [
          %{
            "type" => "rate_limit_event",
            "rate_limit_info" => %{
              "status" => "allowed",
              "unifiedWindows" => %{
                "five_hour" => %{"resetsAt" => 1_892_578_000, "utilization" => 0.4},
                "seven_day" => %{"resetsAt" => 1_892_904_400, "utilization" => 0.23}
              }
            }
          },
          %{"type" => "result", "result" => "done"}
        ],
        "\n",
        &Jason.encode!/1
      )
    end

    defp usage_state(task, session, parser) do
      %TaskRunner{
        task_id: task.id,
        current_session_id: session.id,
        user_id: task.creator_id,
        config: build_config(parser: parser, required_credential_kinds: [:claude_api_key]),
        output_buffer: rate_limit_buffer()
      }
    end

    defp snapshots_for(user) do
      UsageSnapshot
      |> Ash.Query.filter(user_id == ^user.id)
      |> Ash.read!()
    end

    test "a Claude run records weekly and session snapshots on the credential it ran with",
         %{task: task, user: user} do
      {:ok, credential} =
        Ash.create(Credential, %{user_id: user.id, kind: :claude_api_key, value: "sk-ant"})

      {:ok, session} = Ash.create(Session, %{agent_id: task.agent_id, task_id: task.id})

      assert :ok =
               TaskRunner.finish_session(usage_state(task, session, :claude_code_json), 0, nil, [])

      snapshots = snapshots_for(user)

      assert %{used_percent: 23.0, source: :cli, credential_id: cred_id} =
               Enum.find(snapshots, &(&1.window == :weekly))

      assert cred_id == credential.id
      assert %{used_percent: 40.0} = Enum.find(snapshots, &(&1.window == :session))
    end

    test "a failed run still records usage", %{task: task, user: user} do
      {:ok, session} = Ash.create(Session, %{agent_id: task.agent_id, task_id: task.id})

      TaskRunner.finish_session(usage_state(task, session, :claude_code_json), 1, {:error, "x"}, [])

      assert length(snapshots_for(user)) == 2
    end

    test "other parsers record nothing", %{task: task, user: user} do
      {:ok, session} = Ash.create(Session, %{agent_id: task.agent_id, task_id: task.id})

      TaskRunner.finish_session(usage_state(task, session, :codex_jsonl), 0, nil, [])

      assert snapshots_for(user) == []
    end
  end
end
