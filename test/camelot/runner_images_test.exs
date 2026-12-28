defmodule Camelot.RunnerImagesTest do
  use ExUnit.Case, async: true

  alias Camelot.Agents.AntigravityDefaults
  alias Camelot.Agents.CodexDefaults
  alias Camelot.Agents.KimiDefaults
  alias Camelot.Agents.OpenCodeDefaults
  alias Camelot.RunnerImages

  @runner_images_dir Path.join(File.cwd!(), "runner-images")

  defp dockerfile_dirs do
    @runner_images_dir
    |> Path.join("*/Dockerfile")
    |> Path.wildcard()
    |> Enum.map(&(&1 |> Path.dirname() |> Path.basename()))
  end

  describe "list/0" do
    test "has one entry per runner-images/<stack>/Dockerfile" do
      stacks = Enum.map(RunnerImages.list(), & &1.stack)

      assert Enum.sort(stacks) == Enum.sort(dockerfile_dirs())
    end

    test "images point at the ghcr.io/t0ha/camelot-runner-<stack>:latest tag" do
      for %{stack: stack, image: image} <- RunnerImages.list() do
        assert image == "ghcr.io/t0ha/camelot-runner-#{stack}:latest"
      end
    end

    test "lists stacks in build order: base, agent CLIs, languages" do
      tiers = Enum.map(RunnerImages.list(), &RunnerImages.tier(&1.stack))

      assert tiers == Enum.sort_by(tiers, &tier_rank/1)
      assert hd(RunnerImages.list()).stack == "base"
    end

    test "every built-in agent's runner image is one the workflow builds" do
      images = Enum.map(RunnerImages.list(), & &1.image)

      for image <- [
            AntigravityDefaults.runner_image(),
            CodexDefaults.runner_image(),
            KimiDefaults.runner_image(),
            OpenCodeDefaults.runner_image()
          ] do
        assert image in images,
               "#{image} has no runner-images/<stack>/Dockerfile, so " <>
                 "CI never publishes it and every run fails at image pull"
      end
    end
  end

  describe "classify/2" do
    test "the base directory is the base tier" do
      assert RunnerImages.classify("base", "FROM debian\n") == :base
    end

    test "ARG BASE_IMAGE marks an agent-CLI image built on base" do
      dockerfile = "ARG BASE_IMAGE=x\nFROM ${BASE_IMAGE}\n"

      assert RunnerImages.classify("agy", dockerfile) == :agent_cli
    end

    test "ARG CLAUDE_IMAGE marks a language image built on claude" do
      dockerfile = "ARG CLAUDE_IMAGE=x\nFROM ${CLAUDE_IMAGE}\n"

      assert RunnerImages.classify("ruby", dockerfile) == :language
    end

    test "a non-base Dockerfile with neither ARG is unbuildable" do
      assert RunnerImages.classify("odd", "FROM debian\n") == :unbuildable
    end

    test "a Dockerfile declaring both ARGs is unbuildable" do
      dockerfile = "ARG BASE_IMAGE=x\nARG CLAUDE_IMAGE=y\nFROM ${BASE_IMAGE}\n"

      assert RunnerImages.classify("both", dockerfile) == :unbuildable
    end

    test "only matches an ARG at the start of a line" do
      dockerfile = "# see ARG BASE_IMAGE in base\nFROM debian\n"

      assert RunnerImages.classify("odd", dockerfile) == :unbuildable
    end
  end

  describe "sync with .github/workflows/runner-images.yml" do
    test "every Dockerfile under runner-images/ lands in a build job" do
      for stack <- dockerfile_dirs() do
        dockerfile =
          File.read!(Path.join([@runner_images_dir, stack, "Dockerfile"]))

        refute RunnerImages.classify(stack, dockerfile) == :unbuildable,
               "runner-images/#{stack}/Dockerfile declares neither " <>
                 "`ARG BASE_IMAGE` nor `ARG CLAUDE_IMAGE` (or both), so " <>
                 "the workflow's discover job won't build it"
      end
    end

    test "build matrices come from the discover job, not a fixed list" do
      workflow_path =
        Path.join([File.cwd!(), ".github", "workflows", "runner-images.yml"])

      {:ok, workflow} = YamlElixir.read_from_file(workflow_path)
      jobs = workflow["jobs"]

      for {job, output} <- [agent_cli_variants: "agent_cli", language_variants: "language"] do
        job = Atom.to_string(job)

        assert get_in(jobs, [job, "strategy", "matrix", "variant"]) ==
                 "${{ fromJSON(needs.discover.outputs.#{output}) }}"

        assert "discover" in List.wrap(get_in(jobs, [job, "needs"]))
      end

      scan = Enum.map_join(jobs["discover"]["steps"], "\n", &Map.get(&1, "run", ""))

      assert scan =~ "BASE_IMAGE"
      assert scan =~ "CLAUDE_IMAGE"
    end
  end

  defp tier_rank(:base), do: 0
  defp tier_rank(:agent_cli), do: 1
  defp tier_rank(:language), do: 2

  # `runner-images/base/entrypoint.sh` writes two kinds of line, and
  # the difference matters outside the container: `[camelot] ` lines
  # are for the log collector, `[entrypoint] ` lines are shown to the
  # user. `ProvisionMonitor.entrypoint_line/1` picks the last
  # `[entrypoint] ` line and `workspace_progress/1` renders it into
  # the task page verbatim, so putting the task id and stage in one
  # of those turns a status line into "task_id=<uuid> stage=clone
  # cloning …". Pinned here because nothing else exercises the shell.
  describe "entrypoint stage logging" do
    setup do
      path = Path.join([File.cwd!(), "runner-images", "base", "entrypoint.sh"])

      %{script: File.read!(path)}
    end

    test "emits a machine-readable stage line per stage", %{script: script} do
      assert script =~ "[camelot] task_id=%s stage=%s"

      for stage <- ~w(boot clone) do
        assert script =~ "log_stage #{stage}",
               "entrypoint.sh no longer tags the #{stage} stage — " <>
                 "the collector cannot join those container logs to a task"
      end
    end

    test "keeps the task id out of the user-facing lines", %{script: script} do
      user_facing =
        script
        |> String.split("\n")
        |> Enum.filter(&String.match?(&1, ~r/^\s*log "/))

      refute Enum.any?(user_facing, &String.contains?(&1, "task_id=")),
             "a `log \"…\"` line reaches the task page as its progress " <>
               "line — use log_stage for machine-readable metadata"
    end

    test "materialises gemini_api_key and configures modelProvider for agy", %{script: script} do
      assert script =~ "gemini_api_key)"
      assert script =~ "persist_env GEMINI_API_KEY"
      assert script =~ "agy_configure"
    end
  end
end
