defmodule BezgelorWorld.Zone.PlatformsTest do
  @moduledoc """
  The captured moving platforms (`BezgelorWorld.Zone.Platforms`): Exo-Site N22's lifts (player reports 1000, 1015,
  1288, 1290), Walker's Bluff's in Thayd (report 1188) and every other captured Platform unit with a spline are
  spawned and move along their paths all the time.
  """
  use ExUnit.Case, async: true

  alias BezgelorCore.{Entity, Spline}
  alias BezgelorProtocol.{CreatureMovement, CreatureView}
  alias BezgelorWorld.Zone.{Creatures, Platforms}

  @n22 33_523
  @walkers_bluff [52_712, 54_530]
  @ferry 23_206
  @door 53_573
  # The N22 lift under report 1000's feet.
  @n22_at {3125.0, -946.0, -1792.0}

  defp defs(world) do
    {:ok, defs, _designed} = Creatures.world_spawn_defs(world)
    Enum.filter(defs, & &1[:platform_spline])
  end

  defp loaded(world, now) do
    {_, cs} = Creatures.load_spawns(Creatures.new(world), spawns: defs(world))
    Platforms.index(cs, now)
  end

  defp dist({ax, ay, az}, {bx, by, bz}),
    do: :math.sqrt((ax - bx) ** 2 + (ay - by) ** 2 + (az - bz) ** 2)

  defp find({creatures, platforms}, creature_id, near) do
    creatures
    |> Creatures.list()
    |> Enum.filter(&(&1.entity.creature_id == creature_id))
    |> Enum.min_by(&dist(&1.spawn_position, near))
    |> then(&{&1, Map.fetch!(platforms, &1.entity.guid)})
  end

  test "every captured platform with a path is spawned, the doors aside" do
    counts = for world <- [22, 51, 1061], into: %{}, do: {world, length(defs(world))}
    assert counts == %{22 => 22, 51 => 46, 1061 => 25}

    ids = for world <- [22, 51, 1061], d <- defs(world), uniq: true, do: d.creature_id
    assert length(ids) == 23
    refute @door in ids

    assert Enum.count(defs(51), &(&1.creature_id == @n22)) == 3
    for id <- @walkers_bluff, do: assert(Enum.any?(defs(51), &(&1.creature_id == id)), "#{id}")
    for d <- defs(51), do: assert(d.entity_type == 11 and d.plain and d.keep_height)
  end

  test "each one moves for good, from the point of its path nearest its captured place" do
    for world <- [22, 51, 1061] do
      {creatures, platforms} = loaded(world, 0)
      assert map_size(platforms) == length(defs(world))

      for {guid, platform} <- platforms do
        creature = Creatures.get(creatures, guid, 0)
        id = creature.entity.creature_id
        refute Spline.terminates?(platform.spline), "#{id} stops"

        # starts by where the capture had it
        assert dist(Platforms.position(platform, 0), creature.spawn_position) < 20.0,
               "#{id} starts far off"

        # and is somewhere else at some time within one cycle, an hour later too
        cycle = trunc(platform.spline.cycle_ms)
        positions = for k <- 1..8, do: Platforms.position(platform, 3_600_000 + div(cycle * k, 8))
        assert Enum.any?(positions, &(dist(&1, hd(positions)) > 1.0)), "#{id} stands still"
      end
    end
  end

  test "a one-way path is run back and forth" do
    {_creature, ferry} = find(loaded(51, 0), @ferry, {1788.0, -1000.0, -207.0})
    assert ferry.spline.mode == 6
  end

  test "the N22 lift goes up and down, and a new viewer gets it where it is now" do
    now = System.monotonic_time(:millisecond)
    {creature, lift} = find(loaded(51, now), @n22, @n22_at)

    heights = for s <- 0..120, do: elem(Platforms.position(lift, now + s * 1_000), 1)
    assert Enum.max(heights) - Enum.min(heights) > 40.0

    commands = CreatureMovement.platform_commands(lift.spline, 7_200_000)

    assert %{type: :set_position_spline, mode: 6, spline_id: id, position: t} =
             List.last(commands)

    assert id == lift.spline.spline_id
    assert t >= 0.0 and t < 2.0
    # the same place on the path as the time since the start
    assert dist(
             Spline.position_at(lift.spline, t * lift.spline.cycle_ms),
             Spline.position_at(lift.spline, 7_200_000)
           ) <
             0.01

    assert [{:server_entity_create, _} | rest] = CreatureView.packets_for(creature)
    assert Enum.any?(rest, &match?({:server_entity_command, _}, &1))
  end

  test "a platform turns as its spline says: the client gets the spline's facing with its path" do
    {_creature, lift} = find(loaded(51, 0), @n22, @n22_at)
    commands = CreatureMovement.platform_commands(lift.spline, 7_200_000)

    %{position: t, mode: mode, speed: speed} =
      Enum.find(commands, &(&1.type == :set_position_spline))

    assert %{spline_id: id, position: ^t, mode: ^mode, speed: ^speed} =
             Enum.find(commands, &(&1.type == :set_rotation_spline))

    assert id == lift.spline.spline_id
    refute Enum.any?(commands, &(&1.type in [:set_rotation, :set_rotation_defaults]))
  end

  # Spline2Node facings (quaternions about the up axis) of the paths these units ride.
  @facings [
    # N22 lift at 2741 -1647, Spline2 9889: (0, 0.92388, 0, 0.382683), 135 degrees
    {@n22, {2741.0, -963.0, -1647.0}, 3 * :math.pi() / 4},
    # N22 lift at 3125 -1792, Spline2 9978: (0, 0.26627, 0, 0.963899)
    {@n22, @n22_at, 2 * :math.atan2(0.26627, 0.963899)},
    # Walker's Bluff elevator, Spline2 16866: (0, 0.571352, 0, 0.820705) where the capture has it
    {52_712, {4312.0, -714.0, -1607.0}, 2 * :math.atan2(0.571352, 0.820705)}
  ]

  test "a platform is created facing its spline's way, which the capture's rotation (0) is not" do
    loaded = loaded(51, 0)

    for {id, at, yaw} <- @facings do
      {creature, platform} = find(loaded, id, at)
      assert_in_delta elem(creature.entity.rotation, 0), yaw, 1.0e-3, "#{id} at #{inspect(at)}"
      assert_in_delta platform.yaw, yaw, 1.0e-3
    end
  end

  test "the zone's record follows the platform while players are about" do
    {creatures, platforms} = loaded(51, 0)
    {creature, lift} = find({creatures, platforms}, @n22, @n22_at)
    guid = creature.entity.guid
    player = %Entity{guid: 1, type: :player, position: @n22_at}

    state = %{
      zone_creatures: creatures,
      platforms: platforms,
      players: MapSet.new([1]),
      entities: %{1 => player}
    }

    state = Platforms.tick(state, 20_000)

    assert Creatures.get(state.zone_creatures, guid, 0).entity.position ==
             Platforms.position(lift, 20_000)

    empty = Platforms.tick(%{state | players: MapSet.new()}, 33_000)

    assert Creatures.get(empty.zone_creatures, guid, 0).entity.position ==
             Platforms.position(lift, 20_000)
  end

  test "a rider is where the platform is, plus the offset" do
    {_creature, lift} = find(loaded(51, 0), @n22, @n22_at)
    assert Platforms.to_world(lift, 30_000, {0.0, 0.0, 0.0}) == Platforms.position(lift, 30_000)
    {_, y, _} = Platforms.to_world(lift, 30_000, {1.0, 0.5, 0.0})
    assert_in_delta y, elem(Platforms.position(lift, 30_000), 1) + 0.5, 1.0e-6
  end
end
