defmodule BezgelorWorld.Zone.WhitevaleShipsTest do
  @moduledoc """
  The capital ships to Whitevale. Their InstancePortal rows name no world and their activate spells are
  Activate only, so the landing is the server's: `transport_ships.json` (#631) gives Illium's ship
  (Creature2 67494) WorldLocation2 32543 and Thayd's (67490) WorldLocation2 37803. This replaces the 1.1.2
  exit units of `objective_teleports.json`, which landed both in Prosperity Junction. The click goes through
  the instance portal: one move, to the table's landing.
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorProtocol.Teleport
  alias BezgelorWorld.{Instances, ObjectiveTeleports}
  alias BezgelorWorld.Quest.MemoryStore
  alias BezgelorWorld.Zone.Instance

  setup do
    id = 71_000 + System.unique_integer([:positive])
    MemoryStore.reset(id)
    on_exit(fn -> MemoryStore.reset(id) end)
    {:ok, id: id}
  end

  defp unit(zone, creature_id, near) do
    assert [creature | _] = creatures_of(zone, creature_id, near, 30.0)
    creature.entity.guid
  end

  # The click: the activate spell is a yes/no prompt, answered yes as the client's window would; the zone then
  # hands the unit to the connection's instance portal.
  defp click(world, creature_id, at, %{id: id}) do
    zone = start_zone(world_id: world, instance_id: 810_000 + System.unique_integer([:positive]))
    guid = enter(zone, connection(), id: id, position: at, character: [level: 30], health: 10_000)
    collect_packets(200)
    ship = unit(zone, creature_id, at)

    Instance.activate_unit(zone, guid, ship, :cast, 1)

    receive do
      {:sent, :server_spell_start, <<cast_id::little-32, _::binary>>, _} ->
        Instance.client_side_interaction(zone, guid, cast_id, 3)
        Instance.client_side_interaction(zone, guid, cast_id, 1)
    after
      2_000 -> flunk("no spell start")
    end

    assert_receive {:connection_message, {:use_portal, ^ship}}, 8_000
    # The 1.1.2 exit unit no longer moves the player as well.
    refute_receive {:teleport_to, _}, 500
  end

  for {name, world, creature, at, location_id} <- [
        {"Illium", 22, 67_494, {-3464.3, -885.0, -559.5}, 32_543},
        {"Thayd", 51, 67_490, {4039.0, -803.2, -2311.0}, 37_803}
      ] do
    test "#{name}'s ship to Whitevale lands on WorldLocation2 #{location_id}", ctx do
      assert ObjectiveTeleports.exit_unit(unquote(creature), nil) == nil
      assert {:ok, location} = Teleport.world_location(unquote(location_id))
      assert location.world_id == 51

      assert {:ok, %{direction: :travel, to: to}} = Instances.portal(unquote(creature))
      assert Map.delete(to, :world_change) == location
      click(unquote(world), unquote(creature), unquote(Macro.escape(at)), ctx)
    end
  end

  # Thayd and Whitevale are both world 51, so Thayd's ship was the one ship moved by the in-world relocate
  # (ServerLoadingScreen, no world change). The client dropped 5 and 14 s after that arrival in 2 of 3 trips
  # (vm1, 2026-12-05 and 12-06); the ships that change worlds (Northern Wastes, Arcterra, Crimson Badlands,
  # Illium's ship to Whitevale) did not. Its landing, and the way back from it, take the full world change.
  for creature <- [67_490, 46_185] do
    test "the Thayd-Whitevale ship #{creature} moves the player by a full world change" do
      assert %{to: to} = BezgelorWorld.TransportShips.get(unquote(creature))
      assert to.world_id == 51
      assert to[:world_change] == true

      session = %{world_id: 51, entity_guid: 1, instance_id: 1}
      refute Teleport.in_world?(session, to)
    end
  end

  test "the ships to other worlds are unchanged" do
    for creature <- [67_494, 67_489, 67_480] do
      assert %{to: to} = BezgelorWorld.TransportShips.get(creature)
      refute Map.has_key?(to, :world_change)
    end
  end
end
