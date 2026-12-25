defmodule Camelot.Agents.ModelAgentsTest do
  use Camelot.DataCase, async: true

  alias Camelot.Agents.Agent

  defp agent!(slug, models) do
    Ash.create!(Agent, %{
      slug: "#{slug}-#{System.unique_integer([:positive])}",
      name: slug,
      executable: slug,
      required_credential_kinds: [:generic],
      available_models: models
    })
  end

  test "agents_offering_model/2 returns matching agents sorted by slug" do
    user = user!()
    b = agent!("bb", ["ma-1"])
    a = agent!("aa", ["ma-1", "ma-2"])
    agent!("cc", [])
    agent!("dd", ["ma-3"])

    assert Enum.map(Camelot.Agents.agents_offering_model("ma-1", user.id), & &1.id) ==
             [a.id, b.id]

    assert [%{id: id}] = Camelot.Agents.agents_offering_model("ma-2", user.id)
    assert id == a.id
    assert Camelot.Agents.agents_offering_model("nope", user.id) == []
  end
end
