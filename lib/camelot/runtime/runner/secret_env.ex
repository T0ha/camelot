defmodule Camelot.Runtime.Runner.SecretEnv do
  @moduledoc """
  Maps a `Camelot.Runtime.Runner.Spec` secret to the
  `KEY=value` env pairs a runner container/exec needs.
  Shared by the DockerEngine (`TaskContainer`,
  `ExecSession`) and Swarm (`ExecSession`) backends so the
  mapping can't drift between them.
  """

  @type secret :: %{kind: atom(), name: String.t(), value: String.t()}

  @doc """
  Converts one secret into its env pairs.

  `sk-ant-oat*` is an OAuth access token — Anthropic
  401s if it's sent on the `x-api-key` header
  (`ANTHROPIC_API_KEY`), so Claude reads it from
  `CLAUDE_CODE_OAUTH_TOKEN` instead. `ANTHROPIC_API_KEY`
  is explicitly cleared alongside it so a value baked
  into the container at create time (an earlier
  credential, a stale mapping) can't beat the OAuth path
  — `claude` treats an empty value as unset and falls
  back to `CLAUDE_CODE_OAUTH_TOKEN`.
  """
  @spec to_env(secret()) :: [String.t()]
  def to_env(%{kind: :claude_api_key, value: "sk-ant-oat" <> _ = v}) do
    ["CLAUDE_CODE_OAUTH_TOKEN=#{v}", "ANTHROPIC_API_KEY="]
  end

  def to_env(%{kind: :claude_api_key, value: v}) do
    ["ANTHROPIC_API_KEY=#{v}", "CLAUDE_CODE_OAUTH_TOKEN="]
  end

  def to_env(%{kind: :openai_api_key, value: v}), do: ["OPENAI_API_KEY=#{v}"]

  # `agy` requires `GEMINI_API_KEY` when `modelProvider` is `"gemini"`
  # (export `GOOGLE_API_KEY` alongside it as well so neither var can
  # carry a stale value baked into the container).
  def to_env(%{kind: :gemini_api_key, value: v}) do
    ["GEMINI_API_KEY=#{v}", "GOOGLE_API_KEY=#{v}"]
  end

  # Kimi Code reads no API-key env var of its own: the entrypoint's
  # `kimi_configure` probes which endpoint the key belongs to and
  # writes `$KIMI_CODE_HOME/config.toml`. Same pair the generic
  # fallback would build, spelled out so the mapping is documented.
  def to_env(%{kind: :kimi_api_key, value: v}), do: ["CAMELOT_SECRET_KIMI_API_KEY=#{v}"]

  def to_env(%{kind: :github_app_token, value: v}) do
    ["GH_TOKEN=#{v}", "GITHUB_TOKEN=#{v}"]
  end

  # No fresh token could be minted this session: blank GH_TOKEN/
  # GITHUB_TOKEN so `gh` can't reuse an expired token baked into the
  # container at start time (which 401s and reads as "no PR opened").
  def to_env(%{kind: :github_token_clear}) do
    ["GH_TOKEN=", "GITHUB_TOKEN="]
  end

  def to_env(%{kind: kind, value: v}) do
    ["CAMELOT_SECRET_#{String.upcase(Atom.to_string(kind))}=#{v}"]
  end
end
