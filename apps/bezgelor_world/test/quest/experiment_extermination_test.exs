defmodule BezgelorWorld.Quest.ExperimentExterminationTest do
  @moduledoc """
  "Experiment Extermination" (8914, Wilderrun, #3247). Inspecting the Animal Carcass did nothing. A recording shows a
  holdout: three waves, each in groups that come one after another, the last one won with its boss
  (`BezgelorData.QuestHoldouts`).
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorData.{CreatureAbilities, QuestHoldouts, Store}
  alias BezgelorProtocol.PacketReader
  alias BezgelorWorld.Quest.{Info, MemoryStore, ObjectiveRules}
  alias BezgelorWorld.Script.Registry
  alias BezgelorWorld.Zone.CreatureAbilityRotation

  @quest 8914
  @step 16_011
  @event 553
  @carcass 49_616
  @slank 49_610
  @embryo 49_611
  @experiment 49_612
  @ours [@slank, @embryo, @experiment]
  @growth [47_658, 47_662]
  @beside {2251.5, -862.9, -1637.6}

  # The WorldLocation2 rows the attackers come from
  @north 39_484
  @west 39_485
  @east 39_486

  # {ms after the wave, who, the places they come from}
  @waves [
    [
      {0, @slank, [@east, @west]},
      {15_000, @slank, [@north, @west]},
      {30_000, @slank, [@north, @east]}
    ],
    [{0, @embryo, [@east, @north]}, {15_000, @slank, [@north]}, {30_000, @slank, [@west]}],
    [{0, @experiment, [@west]}, {12_000, @slank, [@north, @east]}]
  ]

  @success 9
  @patience 30_000

  describe "the data" do
    test "the step is the client's event 553, started by the carcass at its marker" do
      assert %{
               quest_id: @quest,
               event: @event,
               start: {:use, @carcass},
               world: 22,
               type: 0,
               at_marker?: true,
               initial_spawn_time: 1_500,
               max_time_between_waves: 90_000,
               max_event_time: 360_000,
               clear_pause_ms: 8_000
             } = QuestHoldouts.get(@step)

      {:ok, %{objectives: [step | _]}} = Info.get(@quest)
      refute ObjectiveRules.location_objective?(step)
    end

    test "each group of a wave comes in its time, from the client's points round the marker" do
      for {groups, wave} <- Enum.zip(@waves, QuestHoldouts.get(@step).waves) do
        expected = for {ms, who, rows} <- groups, row <- rows, do: {who, ms, row}
        creatures = for {who, n} <- wave.spawns, _ <- 1..n, do: who
        assert length(creatures) == length(expected)

        for {{who, ms, row}, creature, point, late} <-
              Enum.zip([expected, creatures, wave.from, wave.late_ms]) do
          assert {creature, late} == {who, ms}
          {:ok, at} = Store.get_world_location(row)
          {x, z} = point
          assert abs(x - at.position0) + abs(z - at.position2) < 0.2
        end
      end
    end

    test "only the last wave has a boss, the Failed Experiment" do
      assert [{false, nil}, {false, nil}, {true, @experiment}] ==
               for(w <- QuestHoldouts.get(@step).waves, do: {w.boss, w.boss_creature})
    end

    test "a boss that is none of its wave's attackers is refused" do
      record = %{
        "objective_id" => @step,
        "quest_id" => @quest,
        "start" => %{"on" => "accept"},
        "clear_pause_ms" => 1,
        "waves" => [%{"boss" => @experiment, "spawns" => [[@slank, 1]]}]
      }

      assert_raise ArgumentError, fn -> QuestHoldouts.from_record(record) end
    end

    test "the Embryo casts what the recording shows, the Experiment its telegraphed ability" do
      assert abilities(@embryo) == [53_985, 53_986]
      assert abilities(@experiment) == [45_335]

      # Ethereal Emission's first hit comes with its circle: a creature whose record does not name it leaves it out
      assert 53_985 in CreatureAbilities.spell_ids(23_301)
      assert 53_985 in CreatureAbilityRotation.held_back(23_301, [])
      assert CreatureAbilities.unwarned(23_301) == []
    end

    defp abilities(creature),
      do:
        creature
        |> CreatureAbilityRotation.for_creature([])
        |> Enum.map(& &1.spell4_id)
        |> Enum.sort()
  end

  describe "the holdout" do
    setup :zone

    # (the client's parser on every packet)
    @tag timeout: 240_000
    test "the carcass starts it; the Experiment grows twice, and its death wins with Slanks alive",
         %{id: id, zone: zone} do
      guid = beside(zone, id)
      [carcass] = creatures_of(zone, @carcass, @beside, 5.0)
      Instance.activate_unit(zone, guid, carcass.entity.guid)
      run = eventually(fn -> script(zone, "PathHoldout") end, @patience)

      for {groups, i} <- Enum.with_index(@waves) do
        # (the first wave comes by itself, 1.5 s later; the others when the test says so)
        if i > 0, do: trigger(zone, "PathHoldout", :on_timer, [:wave, nil])
        assert next_wave() == {@event, i, if(i == 2, do: 1, else: 0)}
        # (its late groups come when the test says so)
        hold_timers(zone, run.id, 5_000)

        for {ms, who, rows} <- groups do
          if ms > 0, do: late_group(zone, i, ms)
          units = living(zone, who, length(rows))
          assert objectives(id) == [0]
          if i < 2, do: for(c <- units, do: damage(zone, c.entity.guid, guid, 10_000_000))
        end
      end

      [boss] = living(zone, @experiment, 1)
      boss_guid = boss.entity.guid
      max = boss.entity.max_health
      assert eventually(fn -> script(zone, "PathHoldoutAttacker") end, @patience)
      assert grown(zone, boss_guid) == []

      damage(zone, boss_guid, guid, div(max * 28, 100))
      assert grown(zone, boss_guid) == []
      damage(zone, boss_guid, guid, div(max * 4, 100))
      assert eventually(fn -> grown(zone, boss_guid) == [hd(@growth)] end, @patience)
      damage(zone, boss_guid, guid, div(max * 5, 100))
      damage(zone, boss_guid, guid, div(max * 32, 100))
      assert eventually(fn -> grown(zone, boss_guid) == @growth end, @patience)
      assert objectives(id) == [0]

      slanks = living(zone, @slank, 2)
      damage(zone, boss_guid, guid, 10_000_000)
      assert ending() == {@event, @success}
      assert eventually(fn -> objectives(id) == [1] end, @patience)
      # (gone, not dead: nobody has killed them)
      gone = MapSet.new(slanks, & &1.entity.guid)

      left = fn ->
        for c <- creatures_of(zone, @slank, @beside, 80.0), c.entity.guid in gone, do: c
      end

      assert eventually(fn -> left.() == [] end, @patience)
      assert script_errors(zone) == []
    end

    @tag timeout: 240_000
    test "Slanks dead with the Experiment alive win nothing", %{id: id, zone: zone} do
      guid = beside(zone, id)
      [carcass] = creatures_of(zone, @carcass, @beside, 5.0)
      Instance.activate_unit(zone, guid, carcass.entity.guid)
      run = eventually(fn -> script(zone, "PathHoldout") end, @patience)
      living(zone, @slank, 2)
      hold_timers(zone, run.id, 5_000)
      for _ <- 1..2, do: trigger(zone, "PathHoldout", :on_timer, [:wave, nil])
      living(zone, @experiment, 1)
      late_group(zone, 2, 12_000)
      slanks = living(zone, @slank, 4)
      for c <- slanks, do: damage(zone, c.entity.guid, guid, 10_000_000)
      living(zone, @slank, 0)
      assert objectives(id) == [0]
      assert script(zone, "PathHoldout")
    end
  end

  # -- helpers ---------------------------------------------------------------------

  defp zone(_context) do
    id = 99_000 + 10 * System.unique_integer([:positive])
    MemoryStore.reset(id)
    on_exit(fn -> MemoryStore.reset(id) end)

    zone =
      start_zone(
        world_id: 22,
        instance_id: 888_000 + System.unique_integer([:positive]),
        load_timeout: 240_000,
        scripts: for({module, args} <- Registry.lookup(:map, 22), do: {:map, :all, module, args})
      )

    {:ok, id: id, zone: zone}
  end

  defp beside(zone, id) do
    MemoryStore.save_quest(id, %{
      id: @quest,
      state: 1,
      flags: 2,
      objectives: [0],
      checklist: %{},
      reset: nil
    })

    guid =
      enter(zone, connection(),
        id: id,
        position: @beside,
        character: [level: 36, faction_id: 167, race: 1],
        health: 5_000_000
      )

    :ok = BezgelorWorld.GodMode.set(guid, true)
    on_exit(fn -> BezgelorWorld.GodMode.set(guid, false) end)
    guid
  end

  # The late group of a wave, as its timer brings it.
  defp late_group(zone, wave, ms) do
    spawns =
      Enum.find_value(actions(zone), fn
        {_, {:timer, {:attackers, ^wave, ^ms}, ^ms, spawns}} -> spawns
        _ -> nil
      end)

    assert spawns, "wave #{wave} has no group after #{ms} ms"
    trigger(zone, "PathHoldout", :on_timer, [{:attackers, wave, ms}, spawns])
  end

  defp living(zone, who, count) do
    ours = fn ->
      for kind <- @ours,
          kind == who,
          c <- creatures_of(zone, kind, @beside, 80.0),
          c.entity.health > 0,
          do: c
    end

    assert eventually(fn -> length(ours.()) == count end, @patience),
           "#{length(ours.())} of #{who}, not #{count}"

    ours.()
  end

  defp grown(zone, unit),
    do: for({_, {:apply_aura, ^unit, spell}} <- actions(zone), spell in @growth, do: spell)

  defp objectives(id),
    do: Enum.find_value(MemoryStore.load(id), &(&1.id == @quest && &1.objectives))

  defp next_wave do
    r = PacketReader.new(await_packet(:server_path_soldier_hold_out_next_wave, @patience))
    {:ok, event, r} = PacketReader.read_bits(r, 14)
    {:ok, wave, r} = PacketReader.read_bits(r, 32)
    {:ok, boss, _} = PacketReader.read_bits(r, 1)
    {event, wave, boss}
  end

  defp ending do
    r = PacketReader.new(await_packet(:server_path_soldier_holdout_end, @patience))
    {:ok, event, r} = PacketReader.read_bits(r, 14)
    {:ok, reason, _} = PacketReader.read_bits(r, 32)
    {event, reason}
  end
end
