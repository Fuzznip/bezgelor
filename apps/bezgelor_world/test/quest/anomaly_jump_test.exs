defmodule BezgelorWorld.Quest.AnomalyJumpTest do
  @moduledoc """
  Player reports 1192 and 1208: "Follow the Spatial Anomaly" (4526, QuestObjective 6165) leads up two
  rises of about 15 m that a normal jump cannot climb. The route's terrain stays on the ground while
  Spline2 3377 goes up from travelled nodes 11 and 17. The quest's own closing text says the player
  leaps to great heights there. The follower is given a jump buff (Spell4 24881: JumpHeight x5,
  gravity x0.3, speed x2) and the quest's slow fall (79423) at the foot of each rise, for as long as
  they stand there (designed, docs/design/designed-values.md, "Escorts and tours").
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorWorld.Escorts
  alias BezgelorWorld.Quest.MemoryStore

  @quest 4526
  @escort 6165
  @world 426
  @jump 24_881
  @slow_fall 79_423
  # UnitProperty2: JumpHeight, GravityMultiplier, SlowFallMultiplier.
  @jump_height 129
  @gravity 130
  @slow_fall_property 180

  setup do
    id = 73_000 + System.unique_integer([:positive])
    MemoryStore.reset(id)
    on_exit(fn -> MemoryStore.reset(id) end)

    Application.put_env(:bezgelor_world, :escort_speed, 400.0)
    on_exit(fn -> Application.delete_env(:bezgelor_world, :escort_speed) end)

    {:ok, route} = Escorts.route(@escort)

    zone =
      start_zone(
        world_id: @world,
        instance_id: 830_000 + System.unique_integer([:positive]),
        scripts: [
          {:map, [@world], BezgelorWorld.Scripts.Escorts,
           %{world_id: @world, slug: {:escorts, @world}}}
        ]
      )

    {:ok, id: id, zone: zone, route: route}
  end

  test "the data: a jump at the foot of each of the two rises of Spline2 3377", %{route: route} do
    assert %{nodes: [11, 17], spells: [@jump, @slow_fall]} = route.jumps

    for node <- route.jumps.nodes do
      {_, y, _} = Enum.at(route.points, node)
      {_, above, _} = Enum.at(route.points, node + 2)
      assert above - y > 9.0, "node #{node} is the foot of a rise"
    end
  end

  test "a follower at the foot of the first rise jumps higher, and still does when slow to climb",
       ctx do
    %{zone: zone, route: route} = ctx
    guid = follow_to(ctx, 11)

    assert eventually(fn -> has?(zone, guid, @jump) and has?(zone, guid, @slow_fall) end, 4_000),
           "auras: #{inspect(auras(zone, guid))}"

    values = property_values(collect_packets(300))
    assert_in_delta values[@jump_height], 12.5, 0.01
    # A player's own gravity multiplier is 0.8.
    assert_in_delta values[@gravity], 0.8 * 0.3, 0.01
    assert_in_delta values[@slow_fall_property], 0.4, 0.01

    # The buff lasts 10 s; a player still at the foot after that has it again, not stacked.
    Process.sleep(11_000)
    Instance.player_moved(zone, guid, Enum.at(route.points, 11), nil)
    assert has?(zone, guid, @jump)

    # One aura per effect (speed, jump height, gravity): casting again replaces, never adds.
    assert Enum.count(auras(zone, guid), &(&1.spell4_id == @jump)) == 3
  end

  test "the second rise has the buff too", %{zone: zone, route: route} = ctx do
    guid = follow_to(ctx, 11)
    assert eventually(fn -> has?(zone, guid, @jump) end, 4_000)

    # Away from both feet, then to the foot of the second rise.
    Instance.player_moved(zone, guid, hd(route.points), nil)

    assert eventually(fn -> not has?(zone, guid, @jump) end, 13_000),
           "away from both feet it ends"

    Instance.player_moved(zone, guid, Enum.at(route.points, 17), nil)
    assert eventually(fn -> has?(zone, guid, @jump) end, 4_000)
  end

  test "no buff before the anomaly has gone up the rise", %{zone: zone, route: route, id: id} do
    Application.put_env(:bezgelor_world, :escort_speed, 0.1)
    accept(id)
    guid = enter_near(zone, id, hd(route.points))
    Process.sleep(1_500)
    Instance.player_moved(zone, guid, Enum.at(route.points, 11), nil)
    Process.sleep(2_500)
    refute has?(zone, guid, @jump)
  end

  # -- helpers --------------------------------------------------------------------------------

  # Accept, start the escort at its start, then stand at travelled node `node`.
  defp follow_to(%{id: id, zone: zone, route: route}, node) do
    accept(id)
    guid = enter_near(zone, id, hd(route.points))
    Process.sleep(1_500)
    Instance.player_moved(zone, guid, Enum.at(route.points, node), nil)
    guid
  end

  defp accept(id),
    do:
      MemoryStore.save_quest(id, %{id: @quest, state: 1, flags: 2, objectives: [1, 0], reset: nil})

  defp enter_near(zone, id, {x, y, z}),
    do:
      enter(zone, connection(),
        id: id,
        position: {x + 2.0, y, z},
        character: [level: 4, faction_id: 167, race: 1],
        health: 1_000
      )

  defp auras(zone, guid), do: Instance.spell_state(zone, guid)[:auras] || []
  defp has?(zone, guid, spell), do: Enum.any?(auras(zone, guid), &(&1.spell4_id == spell))

  # The last value sent for each property: unit uint32, count 8 bits, then property 8 bits,
  # base float32, value float32.
  defp property_values(packets) do
    for {:server_entity_properties_update,
         <<_unit::little-32, 1, property, _base::little-float-32, value::little-float-32,
           _::binary>>} <- packets,
        into: %{},
        do: {property, value}
  end
end
