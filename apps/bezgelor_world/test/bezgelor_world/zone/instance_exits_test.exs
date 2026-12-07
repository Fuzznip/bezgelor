defmodule BezgelorWorld.Zone.InstanceExitsTest do
  @moduledoc """
  The ways out of the dungeons, adventures, raids and expeditions, over the data: every exit portal the
  instance data names (`instances/*.json`, `exit_portal`) stands in its instance where the data puts it, is a
  portal the server takes a player out through (walked into, with a trigger no smaller than the unit's drawn
  size; or clicked), and leads out to the instance's entrance in the open world. And every dungeon, adventure
  and raid has a way out that stands from the start, before the first pull.

  Stormtalon's Lair (the owner on vm1, 2026-12-06: "In STL I couldn't leave via the portal"): the client draws a
  portal by the start (map props 154857 Instance_Portal_GRY and 154856 Instance_Vortex_BLU), whose unit is the
  Out portal 23701 (InstancePortal 14, type 2: walked into). The data had no unit there; its only exit (40770)
  appears after Stormtalon, at the far end. The owner walked about the start for two minutes and the log has no
  `[Portal]` line at all: the world had no walk-in pad to step into or pass by.
  """
  use ExUnit.Case, async: true

  alias BezgelorWorld.Instances
  alias BezgelorWorld.Spell.Unit
  alias BezgelorWorld.Zone.PortalPads

  @kinds ["dungeon", "adventure", "raid", "expedition"]
  # Kinds a group must be able to leave from the start (an expedition ends in its own way).
  @from_the_start ["dungeon", "adventure", "raid"]
  # How far a spawn may stand from the place the instance data gives its exit.
  @placed_within 5.0
  # How far from the open-world entrance (its unit or a trigger where players stand) a way out may land.
  @lands_within 15.0

  defp instances, do: Enum.filter(BezgelorData.Instances.all(), &(&1["kind"] in @kinds))

  defp exits(instance), do: Enum.filter(instance["entrances"] || [], &(&1["kind"] == "exit_portal"))

  defp label(i), do: "#{i["slug"]} (#{i["world_id"]})"

  defp distance({ax, ay, az}, {bx, by, bz}), do: :math.sqrt((ax - bx) ** 2 + (ay - by) ** 2 + (az - bz) ** 2)
  defp vec([x, y, z]), do: {x / 1, y / 1, z / 1}

  test "the Out portal of Stormtalon's Lair stands on the portal drawn by the start, walked into, and leads to Galeras" do
    stl = BezgelorData.Instances.for_world(382)
    out = Enum.find(exits(stl), &(&1["creature_id"] == 23_701))
    assert out, "Stormtalon's Lair names no Out portal (23701)"

    assert Enum.any?(
             BezgelorData.Instances.spawns(stl, :normal),
             &(&1.creature_id == 23_701 and &1.phase == 0 and distance(&1.position, {34.52, 21.72, -15.59}) < 1.0)
           ),
           "23701 does not stand from the start on the drawn portal (34.5, 21.7, -15.6)"

    assert PortalPads.walk_in?(23_701)
    assert {:ok, %{direction: :exit}} = Instances.portal(23_701)
    assert [%{position: {_, 13.33, _}, radius: 2.5}] = PortalPads.triggers_of(23_701)

    back = Instances.default_return(382, %{})
    assert back.world_id == 51
  end

  test "every exit portal stands in its instance where the data puts it" do
    missing =
      for i <- instances(),
          e <- exits(i),
          spawns = BezgelorData.Instances.spawns(i, :normal),
          not (e["world_id"] in [nil, i["world_id"]] and
                 Enum.any?(spawns, fn s ->
                   s.creature_id == e["creature_id"] and
                     (not is_list(e["position"]) or distance(s.position, vec(e["position"])) <= @placed_within)
                 end)),
          do: "#{label(i)}: exit #{e["creature_id"]}"

    assert missing == [], "exits with no unit in their instance: #{inspect(missing)}"
  end

  test "every exit portal takes a player out: an exit portal, walked into with a trigger as wide as the unit, or clicked" do
    unusable =
      for i <- instances(),
          e <- exits(i),
          c = e["creature_id"],
          why = unusable(c),
          do: "#{label(i)}: exit #{c} #{why}"

    assert unusable == [], "exits that cannot take a player out: #{inspect(unusable)}"
  end

  defp unusable(c) do
    cond do
      not match?({:ok, %{direction: :exit}}, Instances.portal(c)) -> "is not an exit portal (#{inspect(Instances.portal(c))})"
      PortalPads.clickable_portal?(c) -> nil
      not PortalPads.walk_in?(c) -> "is neither clicked nor walked into"
      PortalPads.radius_of(c) < Unit.hit_radius(c) -> "has a trigger (#{PortalPads.radius_of(c)} m) smaller than its unit (#{Unit.hit_radius(c)} m)"
      true -> nil
    end
  end

  test "every way out leads to the instance's entrance in the open world" do
    astray =
      for i <- instances(),
          exits(i) != [],
          entrances = Enum.filter(i["entrances"] || [], &(&1["kind"] == "open_world_portal" and is_list(&1["position"]))),
          back = Instances.default_return(i["world_id"], %{}),
          not Enum.any?(entrances, fn e ->
            places = [vec(e["position"]) | for(t <- e["triggers"] || [], do: vec(t["position"]))]
            back.world_id == e["world_id"] and Enum.any?(places, &(distance(&1, back.position) <= @lands_within))
          end),
          do: "#{label(i)} -> world #{back.world_id} #{inspect(back.position)}"

    assert astray == [], "exits that do not lead to their entrance: #{inspect(astray)}"
  end

  test "every dungeon, adventure and raid has a way out that stands from the start" do
    none =
      for i <- instances(),
          i["kind"] in @from_the_start,
          ids = MapSet.new(exits(i), & &1["creature_id"]),
          not Enum.any?(BezgelorData.Instances.spawns(i, :normal), &(MapSet.member?(ids, &1.creature_id) and &1.phase == 0)),
          do: label(i)

    assert none == [], "no way out from the start: #{inspect(none)}"
  end
end
