defmodule Camelot.RunnerImages do
  @moduledoc """
  Catalog of the runner images Camelot itself builds and
  pushes to GHCR.

  The list is derived at compile time from the
  `runner-images/<stack>/Dockerfile` files, using the same rule
  as the `discover` job in `.github/workflows/runner-images.yml`
  (see `classify/2`). Adding a runner image is just adding its
  directory: CI builds it and the picker offers it, with no list
  to keep in sync. A release build has no `runner-images/` tree
  at runtime, so the scan runs at compile time (the release
  `Dockerfile` copies the directory in before `mix compile`).

  This is suggestions only: `Agent.runner_image` and
  `Project.runner_image_override` remain plain unconstrained
  strings, so a fully custom image reference is always valid.
  """

  alias Camelot.RunnerImages.Tier

  @registry "ghcr.io/t0ha/camelot-runner"
  @root Path.expand("../../runner-images", __DIR__)
  @glob Path.join(@root, "*/Dockerfile")

  @type tier :: Tier.t()
  @type entry :: %{stack: String.t(), image: String.t()}

  @doc "See `Camelot.RunnerImages.Tier.classify/2`."
  defdelegate classify(stack, dockerfile), to: Tier

  @dockerfiles Path.wildcard(@glob)
  for path <- @dockerfiles, do: @external_resource(path)

  @tier_order [:base, :agent_cli, :language, :unbuildable]

  @stacks @dockerfiles
          |> Enum.map(fn path ->
            stack = path |> Path.dirname() |> Path.basename()
            {stack, Tier.classify(stack, File.read!(path))}
          end)
          |> Enum.sort_by(fn {stack, tier} ->
            {Enum.find_index(@tier_order, &(&1 == tier)), stack}
          end)

  @doc """
  The images to suggest, base first, then agent-CLI and language
  images in name order. Unbuildable directories are left out.
  """
  @spec list() :: [entry()]
  def list do
    for {stack, tier} <- @stacks, tier != :unbuildable do
      %{stack: stack, image: "#{@registry}-#{stack}:latest"}
    end
  end

  @doc "Build tier of a cataloged `stack`, or `nil` when unknown."
  @spec tier(String.t()) :: tier() | :unbuildable | nil
  def tier(stack) do
    case List.keyfind(@stacks, stack, 0) do
      {^stack, tier} -> tier
      nil -> nil
    end
  end

  # `@external_resource` only tracks files that existed at compile
  # time; recompile when a stack directory is added or removed.
  @doc false
  def __mix_recompile__?, do: Path.wildcard(@glob) != @dockerfiles
end
