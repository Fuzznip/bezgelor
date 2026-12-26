defmodule BezgelorWorld.PrimalFireZoneTest do
  @moduledoc """
  The Chamber of Primal Fire (WorldZone 2861) in the Nursery of Blighthaven, where "Braving the Elements" (9016) gives a
  protection from the burning lava that lasts only inside the Nursery (zone 4310).

  The chamber lies 430 m under the edge of two of the map's zones: 2874, a parent of it, and 4152, which is not. The
  client reports 2861 at the door and nothing more while the player stays, so the server has to keep that word under
  4152 too. The chamber's own marker says how large it is: WorldLocation2, 88 m about (2243.6, -1259.3, -7006.7).

  The tests need the generated NewCentral zone map (`BEZGELOR_TERRAIN_DIR`) and skip without it.
  """
  use ExUnit.Case, async: false

  alias BezgelorData.ZoneMap
  alias BezgelorProtocol.WorldZone

  @world 1061
  @fire 2_861
  @air 2_862
  @nursery 4_310
  @above 4_152

  # The south room, where the pad arrives (a marker of 2861), and the lava at the chamber's far side of the map's edge.
  @south_room {2189.3, -1257.7, -6862.7}
  @lava {2238.7, -1259.5, -6981.8}

  defp map?, do: ZoneMap.available?(@world)

  defp state(position, zone_id) do
    %{
      session_data: %{
        world_id: @world,
        entity: %{position: position},
        zone_id: zone_id,
        character_name: "Tester"
      }
    }
  end

  # Every step of 2 m on the straight way, the zone after each.
  defp walk(state, {x, y, z}, {tx, ty, tz}) do
    steps = ceil(:math.sqrt((tx - x) ** 2 + (tz - z) ** 2) / 2.0)

    Enum.map_reduce(1..steps, state, fn n, state ->
      at = {x + (tx - x) * n / steps, y + (ty - y) * n / steps, z + (tz - z) * n / steps}
      state = WorldZone.moved(put_in(state.session_data.entity.position, at), at)
      {state.session_data.zone_id, state}
    end)
  end

  @tag :terrain
  test "the map gives a zone beside the chamber's over part of it" do
    if map?() do
      assert {:ok, @above} = ZoneMap.zone_at(@world, @south_room)
      assert {:ok, @above} = ZoneMap.zone_at(@world, {2238.0, -1259.5, -6950.0})
      refute @above in WorldZone.ancestors(@fire)
      assert @nursery in WorldZone.ancestors(@fire)
    end
  end

  @tag :terrain
  test "the client's report of the chamber holds on the whole way into the lava and across the room" do
    if map?() do
      inside = WorldZone.reported(state(@south_room, 2_857), 2_857, @fire)
      assert inside.session_data.zone_id == @fire

      {zones, inside} = walk(inside, @south_room, @lava)
      assert Enum.uniq(zones) == [@fire]

      for far <- [
            {2243.6, -1259.3, -6922.0},
            {2320.0, -1259.3, -6975.0},
            {2175.0, -1259.3, -6960.0},
            {2243.6, -1259.3, -7090.0}
          ] do
        {zones, _} = walk(inside, @lava, far)
        assert Enum.uniq(zones) == [@fire], "on the way to #{inspect(far)}"
      end
    end
  end

  @tag :terrain
  test "a report from inside the chamber's marker is taken (a log-in in the lava)" do
    if map?() do
      at = {2238.0, -1259.5, -6945.0}
      refute WorldZone.marker_here?(@world, @fire, at)
      taken = WorldZone.reported(state(at, @above), 0, @fire)
      assert taken.session_data.zone_id == @fire
    end
  end

  @tag :terrain
  test "the word ends outside: on the ground above, and with the client's next report" do
    if map?() do
      inside = WorldZone.reported(state(@south_room, 2_857), 2_857, @fire)

      # The same place on the map, 420 m higher.
      ground = {2189.3, -829.9, -6862.7}
      risen = put_in(inside.session_data.entity.position, ground)
      out = WorldZone.moved(risen, {2195.0, -829.9, -6862.7})
      assert out.session_data.zone_id == @above
      refused = WorldZone.reported(state(ground, @above), @above, @fire)
      assert refused.session_data.zone_id == @above

      door = {1900.5, -1257.7, -7154.0}
      next = put_in(inside.session_data.entity.position, door)
      assert WorldZone.reported(next, @fire, @air).session_data.zone_id == @air
    end
  end

  @tag :terrain
  test "the zone comes back by itself after a stay beyond the reach of the markers" do
    if map?() do
      inside = WorldZone.reported(state(@south_room, 2_857), 2_857, @fire)
      # Where a captured unit stands in the east of the south room, 43 m from the pad's marker.
      east = {2231.0, -1260.0, -6872.0}
      {_, inside} = walk(inside, @south_room, east)
      {zones, _} = walk(inside, east, {2234.0, -1259.5, -6966.0})
      assert List.last(zones) == @fire
      # From the edge of the 88 m circle, 47 m before the end, it is the chamber's at every step (2 m each).
      assert zones |> Enum.reverse() |> Enum.take_while(&(&1 == @fire)) |> length() >= 20
    end
  end

  @tag :terrain
  test "a report made between the markers is taken as soon as it fits" do
    if map?() do
      gap = {2225.0, -1260.0, -6901.0}
      refused = WorldZone.reported(state(gap, @above), 0, @fire)
      assert refused.session_data.zone_id == @above

      {zones, _} = walk(refused, gap, {2234.0, -1259.5, -6966.0})
      assert List.last(zones) == @fire
    end
  end

  @tag :terrain
  test "a report of the next interior, made before its door, wins over the last one" do
    # "A Taste of Augmentation" (6971): Essential Reactor Entrance (1780) and Room (380), markers 23 m apart.
    if ZoneMap.available?(51) do
      # WorldLocation2 26554 and 26553
      entrance = {2545.522, -1205.981, -1664.326}
      room = {2545.636, -1205.77, -1641.227}
      start = state(entrance, 0)
      inside = WorldZone.reported(put_in(start.session_data.world_id, 51), 0, 1_780)
      assert inside.session_data.zone_id == 1_780

      {x, y, z} = entrance
      {rx, ry, rz} = room
      # 15 m before the room's marker.
      at = 1.0 - 15.0 / :math.sqrt((rx - x) ** 2 + (ry - y) ** 2 + (rz - z) ** 2)
      door = {x + (rx - x) * at, y + (ry - y) * at, z + (rz - z) * at}

      {_, inside} = walk(inside, entrance, door)
      inside = WorldZone.reported(inside, 1_780, 380)
      {zones, _} = walk(inside, door, room)
      assert List.last(zones) == 380
    end
  end

  @tag :terrain
  test "a wide marker on open ground takes nothing from the map" do
    if map?() do
      # A marker of 1848 with a radius of 18.4 m, and a place 16.5 m from it over the border to 1847.
      marker = {1873.2, -955.8, 3892.1}
      over = {1861.5, -955.8, 3903.8}
      assert {:ok, 1_848} = ZoneMap.zone_at(@world, marker)
      assert {:ok, 1_847} = ZoneMap.zone_at(@world, over)
      refute WorldZone.marker_here?(@world, 1_848, over)
      refute WorldZone.marked_area?(@world, 1_848, over, 0.0)

      kept = WorldZone.reported(state(over, 1_847), 1_847, 1_848)
      assert kept.session_data.zone_id == 1_847
    end
  end
end
