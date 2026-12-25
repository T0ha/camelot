defmodule Camelot.Accounts.UserCredentials do
  @moduledoc """
  Answers which credential kinds a user holds, and whether they cover
  what an agent CLI needs to authenticate.

  Separate from `Camelot.Accounts.Credential` because that module is
  Ash DSL only. It is the read side of the same constraint
  `CamelotWeb.Onboarding.agent_key?/1` documents: `Credential` runs
  with `authorizers: []`, so the `user_id` filter in `held_kinds/1`
  *is* the access control — never drop it. Only `:kind` is selected,
  so the encrypted `:value` is never decrypted to answer a question
  about mere presence.

  Both predicates degrade *open*: an agent declaring no kinds, and a
  form with no agent picked yet, are covered. The point is to name a
  missing key before a run starts, not to invent a requirement.
  """
  alias Camelot.Accounts.Credential
  alias Camelot.Accounts.User
  alias Camelot.Agents.Agent

  require Ash.Query

  @doc "The credential kinds `user` currently holds."
  @spec held_kinds(User.t()) :: MapSet.t(atom())
  def held_kinds(%User{id: user_id}) do
    Credential
    |> Ash.Query.filter(user_id == ^user_id)
    |> Ash.Query.select([:kind])
    |> Ash.read!()
    |> MapSet.new(& &1.kind)
  end

  @doc """
  The kinds `agent` requires that `held` doesn't cover.

  A `nil` agent — nothing picked in the form yet — is missing nothing:
  that is the form's own `required` error to report, not a credential
  problem.
  """
  @spec missing_kinds(MapSet.t(atom()), Agent.t() | nil) :: [atom()]
  def missing_kinds(_held, nil), do: []

  def missing_kinds(held, %Agent{required_credential_kinds: kinds}) do
    Enum.reject(kinds, &MapSet.member?(held, &1))
  end

  @doc """
  Whether `held` satisfies every kind `agent` requires.

  An agent that declares none is always covered — `required_credential_kinds`
  describes what the CLI needs mounted, and a CLI that needs nothing
  mounted is one the user can always pick.
  """
  @spec covered?(MapSet.t(atom()), Agent.t() | nil) :: boolean()
  def covered?(held, agent), do: missing_kinds(held, agent) == []

  @doc """
  `user_id`'s credentials of `kind`, newest first.

  A legacy account may hold several of one kind: the identity
  `[:user_id, :kind, :name]` does not stop duplicates while `name` is
  `nil`, because Postgres treats NULLs as distinct.
  """
  @spec of_kind(String.t(), atom()) :: [Credential.t()]
  def of_kind(user_id, kind) do
    Credential
    |> Ash.Query.filter(user_id == ^user_id and kind == ^kind)
    |> Ash.Query.sort(inserted_at: :desc)
    |> Ash.read!()
  end

  @doc """
  The credential a save of `kind` for `user_id` should write to: the
  newest one held, or `nil` when there is none yet.

  Every place that saves a key goes through this, so a second save —
  from a stale tab, say — replaces the value rather than adding a row
  the runner would never read (`Credential.for_user_and_kind/3` picks
  the oldest).
  """
  @spec upsert_target(String.t(), atom()) :: Credential.t() | nil
  def upsert_target(user_id, kind) do
    user_id
    |> of_kind(kind)
    |> List.first()
  end

  @doc """
  Sets `user_id`'s key of `kind` to `value`, updating the newest
  existing credential of that kind or creating the first one.
  """
  @spec upsert_key(String.t(), atom(), String.t()) ::
          {:ok, Credential.t()} | {:error, Ash.Error.t()}
  def upsert_key(user_id, kind, value) do
    case upsert_target(user_id, kind) do
      nil ->
        Ash.create(Credential, %{
          user_id: user_id,
          kind: kind,
          name: nil,
          value: value
        })

      %Credential{} = newest ->
        Ash.update(newest, %{value: value}, action: :update)
    end
  end
end
