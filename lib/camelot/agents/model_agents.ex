defmodule Camelot.Agents.ModelAgents do
  @moduledoc """
  Finds the agents that offer a given model to a user, using the same
  model list the task form offers (`Camelot.Agents.ModelDiscovery`).
  """
  alias Camelot.Agents.Agent
  alias Camelot.Agents.ModelDiscovery

  require Ash.Query

  @doc """
  Every agent (sorted by slug) paired with the models it offers
  `user_id`. Agents offering no models are omitted.
  """
  @spec models_by_agent(String.t()) :: [{Agent.t(), [String.t()]}]
  def models_by_agent(user_id) do
    Agent
    |> Ash.Query.sort(:slug)
    |> Ash.read!(authorize?: false)
    |> Enum.map(&{&1, ModelDiscovery.models_for(&1, user_id)})
    |> Enum.reject(fn {_agent, models} -> models == [] end)
  end

  @doc """
  The agents (sorted by slug) that offer `model` to `user_id`.
  """
  @spec agents_offering_model(String.t(), String.t()) :: [Agent.t()]
  def agents_offering_model(model, user_id) do
    user_id
    |> models_by_agent()
    |> offering(model)
  end

  @doc """
  Filters a `models_by_agent/1` listing down to the agents offering
  `model`.
  """
  @spec offering([{Agent.t(), [String.t()]}], String.t()) :: [Agent.t()]
  def offering(listing, model) do
    for {agent, models} <- listing, model in models, do: agent
  end
end
