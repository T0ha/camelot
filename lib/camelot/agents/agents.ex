defmodule Camelot.Agents do
  @moduledoc """
  Domain for AI agent management and session tracking.
  """
  use Ash.Domain

  resources do
    resource Camelot.Agents.Agent do
      define(:get_agent_by_slug, action: :read, get_by: [:slug])
    end

    resource(Camelot.Agents.Session)
    resource(Camelot.Agents.UsagePolicy)
    resource(Camelot.Agents.UsageSnapshot)
  end

  @doc "See `Camelot.Agents.ModelAgents.agents_offering_model/2`."
  defdelegate agents_offering_model(model, user_id),
    to: Camelot.Agents.ModelAgents
end
