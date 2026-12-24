defmodule BezgelorWorld.Zone.CrashedShipPodsTest do
  @moduledoc """
  "Freedom" (Exile 8097, Dominion 7683): somebody comes out of an opened cryo pod
  (`BezgelorWorld.Scripts.CrashedShipPods`).
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorData.Store
  alias BezgelorWorld.Quest.MemoryStore
  alias BezgelorWorld.Scripts.CrashedShipPods

  for {%{quest: quest} = ship, faction, at} <-
        Enum.zip([CrashedShipPods.ships(), [167, 166], [{1906.0, -1535.0, -4075.0}, {1406.0, -1535.0, -4075.0}]]) do
    test "#{quest}: opened pods let out freed people and enemies, each at its own pod" do
      ship = unquote(Macro.escape(ship))
      at = unquote(Macro.escape(at))
      id = 77_300 + System.unique_integer([:positive])
      MemoryStore.reset(id)
      on_exit(fn -> MemoryStore.reset(id) end)
      MemoryStore.save_quest(id, %{id: ship.quest, state: 1, flags: 2, objectives: [0, 0], reset: nil})

      zone =
        start_zone(
          world_id: 1061,
          instance_id: 867_000 + System.unique_integer([:positive]),
          scripts: [{:map, 1061, CrashedShipPods, nil}]
        )

      guid =
        enter(zone, connection(),
          id: id,
          position: at,
          character: [level: 48, faction_id: unquote(faction), race: 1],
          health: 5_000_000
        )

      freed = Enum.map(ship.freed, &elem(&1, 0))
      who = freed ++ ship.corrupted
      count = fn -> Enum.sum(for c <- who, do: length(creatures_of(zone, c, at, 60.0))) end
      before = count.()

      pods = creatures_of(zone, ship.upright, at, 80.0) ++ creatures_of(zone, ship.lying, at, 80.0)
      assert length(pods) == 15

      for pod <- pods do
        Instance.player_relocated(zone, guid, pod.entity.position, nil)
        Instance.activate_unit(zone, guid, pod.entity.guid, :plain)
      end

      assert eventually(fn -> count.() == before + 15 end, 15_000)
    end
  end

  test "a used pod stays open before the player, and its line comes over the Datachron" do
    [ship | _] = Enum.filter(CrashedShipPods.ships(), &(&1.quest == 8097))
    id = 77_300 + System.unique_integer([:positive])
    MemoryStore.reset(id)
    on_exit(fn -> MemoryStore.reset(id) end)
    MemoryStore.save_quest(id, %{id: 8097, state: 1, flags: 2, objectives: [0, 0], checklist: %{}, reset: nil})
    at = {1906.0, -1535.0, -4075.0}

    zone =
      start_zone(
        world_id: 1061,
        instance_id: 867_000 + System.unique_integer([:positive]),
        scripts: [{:map, 1061, CrashedShipPods, nil}]
      )

    guid =
      enter(zone, connection(),
        id: id,
        position: at,
        character: [level: 48, faction_id: 167, race: 1],
        health: 5_000_000
      )

    [pod | _] = creatures_of(zone, ship.upright, at, 80.0)
    unit = pod.entity.guid
    Instance.player_relocated(zone, guid, pod.entity.position, nil)
    # Used as the client does, by the pod's own spell.
    Instance.activate_unit(zone, guid, unit)

    # (ChatChannelType 23 is the packet's first 14 bits.)
    <<23, 0, _::binary>> = await_packet(:server_chat, 10_000)
    # Gone at once, the closed prop of the map would show in its place.
    assert_receive {:connection_message, {:hide_creature_later, ^unit}}, 10_000
    assert eventually(fn -> hd(MemoryStore.dump(id).quests[8097].objectives) == 1 end, 5_000)
  end

  test "everybody who can come out, and every line, is in the client's tables" do
    for ship <- CrashedShipPods.ships(), {creature, lines} <- ship.freed ++ Enum.map(ship.corrupted, &{&1, []}) do
      assert {:ok, _} = Store.get_creature_full(creature)
      for line <- lines, do: assert(is_binary(BezgelorData.Names.text(line)))
    end
  end
end
