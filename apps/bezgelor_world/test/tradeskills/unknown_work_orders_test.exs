defmodule BezgelorWorld.Tradeskills.UnknownWorkOrdersTest do
  @moduledoc """
  Work orders with objective type 31 ask for an item the client does not name. Only those whose
  item is known are offered (none yet; GitHub issue 743 collects them); a crafted item credits
  them. One already in a log can be abandoned. Type 38 orders are not affected.
  """
  use ExUnit.Case, async: false

  alias BezgelorWorld.Quest.{Info, QuestLog, Relations}
  alias BezgelorWorld.Tradeskills.WorkOrders
  alias BezgelorWorld.Why.QuestRefusal

  # "Work Order: Novice Training Armor": one objective of type 31, data 381
  @unknown 10146
  @data 381
  # "Medishot Madness": ObtainSchematic (38)
  @obtain 6097
  # any schematic: a stand-in for "the known item" in these tests
  @schematic 5724

  defp ctx(quest_id) do
    {:ok, entry} = BezgelorData.Store.get_quest(quest_id)
    faction = if entry.questPlayerFactionEnum == 1, do: 166, else: 167
    visible = MapSet.new(Relations.givers(quest_id))

    %{visible_creatures: visible, level: 50, race: 1, class: 1, faction: faction, meets_prerequisite: fn _ -> true end, item: nil, now: ~U[2026-12-05 12:00:00Z]}
  end

  defp known!(map) do
    Application.put_env(:bezgelor_world, :work_order_items, map)
    on_exit(fn -> Application.delete_env(:bezgelor_world, :work_order_items) end)
  end

  test "an order whose item is unknown is refused, and says why" do
    assert {:error, :work_order_unknown} = QuestLog.accept(QuestLog.new(), @unknown, ctx(@unknown))
    assert QuestRefusal.text(:accept, :work_order_unknown, @unknown, %{}) =~ "work order"
  end

  test "none is known yet" do
    assert WorkOrders.known() == %{}
  end

  test "a type 38 order is offered as before" do
    assert {:ok, _, _} = QuestLog.accept(QuestLog.new(), @obtain, ctx(@obtain))
  end

  test "an order already in the log can be abandoned" do
    log = QuestLog.new([%{id: @unknown, state: 1, flags: 0, objectives: [0], reset: nil}])
    assert {:ok, log, _} = QuestLog.abandon(log, @unknown)
    assert QuestLog.quest_state(log, @unknown) == nil
  end

  test "every hidden order can be abandoned" do
    for q <- BezgelorData.Store.list(:quests), {:ok, info} <- [Info.get(q.id)], not WorkOrders.offered?(info) do
      refute Info.cannot_abandon?(info), "quest #{q.id}"
    end
  end

  test "an order with a known item is offered, and crafting that item completes it" do
    known!(%{@data => @schematic})
    assert {:ok, log, _} = QuestLog.accept(QuestLog.new(), @unknown, ctx(@unknown))

    assert WorkOrders.credits(@schematic) == [@data]
    assert WorkOrders.credits(@schematic + 1) == []

    assert {:ok, log, _} = QuestLog.objective_update(log, 31, @data, 1)
    assert QuestLog.quest_state(log, @unknown) == QuestLog.state(:achieved)
  end
end
