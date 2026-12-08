defmodule BezgelorWorld.Quest.VitalHarvestTest do
  @moduledoc """
  "Vital Harvest" (Dominion, level 19, Auroria, quest 6215): "Feed Famished Farmers at the Bingberry
  Distillery" (QuestObjective 9447: ActivateEntity, `data` 0, TargetGroup 3279 = Famished Farmer
  27490 and 27491, count 6, sequential after 9460, collect the Fresh Bingberries). The farmers have
  no activate spell, so the client offers nothing to press on them, and no quest was ever completed
  (player reports 339, 433, 1128: "You cannot click on the famished farmers"). The quest's own spell,
  Spell4 32541 "Q6215 - bingberry toss" (a player tooltip, 5 m, its cast group TargetGroup 3059 = the
  two farmers), is granted by no client table. It is linked to 9447 as a designed quest ability
  (`BezgelorWorld.Quest.ZoneAbilities`, docs/design/designed-values.md, "Quest abilities"): on the
  tracker while the step is open, a cast within 5 m of a farmer feeds that one.
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorProtocol.PacketReader
  alias BezgelorWorld.Quest.{Abilities, MemoryStore, QuestLog, ZoneAbilities}

  @quest 6215
  @feed 9447
  @toss 32_541
  @farmer 27_490
  # A Famished Farmer at the Bingberry Distillery, Auroria (creature_spawns.json, world 22); the
  # nearest other farmer is 33 m away.
  @farmer_at {-1715.598, -923.0801, -1162.788}
  # CastResult SpellPreRequisites.
  @prerequisites 0x11

  defp log(progress),
    do: QuestLog.new([%{id: @quest, state: 1, flags: 2, objectives: progress, reset: nil}])

  defp objectives(id),
    do: (id |> MemoryStore.dump() |> get_in([:quests, @quest]) || %{})[:objectives]

  test "the toss is the ability of the feeding step, reaching 5 m" do
    assert ZoneAbilities.spell_for(@feed) == @toss
    assert ZoneAbilities.objectives_of(@toss) == [@feed]
    assert ZoneAbilities.radius(@toss) == 5.0
    # The generated links are unchanged.
    assert ZoneAbilities.spell_for(10_392) == 34_493
  end

  test "on the tracker once the berries are collected, until six farmers are fed" do
    # Sequential: not while the berries are still to collect.
    refute {@toss, @feed} in Abilities.wanted(log([0, 0]))
    assert {@toss, @feed} in Abilities.wanted(log([1, 0]))
    assert Abilities.allowed?(log([1, 5]), @toss)
    refute {@toss, @feed} in Abilities.wanted(log([1, 6]))
  end

  describe "at the Bingberry Distillery" do
    setup do
      id = 74_000 + System.unique_integer([:positive])
      MemoryStore.reset(id)
      on_exit(fn -> MemoryStore.reset(id) end)

      MemoryStore.save_quest(id, %{id: @quest, state: 1, flags: 2, objectives: [1, 0], reset: nil})

      zone =
        start_zone(world_id: 22, instance_id: 840_000 + System.unique_integer([:positive]))

      {:ok, id: id, zone: zone}
    end

    test "a toss within 5 m feeds the farmer, once", %{id: id, zone: zone} do
      {x, y, z} = @farmer_at
      guid = enter(zone, connection(), id: id, position: {x + 3.0, y, z}, character: [level: 19])
      assert [_] = creatures_of(zone, @farmer, @farmer_at, 1.0)
      collect_packets(200)

      press(zone, guid)
      assert eventually(fn -> objectives(id) == [1, 1] end, 3_000)

      # That farmer is fed: a second toss there finds no hungry farmer in reach.
      collect_packets(100)
      press(zone, guid, 8)
      assert {8, @toss, @prerequisites} in cast_results(collect_packets(300))
      assert objectives(id) == [1, 1]
    end

    test "a toss 10 m away is refused", %{id: id, zone: zone} do
      {x, y, z} = @farmer_at
      guid = enter(zone, connection(), id: id, position: {x + 10.0, y, z}, character: [level: 19])
      collect_packets(200)

      press(zone, guid)
      assert {7, @toss, @prerequisites} in cast_results(collect_packets(300))
      Process.sleep(1_000)
      assert objectives(id) == [1, 0]
    end
  end

  defp press(zone, guid, client_cast_id \\ 7) do
    Instance.cast_objective_ability(zone, guid, %{
      spell4_id: @toss,
      target_id: 0,
      client_cast_id: client_cast_id
    })

    _ = Instance.info(zone)
  end

  defp cast_results(packets) do
    for {:server_spell_cast_result, data} <- packets do
      {:ok, cast_id, r} = PacketReader.read_uint32(PacketReader.new(data))
      {:ok, spell4_id, r} = PacketReader.read_bits(r, 18)
      {:ok, result, _} = PacketReader.read_bits(r, 9)
      {cast_id, spell4_id, result}
    end
  end
end
