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
  test "a wide marker on open ground takes nothing from the map" do
    if map?() do
      # A marker of 4748 with a radius of 14.7 m, where the map gives 4748 itself.
      refute WorldZone.marked_area?(@world, 4_748, {2780.5, -1006.1, -6422.4}, 0.0) and
               match?({:ok, 4_748}, ZoneMap.zone_at(@world, {2780.5, -1006.1, -6422.4}))
    end
  end
end
