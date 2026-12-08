defmodule BezgelorProtocol.NetworkItemLevelTest do
  @moduledoc """
  An item is sent with its Item2 PowerLevel as EffectiveItemLevel. The client averages that over an
  inspected player's equipped items for `Unit:GetEffectiveItemLevel` (WildStar64 `0x1403deff0`), so
  with 0 every other player read item level 0.
  """
  use ExUnit.Case, async: true

  alias BezgelorProtocol.Packets.World.NetworkItem

  # A starter chest piece, PowerLevel 2.
  @chest 81_359

  defp stored(item_id),
    do: %{id: 1, item_id: item_id, container_type: :equipped, slot: 0, quantity: 1, charges: 0, durability: 100}

  test "an item carries its power level as its effective item level" do
    {:ok, %{power_level: level}} = BezgelorData.Store.get(:items, @chest)
    assert level > 0
    assert NetworkItem.from_db(stored(@chest)).effective_item_level == level
  end

  test "an unknown item gets 0" do
    assert NetworkItem.item_level(999_999_999) == 0
  end
end
