defmodule BezgelorWorld.Quest.QuestHoldoutsTest do
  @moduledoc """
  Quest steps that are a holdout (`BezgelorData.QuestHoldouts`, `BezgelorWorld.Scripts.QuestHoldouts`): "Defend the
  Gate" (4954, Galeras, #1294) and "Ravenous Dusk" (6900, Celestion, #1332). Their CompleteEvent step was read as
  naming a public event the server does not run, so its marker did it and no enemy came. Recordings show a holdout:
  three waves, the holdout window, and the step done when the last wave is dead. "Gallow's Departed" (4023, Algoroc,
  #1513) adds attackers who run in from points of their own, a wave that comes a while after it is announced, and
  what the mourners say. "Last One In, Shut the Door" (4853, Algoroc, #929) has two, each started at its console and
  fought there, far from the step's marker. "The Lifeblood Pool" (6956, Celestion, #1565) starts by talking to somebody,
  who walks to the root and works there while it is fought, and runs off afterwards.
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorData.{QuestHoldouts, Store}
  alias BezgelorProtocol.PacketReader
  alias BezgelorProtocol.Packets.World.ServerPathSoldierHoldOutNextWave
  alias BezgelorWorld.CreatureViewers
  alias BezgelorWorld.Path.Holdout
  alias BezgelorWorld.Quest.{Info, MemoryStore, ObjectiveRules, QuestLog}
  alias BezgelorWorld.Script.Registry
  alias BezgelorWorld.Zone.{CreatureCombat, PlayerQuests}

  @gate 4954
  @gate_step 7260
  @dusk 6900
  @dusk_step 12_928
  @charge 32_826
  @memorial 4023
  @memorial_step 5281

  @soldier 19_174
  @cadet 19_694
  @ghoul 33_741
  @wight 33_742
  @malignant 33_743
  @carver 17_974
  @pounder 17_975
  @breaker 17_976
  @gunner 17_977
  # Chronicler Holt, who speaks at the memorial, and the mourners
  @holt 17_748
  @citizens [17_750, 17_751, 17_752, 17_753, 17_754]
  @exo_lab 4853
  # {step, its console, event, the door's force field its attackers come from}
  @first_console {6_751, 18_341, 97, {4930.5, -4283.4}}
  @second_console {6_852, 18_342, 98, {4923.1, -4167.7}}
  @scientist 23_993
  @probe 22_290
  @augmentor 22_293
  @pool 6956
  @pool_step 12_725
  # "Seeking the Source", the quest before it: who is on 6956 has done it (prerequisite 22484 shows Polovic to them)
  @before_pool 6955
  @guardian 33_230
  @demetra 33_061
  # Attackers whose own row names no quest, and where the client's tables name them in that quest
  @described_elsewhere %{{6956, 33_061} => "Quest2 6956 completed summary, text 309835"}
  # Polovic's lines in the chat (her first two, as the first wave comes, as each wave falls, as the last one falls)
  @polovic_lines [480_633, 328_881, 328_864, 492_041, 492_041, 492_041, 492_042]
  # Alchemist Polovic, and the copy of her that leaves when the step is done
  @polovic 33_231
  @polovic_copy 36_253
  # "Soldier Holdout Ring - Global Soldier Holdout Unit"
  @ring 16_585

  # Kit Brinny, 33 m from the holdout's marker (WorldLocation2 14672), where the recording's player fights.
  @kit {4629.0, -847.7, -2366.7}
  @at_charge {3846.0, -837.5, -2455.0}
  @far_away {4300.0, -847.0, -2300.0}

  @success 9
  @fail_time 1
  @fail_death 6
  @fail_leave 5

  # How long a test waits for what has to come (ms). Only one that fails waits that long: a busy machine is slow.
  @patience 30_000

  describe "the data" do
    test "each record is a quest's step of type 25 whose event is a holdout with that many waves" do
      assert Enum.map(QuestHoldouts.all(), & &1.objective_id) |> Enum.sort() == [
               @memorial_step,
               elem(@first_console, 0),
               elem(@second_console, 0),
               @gate_step,
               @pool_step,
               @dusk_step
             ]

      for h <- QuestHoldouts.all() do
        {:ok, info} = Info.get(h.quest_id)
        assert %{type: 25, data: event} = Enum.find(info.objectives, &(&1.id == h.objective_id))
        assert h.event == event

        waves =
          for w <- Store.list(:path_soldier_event_waves), w.pathSoldierEventId == event, do: w

        # (event 92 has each of its three waves three times over: the client counts an index once)
        assert waves |> Enum.map(& &1.waveIndex) |> Enum.uniq() |> length() == length(h.waves),
               h.name

        assert h.provenance in ["reference", "derived", "guess"] and h.basis != ""
      end
    end

    test "the attackers are the rows the client's tables describe as the quest's holdout" do
      for h <- QuestHoldouts.all(), %{spawns: spawns} <- h.waves, {creature, count} <- spawns do
        {:ok, row} = Store.get_creature_full(creature)

        assert row.description =~ ~r/Q#{h.quest_id}( -)? (Holdout|Liferoot Guardian)/ or
                 Map.has_key?(@described_elsewhere, {h.quest_id, creature}),
               "#{h.name}: #{creature}"

        assert count > 0
      end
    end

    test "the times and the place are the client's" do
      assert %{
               initial_spawn_time: 8_500,
               max_time_between_waves: 30_000,
               max_event_time: 180_000,
               type: 0
             } =
               gate = QuestHoldouts.get(@gate_step)

      assert gate.world == 51
      assert distance(gate.position, {4659.67, -855.47, -2377.45}) < 0.1

      assert %{initial_spawn_time: 3_000, max_time_between_waves: 35_000, max_event_time: 180_000} =
               QuestHoldouts.get(@dusk_step)
    end

    test "every world with a holdout runs the script" do
      for world <- QuestHoldouts.all() |> Enum.map(& &1.world) |> Enum.uniq() do
        assert Enum.any?(
                 Registry.lookup(:map, world),
                 &match?({BezgelorWorld.Scripts.QuestHoldouts, _}, &1)
               ),
               "world #{world}"
      end
    end
  end

  describe "what does the step" do
    test "not its marker, and not the public event that has the same number" do
      for h <- QuestHoldouts.all() do
        {:ok, info} = Info.get(h.quest_id)
        step = Enum.find_index(info.objectives, &(&1.id == h.objective_id))
        objective = Enum.at(info.objectives, step)
        refute ObjectiveRules.event_stand_in?(objective), h.name
        refute ObjectiveRules.location_objective?(objective), h.name

        progress =
          for {o, i} <- Enum.with_index(info.objectives),
              do: if(i < step, do: Info.max_progress(o), else: 0)

        quest = %{id: h.quest_id, state: 1, flags: 0, objectives: progress, reset: nil}
        log = %QuestLog{quests: %{h.quest_id => quest}}
        refute QuestLog.waiting_for_event?(log, h.event), h.name

        # (no public event the server runs has either number: one that did would not do the step)
        {after_event, _} =
          PlayerQuests.objective(%{quests: log, character: %{id: 1}}, 25, h.event)

        assert after_event.quests.quests[h.quest_id].objectives == progress, h.name
      end
    end
  end

  describe "Defend the Gate" do
    setup :zone

    test "accepting it starts three waves of four; the last one's death does the step", %{
      id: id,
      zone: zone
    } do
      scale_time(0.2)
      conn = connection()
      guid = hardy(zone, conn, id: id, position: @kit, character: [level: 14], health: 5_000_000)
      accept(zone, guid, @gate)
      stop_clock(zone, 3_000)

      # The window opens at once: initial delay, no wave yet (wave index -1: the client shows the whole 3:00).
      assert %{event: 85, mode: 2, wave: 0xFFFFFFFF} =
               status(await_packet(:server_path_soldier_holdout_status, @patience))

      for wave <- 0..2 do
        assert next_wave() == {85, wave}
        units = wave_units(zone, [@soldier, @cadet], 4)

        assert Enum.frequencies_by(units, & &1.entity.creature_id) == %{
                 @soldier => 2,
                 @cadet => 2
               }

        assert Enum.all?(
                 units,
                 &(distance(&1.entity.position, QuestHoldouts.get(@gate_step).position) < 45.0)
               )

        assert objectives(id, @gate) == [0], "wave #{wave}"
        kill(zone, units, guid)
      end

      assert ending() == {85, @success}

      assert eventually(fn -> objectives(id, @gate) == [1] end, @patience),
             inspect(objectives(id, @gate))

      assert script_errors(zone) == []
    end

    test "the next wave comes 10 s after a wave is dead, before the clock's 30 s", %{
      id: id,
      zone: zone
    } do
      scale_time(0.5)

      guid =
        hardy(zone, connection(),
          id: id,
          position: @kit,
          character: [level: 14],
          health: 5_000_000
        )

      accept(zone, guid, @gate)
      stop_clock(zone, 10_000)

      # Killed as soon as the zone has it: the pause is the plan's only while the clock's next wave is
      # further off than that.
      kill(zone, wave_units(zone, [@soldier, @cadet], 4), guid)
      assert next_wave() == {85, 0}
      # (5 s here; the clock's 15 s are held, so nothing else brings it, and the kill has 10 s before the clock's
      # next wave would shorten the pause)
      assert_action(zone, {:timer, :wave, 5_000}, @patience)
      assert next_wave() == {85, 1}
    end

    # Each event shows its own words in the window, the last one staying: "Holdout starting!" for a status,
    # "Incoming!" for a wave, which the recording shows at every wave.
    test "a wave is announced after the status that goes with it", %{id: id, zone: zone} do
      scale_time(0.1)

      guid =
        hardy(zone, connection(),
          id: id,
          position: @kit,
          character: [level: 14],
          health: 5_000_000
        )

      accept(zone, guid, @gate)
      _ = await_packet(:server_path_soldier_holdout_status, @patience)

      # Nobody kills the first wave, so the second comes by the clock.
      order =
        for _ <- 1..4 do
          assert_receive {:sent, opcode, _, _}
                         when opcode in [
                                :server_path_soldier_holdout_status,
                                :server_path_soldier_hold_out_next_wave
                              ],
                         @patience

          opcode
        end

      assert order == [
               :server_path_soldier_holdout_status,
               :server_path_soldier_hold_out_next_wave,
               :server_path_soldier_holdout_status,
               :server_path_soldier_hold_out_next_wave
             ]
    end

    test "standing at the marker without the quest, or with it done, starts nothing", %{
      id: id,
      zone: zone
    } do
      save(id, @gate, 2, [1])
      marker = QuestHoldouts.get(@gate_step).position
      enter(zone, connection(), id: id, position: marker, character: [level: 14])
      enter(zone, connection(), id: id + 1, position: marker, character: [level: 14])
      Process.sleep(3_500)
      refute_received {:sent, :server_path_soldier_holdout_status, _, _}
      assert script(zone, "PathHoldout") == nil
    end

    test "a player who is still arriving at the place starts it when the arrival is over", %{
      id: id,
      zone: zone
    } do
      Application.put_env(:bezgelor_world, :arrival_grace_ms, 5_000)
      on_exit(fn -> Application.put_env(:bezgelor_world, :arrival_grace_ms, 0) end)
      save(id, @gate, 1, [0])
      before = System.monotonic_time(:millisecond)

      hardy(zone, connection(),
        id: id,
        position: QuestHoldouts.get(@gate_step).position,
        character: [level: 14, arriving: true],
        health: 5_000_000
      )

      _ = await_packet(:server_path_soldier_holdout_status, @patience)
      assert System.monotonic_time(:millisecond) - before >= 5_000
    end

    test "everybody dead ends it; a player who comes back to the place alive starts it again", %{
      id: id,
      zone: zone
    } do
      scale_time(0.2)
      marker = QuestHoldouts.get(@gate_step).position
      save(id, @gate, 1, [0])

      guid =
        hardy(zone, connection(),
          id: id,
          position: marker,
          character: [level: 14],
          health: 5_000_000
        )

      stop_clock(zone, 3_000)
      assert next_wave() == {85, 0}

      _ = wave_units(zone, [@soldier, @cadet], 4)
      assert {:ok, :killed} = Instance.death_admin(zone, guid, :kill)
      assert ending() == {85, @fail_death}

      assert eventually(fn -> alive(zone, [@soldier, @cadet], marker) == [] end, @patience),
             "the wave left the field"

      assert objectives(id, @gate) == [0]
      assert {:ok, _} = Instance.death_admin(zone, guid, :revive)
      assert next_wave() == {85, 0}
    end

    test "the attackers follow a player who backs away inside the holdout", %{id: id, zone: zone} do
      scale_time(0.2)

      guid =
        hardy(zone, connection(),
          id: id,
          position: @kit,
          character: [level: 14],
          health: 5_000_000
        )

      accept(zone, guid, @gate)
      stop_clock(zone, 3_000)
      assert next_wave() == {85, 0}
      first = MapSet.new(wave_units(zone, [@soldier, @cadet], 4), & &1.entity.guid)
      Process.sleep(4_000)

      # From Kit (33 m from the marker) straight back to 47 m, past the default leash of 40 m.
      {mx, my, mz} = QuestHoldouts.get(@gate_step).position
      {kx, _, kz} = @kit

      for step <- 1..15 do
        part = 1 + step * 0.03
        Instance.player_moved(zone, guid, {mx + (kx - mx) * part, my, mz + (kz - mz) * part}, nil)
        Process.sleep(250)
      end

      Process.sleep(2_000)

      now = System.monotonic_time(:millisecond)

      wave =
        for id <- [@soldier, @cadet],
            c <- creatures_of(zone, id, {mx, my, mz}, 120.0),
            c.entity.guid in first,
            do: {c.ai.state, distance(CreatureCombat.current_position(c, now), {mx, my, mz})}

      # (at Kit they fight at 28 m from the marker)
      assert length(wave) == 4

      assert Enum.all?(wave, fn {state, from_marker} ->
               state == :combat and from_marker > 36.0
             end),
             inspect(wave)
    end

    test "leaving the place ends it for the player", %{id: id, zone: zone} do
      scale_time(0.2)

      guid =
        hardy(zone, connection(),
          id: id,
          position: @kit,
          character: [level: 14],
          health: 5_000_000
        )

      accept(zone, guid, @gate)
      _ = await_packet(:server_path_soldier_holdout_status, @patience)
      Instance.player_moved(zone, guid, @far_away, nil)
      assert ending() == {85, @fail_leave}
      assert objectives(id, @gate) == [0]
    end

    test "a script reload ends the run and leaves nothing of it behind", %{
      id: id,
      zone: {world, instance} = zone
    } do
      scale_time(0.2)
      marker = QuestHoldouts.get(@dusk_step).position
      save(id, @dusk, 1, [1, 0, 0])

      hardy(zone, connection(),
        id: id,
        position: marker,
        character: [level: 14],
        health: 5_000_000
      )

      assert next_wave() == {334, 0}
      # (a wave runs; how many of it are there by now depends on the machine)
      assert eventually(fn -> alive(zone, [@ghoul], marker) != [] end, @patience)
      assert [%{spawn_def: %{entity_type: 10}}] = creatures_of(zone, @ring, marker, 1.0)

      send(GenServer.whereis(Instance.via_tuple(world, instance)), :scripts_reloaded)
      assert ending() == {334, 8}

      assert eventually(
               fn ->
                 creatures_of(zone, @ring, marker, 10.0) == [] and
                   alive(zone, [@ghoul], marker) == []
               end,
               @patience
             )

      assert next_wave() == {334, 0}
    end

    test "a second player on the step joins the running holdout and shares it", %{
      id: id,
      zone: zone
    } do
      scale_time(0.2)

      first =
        hardy(zone, connection(),
          id: id,
          position: @kit,
          character: [level: 14],
          health: 5_000_000
        )

      accept(zone, first, @gate)
      # (not the check every 2 s, which takes the second in)
      stop_clock(zone, 3_000)
      assert next_wave() == {85, 0}

      other = id + 1
      on_exit(fn -> MemoryStore.reset(other) end)
      save(other, @gate, 1, [0])
      marker = QuestHoldouts.get(@gate_step).position
      test = self()
      relay = spawn_link(fn -> relay(test) end)

      hardy(zone, connection(relay),
        id: other,
        position: marker,
        character: [level: 14],
        health: 5_000_000
      )

      assert_receive {:other, {:sent, :server_path_soldier_holdout_status, _, _}}, @patience

      for _ <- 0..2 do
        kill(zone, wave_units(zone, [@soldier, @cadet], 4), first)
      end

      assert eventually(
               fn -> objectives(id, @gate) == [1] and objectives(other, @gate) == [1] end,
               @patience
             )
    end
  end

  describe "a quest's run" do
    setup :zone

    test "nobody kills the wave: the time runs out and the step stays open", %{id: id, zone: zone} do
      scale_time(0.02)

      guid =
        hardy(zone, connection(),
          id: id,
          position: @kit,
          character: [level: 14],
          health: 5_000_000
        )

      accept(zone, guid, @gate)
      assert ending() == {85, @fail_time}
      assert eventually(fn -> script(zone, "PathHoldout") == nil end, @patience)
      assert objectives(id, @gate) == [0]
    end

    test "the waves come in at the marker and the Defender's line goes out; after a win the bodies stay",
         %{
           id: id,
           zone: zone
         } do
      scale_time(0.2)
      marker = QuestHoldouts.get(@gate_step).position

      guid =
        hardy(zone, connection(),
          id: id,
          position: @kit,
          character: [level: 14],
          health: 5_000_000
        )

      accept(zone, guid, @gate)
      stop_clock(zone, 3_000)
      assert [_defender] = creatures_of(zone, 19_819, marker, 10.0)

      assert eventually(
               fn ->
                 match?(
                   [%{spawn_def: %{entity_type: 10}}],
                   creatures_of(zone, @ring, marker, 1.0)
                 )
               end,
               @patience
             ),
             "the ring lies at the marker while the holdout runs"

      assert_action(zone, {:say, {:creature_id, 19_819}, {:text_id, 171_106}}, @patience)

      for _ <- 0..2 do
        units = wave_units(zone, [@soldier, @cadet], 4)
        assert Enum.all?(units, &(distance(&1.spawn_position, marker) < 3.5))
        kill(zone, units, guid)
      end

      assert ending() == {85, @success}
      assert eventually(fn -> creatures_of(zone, @ring, marker, 10.0) == [] end, @patience)

      assert Enum.sum(
               for c <- [@soldier, @cadet], do: length(creatures_of(zone, c, marker, 70.0))
             ) >= 4
    end

    # They went for the nearest player of the whole zone, on the quest or not.
    test "the attackers come for who takes part, not for somebody nearer to where they come in",
         %{
           id: id,
           zone: zone
         } do
      marker = QuestHoldouts.get(@gate_step).position
      other = id + 1
      on_exit(fn -> MemoryStore.reset(other) end)

      hardy(zone, connection(),
        id: other,
        position: marker,
        character: [level: 14],
        health: 5_000_000
      )

      guid =
        hardy(zone, connection(),
          id: id,
          position: @kit,
          character: [level: 14],
          health: 5_000_000
        )

      accept(zone, guid, @gate)
      assert next_wave() == {85, 0}
      assert targets(wave_units(zone, [@soldier, @cadet], 4)) == [guid]
    end

    test "attackers whose player died come for another who takes part", %{id: id, zone: zone} do
      scale_time(0.5)
      {guid, second} = two_on_the_step(zone, id)
      assert next_wave() == {85, 0}
      assert targets(wave_units(zone, [@soldier, @cadet], 4)) == [second]
      assert {:ok, :killed} = Instance.death_admin(zone, second, :kill)

      # (the next wave's attackers would send these too)
      stop_clock(zone, 3_000)
      marker = QuestHoldouts.get(@gate_step).position

      assert eventually(
               fn -> targets(alive(zone, [@soldier, @cadet], marker)) == [guid] end,
               @patience
             )
    end

    test "a stealthed player is passed over for one the attackers can see", %{id: id, zone: zone} do
      {guid, second} = two_on_the_step(zone, id)

      Instance.cast_spell(zone, second, %{
        spell4_id: 46_073,
        target_id: second,
        user_initiated: false
      })

      _ = await_packet(:server_unit_stealth, @patience)
      assert next_wave() == {85, 0}
      assert targets(wave_units(zone, [@soldier, @cadet], 4)) == [guid]
    end

    # The zone's own aggro starts no fight with a player under an AggroImmune aura (GitHub #1989);
    # the attackers are not sent at one either, and are once it has ended.
    test "a player no creature may start a fight with is sent the attackers once that ends", %{
      id: id,
      zone: zone
    } do
      scale_time(0.2)

      guid =
        hardy(zone, connection(),
          id: id,
          position: @kit,
          character: [level: 14],
          health: 5_000_000
        )

      # "Q4508 - Aggro Immune - Cinematic": one AggroImmune row of 10 s.
      Instance.cast_spell(zone, guid, %{spell4_id: 28_899, target_id: guid, user_initiated: false})

      assert eventually(fn -> aggro_immune?(zone, guid) end, @patience)
      accept(zone, guid, @gate)
      stop_clock(zone, 3_000)
      _ = wave_units(zone, [@soldier, @cadet], 4)

      # From one look at the zone, as soon as it has the wave (and not after the packets the client's parser checks):
      # the attackers' targets while the aura still lasts.
      assert {true, [nil]} = immune_and_targets(zone, guid),
             "the aura ended before the wave was counted, or an attacker was sent at the player"

      assert next_wave() == {85, 0}

      marker = QuestHoldouts.get(@gate_step).position

      assert eventually(
               fn -> targets(alive(zone, [@soldier, @cadet], marker)) == [guid] end,
               @patience
             )
    end

    test "a player who drops the quest is out of it", %{id: id, zone: zone} do
      scale_time(0.2)

      guid =
        hardy(zone, connection(),
          id: id,
          position: @kit,
          character: [level: 14],
          health: 5_000_000
        )

      accept(zone, guid, @gate)
      assert next_wave() == {85, 0}
      Instance.quest_abandon(zone, guid, @gate)
      assert ending() == {85, @fail_leave}
    end

    test "with nobody alive at the place a lost one does not start again", %{id: id, zone: zone} do
      scale_time(0.05)
      marker = QuestHoldouts.get(@gate_step).position
      save(id, @gate, 1, [0])

      guid =
        hardy(zone, connection(),
          id: id,
          position: marker,
          character: [level: 14],
          health: 5_000_000
        )

      stop_clock(zone)
      assert next_wave() == {85, 0}
      assert {:ok, :killed} = Instance.death_admin(zone, guid, :kill)
      assert ending() == {85, @fail_death}
      Process.sleep(3_000)
      assert script(zone, "PathHoldout") == nil
    end

    test "a player on the step starts it within 20 m of the place", %{id: id, zone: zone} do
      scale_time(0.05)
      save(id, @gate, 1, [0])
      {x, y, z} = QuestHoldouts.get(@gate_step).position

      guid =
        hardy(zone, connection(),
          id: id,
          position: {x + 22.0, y, z},
          character: [level: 14],
          health: 5_000_000
        )

      Process.sleep(3_000)
      assert script(zone, "PathHoldout") == nil
      Instance.player_moved(zone, guid, {x + 18.0, y, z}, nil)
      assert next_wave() == {85, 0}
    end

    test "a lost Ravenous Dusk starts again without using the charge again", %{id: id, zone: zone} do
      scale_time(0.2)
      save(id, @dusk, 1, [1, 0, 0])
      place = QuestHoldouts.get(@dusk_step).position

      guid =
        hardy(zone, connection(),
          id: id,
          position: place,
          character: [level: 14],
          health: 5_000_000
        )

      assert next_wave() == {334, 0}
      assert {:ok, :killed} = Instance.death_admin(zone, guid, :kill)
      assert ending() == {334, @fail_death}
      assert {:ok, _} = Instance.death_admin(zone, guid, :revive)
      assert next_wave() == {334, 0}
    end
  end

  describe "Ravenous Dusk" do
    setup :zone

    test "arming the charge starts it: four ghouls, two ghouls and a wight, then the malignant",
         %{id: id, zone: zone} do
      scale_time(0.2)
      save(id, @dusk, 1, [0, 0, 0])

      guid =
        hardy(zone, connection(),
          id: id,
          position: @at_charge,
          character: [level: 14],
          health: 5_000_000
        )

      # Walking up to the charge did the step before (reports 1197, 2170).
      Instance.player_moved(zone, guid, QuestHoldouts.get(@dusk_step).position, nil)
      Process.sleep(3_000)
      assert objectives(id, @dusk) == [0, 0, 0]
      refute_received {:sent, :server_path_soldier_holdout_status, _, _}

      [charge] = creatures_of(zone, @charge, @at_charge, 15.0)
      Instance.activate_unit(zone, guid, charge.entity.guid)
      stop_clock(zone, 3_000)

      for {wave, expected} <- [
            {0, %{@ghoul => 4}},
            {1, %{@ghoul => 2, @wight => 1}},
            {2, %{@malignant => 1}}
          ] do
        assert next_wave() == {334, wave}

        units =
          wave_units(zone, [@ghoul, @wight, @malignant], expected |> Map.values() |> Enum.sum())

        assert Enum.frequencies_by(units, & &1.entity.creature_id) == expected
        assert Enum.at(objectives(id, @dusk), 1) == 0

        # (the charge stays where it is all through the fight, as in the recording)
        refute charge.entity.guid in Instance.hidden_units(zone, guid)

        # On the floor the marker stands on: the terrain is 6.7 m under it here (BezgelorData.Terrain).
        {_, floor, _} = QuestHoldouts.get(@dusk_step).position
        assert Enum.all?(units, &(abs(elem(&1.spawn_position, 1) - floor) < 0.5))
        kill(zone, units, guid)
      end

      assert ending() == {334, @success}

      assert eventually(fn -> match?([1, 1 | _], objectives(id, @dusk)) end, @patience),
             inspect(objectives(id, @dusk))

      assert script_errors(zone) == []
    end
  end

  describe "Gallow's Departed" do
    setup :zone

    # The recording (Menelamdir, part 9, from 31:30) starts it by talking to Chronicler Holt. The marker, at the coffin
    # 6 m from him, did the step (reports 1738, 2218).
    test "standing at the coffin neither does the step nor starts it; talking to Holt does, and three waves come",
         %{
           id: id,
           zone: zone
         } do
      scale_time(0.2)
      guid = mourner(zone, id)
      Process.sleep(3_000)
      assert objectives(id, @memorial) == [0]
      refute_received {:sent, :server_path_soldier_holdout_status, _, _}

      talk_to_holt(zone, guid)
      stop_clock(zone, 3_000)

      assert %{event: 92, mode: 2, wave: 0xFFFFFFFF} =
               status(await_packet(:server_path_soldier_holdout_status, @patience))

      for {index, expected} <- [
            {1, %{@carver => 2, @pounder => 1}},
            {2, %{@gunner => 1, @carver => 2}},
            {3, %{@breaker => 1, @carver => 2}}
          ] do
        # (the event's waves are numbered 1, 2, 3: the client counts the numbers up to the one sent, 0x140616cf0)
        assert next_wave() == {92, index}
        units = throgs(zone, 3)
        assert Enum.frequencies_by(units, & &1.entity.creature_id) == expected
        assert objectives(id, @memorial) == [0], "wave #{index}"
        kill(zone, units, guid)
      end

      assert ending() == {92, @success}
      assert eventually(fn -> objectives(id, @memorial) == [1] end, @patience)
      assert script_errors(zone) == []
    end

    test "the attackers run in from far off, each wave from three of the same four points", %{
      id: id,
      zone: zone
    } do
      scale_time(0.2)
      guid = mourner(zone, id)
      talk_to_holt(zone, guid)

      # (and the area check every 2 s: the attackers are sent when they come in, the third wave's too)
      stop_clock(zone, 1_500)
      {mx, _, mz} = QuestHoldouts.get(@memorial_step).position

      for expected <- [
            [{@carver, :north}, {@carver, :south}, {@pounder, :southeast}],
            [{@gunner, :north}, {@carver, :south}, {@carver, :southwest}],
            [{@breaker, :north}, {@carver, :south}, {@carver, :southeast}]
          ] do
        _ = next_wave()
        units = throgs(zone, 3)
        assert targets(units) == [guid]

        from =
          for u <- units, {x, _, z} = u.spawn_position do
            assert :math.sqrt((x - mx) ** 2 + (z - mz) ** 2) > 25.0

            side =
              cond do
                z < mz - 25 -> :north
                z > mz + 25 -> :south
                x > mx -> :southeast
                true -> :southwest
              end

            {u.entity.creature_id, side}
          end

        assert Enum.sort(from) == Enum.sort(expected)
        kill(zone, units, guid)
      end
    end

    # A player on the step can stand up to 80 m from the coffin, and the points are up to 39 m from it: the south
    # attacker of the first wave reaches a player 55 m north of the coffin and does not turn back on the way.
    test "an attacker from a far point reaches a player on the far side of the coffin", %{
      id: id,
      zone: zone
    } do
      scale_time(0.2)
      guid = mourner(zone, id)
      talk_to_holt(zone, guid)
      stop_clock(zone, 3_000)
      {cx, cy, cz} = coffin()
      far = {cx, BezgelorData.Terrain.height_at(51, cx, cz - 55.0) || cy, cz - 55.0}
      Instance.player_moved(zone, guid, far, nil)
      assert next_wave() == {92, 1}
      [south] = for c <- throgs(zone, 3), elem(c.spawn_position, 2) > cz + 25.0, do: c

      reached =
        eventually(
          fn ->
            [c] =
              for c <- creatures_of(zone, @carver, far, 200.0),
                  c.entity.guid == south.entity.guid,
                  do: c

            send(self(), {:carver, c.ai.state})
            now = System.monotonic_time(:millisecond)
            distance(CreatureCombat.current_position(c, now), far) <= 8.0
          end,
          @patience
        )

      states = Enum.dedup(collect_states([]))
      assert reached, inspect(states)
      refute :evade in states, inspect(states)
    end

    test "the last wave's attackers come 5 s after it is announced, and it is not won before they are dead",
         %{
           id: id,
           zone: zone
         } do
      assert Holdout.wave_delay_ms(QuestHoldouts.get(@memorial_step), 2) == 5_000
      scale_time(0.2)
      guid = mourner(zone, id)
      talk_to_holt(zone, guid)
      assert next_wave() == {92, 1}
      kill(zone, throgs(zone, 3), guid)
      assert next_wave() == {92, 2}
      left = throgs(zone, 3)
      # The second wave outlives the clock's 40 s (8 s here) and dies once the third is announced.
      assert next_wave() == {92, 3}
      kill(zone, left, guid)
      refute_receive {:sent, :server_path_soldier_holdout_end, _, _}, 500
      units = throgs(zone, 3)
      log = Instance.scripts(zone, :log)

      announced =
        Enum.find(
          log,
          &match?({:packet, _, %ServerPathSoldierHoldOutNextWave{wave_index: 3}}, &1.action)
        )

      came = Enum.find(log, &match?({:spawn, @breaker, _, _}, &1.action))
      # (1 s here: the zone was told to wait that long, and a busy one can be later with it)
      assert_action(zone, {:timer, :attackers, 1_000, _})
      assert came.at - announced.at >= 950
      kill(zone, units, guid)
      assert ending() == {92, @success}
    end

    test "Holt speaks to a player who comes up, the mourners cry out, and Holt goes on after the victory",
         %{
           id: id,
           zone: zone
         } do
      scale_time(0.2)
      guid = mourner(zone, id)
      assert_action(zone, {:say, {:creature_id, @holt}, {:text_id, 184_251}}, @patience)
      assert_action(zone, {:say, {:creature_id, @holt}, {:text_id, 194_356}}, @patience)
      refute said?(zone, 174_737)

      talk_to_holt(zone, guid)
      stop_clock(zone, 3_000)
      # (a bubble only: the recording's chat does not have them)
      assert eventually(fn -> cried?(zone, 174_760) end, @patience)
      assert eventually(fn -> cried?(zone, 174_761) end, @patience)
      assert eventually(fn -> cried?(zone, 174_762) end, @patience)

      for _ <- 1..3 do
        _ = next_wave()
        kill(zone, throgs(zone, 3), guid)
      end

      assert ending() == {92, @success}
      assert eventually(fn -> cried?(zone, 193_028) end, @patience)
      assert_action(zone, {:say, {:creature_id, @holt}, {:text_id, 174_737}}, @patience)
      assert_action(zone, {:say, {:creature_id, @holt}, {:text_id, 193_103}}, @patience)
    end

    test "Holt has nothing to say to a player without the step, nor while it is fought", %{
      id: id,
      zone: zone
    } do
      scale_time(0.05)
      save(id, @memorial, 2, [1])

      hardy(zone, connection(),
        id: id,
        position: coffin(),
        character: [level: 10],
        health: 5_000_000
      )

      Process.sleep(2_500)
      refute said?(zone, 184_251)

      first = id + 1
      on_exit(fn -> MemoryStore.reset(first) end)
      guid = mourner(zone, first, {4051.0, -1054.0, -3890.0})
      talk_to_holt(zone, guid)
      run = eventually(fn -> script(zone, "PathHoldout") end, @patience)
      # (its time limit is 9 s here, and a slow machine can need as long to get this far)
      hold_timers(zone, run.id)
      Instance.player_moved(zone, guid, coffin(), nil)
      assert eventually(fn -> noticed(zone) == [guid] end, @patience)
      Process.sleep(500)
      assert script(zone, "PathHoldout")
      refute said?(zone, 184_251)
    end

    test "a player who comes up while it is fought is not greeted once it is over", %{
      id: id,
      zone: zone
    } do
      scale_time(0.5)
      guid = mourner(zone, id, {4051.0, -1054.0, -3890.0})
      talk_to_holt(zone, guid)
      run = eventually(fn -> script(zone, "PathHoldout") end, @patience)
      Instance.player_moved(zone, guid, coffin(), nil)
      assert eventually(fn -> noticed(zone) == [guid] end, @patience)
      Instance.scripts(zone, {:trigger, run.id, :on_signal, [:cancel, nil]})
      assert eventually(fn -> script(zone, "PathHoldout") == nil end, @patience)
      # (the second line of a greeting is due 2.1 s after it)
      Process.sleep(2_600)
      refute said?(zone, 184_251)
      refute said?(zone, 194_356)
    end

    test "a greeting stops when the holdout starts", %{id: id, zone: zone} do
      guid = mourner(zone, id)
      assert_action(zone, {:say, {:creature_id, @holt}, {:text_id, 184_251}}, @patience)
      talk_to_holt(zone, guid)
      assert eventually(fn -> script(zone, "PathHoldout") end, @patience)
      # (its second line is due 4.25 s after the first)
      Process.sleep(4_600)
      assert script(zone, "PathHoldout")
      refute said?(zone, 194_356)
    end

    test "Holt greets once when players come up one after another", %{id: id, zone: zone} do
      first = mourner(zone, id)
      assert_action(zone, {:say, {:creature_id, @holt}, {:text_id, 184_251}}, @patience)
      other = id + 1
      on_exit(fn -> MemoryStore.reset(other) end)
      second = mourner(zone, other)

      assert eventually(
               fn -> Enum.sort(noticed(zone)) == Enum.sort([first, second]) end,
               @patience
             )

      Process.sleep(300)
      assert Enum.count(actions(zone), &match?({_, {:say, _, {_, 184_251}}}, &1)) == 1
    end

    # The town's bank (a Personal Depositron at this place) is 22 m from where the northern attacker comes in, the
    # coffin 33 m.
    test "the attackers come for who takes part, not for somebody nearer to where they come in",
         %{id: id, zone: zone} do
      guid = mourner(zone, id)
      other = id + 1
      on_exit(fn -> MemoryStore.reset(other) end)

      hardy(zone, connection(),
        id: other,
        position: {4068.3, -1051.8, -3949.5},
        character: [level: 10],
        health: 5_000_000
      )

      talk_to_holt(zone, guid)
      assert next_wave() == {92, 1}
      assert for(c <- throgs(zone, 3), uniq: true, do: c.ai.target_guid) == [guid]
    end

    # The client never plays the mourners' own cower (Creature2 animation 5555): its prerequisite, type 126, is always
    # false there (0x1404a3dae -> 0x140001ba0), and an emote does not show over the animation four of them have instead.
    # The recording's mourners do not cower before the fight.
    test "the mourners cower and weep from the first wave on, and stand up one after another once it is over",
         %{
           id: id,
           zone: zone
         } do
      scale_time(0.2)
      guid = mourner(zone, id)
      assert cowering(zone) == []
      talk_to_holt(zone, guid)
      stop_clock(zone, 3_000)
      assert next_wave() == {92, 1}
      assert eventually(fn -> cowering(zone) == @citizens end, @patience)
      # (nobody before the wave is announced)
      log = actions(zone)

      announced =
        Enum.find_index(log, &match?({_, {:packet, _, %ServerPathSoldierHoldOutNextWave{}}}, &1))

      first = Enum.find_index(log, &match?({_, {:apply_aura, {:creature_id, _}, _}}, &1))
      assert announced < first
      assert eventually(fn -> posed(zone) == @citizens end, @patience)
      kill(zone, throgs(zone, 3), guid)

      for _ <- 2..3 do
        _ = next_wave()
        kill(zone, throgs(zone, 3), guid)
      end

      assert risen(zone) == []
      assert ending() == {92, @success}
      assert eventually(fn -> Enum.sort(risen(zone)) == @citizens end, @patience)
      assert List.last(risen(zone)) == 17_753
      assert eventually(fn -> posed(zone) == [] end, @patience)
      assert script_errors(zone) == []
    end

    test "Holt cannot be used while it runs, and can again once it is lost", %{id: id, zone: zone} do
      scale_time(0.05)
      guid = mourner(zone, id)
      [holt] = creatures_of(zone, @holt, coffin(), 15.0)
      talk_to_holt(zone, guid)
      stop_clock(zone)
      assert in_use() == {holt.entity.guid, 1}
      assert next_wave() == {92, 1}
      assert eventually(fn -> posed(zone) == @citizens end, @patience)
      assert {:ok, :killed} = Instance.death_admin(zone, guid, :kill)
      assert in_use() == {holt.entity.guid, 0}
      # (the mourners stand up after a defeat too)
      assert eventually(fn -> posed(zone) == [] end, @patience)
    end

    test "Holt is in use for a player who joins, and free for one who goes away", %{
      id: id,
      zone: zone
    } do
      guid = mourner(zone, id)
      [holt] = creatures_of(zone, @holt, coffin(), 15.0)
      talk_to_holt(zone, guid)
      assert in_use() == {holt.entity.guid, 1}
      test = self()
      other = id + 1
      on_exit(fn -> MemoryStore.reset(other) end)
      relay = spawn_link(fn -> relay(test) end)
      second = mourner(zone, other, coffin(), connection(relay))
      assert_receive {:other, {:sent, :server_unit_in_use, joined, _}}, @patience
      assert in_use_of(joined) == {holt.entity.guid, 1}
      Instance.player_moved(zone, second, {4051.0, -1054.0, -3820.0}, nil)
      assert_receive {:other, {:sent, :server_unit_in_use, away, _}}, @patience
      assert in_use_of(away) == {holt.entity.guid, 0}
    end

    test "a lost one waits for Holt to be talked to again", %{id: id, zone: zone} do
      scale_time(0.05)
      guid = mourner(zone, id)
      talk_to_holt(zone, guid)
      stop_clock(zone)
      assert next_wave() == {92, 1}
      assert {:ok, :killed} = Instance.death_admin(zone, guid, :kill)
      assert ending() == {92, @fail_death}
      assert {:ok, _} = Instance.death_admin(zone, guid, :revive)
      refute_receive {:sent, :server_path_soldier_hold_out_next_wave, _, _}, 3_500
      # (nobody thanks for a defence that was lost)
      refute said?(zone, 174_737)
      talk_to_holt(zone, guid)
      assert next_wave() == {92, 1}
    end
  end

  describe "Last One In, Shut the Door" do
    setup :zone

    # The steps' marker, WorldLocation2 37190, is the Exo-Lab's entrance, 160 m above the room.
    test "each defence is fought round the console it starts with, on the floor there", %{
      zone: zone
    } do
      for {step, console, _, _} <- [@first_console, @second_console] do
        h = QuestHoldouts.get(step)
        assert h.start == {:use, console}
        refute h.at_marker?
        {x, floor, z} = h.position
        [%{entity: %{position: {cx, cy, cz}}}] = creatures_of(zone, console, h.position, 5.0)
        assert_in_delta x, cx, 0.1
        assert_in_delta z, cz, 0.1
        # (it hangs on a pillar)
        assert_in_delta cy - floor, 2.2, 0.8
      end

      assert QuestHoldouts.get(@gate_step).at_marker?
    end

    # The recording (TheRealLink, part 18, from 24:01): both defences are the same two waves.
    test "using a console starts its two waves, a scientist and two probes, then an Augmentor", %{
      id: id,
      zone: zone
    } do
      scale_time(0.2)
      guid = in_exo_lab(zone, id, @first_console, [1, 0, 0, 0, 0])
      hold_check(zone)

      for {{_, _, event, _} = console, before, done} <- [
            {@first_console, [1, 1, 0, 0, 0], [1, 1, 1, 0, 0]},
            {@second_console, [1, 1, 1, 1, 0], [1, 1, 1, 1, 1]}
          ] do
        Instance.player_moved(zone, guid, beside(console), nil)
        use_console(zone, guid, console)
        stop_clock(zone, 3_000)

        assert %{event: ^event, mode: 2, wave: 0xFFFFFFFF} =
                 status(await_packet(:server_path_soldier_holdout_status, @patience))

        assert next_wave() == {event, 0}
        units = security(zone, console, 3)

        assert Enum.frequencies_by(units, & &1.entity.creature_id) == %{
                 @scientist => 1,
                 @probe => 2
               }

        assert Enum.all?(units, &(abs(Map.get(&1, :leash_range, 0.0) - leash(console)) < 0.01)),
               inspect(Enum.map(units, &Map.get(&1, :leash_range)))

        kill(zone, units, guid)
        assert next_wave() == {event, 1}
        units = security(zone, console, 1)
        assert [%{entity: %{creature_id: @augmentor}} = augmentor] = units
        assert_in_delta Map.get(augmentor, :leash_range, 0.0), leash(console), 0.01
        assert objectives(id, @exo_lab) == before
        kill(zone, units, guid)
        assert ending() == {event, @success}
        assert eventually(fn -> objectives(id, @exo_lab) == done end, @patience)
      end

      assert script_errors(zone) == []
    end

    test "the attackers come in before the door's force field, on the floor that rises to it", %{
      id: id,
      zone: zone
    } do
      scale_time(0.2)

      for {{step, _, _, {dx, dz}} = console, i, progress} <- [
            {@first_console, 0, [1, 0, 0, 0, 0]},
            {@second_console, 1, [1, 1, 1, 0, 0]}
          ] do
        on_exit(fn -> MemoryStore.reset(id + i) end)
        guid = in_exo_lab(zone, id + i, console, progress)
        use_console(zone, guid, console)
        stop_clock(zone, 3_000)
        {px, floor, pz} = QuestHoldouts.get(step).position

        for count <- [3, 1] do
          units = security(zone, console, count)

          for u <- units, {x, y, z} = u.spawn_position do
            assert :math.sqrt((x - dx) ** 2 + (z - dz) ** 2) < 19.0
            assert :math.sqrt((x - px) ** 2 + (z - pz) ** 2) > 10.0
            # (the terrain over the lab says nothing of its floor)
            assert_in_delta y - floor, 2.5, 1.0
          end

          places = for u <- units, do: u.spawn_position
          for a <- places, b <- places, a != b, do: assert(distance(a, b) > 2.5)
          kill(zone, units, guid)
        end
      end
    end

    test "the second wave is announced 5 s after the first is dead, and its Augmentor comes 5 s later" do
      for {step, _, _, _} <- [@first_console, @second_console] do
        h = QuestHoldouts.get(step)
        assert Holdout.initial_delay_ms(h) == 3_000
        assert Holdout.clear_pause_ms(h) == 5_000
        assert for(i <- 0..1, do: Holdout.wave_delay_ms(h, i)) == [0, 5_000]
      end
    end

    test "a console used out of its turn starts nothing", %{id: id, zone: zone} do
      scale_time(0.05)

      for {{console, progress}, i} <-
            Enum.with_index([
              {@second_console, [1, 1, 0, 0, 0]},
              {@first_console, [1, 1, 1, 0, 0]},
              {@second_console, [1, 1, 1, 1, 1]}
            ]) do
        on_exit(fn -> MemoryStore.reset(id + i) end)

        guid = in_exo_lab(zone, id + i, console, progress)
        use_console(zone, guid, console)
      end

      # (using one takes a cast of 2 s)
      refute_receive {:sent, :server_path_soldier_holdout_status, _, _}, 4_500
      assert script(zone, "PathHoldout") == nil
    end

    # ("(Optional) Enter the Exo-Lab's main corridor")
    test "the optional step before it is not asked for, neither to start it nor to start it again",
         %{
           id: id,
           zone: zone
         } do
      scale_time(0.05)
      guid = in_exo_lab(zone, id, @first_console, [0, 0, 0, 0, 0])
      hold_check(zone)
      use_console(zone, guid, @first_console)
      stop_clock(zone)
      assert next_wave() == {97, 0}
      assert {:ok, :killed} = Instance.death_admin(zone, guid, :kill)
      assert ending() == {97, @fail_death}
      assert {:ok, _} = Instance.death_admin(zone, guid, :revive)
      # (the rest after the last one is 0.5 s here)
      Process.sleep(600)
      check(zone)
      assert next_wave() == {97, 0}
    end

    # In the recording it hangs there all through the fight and after it; the server took it from the view of who had
    # used it, as a unit with nothing left for them.
    test "the console stays in view, red before and after its defence, green while it runs", %{
      id: id,
      zone: zone
    } do
      scale_time(0.2)
      conn = connection()
      guid = in_exo_lab(zone, id, @first_console, [1, 0, 0, 0, 0], conn)
      [console] = creatures_of(zone, 18_341, beside(@first_console), 5.0)
      CreatureViewers.add(console.entity.guid, conn)
      on_exit(fn -> CreatureViewers.remove(console.entity.guid, conn) end)
      assert eventually(fn -> screen(zone, @first_console) == 4 end, @patience)
      use_console(zone, guid, @first_console)
      stop_clock(zone, 3_000)
      assert stand_state() == {console.entity.guid, 3}
      assert next_wave() == {97, 0}
      assert screen(zone, @first_console) == 3
      refute console.entity.guid in Instance.hidden_units(zone, guid)
      kill(zone, security(zone, @first_console, 3), guid)
      kill(zone, security(zone, @first_console, 1), guid)
      assert ending() == {97, @success}
      assert stand_state() == {console.entity.guid, 4}
      assert eventually(fn -> screen(zone, @first_console) == 4 end, @patience)
      refute console.entity.guid in Instance.hidden_units(zone, guid)
    end

    test "a lost one starts again at the console, or when it is used again", %{id: id, zone: zone} do
      scale_time(0.05)
      guid = in_exo_lab(zone, id, @first_console, [1, 1, 0, 0, 0])
      stop_clock(zone)
      assert next_wave() == {97, 0}
      assert {:ok, :killed} = Instance.death_admin(zone, guid, :kill)
      assert ending() == {97, @fail_death}
      assert eventually(fn -> security(zone, @first_console) == [] end, @patience)
      assert screen(zone, @first_console) == 4
      hold_check(zone)
      assert {:ok, _} = Instance.death_admin(zone, guid, :revive)
      use_console(zone, guid, @first_console)
      assert next_wave() == {97, 0}
    end

    test "a player in the room who has not used the console yet does not take part", %{
      id: id,
      zone: zone
    } do
      guid = in_exo_lab(zone, id, @first_console, [1, 0, 0, 0, 0])
      other = id + 1
      on_exit(fn -> MemoryStore.reset(other) end)
      test = self()
      relay = spawn_link(fn -> relay(test) end)
      second = in_exo_lab(zone, other, @first_console, [1, 0, 0, 0, 0], connection(relay))
      use_console(zone, guid, @first_console)
      _ = await_packet(:server_path_soldier_holdout_status, @patience)
      refute_receive {:other, {:sent, :server_path_soldier_holdout_status, _, _}}, 3_000

      # Using it counts the step, and the run that is on takes them in.
      use_console(zone, second, @first_console)
      assert_receive {:other, {:sent, :server_path_soldier_holdout_status, _, _}}, @patience
    end

    test "the console says what it does, and the green Caretaker that it is over", %{
      id: id,
      zone: zone
    } do
      scale_time(0.2)
      guid = in_exo_lab(zone, id, @first_console, [1, 0, 0, 0, 0])

      for {{_, creature, _, _} = console, line, green} <- [
            {@first_console, 201_666, 23_584},
            {@second_console, 201_667, 23_585}
          ] do
        Instance.player_moved(zone, guid, beside(console), nil)
        assert bubbles(zone, [creature, green]) == []
        use_console(zone, guid, console)
        stop_clock(zone, 3_000)
        # (bubbles: the recording's chat has neither)
        assert eventually(fn -> bubbles(zone, [creature]) == [{creature, line}] end, @patience)
        kill(zone, security(zone, console, 3), guid)
        units = security(zone, console, 1)
        assert bubbles(zone, [green]) == []
        kill(zone, units, guid)
        assert eventually(fn -> bubbles(zone, [green]) == [{green, 199_124}] end, @patience)
      end
    end

    # In the recording before the console is used and all through the fight, every 6 to 14 s.
    test "the red Caretaker mutters while a player whose defence is not done is near, and only then",
         %{id: id, zone: zone} do
      scale_time(0.01)
      guid = in_exo_lab(zone, id, @first_console, [1, 1, 1, 0, 0])
      Process.sleep(4_500)
      assert muttered(zone) == []

      Instance.player_moved(zone, guid, beside(@second_console), nil)
      assert eventually(fn -> length(muttered(zone)) >= 2 end, @patience)

      assert Enum.all?(muttered(zone), fn {who, text} ->
               who == 23_583 and text in 199_108..199_117
             end)
    end

    test "the red Caretaker keeps the pause between two of its lines", %{id: id, zone: zone} do
      scale_time(0.01)
      _ = in_exo_lab(zone, id, @second_console, [1, 1, 1, 0, 0])
      hold_check(zone)
      check(zone)
      Process.sleep(100)
      # (the pause after this line is 6 to 9 s)
      Application.put_env(:bezgelor_world, :holdout_time_scale, 1.0)
      said = length(muttered(zone))
      # The zone takes its now for the next line between these two readings of the test's clock.
      before = System.monotonic_time(:millisecond)
      check(zone)
      assert length(muttered(zone)) == said + 1
      due = script_state(zone, "QuestHoldouts").mutters[23_583]
      later = System.monotonic_time(:millisecond)
      assert due >= before + 6_000 and due <= later + 9_000, inspect({due - before, due - later})
      check(zone)
      assert length(muttered(zone)) == said + 1
    end

    test "the red Caretaker goes on muttering while its defence is fought", %{id: id, zone: zone} do
      scale_time(0.05)
      _ = in_exo_lab(zone, id, @second_console, [1, 1, 1, 1, 0])
      hold_check(zone)
      check(zone)
      assert script(zone, "PathHoldout")
      said = length(muttered(zone))
      Process.sleep(500)
      check(zone)
      assert script(zone, "PathHoldout")
      assert length(muttered(zone)) == said + 1
    end

    test "the green Caretakers stand where the red ones do, each shown once its defence is won" do
      {:ok, defs, _designed} = BezgelorWorld.Zone.Creatures.world_spawn_defs(51)
      gate = &BezgelorWorld.Zone.VisibilityGates.gate/1

      # {red, green, red's gate, green's gate}: objective 2 or 4 not done / done.
      for {red, green, red_gate, green_gate} <- [
            {23_582, 23_584, 7836, 7838},
            {23_583, 23_585, 7837, 7839}
          ] do
        assert [red_at] = for(d <- defs, d.creature_id == red, do: d)
        assert [green_at] = for(d <- defs, d.creature_id == green, do: d)

        assert Enum.zip_with(red_at.position, green_at.position, &abs(&1 - &2)) |> Enum.max() <
                 0.01

        assert gate.(red) == red_gate
        assert gate.(green) == green_gate
      end
    end
  end

  describe "The Lifeblood Pool" do
    setup :zone

    # The recording (Checkpoint, part 05, from 2:12). Its marker did the step for who came to the pool (report 2156).
    test "coming to the pool neither does the step nor starts it; talking to Polovic does, and four waves come",
         %{
           id: id,
           zone: zone
         } do
      scale_time(0.2)

      # (from 40 m away, inside the step's marker and outside the reach of a start by standing there)
      {x, y, z} = pool()
      guid = at_the_pool(zone, id, [0, 0, 0], connection(), {x + 40.0, y, z})
      Instance.player_moved(zone, guid, pool(), nil)
      Process.sleep(2_500)
      refute_received {:sent, :server_path_soldier_holdout_status, _, _}
      assert Enum.at(objectives(id, @pool), 2) == 0

      hold_check(zone)
      talk_to_polovic(zone, guid)
      stop_clock(zone, 3_000)

      assert %{event: 319, mode: 2, wave: 0xFFFFFFFF} =
               status(await_packet(:server_path_soldier_holdout_status, @patience))

      for {wave, expected} <- [
            {0, %{@guardian => 2}},
            {1, %{@guardian => 3}},
            {2, %{@guardian => 4}},
            {3, %{@demetra => 1}}
          ] do
        assert next_wave() == {319, wave}
        units = torine(zone, expected |> Map.values() |> Enum.sum())
        assert Enum.frequencies_by(units, & &1.entity.creature_id) == expected
        assert Enum.at(objectives(id, @pool), 2) == 0
        kill(zone, units, guid)
      end

      assert ending() == {319, @success}
      assert eventually(fn -> Enum.at(objectives(id, @pool), 2) == 1 end, @patience)
      assert script_errors(zone) == []
    end

    test "the first Guardians come 9.5 s after they are announced, each next wave 2.7 s after the last one is dead" do
      h = QuestHoldouts.get(@pool_step)
      assert Holdout.initial_delay_ms(h) == 2_000
      assert Holdout.clear_pause_ms(h) == 2_700
      assert for(i <- 0..3, do: Holdout.wave_delay_ms(h, i)) == [9_500, 0, 0, 0]
    end

    # (the ring's four plates lie round the root in the recording)
    test "it is fought round the Godwood Root, and Polovic stands in front of it", %{zone: zone} do
      [root] = creatures_of(zone, 32_915, pool(), 5.0)
      assert distance(root.entity.position, pool()) < 1.0
      [%{spawn_position: {x, _, z}}] = creatures_of(zone, @polovic, pool(), 15.0)
      assert {Float.round(x, 1), Float.round(z, 1)} == {2082.8, -2967.7}
    end

    test "Polovic goes to the root and kneels there while it is fought, and back once it is lost",
         %{
           id: id,
           zone: zone
         } do
      scale_time(0.1)
      %{walks: [walk]} = QuestHoldouts.get(@pool_step)
      guid = at_the_pool(zone, id, [1, 0, 0])

      [%{spawn_position: home, entity: %{rotation: {yaw, _, _}}}] =
        creatures_of(zone, @polovic, pool(), 15.0)

      refute kneeling?(zone)
      talk_to_polovic(zone, guid)
      assert eventually(fn -> distance(standing(zone, @polovic), walk.to) < 0.5 end, @patience)
      assert eventually(fn -> kneeling?(zone) end, @patience)
      assert {:ok, :killed} = Instance.death_admin(zone, guid, :kill)
      assert eventually(fn -> not kneeling?(zone) end, @patience)
      assert eventually(fn -> distance(standing(zone, @polovic), home) < 0.5 end, @patience)
      # (and turned as she stood there)
      assert eventually(
               fn -> Enum.any?(actions(zone), &faces?(&1, @polovic, home, yaw)) end,
               @patience
             )

      # (nobody runs off after a defeat)
      assert creatures_of(zone, @polovic_copy, pool(), 60.0) == []
      assert script_errors(zone) == []
    end

    test "a lost one starts again at the root for who has spoken with Polovic", %{
      id: id,
      zone: zone
    } do
      scale_time(0.2)
      guid = at_the_pool(zone, id, [1, 0, 0])
      talk_to_polovic(zone, guid)
      assert next_wave() == {319, 0}
      assert {:ok, :killed} = Instance.death_admin(zone, guid, :kill)
      assert ending() == {319, @fail_death}
      assert {:ok, _} = Instance.death_admin(zone, guid, :revive)
      assert next_wave() == {319, 0}
    end

    test "what is said: at the start, as the Guardians come, as each wave falls, and by Demetra",
         %{
           id: id,
           zone: zone
         } do
      scale_time(0.2)
      %{walks: [%{look: look}]} = QuestHoldouts.get(@pool_step)
      guid = at_the_pool(zone, id, [1, 0, 0])
      talk_to_polovic(zone, guid)
      stop_clock(zone, 3_000)
      assert_action(zone, {:say, {:creature_id, @polovic}, {:text_id, 480_633}}, @patience)
      assert_action(zone, {:say, {:creature_id, @polovic}, {:text_id, 328_881}}, @patience)

      for {count, fallen} <- [{2, 1}, {3, 2}, {4, 3}] do
        units = torine(zone, count)

        if count == 2 do
          assert_action(zone, {:say, {:creature_id, @polovic}, {:text_id, 328_864}})
          # (she has run to the root by then, and turns to it)
          assert_action(zone, {:face, {:creature_id, @polovic}, ^look})
        end

        assert times_said(zone, 492_041) == fallen - 1
        kill(zone, units, guid)
        assert eventually(fn -> times_said(zone, 492_041) == fallen end, @patience)
      end

      units = torine(zone, 1)
      assert_action(zone, {:say, {:creature_id, @demetra}, {:line, 306_326}}, @patience)
      refute said?(zone, 492_042)
      kill(zone, units, guid)
      assert eventually(fn -> said?(zone, 492_042) end, @patience)
      assert times_said(zone, 492_041) == 3

      # (the last one before the step is done: who has done it no longer sees her)
      assert_action(zone, {:advance_objective, _, @pool_step, _}, @patience)
      log = actions(zone)
      said = Enum.find_index(log, &match?({_, {:say, _, {_, 492_042}}}, &1))
      done = Enum.find_index(log, &match?({_, {:advance_objective, _, @pool_step, _}}, &1))
      assert said < done
    end

    # The client hides Polovic (33231) once the step is done (prerequisite 22484), and the recording shows her run off
    # to the west: a copy of her, 36253 "Personal".
    test "after the victory a copy of Polovic appears where she knelt, speaks and runs off", %{
      id: id,
      zone: zone
    } do
      scale_time(0.2)
      [polovic] = QuestHoldouts.get(@pool_step).leavers
      assert polovic.creature_id == @polovic_copy
      guid = at_the_pool(zone, id, [1, 0, 0])
      talk_to_polovic(zone, guid)
      stop_clock(zone, 3_000)
      for count <- [2, 3, 4, 1], do: kill(zone, torine(zone, count), guid)
      assert ending() == {319, @success}

      # (read from its spawn: it is off again 1.4 s later)
      at = polovic.at
      assert_action(zone, {:spawn, @polovic_copy, ^at, _}, @patience)

      # (turned to the root, as she knelt)
      assert [yaw] = for({_, {:spawn, @polovic_copy, ^at, opts}} <- actions(zone), do: opts.yaw)
      {ax, _, az} = at
      {lx, _, lz} = polovic.look
      assert_in_delta yaw, :math.atan2(-(lx - ax), -(lz - az)), 1.0e-6

      assert_action(zone, {:say, {:creature_id, @polovic_copy}, {:text_id, 328_856}}, @patience)

      last = List.last(polovic.path)

      assert_action(
        zone,
        {:move_to, {:spawned, {:leaver, _, @polovic_copy, _}}, ^last, _},
        @patience
      )

      # (she is gone at the end of her way)
      way =
        [polovic.at | polovic.path]
        |> Enum.chunk_every(2, 1, :discard)
        |> Enum.map(fn [a, b] -> distance(a, b) end)

      ms = round(1_000 * Enum.sum(way) / polovic.speed)

      assert eventually(
               fn -> creatures_of(zone, @polovic_copy, pool(), 200.0) == [] end,
               ms + @patience
             )

      assert script_errors(zone) == []
    end

    # Somebody there who has not done 6955 does not see Polovic (prerequisite 22484), and so does not hear her either.
    test "each of two who won sees and hears a copy of their own; somebody there who cannot see Polovic hears neither",
         %{
           id: id,
           zone: zone
         } do
      scale_time(0.2)
      on_exit(fn -> for i <- [id + 1, id + 2], do: MemoryStore.reset(i) end)
      first = at_the_pool(zone, id, [1, 0, 0], listener(:first))
      second = at_the_pool(zone, id + 1, [1, 0, 0], listener(:second))

      hardy(zone, listener(:bystander),
        id: id + 2,
        position: pool(),
        character: [level: 12],
        health: 5_000_000
      )

      talk_to_polovic(zone, first)
      stop_clock(zone, 3_000)
      for count <- [2, 3, 4], do: kill(zone, torine(zone, count), first)
      # (Demetra speaks as she comes: not once she is dead)
      units = torine(zone, 1)
      assert_action(zone, {:say, {:creature_id, @demetra}, {:line, 306_326}}, @patience)
      kill(zone, units, first)

      assert eventually(
               fn -> length(creatures_of(zone, @polovic_copy, pool(), 20.0)) == 2 end,
               @patience
             )

      copies = creatures_of(zone, @polovic_copy, pool(), 20.0)
      assert Enum.sort(for(c <- copies, do: c.spawn_def.only_for)) == Enum.sort([first, second])
      assert_action(zone, {:say, {:creature_id, @polovic_copy}, {:line, 328_857}}, @patience)

      # (Polovic's lines and the copy's 328856 in the chat, its 328857 as a bubble)
      heard = Enum.sort([text(328_856) | Enum.map(@polovic_lines, &text/1)])

      for who <- [:first, :second] do
        assert eventually(fn -> Enum.count(bubbles(who), &(&1 == 328_857)) == 1 end, @patience),
               "#{who}"

        assert eventually(fn -> Enum.sort(chat_texts(who)) == heard end, @patience),
               "#{who}: #{inspect(chat_texts(who))}"
      end

      assert 306_326 in bubbles(:bystander)
      refute 328_857 in bubbles(:bystander)
      assert chat_texts(:bystander) == []
    end
  end

  # -- helpers -------------------------------------------------------------------------------------

  # Two players on "Defend the Gate": one beside Kit, 33 m from the marker, and a Stalker at the marker, who starts it.
  defp two_on_the_step(zone, id) do
    other = id + 1
    on_exit(fn -> MemoryStore.reset(other) end)
    for i <- [id, other], do: save(i, @gate, 1, [0])

    guid =
      hardy(zone, connection(), id: id, position: @kit, character: [level: 14], health: 5_000_000)

    marker = QuestHoldouts.get(@gate_step).position
    stalker = [level: 14, class: 5]

    {guid,
     hardy(zone, connection(), id: other, position: marker, character: stalker, health: 5_000_000)}
  end

  # `ScriptCase.enter/3`'s `health:` gives way to the character's own on entry (2,800 at level 14), and a player who
  # stands in a wave dies in about 16 s: the zone is given the health after the entry.
  defp hardy(zone, conn, opts) do
    guid = enter(zone, conn, opts)
    health = Keyword.fetch!(opts, :health)
    :ok = Instance.update_entity(zone, guid, &%{&1 | health: health, max_health: health})
    guid
  end

  defp targets(units), do: for(c <- units, uniq: true, do: c.ai.target_guid)

  defp aggro_immune?({world, instance}, guid) do
    state = GenServer.call(Instance.via_tuple(world, instance), :get_state)
    BezgelorWorld.Zone.PlayerAuras.aggro_immune?(state.player_info[guid])
  end

  # Whether the player is immune to aggro, and the targets of the Gate's living attackers, from one
  # look at the zone.
  defp immune_and_targets({world, instance}, guid) do
    state = GenServer.call(Instance.via_tuple(world, instance), :get_state)
    marker = QuestHoldouts.get(@gate_step).position

    targets =
      for c <- Map.values(state.zone_creatures.creatures),
          c.entity.creature_id in [@soldier, @cadet],
          c.entity.health > 0,
          distance(c.entity.position, marker) < 70.0,
          uniq: true,
          do: c.ai.target_guid

    {BezgelorWorld.Zone.PlayerAuras.aggro_immune?(state.player_info[guid]), targets}
  end

  defp pool, do: QuestHoldouts.get(@pool_step).position

  defp at_the_pool(zone, id, progress, conn \\ connection(), position \\ nil) do
    save(id, @pool, 1, progress)

    MemoryStore.save_quest(id, %{id: @before_pool, state: 3, flags: 0, objectives: [], reset: nil})

    hardy(zone, conn,
      id: id,
      position: position || pool(),
      character: [level: 12],
      health: 5_000_000
    )
  end

  # A connection whose packets come to the test as `{name, opcode, data}`, as they are sent (not by way of the client's
  # parser, as `connection/0` sends them).
  defp listener(name) do
    test = self()
    spawn_link(fn -> listen(test, name) end)
  end

  defp listen(test, name) do
    receive do
      {:"$gen_cast", {:send_packet, opcode, data}} -> send(test, {name, opcode, data})
      _ -> :ok
    end

    listen(test, name)
  end

  # What a listener has been sent so far, and the texts of the bubbles among it.
  defp packets(name, opcode) do
    {:messages, messages} = Process.info(self(), :messages)
    for {^name, ^opcode, data} <- messages, do: data
  end

  defp bubbles(name) do
    for data <- packets(name, :server_story_text_unit) do
      {:ok, text_id, _} = PacketReader.read_bits(PacketReader.new(data), 32)
      text_id
    end
  end

  # The texts of the chat lines a listener has been sent (ServerChat: channel, chat id, three flags, realm, sender, its
  # name and realm, presence, text).
  defp chat_texts(name) do
    for data <- packets(name, :server_chat) do
      r = PacketReader.new(data)
      {:ok, _, r} = PacketReader.read_bits(r, 14 + 64 + 3 + 14 + 64)
      {:ok, _, r} = PacketReader.read_wide_string(r)
      {:ok, _, r} = PacketReader.read_wide_string(r)
      {:ok, _, r} = PacketReader.read_bits(r, 3)
      {:ok, text, _} = PacketReader.read_wide_string(r)
      text
    end
  end

  defp text(text_id) do
    {:ok, text} = BezgelorData.get_text(text_id)
    text
  end

  # A turn of the creature to a point that faces the yaw from `from`.
  defp faces?({_, {:face, {:creature_id, creature}, {x, _, z}}}, creature, {fx, _, fz}, yaw),
    do: abs(:math.atan2(-(x - fx), -(z - fz)) - yaw) < 1.0e-6

  defp faces?(_action, _creature, _from, _yaw), do: false

  # (the client says it talks to a unit without an activate spell: ClientEntityInteract)
  defp talk_to_polovic(zone, guid) do
    [polovic] = creatures_of(zone, @polovic, pool(), 15.0)
    Instance.entity_interact(zone, guid, polovic.entity.guid)
  end

  # The living attackers of the pool, once all `count` are there.
  defp torine(zone, count) do
    ids = [@guardian, @demetra]

    assert eventually(fn -> length(alive(zone, ids, pool())) == count end, @patience),
           "#{length(alive(zone, ids, pool()))} of #{count}"

    alive(zone, ids, pool())
  end

  defp kneeling?(zone) do
    [%{spell: spell}] = QuestHoldouts.get(@pool_step).poses

    Enum.any?(creatures_of(zone, @polovic, pool(), 15.0), fn c ->
      Enum.any?(Map.get(c, :auras, %{}), fn {_, a} -> a.spell4_id == spell end)
    end)
  end

  # Where a creature is now, on its way too.
  defp standing(zone, creature) do
    [c | _] = creatures_of(zone, creature, pool(), 200.0)
    CreatureCombat.current_position(c, System.monotonic_time(:millisecond))
  end

  defp times_said(zone, text_id),
    do: Enum.count(actions(zone), &match?({_, {:say, _, {_, ^text_id}}}, &1))

  # A player of "Last One In, Shut the Door" beside a console.
  defp in_exo_lab(zone, id, console, progress, conn \\ connection()) do
    save(id, @exo_lab, 1, progress)

    hardy(zone, conn,
      id: id,
      position: beside(console),
      character: [level: 13],
      health: 5_000_000
    )
  end

  defp beside({step, _, _, _}), do: QuestHoldouts.get(step).position

  # How far a console's attackers chase: 80 m and the distance on the ground from its place to the farthest point they
  # come from (97.5 m at the first console, 101.1 m at the second).
  defp leash({step, _, _, _}) do
    %{position: {px, _, pz}, waves: waves} = QuestHoldouts.get(step)

    far =
      for %{from: from} <- waves, point <- from, point != nil do
        {x, z} = if tuple_size(point) == 3, do: {elem(point, 0), elem(point, 2)}, else: point
        :math.sqrt((x - px) ** 2 + (z - pz) ** 2)
      end

    80.0 + Enum.max(far)
  end

  defp use_console(zone, guid, {_, creature, _, _} = console) do
    [unit] = creatures_of(zone, creature, beside(console), 15.0)
    Instance.activate_unit(zone, guid, unit.entity.guid)
  end

  # The living attackers at a console, once all `count` are there.
  defp security(zone, console, count) do
    assert eventually(fn -> length(security(zone, console)) == count end, @patience),
           "#{length(security(zone, console))} of #{count}"

    security(zone, console)
  end

  defp security(zone, console) do
    for id <- [@scientist, @probe, @augmentor],
        c <- creatures_of(zone, id, beside(console), 35.0),
        c.entity.health > 0,
        do: c
  end

  # The StandState a console is created in for who comes into view.
  defp screen(zone, {_, creature, _, _} = console) do
    [%{spawn_def: spawn_def}] = creatures_of(zone, creature, beside(console), 5.0)
    Enum.find_value(spawn_def[:stat_overrides] || [], &(&1.stat_id == 12 and &1.value))
  end

  # What the red Caretakers said, `{who, text}`.
  defp muttered(zone), do: bubbles(zone, [23_582, 23_583])

  # The lines creatures said over their heads, `{who, text}`.
  defp bubbles(zone, creatures) do
    for {_, {:say, {:creature_id, who}, {:line, text}}} <- actions(zone),
        who in creatures,
        do: {who, text}
  end

  # The check every 2 s starts a holdout too, for who stands at its place: from here on only `check/1` runs it.
  defp hold_check(zone), do: hold_timers(zone, script(zone, "QuestHoldouts").id, 0)
  defp check(zone), do: trigger(zone, "QuestHoldouts", :on_timer, [:check, nil])

  defp stand_state(timeout \\ @patience) do
    r = PacketReader.new(await_packet(:server_entity_stand_state, timeout))
    {:ok, unit, r} = PacketReader.read_bits(r, 32)
    {:ok, state, _} = PacketReader.read_bits(r, 4)
    {unit, state}
  end

  defp coffin, do: QuestHoldouts.get(@memorial_step).position

  defp collect_states(acc) do
    receive do
      {:carver, state} -> collect_states([state | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # Who `QuestHoldouts` saw at the memorial at its last check.
  defp noticed(zone), do: Map.get(script_state(zone, "QuestHoldouts").near, @memorial_step, [])

  defp mourner(zone, id, position \\ nil, conn \\ connection()) do
    save(id, @memorial, 1, [0])

    hardy(zone, conn,
      id: id,
      position: position || coffin(),
      character: [level: 10],
      health: 5_000_000
    )
  end

  defp talk_to_holt(zone, guid) do
    [holt] = creatures_of(zone, @holt, coffin(), 15.0)
    Instance.activate_unit(zone, guid, holt.entity.guid)
  end

  # The living attackers of the memorial, once all `count` are there.
  defp throgs(zone, count) do
    ids = [@carver, @pounder, @breaker, @gunner]

    assert eventually(fn -> length(alive(zone, ids, coffin())) == count end, @patience),
           "#{length(alive(zone, ids, coffin()))} of #{count}"

    alive(zone, ids, coffin())
  end

  # The people given a pose spell, and those it was taken off again, in that order.
  defp cowering(zone),
    do:
      Enum.sort(
        for {_, {:apply_aura, {:creature_id, who}, _spell}} <- actions(zone), uniq: true, do: who
      )

  # The mourners who have a pose's aura.
  defp posed(zone) do
    poses =
      for pose <- QuestHoldouts.get(@memorial_step).poses, do: {pose.creature_id, pose.spell}

    Enum.sort(
      for {who, spell} <- poses,
          c <- creatures_of(zone, who, coffin(), 15.0),
          Enum.any?(Map.get(c, :auras, %{}), fn {_, aura} -> aura.spell4_id == spell end),
          do: who
    )
  end

  defp risen(zone),
    do:
      for(
        {_, {:remove_aura, {:creature_id, who}, _, :any}} <- actions(zone),
        uniq: true,
        do: who
      )

  defp in_use(timeout \\ @patience), do: in_use_of(await_packet(:server_unit_in_use, timeout))

  defp in_use_of(data) do
    r = PacketReader.new(data)
    {:ok, unit, r} = PacketReader.read_bits(r, 32)
    {:ok, in_use, _} = PacketReader.read_bits(r, 1)
    {unit, in_use}
  end

  defp said?(zone, text_id),
    do: Enum.any?(actions(zone), fn {_, action} -> match?({:say, _, {_, ^text_id}}, action) end)

  # A mourner's speech bubble.
  defp cried?(zone, text_id) do
    Enum.any?(actions(zone), fn
      {_, {:say, {:creature_id, who}, {:line, ^text_id}}} -> who in @citizens
      _ -> false
    end)
  end

  defp zone(_context) do
    id = 83_000 + 10 * System.unique_integer([:positive])
    MemoryStore.reset(id)
    on_exit(fn -> MemoryStore.reset(id) end)
    # The map scripts of world 51 as production binds them.
    scripts = for {module, args} <- Registry.lookup(:map, 51), do: {:map, :all, module, args}

    zone =
      start_zone(
        world_id: 51,
        instance_id: 870_000 + System.unique_integer([:positive]),
        scripts: scripts
      )

    {:ok, id: id, zone: zone}
  end

  defp scale_time(scale) do
    Application.put_env(:bezgelor_world, :holdout_time_scale, scale)
    on_exit(fn -> Application.delete_env(:bezgelor_world, :holdout_time_scale) end)
  end

  # A holdout at a twentieth of its time sends the next wave 1.5 s after the last and is over in 9 s, sooner than a busy
  # machine gets to kill a wave. From here on the run starts no timer of `min_ms` or more. The hold cancels the running
  # ones that still have `min_ms` left and keeps the others, so it has to come before the clock's timer runs below
  # `min_ms`: the tests that kill waves run at a fifth of the time and hold the timers of 3 s or more, which gives it
  # about 4.6 s after the run starts (the clock's next wave comes 6 s after the first, 7 s in Ravenous Dusk). The test of
  # the pause after a cleared wave runs at a half and holds those of 10 s or more (9.25 s).
  defp stop_clock(zone, min_ms \\ 1_000) do
    run = eventually(fn -> script(zone, "PathHoldout") end, @patience)
    assert run, "no holdout runs"
    hold_timers(zone, run.id, min_ms)
  end

  defp save(id, quest, state, progress),
    do:
      MemoryStore.save_quest(id, %{
        id: quest,
        state: state,
        flags: 2,
        objectives: progress,
        checklist: %{},
        reset: nil
      })

  defp accept(zone, guid, quest),
    do: assert({:ok, _} = Instance.quest_command(zone, guid, {:add, quest}))

  defp objectives(id, quest) do
    with %{objectives: objectives} <- Enum.find(MemoryStore.load(id), &(&1.id == quest)),
         do: objectives
  end

  defp alive(zone, ids, at),
    do: for(id <- ids, c <- creatures_of(zone, id, at, 70.0), c.entity.health > 0, do: c)

  # The living attackers of the wave just released, once all `count` are there.
  defp wave_units(zone, ids, count) do
    at =
      if @ghoul in ids,
        do: QuestHoldouts.get(@dusk_step).position,
        else: QuestHoldouts.get(@gate_step).position

    assert eventually(fn -> length(alive(zone, ids, at)) == count end, @patience),
           "#{length(alive(zone, ids, at))} of #{count}"

    alive(zone, ids, at)
  end

  defp kill(zone, units, guid),
    do: for(c <- units, do: damage(zone, c.entity.guid, guid, 10_000_000))

  defp next_wave(timeout \\ @patience) do
    r = PacketReader.new(await_packet(:server_path_soldier_hold_out_next_wave, timeout))
    {:ok, event, r} = PacketReader.read_bits(r, 14)
    {:ok, wave, _} = PacketReader.read_bits(r, 32)
    {event, wave}
  end

  defp ending(timeout \\ @patience) do
    r = PacketReader.new(await_packet(:server_path_soldier_holdout_end, timeout))
    {:ok, event, r} = PacketReader.read_bits(r, 14)
    {:ok, reason, _} = PacketReader.read_bits(r, 32)
    {event, reason}
  end

  # ServerPathSoldierHoldoutStatus: event 14, a list of units (none here), unit 32, boss 1, mode 32, clock 32, wave 32.
  defp status(data) do
    r = PacketReader.new(data)
    {:ok, event, r} = PacketReader.read_bits(r, 14)
    {:ok, 0, r} = PacketReader.read_bits(r, 32)
    {:ok, _unit, r} = PacketReader.read_bits(r, 32)
    {:ok, _boss, r} = PacketReader.read_bits(r, 1)
    {:ok, mode, r} = PacketReader.read_bits(r, 32)
    {:ok, _clock, r} = PacketReader.read_bits(r, 32)
    {:ok, wave, _} = PacketReader.read_bits(r, 32)
    %{event: event, mode: mode, wave: wave}
  end

  defp relay(test) do
    receive do
      message -> send(test, {:other, message})
    end

    relay(test)
  end

  defp distance({x1, y1, z1}, {x2, y2, z2}),
    do: :math.sqrt(:math.pow(x1 - x2, 2) + :math.pow(y1 - y2, 2) + :math.pow(z1 - z2, 2))
end
