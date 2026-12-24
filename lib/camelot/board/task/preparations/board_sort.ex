defmodule Camelot.Board.Task.Preparations.BoardSort do
  @moduledoc """
  Sorts the `:board` read by its `sort`/`dir` arguments, in Postgres.

  Cards with no value for the key (no agent, no model) always go last,
  whichever the direction. Ties are broken by the newest update, then
  by id, so a Done page is stable between reads. Names and titles are
  compared case-insensitively.
  """
  use Ash.Resource.Preparation

  require Ash.Sort

  @impl true
  @spec prepare(Ash.Query.t(), keyword(), Ash.Resource.Preparation.Context.t()) ::
          Ash.Query.t()
  def prepare(query, _opts, _context) do
    key = sort_key(Ash.Query.get_argument(query, :sort))
    order = nils_last(Ash.Query.get_argument(query, :dir))

    Ash.Query.sort(query, [{key, order}, {:updated_at, :desc}, {:id, :asc}])
  end

  @spec sort_key(atom()) :: atom() | Ash.Query.Calculation.t()
  defp sort_key(:start), do: :started_on
  defp sort_key(:model), do: :effective_model
  defp sort_key(:title), do: Ash.Sort.expr_sort(string_downcase(title), :string)
  defp sort_key(:project), do: Ash.Sort.expr_sort(string_downcase(project.name), :string)
  defp sort_key(:agent), do: Ash.Sort.expr_sort(string_downcase(agent.name), :string)
  defp sort_key(_updated_at), do: :updated_at

  @spec nils_last(atom()) :: :asc_nils_last | :desc_nils_last
  defp nils_last(:asc), do: :asc_nils_last
  defp nils_last(_desc), do: :desc_nils_last
end
