defmodule BezgelorWorld.Quest.RockEmShockEmTest do
  @moduledoc """
  Player reports 1181, 1272 and 1402: "Rock 'Em Shock 'Em" (Quest2 9645, a Shade's Eve quest of
  level 10 in Thayd) cannot be handed in. Its one objective, 18500 ("Win Two Games", an
  ActivateEntity with no `data` and no TargetGroup), has a map marker, WorldLocation2 47258 in
  world 51 (Fortune's Ground, Thayd), and is done on arrival there
  (`ObjectiveRules.location_objective?/1`); the hand-in then names the Game Facilitator (Creature2
  65383), the quest's only giver and receiver, and no world had one. The quest repeats, and its
  Quest2 zone is no levelling zone, so the designed spawns left it out
  (`tools/designed_spawns/generate.py`, `PLACED_REPEATABLES` and `EXTRA_QUESTS`). The Facilitator
  now stands at the quest's receiver location, the same WorldLocation2 47258.
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorData.Store
  alias BezgelorWorld.DesignedSpawns
  alias BezgelorWorld.Quest.{Info, MemoryStore, ObjectiveRules, Relations}
  alias BezgelorWorld.Zone.Instance

  @quest 9645
  @objective 18_500
  @facilitator 65_383
  # WorldLocation2 47258: the quest's receiver location and the objective's marker.
  @marker {3895.358643, -858.588745, -1635.103394}
  # Thayd's Shade's Eve hub (Doctor Pryzraka's captured spawn), 190 m west of the marker.
  @hub {3705.0, -835.0, -1658.0}

  test "the quest's data: one objective done at the marker, handed in to the Game Facilitator" do
    {:ok, info} = Info.get(@quest)
    assert [%{id: @objective} = o] = info.objectives
    assert o.locations == [47_258]
    assert ObjectiveRules.location_objective?(o)

    assert {:ok, %{worldId: 51}} = Store.get_world_location(47_258)
    assert @facilitator in Relations.receivers(@quest)
  end

  test "the Game Facilitator stands at the quest's receiver location in world 51" do
    assert [s] = Enum.filter(DesignedSpawns.for_world(51), &(&1.creature_id == @facilitator))
    assert s.quest_id == @quest
    assert s.label =~ "WorldLocation2 47258"
    assert distance(List.to_tuple(s.position), @marker) < 1.0
  end

  describe "in Thayd (world 51)" do
    setup do
      id = 72_000 + System.unique_integer([:positive])
      MemoryStore.reset(id)
      on_exit(fn -> MemoryStore.reset(id) end)
      MemoryStore.save_quest(id, %{id: @quest, state: 1, flags: 2, objectives: [0], reset: nil})

      zone = start_zone(world_id: 51, instance_id: 820_000 + System.unique_integer([:positive]))
      {:ok, id: id, zone: zone}
    end

    test "a player who reaches the marker finds the Game Facilitator and hands the quest in", %{
      id: id,
      zone: zone
    } do
      assert [%{entity: %{position: position}}] = creatures_of(zone, @facilitator, @marker, 20.0)
      assert distance(position, @marker) < 1.0

      guid = enter(zone, connection(), id: id, position: @hub, character: [level: 10])

      Instance.player_moved(zone, guid, @marker, nil)

      assert eventually(fn -> get_in(MemoryStore.dump(id), [:quests, @quest, :state]) == 2 end, 5_000),
             "the objective was not done at its marker"

      Instance.quest_complete(zone, guid, @quest, 0, false)

      assert eventually(fn -> get_in(MemoryStore.dump(id), [:quests, @quest, :state]) == 3 end, 5_000),
             "the quest was not handed in to the Game Facilitator"
    end
  end

  defp distance({x1, y1, z1}, {x2, y2, z2}),
    do: :math.sqrt((x1 - x2) ** 2 + (y1 - y2) ** 2 + (z1 - z2) ** 2)
end
