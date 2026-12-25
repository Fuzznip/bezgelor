defmodule BezgelorWorld.Quest.PerfectBlemishesTest do
  @moduledoc """
  "Perfect Blemishes" (9002, Dominion) and "Components for Life" (8994, Exile), Blighthaven: a Terrain Tremor in a hole
  brings parasites and a Grimwort, whose samples are the quest's (`BezgelorWorld.Scripts.TerrainTremors`, GitHub #3428).
  """
  use BezgelorWorld.ScriptCase, async: false

  defmodule Stage do
    @moduledoc false
    use BezgelorWorld.Script

    @impl true
    def on_load(_ctx), do: [{:spawn, 52_619, {0.0, 0.0, 0.0}, %{tag: :hole}}]
  end

  alias BezgelorWorld.Quest.{KillDrops, MemoryStore, ObjectiveRules, Relations}
  alias BezgelorWorld.Scripts.TerrainTremors
  alias BezgelorWorld.Zone.Instance

  @hole 52_619
  @tremor 52_628
  @broken 52_695
  @base 52_631
  @grimwort 52_647
  @parasite 53_452
  @samples 931
  @origin {0.0, 0.0, 0.0}

  @scripts [
    {:map, :all, Stage, nil},
    {:map, :all, TerrainTremors, nil},
    {:creature, 52_619, TerrainTremors.Hole, nil},
    {:creature, 52_631, TerrainTremors.Base, nil}
  ]

  # The markers of the collect steps: {x, z, radius}.
  @markers %{
    8994 => [{1603.6, -4905.7, 64.4}, {1400.2, -4923.9, 58.7}],
    9002 => [{1491.7, -5277.8, 52.0}, {1341.2, -5164.7, 44.4}]
  }

  defp accept(id, quest),
    do:
      MemoryStore.save_quest(id, %{id: quest, state: 1, flags: 2, objectives: [0, 0], reset: nil})

  defp objectives(id, quest), do: MemoryStore.dump(id).quests[quest].objectives

  defp units(zone, creature), do: creatures_of(zone, creature, @origin)

  defp stage(quest, faction) do
    id = System.unique_integer([:positive]) + 3_428_000
    accept(id, quest)
    zone = start_zone(scripts: @scripts)

    guid =
      enter(zone, connection(),
        id: id,
        position: {2.0, 0.0, 0.0},
        health: 1_000_000,
        character: [level: 50, faction_id: faction]
      )

    collect_packets(200)
    %{id: id, zone: zone, guid: guid}
  end

  # The window of two taps, answered as the client does: started, then the result.
  defp tap(zone, guid, result) do
    [hole] = units(zone, @hole)
    Instance.activate_unit(zone, guid, hole.entity.guid, :cast, 1)
    assert_receive {:sent, :server_spell_start, <<cast_id::little-32, _::binary>>, _}, 3_000
    Instance.client_side_interaction(zone, guid, cast_id, 3)
    Instance.client_side_interaction(zone, guid, cast_id, result)
    hole.entity.guid
  end

  defp bags({world, instance}) do
    drops = Instance.loot_list(GenServer.whereis(Instance.via_tuple(world, instance))).drops
    Enum.filter(drops, &(&1.drop.kind == :virtual))
  end

  for {quest, faction} <- [{9002, 166}, {8994, 167}] do
    test "quest #{quest}: from the hole to the samples" do
      %{id: id, zone: zone, guid: guid} = stage(unquote(quest), unquote(faction))
      tap(zone, guid, 1)

      assert eventually(fn -> length(units(zone, @tremor)) == 1 end, 2_000)

      assert eventually(fn -> objectives(id, unquote(quest)) == [1, 0] end, 2_000),
             inspect(objectives(id, unquote(quest)))

      assert units(zone, @parasite) == []

      assert eventually(fn -> length(units(zone, @parasite)) == 2 end, 6_000)

      assert eventually(
               fn -> Enum.all?(units(zone, @parasite), &(&1.ai.target_guid == guid)) end,
               2_000
             )

      assert units(zone, @base) == []

      assert eventually(fn -> length(units(zone, @base)) == 1 end, 8_000)
      assert units(zone, @grimwort) == []
      assert eventually(fn -> length(units(zone, @grimwort)) == 1 end, 3_000)

      [grimwort] = units(zone, @grimwort)
      damage(zone, grimwort.entity.guid, guid, 10_000_000)
      assert eventually(fn -> length(bags(zone)) == 1 end, 3_000)
      assert [%{creature_id: @grimwort, drop: %{item_id: @samples, count: 7}} = bag] = bags(zone)
      Instance.loot(zone, guid, {:loot_item, bag.id})

      assert eventually(fn -> objectives(id, unquote(quest)) == [1, 7] end, 3_000),
             inspect(objectives(id, unquote(quest)))

      assert script_errors(zone) == []
    end
  end

  test "a missed tap breaks the Tremor, and the hole can be used again" do
    %{id: id, zone: zone, guid: guid} = stage(9002, 166)
    hole = tap(zone, guid, 0)

    assert eventually(fn -> length(units(zone, @broken)) == 1 end, 2_000)
    assert objectives(id, 9002) == [0, 0]
    assert eventually(fn -> units(zone, @broken) == [] end, 13_000)
    assert [%{entity: %{guid: ^hole}}] = units(zone, @hole)

    assert units(zone, @tremor) == [] and units(zone, @parasite) == [] and
             units(zone, @base) == []

    tap(zone, guid, 1)
    assert eventually(fn -> objectives(id, 9002) == [1, 0] end, 2_000)
    assert script_errors(zone) == []
  end

  test "a used hole goes with its Tremor and comes back" do
    %{zone: zone, guid: guid} = stage(9002, 166)
    old = tap(zone, guid, 1)
    assert eventually(fn -> length(units(zone, @tremor)) == 1 end, 2_000)
    assert [_] = units(zone, @hole)
    assert eventually(fn -> units(zone, @hole) == [] and units(zone, @tremor) == [] end, 13_000)
    trigger(zone, "TerrainTremors", :on_timer, [{:back, old}, @origin])
    assert eventually(fn -> length(units(zone, @hole)) == 1 end, 2_000)
    assert script_errors(zone) == []
  end

  test "using a hole gives no sample; the Grimwort and its parasites do" do
    groups = MapSet.new(Relations.target_groups(@hole))

    for {step, deploy} <- [{16_512, 16_511}, {16_322, 16_261}] do
      {:ok, collect} = BezgelorData.Store.get_quest_objective(step)
      {:ok, first} = BezgelorData.Store.get_quest_objective(deploy)
      refute ObjectiveRules.matches?(collect, {:activate, @hole}, groups)
      assert ObjectiveRules.matches?(first, {:activate, @hole}, groups)
      assert KillDrops.bags(collect, @grimwort) == [7]
      assert KillDrops.bags(collect, @parasite, fn -> 0.0 end) == []
      assert KillDrops.bags(collect, @parasite, fn -> 0.99 end) == [1]
    end
  end

  test "holes stand on the markers of both quests, and nothing that comes out of them stands about" do
    spawns = BezgelorWorld.DesignedSpawns.for_world(1061)
    holes = Enum.filter(spawns, &(&1.creature_id == @hole))
    assert length(holes) == 53
    refute Enum.any?(spawns, &(&1.creature_id in [@tremor, @broken, @base, @grimwort, @parasite]))

    for {quest, markers} <- @markers do
      near = Enum.count(holes, fn hole -> Enum.any?(markers, &near?(hole, &1)) end)
      assert near >= 12, "quest #{quest} has #{near}"
    end
  end

  test "the other quests that share a creature have units at their own markers too" do
    # {quest, world, creatures, count, markers}: Friend or Foe? 9001 / What's That Blue Thing Doing Here? 9009 and the
    # two Backed Into A Corner.
    for {quest, world, creatures, count, markers} <- [
          {9001, 1061, [54_222, 54_328], 8, [{1873.6, -4885.0, 120.0}]},
          {9009, 1061, [54_222, 54_328], 8, [{1714.8, -5339.4, 110.0}]},
          {8241, 51, [42_664], 10, [{719.6, 2543.1, 100.0}, {599.8, 2447.3, 124.4}]}
        ] do
      units =
        Enum.filter(BezgelorWorld.DesignedSpawns.for_world(world), &(&1.creature_id in creatures))

      near = Enum.count(units, fn unit -> Enum.any?(markers, &near?(unit, &1)) end)
      assert near == count, "quest #{quest} has #{near}"
    end
  end

  defp near?(%{position: at}, {mx, mz, radius}) do
    [x, _, z] = if is_tuple(at), do: Tuple.to_list(at), else: at
    :math.sqrt((x - mx) ** 2 + (z - mz) ** 2) <= radius + 15
  end
end
