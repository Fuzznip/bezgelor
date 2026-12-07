defmodule BezgelorWorld.Zone.ReturnConsolesTest do
  @moduledoc """
  The consoles back to the starting zones, player reports 283, 1199, 1212, 1258: the Ship Controls in
  Tremor Ridge (Algoroc to the Northern Wilds, Creature2 45102) and the Transportation Console in
  Bloodfire Village (Deradune to Crimson Isle, 45366) asked "are you sure?" and did nothing: their
  activate spells are Activate only. Each now takes anyone to the starting zone's arrival
  (`objective_teleports.json`, a guessed landing: no table names it).
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorWorld.ObjectiveTeleports
  alias BezgelorWorld.Quest.MemoryStore
  alias BezgelorWorld.Zone.Instance

  setup do
    id = 73_000 + System.unique_integer([:positive])
    MemoryStore.reset(id)
    on_exit(fn -> MemoryStore.reset(id) end)
    {:ok, id: id}
  end

  defp unit(zone, creature_id, near) do
    assert [creature | _] = creatures_of(zone, creature_id, near, 30.0)
    creature.entity.guid
  end

  # ClientActivateUnitCast; the yes/no activate spell is answered yes as the client's window would.
  # The character is of the console's faction (Exile 167, Dominion 166): the town's guards leave it be.
  defp use_unit(world, creature_id, at, id, faction) do
    zone = start_zone(world_id: world, instance_id: 830_000 + System.unique_integer([:positive]))

    guid =
      enter(zone, connection(),
        id: id,
        position: at,
        character: [level: 12, faction_id: faction],
        health: 10_000
      )

    collect_packets(200)
    target = unit(zone, creature_id, at)

    Instance.activate_unit(zone, guid, target, :cast, 1)

    receive do
      {:sent, :server_spell_start, <<cast_id::little-32, _::binary>>, _} ->
        Instance.client_side_interaction(zone, guid, cast_id, 3)
        Instance.client_side_interaction(zone, guid, cast_id, 1)
    after
      2_000 -> flunk("no spell start")
    end
  end

  # Where the players of reports 1199 and 283 stood.
  for {name, world, creature, at, faction, to_world, to_position} <- [
        {"Tremor Ridge's Ship Controls take the player to the Northern Wilds", 51, 45_102,
         {3826.5, -998.6, -4482.3}, 167, 426, {4110.71, -658.6249, -5145.48}},
        {"Bloodfire Village's Transportation Console takes the player to Crimson Isle", 22,
         45_366, {-5749.3, -971.8, -614.4}, 166, 870, {-8261.398, -995.471, -242.3648}}
      ] do
    test name, %{id: id} do
      # Done with the starting zone: its last quest completed.
      MemoryStore.save_quest(id, %{id: 3963, state: 3, flags: 2, objectives: [1], reset: nil})

      MemoryStore.save_quest(id, %{
        id: 5594,
        state: 3,
        flags: 2,
        objectives: [1, 1, 1],
        reset: nil
      })

      use_unit(unquote(world), unquote(creature), unquote(Macro.escape(at)), id, unquote(faction))

      assert_receive {:teleport_to, location}, 6_000
      assert location.world_id == unquote(to_world)
      assert location.position == unquote(Macro.escape(to_position))
      refute_receive {:teleport_to, _}, 1_000
    end
  end

  test "they serve anyone: no quest in the log, or any" do
    for creature <- [45_102, 45_366] do
      assert %{quest: nil} = ObjectiveTeleports.exit_unit(creature, nil)
      assert %{quest: nil} = ObjectiveTeleports.exit_unit(creature, %{quests: %{}})
    end
  end
end
