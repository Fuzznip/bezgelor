defmodule BezgelorWorld.Quest.ReputationRewardTest do
  @moduledoc """
  The reputation a hand-in gives a player (`QuestLog.complete/5`), against hand-ins recorded on the
  live servers (docs/design/designed-values.md, "Quest reputation").
  """
  use ExUnit.Case, async: true

  alias BezgelorWorld.Quest.QuestLog

  @dominion 166
  @exile 167

  defp hand_in(quest_id, faction) do
    log = QuestLog.new([%{id: quest_id, state: 2, flags: 0, objectives: [], reset: nil}])

    {:ok, _log, events} =
      QuestLog.complete(log, quest_id, 0, false, %{scripted: true, faction: faction})

    for {:reputation, faction_id, amount} <- events, do: {faction_id, amount}
  end

  defp given(quest_id, faction), do: quest_id |> hand_in(faction) |> Map.new()

  test "a quest for both sides gives no reputation of the other side" do
    # 5588 A Frosty Request, 7419 On Record
    refute Map.has_key?(given(5588, @dominion), 905)
    refute Map.has_key?(given(5588, @exile), 919)
    refute Map.has_key?(given(7419, @exile), 922)
    assert %{909 => 147, 755 => 100} = given(7419, @exile)
  end
end
