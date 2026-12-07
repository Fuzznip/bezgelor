defmodule BezgelorWorld.Tradeskills.WorkOrders do
  @moduledoc """
  The work orders with objective type 31. Their objective text is empty in the client and the
  objective's data matches no client table: which item each one asked for was evidently held by
  the retail server. Such an order is offered only when its item is known (`known/0`), and then a
  craft of that item credits it (`credits/1`). One whose item we do not know is refused; one
  already in a log can be abandoned. GitHub issue 743 collects the missing items.

  `known/0` is `%{objective data => schematic id}` and is empty: for none of the 260 orders do we
  have both the item and the count. An entry only fits an order the client counts as one craft
  (its objective count is 1). Orders of other types (38, 33) are not concerned.
  """

  alias BezgelorWorld.Quest.Info

  @type_31 31
  @known %{}

  @doc "The orders whose item is known: `%{objective data => schematic id}`."
  @spec known() :: %{non_neg_integer() => non_neg_integer()}
  def known, do: Application.get_env(:bezgelor_world, :work_order_items, @known)

  @doc "Is the quest one we can offer: no type 31 objective, or the item of each is known?"
  @spec offered?(Info.t()) :: boolean()
  def offered?(%{objectives: objectives}) do
    known = known()
    Enum.all?(objectives, &(&1.type != @type_31 or Map.has_key?(known, &1.data)))
  end

  @doc "The type 31 objective data values a craft of `schematic_id` credits."
  @spec credits(non_neg_integer()) :: [non_neg_integer()]
  def credits(schematic_id), do: for({data, ^schematic_id} <- known(), do: data)
end
