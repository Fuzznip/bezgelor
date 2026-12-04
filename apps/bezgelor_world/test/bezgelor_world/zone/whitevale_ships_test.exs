defmodule BezgelorWorld.Zone.WhitevaleShipsTest do
  @moduledoc """
  A player report on 1.1.1: the 'Ship to Whitevale' terminal in Illium answered "Unable to transfer character
  to instance". The capital ships' InstancePortal rows name no world, and their activate spells are Activate
  only. The terminals are transport ships (`transport_ships.json`): the zone hands the prompt's yes to the
  player's connection as a portal click, and the portal travels to the ship's landing. Illium's (Creature2
  67494) lands at Palerock Post (WorldLocation2 32543), Thayd's (67490) at Thermock Hold (37803), the arrivals
  of the client's own 'Transportation' spells (Spell4 42153, 45066). They are not exit units, so a terminal
  has one destination.
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorWorld.Instances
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

  defp distance({x1, y1, z1}, {x2, y2, z2}),
    do: :math.sqrt((x1 - x2) ** 2 + (y1 - y2) ** 2 + (z1 - z2) ** 2)

  defp ride(world, creature_id, at, %{id: id}) do
    zone = start_zone(world_id: world, instance_id: 810_000 + System.unique_integer([:positive]))
    guid = enter(zone, connection(), id: id, position: at, character: [level: 30], health: 10_000)
    collect_packets(200)

    # ClientActivateUnitCast: the terminal's activate spell is a ClientSideInteraction (the yes/no
    # prompt), answered yes as the client's window would.
    Instance.activate_unit(zone, guid, unit(zone, creature_id, at), :cast, 1)

    receive do
      {:sent, :server_spell_start, <<cast_id::little-32, _::binary>>, _} ->
        Instance.client_side_interaction(zone, guid, cast_id, 3)
        Instance.client_side_interaction(zone, guid, cast_id, 1)
    after
      2_000 -> flunk("no spell start")
    end

    # The zone hands the click to the portal; it does not move the player through an exit unit.
    assert_receive {:connection_message, {:use_portal, _unit}}, 8_000
    refute_receive {:teleport_to, _}, 500

    assert {:ok, %{direction: :travel, to: location}} = Instances.portal(creature_id)
    location
  end

  test "Illium's Ship to Whitevale lands at Palerock Post", ctx do
    location = ride(22, 67_494, {-3464.3, -885.0, -559.5}, ctx)
    assert location.world_id == 51
    assert location.zone_id == 1151
    assert distance(location.position, {1779.948, -998.343, -734.381}) < 0.5
  end

  test "Thayd's Ship to Whitevale lands at Thermock Hold", ctx do
    location = ride(51, 67_490, {4039.0, -803.2, -2311.0}, ctx)
    assert location.world_id == 51
    assert location.zone_id == 1099
  end
end
