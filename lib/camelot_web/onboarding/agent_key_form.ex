defmodule CamelotWeb.Onboarding.AgentKeyForm do
  @moduledoc """
  The agent key form the setup guide renders for its
  `:claude_token` step, so a new user can add a key without
  leaving the guide.

  It saves through the same upsert as `/profile/api-keys`
  (`Camelot.Accounts.UserCredentials.upsert_target/2`): the first
  key of a kind goes through `Camelot.Accounts.Credential` `:create`,
  a later one updates the newest held. It offers only the
  kinds that complete the step
  (`CamelotWeb.Onboarding.agent_key_kinds/0`). The create action
  itself accepts every kind — the account's own SSH key
  included — so the kind arriving off the wire is checked here
  and anything else is blanked, which the action then rejects as
  missing.

  `Credential` runs with `authorizers: []`, so the owner is never
  taken from the submitted params: `user_id` is set from the
  signed-in user, and only `kind` and `value` are let through.
  """
  alias AshPhoenix.Form
  alias Camelot.Accounts.Credential
  alias Camelot.Accounts.User
  alias Camelot.Accounts.UserCredentials
  alias CamelotWeb.Onboarding

  @as "credential"

  @doc "A blank form, with the first agent key kind preselected."
  @spec new() :: Phoenix.HTML.Form.t()
  def new do
    Credential
    |> Form.for_create(:create,
      as: @as,
      params: %{"kind" => default_kind()}
    )
    |> Phoenix.Component.to_form()
  end

  @doc """
  Saves `user`'s key from the submitted `params`: creates the
  first credential of the kind, or replaces the value of the newest
  one already held.

  On failure the returned form carries the errors to render.
  """
  @spec submit(map(), User.t()) ::
          {:ok, Credential.t()} | {:error, Phoenix.HTML.Form.t()}
  def submit(params, %User{id: user_id}) do
    params
    |> fetch_kind()
    |> upsert_target(user_id)
    |> submit_to(params, user_id)
    |> to_result()
  end

  @doc """
  The bounded `kind` property for a capture: the submitted kind
  when the guide offers it, `"unknown"` otherwise — never the raw
  string a client sent.
  """
  @spec kind_property(map()) :: String.t()
  def kind_property(params) do
    case fetch_kind(params) do
      {:ok, kind} -> kind
      :error -> "unknown"
    end
  end

  @doc """
  Names of the fields that failed on `form`, sorted and without
  duplicates. Field names come from the resource, so the list is
  bounded and never carries a submitted value.
  """
  @spec error_fields(Phoenix.HTML.Form.t()) :: [String.t()]
  def error_fields(form) do
    form
    |> error_messages()
    |> Enum.map(fn {field, _message} -> to_string(field) end)
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc "`{field, message}` pairs to show under the form."
  @spec error_messages(Phoenix.HTML.Form.t()) :: [{atom(), String.t()}]
  def error_messages(form), do: Form.errors(form)

  @doc "Wire values of the kinds the guide offers."
  @spec kind_values() :: [String.t()]
  def kind_values, do: Enum.map(Onboarding.agent_key_kinds(), &Atom.to_string/1)

  # A kind the user already holds updates its newest credential, the
  # same upsert `/profile/api-keys` does: a plain create from a stale
  # tab would add a second row the runner never reads.
  defp upsert_target({:ok, kind}, user_id) do
    UserCredentials.upsert_target(user_id, kind_atom(kind))
  end

  defp upsert_target(:error, _user_id), do: nil

  defp submit_to(nil, params, user_id) do
    Credential
    |> Form.for_create(:create, as: @as)
    |> Form.submit(params: credential_params(params, user_id))
  end

  defp submit_to(%Credential{} = existing, params, _user_id) do
    existing
    |> Form.for_update(:update, as: @as)
    |> Form.submit(params: %{"value" => Map.get(params, "value", "")})
  end

  defp to_result({:ok, %Credential{} = credential}), do: {:ok, credential}

  defp to_result({:error, form}) do
    {:error, Phoenix.Component.to_form(form)}
  end

  defp credential_params(params, user_id) do
    %{
      "kind" => kind_or_blank(params),
      "value" => Map.get(params, "value", ""),
      "user_id" => user_id
    }
  end

  defp kind_or_blank(params) do
    case fetch_kind(params) do
      {:ok, kind} -> kind
      :error -> ""
    end
  end

  # Kinds come off the wire as strings: match against the offered
  # list rather than converting client input to an atom.
  defp fetch_kind(%{"kind" => kind}) do
    if Enum.member?(kind_values(), kind) do
      {:ok, kind}
    else
      :error
    end
  end

  defp fetch_kind(_params), do: :error

  defp kind_atom(kind) do
    Enum.find(Onboarding.agent_key_kinds(), &(Atom.to_string(&1) == kind))
  end

  defp default_kind, do: hd(kind_values())
end
