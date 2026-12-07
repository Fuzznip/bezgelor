defmodule BezgelorWorld.Quest.SylvanTestOfSpiritTest do
  @moduledoc """
  Sylvan Test of Spirit (Quest2 7023, Celestion, level 9): nobody had finished it. After the talk
  with Yaenna, the Sense step (12879, SpellSuccess on Spell4 36715, already on the quest tracker)
  and the step done at its three markers (12896), the quest asks for three digs: QuestObjectives
  12826, 12827 and 12828, SucceedCSI on the Dig Spots 33216, 33224 and 33225. A Dig Spot has no
  activate spell, so a right-click on it sends nothing (`Quest.ClientActivation`).

  Retail dug with Spell4 38040 "Q7023 Dig" (tooltip, a 5 s cast): it sits in ActionBarShortcutSet
  333 with Sense, the bar the quest's Spirit Vind disguise (36424) sets, and nothing casts the
  disguise. Its effects are four RavelSignals: one per Dig Spot, each behind a caster prerequisite
  "within 5 m of" the spot's WorldLocation2 (type 16, 25525-25527), and one for "beyond 5 m of
  all three". So Dig is the dig steps' ability on the tracker (`tools/quest_zone_abilities.py`,
  fifth rule), a cast within 5 m of a Dig Spot uses it, and a press farther away is refused.
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorProtocol.PacketReader
  alias BezgelorWorld.Quest.{Abilities, MemoryStore, QuestLog, ZoneAbilities}

  @quest 7023
  @dig 38_040
  @sense 36_715
  @dig_steps [12_826, 12_827, 12_828]
  # The Dig Spots (creature_spawns.json, world 51), in the order of the dig steps; each is within
  # 1.5 m of its WorldLocation2 (25525, 25526, 25527) and over 100 m from the next.
  @spots [
    {33_216, {2628.728, -931.8564, -2618.818}},
    {33_224, {2741.186, -924.9442, -2629.61}},
    {33_225, {2840.573, -920.4353, -2600.806}}
  ]
  @exile 167
  # CastResult SpellPreRequisites.
  @prerequisites 0x11

  defp quest(id), do: id |> MemoryStore.dump() |> get_in([:quests, @quest]) || %{}

  test "Dig is the ability of the three dig steps, with a 5 m reach" do
    for step <- @dig_steps, do: assert(ZoneAbilities.spell_for(step) == @dig)
    assert Enum.sort(ZoneAbilities.objectives_of(@dig)) == @dig_steps
    assert ZoneAbilities.radius(@dig) == 5.0

    # Talk, Sense and the marker step done: Dig is on the tracker for the three digs.
    sensed =
      QuestLog.new([
        %{id: @quest, state: 1, flags: 2, objectives: [1, 1, 1, 0, 0, 0], reset: nil}
      ])

    for step <- @dig_steps, do: assert({@dig, step} in Abilities.wanted(sensed))

    # Sense stays the Sense step's ability (SpellSuccess), as before.
    talked =
      QuestLog.new([
        %{id: @quest, state: 1, flags: 2, objectives: [1, 0, 0, 0, 0, 0], reset: nil}
      ])

    assert {@sense, 12_879} in Abilities.wanted(talked)

    dug =
      QuestLog.new([
        %{id: @quest, state: 2, flags: 2, objectives: [1, 1, 1, 1, 1, 1], reset: nil}
      ])

    refute Abilities.allowed?(dug, @dig)
  end

  # The dig steps are hidden objectives (QuestObjective flag 0x08, no full text): the client's
  # QuestTracker draws an objective's ability button only on the rows
  # `Quest:GetVisibleObjectiveData()` returns, so a shortcut on 12826 (reason 2) is never drawn.
  # It goes on the quest (reason 1, `DrawQuestSpell`: "Use quest ability" under the quest), once.
  test "Dig goes on the quest in the tracker, since the dig steps are hidden" do
    sensed =
      QuestLog.new([
        %{id: @quest, state: 1, flags: 2, objectives: [1, 1, 1, 0, 0, 0], reset: nil}
      ])

    assert [%{spell4_id: @dig, reason: 1, source_id: @quest, add: true}] =
             shortcuts(Abilities.packets(MapSet.new(), Abilities.wanted(sensed)))

    # One dig done: nothing changes on the tracker.
    one_dug =
      QuestLog.new([
        %{id: @quest, state: 1, flags: 2, objectives: [1, 1, 1, 1, 0, 0], reset: nil}
      ])

    assert Abilities.packets(Abilities.wanted(sensed), Abilities.wanted(one_dug)) == []

    # The last dig removes it.
    dug =
      QuestLog.new([
        %{id: @quest, state: 2, flags: 2, objectives: [1, 1, 1, 1, 1, 1], reset: nil}
      ])

    assert [%{spell4_id: @dig, reason: 1, source_id: @quest, add: false}] =
             shortcuts(Abilities.packets(Abilities.wanted(one_dug), Abilities.wanted(dug)))

    # Sense's step is visible: its button stays on the objective.
    talked =
      QuestLog.new([
        %{id: @quest, state: 1, flags: 2, objectives: [1, 0, 0, 0, 0, 0], reset: nil}
      ])

    assert %{spell4_id: @sense, reason: 2, source_id: 12_879, add: true} in shortcuts(
             Abilities.packets(MapSet.new(), Abilities.wanted(talked))
           )
  end

  defp shortcuts(packets) do
    for {:player, :server_quest_spell_shortcut, data} <- packets do
      {:ok, spell, r} = PacketReader.read_bits(PacketReader.new(data), 18)
      {:ok, reason, r} = PacketReader.read_bits(r, 3)
      {:ok, source, r} = PacketReader.read_uint32(r)
      {:ok, add, _} = PacketReader.read_bits(r, 1)
      %{spell4_id: spell, reason: reason, source_id: source, add: add == 1}
    end
  end

  describe "an Exile holding the quest with the three digs left" do
    setup do
      id = 74_000 + System.unique_integer([:positive])
      MemoryStore.reset(id)
      on_exit(fn -> MemoryStore.reset(id) end)

      MemoryStore.save_quest(id, %{
        id: @quest,
        state: 1,
        flags: 2,
        objectives: [1, 1, 1, 0, 0, 0],
        reset: nil
      })

      zone =
        start_zone(world_id: 51, instance_id: 840_000 + System.unique_integer([:positive]))

      {:ok, id: id, zone: zone}
    end

    test "a Dig within 5 m of each Dig Spot does its step, and the quest is achieved", %{
      id: id,
      zone: zone
    } do
      [{_, {x, y, z}} | _] = @spots

      guid =
        enter(zone, connection(),
          id: id,
          position: {x, y, z - 60.0},
          character: [level: 9, faction_id: @exile, race: 1]
        )

      collect_packets(200)

      for {{creature_id, {ux, uy, uz} = at}, n} <- Enum.with_index(@spots) do
        assert [_] = creatures_of(zone, creature_id, at, 2.0),
               "Dig Spot #{creature_id} is spawned"

        Instance.player_moved(zone, guid, {ux + 3.0, uy, uz}, nil)
        # Dig's 5 s cooldown from the last cast.
        if n > 0, do: Process.sleep(5_100)
        cast_dig(zone, guid, 10 + n)

        assert Enum.drop(quest(id)[:objectives], 3) ==
                 List.duplicate(1, n + 1) ++ List.duplicate(0, 2 - n),
               "a Dig 3 m from Dig Spot #{creature_id} does its step"
      end

      assert quest(id)[:state] == QuestLog.state(:achieved)
    end

    test "a press 10 m from a Dig Spot is refused and does nothing", %{id: id, zone: zone} do
      [{_, {x, y, z}} | _] = @spots

      guid =
        enter(zone, connection(),
          id: id,
          position: {x + 10.0, y, z},
          character: [level: 9, faction_id: @exile, race: 1]
        )

      collect_packets(200)
      press(zone, guid, 7)
      assert {7, @dig, @prerequisites} in cast_results(collect_packets(300))
      Process.sleep(5_600)
      assert quest(id)[:objectives] == [1, 1, 1, 0, 0, 0]
    end
  end

  defp press(zone, guid, client_cast_id) do
    Instance.cast_objective_ability(zone, guid, %{
      spell4_id: @dig,
      target_id: 0,
      client_cast_id: client_cast_id
    })

    _ = Instance.info(zone)
  end

  # A press and its 5 s cast.
  defp cast_dig(zone, guid, client_cast_id) do
    press(zone, guid, client_cast_id)
    Process.sleep(5_600)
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
