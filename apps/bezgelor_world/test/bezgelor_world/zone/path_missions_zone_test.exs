defmodule BezgelorWorld.Zone.PathMissionsZoneTest do
  @moduledoc """
  The remaining path mission types driven through a real zone instance
  (`BezgelorWorld.Zone.PathHooks`): Soldier holdouts on the scripting layer
  (win, timed win, leaving), Explorer nodes (movement and the client's
  report), cartography, Scientist scanbot scans, and the progress feed.
  Every packet is checked by the client oracle (ScriptCase).
  """
  use BezgelorWorld.ScriptCase

  alias BezgelorProtocol.PacketReader
  alias BezgelorWorld.Path.MemoryStore

  @moduletag :path_missions

  defmodule Spawner do
    @moduledoc false
    use BezgelorWorld.Script, name: "PathTestSpawner"

    @impl true
    def on_signal({:spawn, creature_id, position}, _data, _ctx),
      do: [{:spawn, creature_id, position, %{tag: :test}}]

    def on_signal(_name, _data, _ctx), do: :ok
  end

  # Northern Wilds (subzone of 35): Soldier episode 8, Explorer 9, Scientist 28.
  @northern_wilds 35
  # Galeras (zone 29, world 51): Exile Soldier episode 51.
  @galeras 29
  # The client's quest test island (world 625), zone of its Soldier episode 46.
  @test_island 642
  @holdout_yeti 156
  @holdout_timed 34
  @vista 35
  # Vista 35's node: WorldLocation2 8912
  @vista_node {4469.2, -701.6, -5516.5}
  @scan_vitalium 160
  @vitalium_crystal 15_888

  # Levian Bay (world 1387, zone 1304): Dominion Soldier episode 226. HOLDOUT:
  # Fray in the Fog (1261, PathSoldierEvent 183) at WorldLocation2 19380,
  # beacon 26129; its attackers are level 3 in Creature2. Fire in the Sky's
  # beacon 26715 is level 4 there.
  @levian_bay 1304
  @dominion 166
  @fray_in_the_fog 1261
  @fray_place {-3613.92, -981.22, -6242.2}
  @fray_beacon 26_129
  @sky_beacon 26_715

  setup do
    previous = Application.get_env(:bezgelor_world, :holdout_time_scale)
    Application.put_env(:bezgelor_world, :holdout_time_scale, 0.02)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:bezgelor_world, :holdout_time_scale, previous),
        else: Application.delete_env(:bezgelor_world, :holdout_time_scale)
    end)

    :ok
  end

  # A holdout beacon unit at a holdout's place (the Yeti holdout's by default), at `level`.
  defp spawn_beacon(zone, creature_id, position \\ {4157.45, -744.21, -5536.05}, level \\ 1) do
    {:ok, guid} = Instance.spawn_creature(zone, 1, position)

    :ok =
      Instance.update_creature(zone, guid, fn c ->
        entity = %{
          c.entity
          | creature_id: creature_id,
            health: 100,
            position: position,
            level: level
        }

        c
        |> Map.put(:entity, entity)
        |> Map.put(:spawn_def, %{faction1: 171, faction2: 171, entity_type: 10})
      end)

    guid
  end

  defp start(path, id, world_zone_id \\ @northern_wilds, opts \\ []) do
    MemoryStore.reset(id)
    on_exit(fn -> MemoryStore.reset(id) end)
    world_id = 961_000 + System.unique_integer([:positive])
    zone = start_zone(world_id: world_id, scripts: [{:map, [world_id], Spawner, nil}])
    conn = connection()

    guid =
      enter(zone, conn,
        id: id,
        position: Keyword.get(opts, :position, {4157.0, -744.0, -5536.0}),
        character:
          [active_path: path, world_zone_id: world_zone_id] ++
            Keyword.take(opts, [:faction_id, :level])
      )

    _ = collect_packets(300)
    {zone, guid}
  end

  defp mission_update(data) do
    r = PacketReader.new(data)
    {:ok, id, r} = PacketReader.read_bits(r, 15)
    {:ok, completed, r} = PacketReader.read_bits(r, 1)
    {:ok, flags, r} = PacketReader.read_bits(r, 32)
    {:ok, state, _} = PacketReader.read_bits(r, 32)
    %{id: id, completed: completed == 1, flags: flags, state: state}
  end

  # ServerQuestSpellShortcut: spell 18, reason 3, source 32, add 1
  defp shortcut(data) do
    r = PacketReader.new(data)
    {:ok, spell, r} = PacketReader.read_bits(r, 18)
    {:ok, reason, r} = PacketReader.read_bits(r, 3)
    {:ok, source, r} = PacketReader.read_bits(r, 32)
    {:ok, add, _} = PacketReader.read_bits(r, 1)
    %{spell: spell, reason: reason, source: source, add: add == 1}
  end

  # The client oracle checks every packet, which takes time: generous timeouts.
  defp await_mission(mission, timeout \\ 60_000) do
    data = await_packet(:server_path_mission_update, timeout)

    case mission_update(data) do
      %{id: ^mission} = update -> update
      _ -> await_mission(mission, timeout)
    end
  end

  # Kill whatever the holdout spawned around its place (not its beacon) until it
  # ends: the ServerPathSoldierHoldoutEnd payload and `{creature_id, level}` of
  # every unit hit.
  defp fight(zone, guid, position, deadline, seen \\ [], hit \\ MapSet.new()) do
    if System.monotonic_time(:millisecond) > deadline do
      flunk(
        "the holdout never ended: #{inspect(script_errors(zone))} #{inspect(Enum.frequencies(seen))}"
      )
    else
      targets =
        for c <- Instance.creatures_in_range(zone, position, 60.0),
            c.entity.creature_id not in [nil, 0],
            BezgelorData.Paths.holdout_for_beacon(c.entity.creature_id) == nil,
            (c.entity.health || 0) > 0 do
          Instance.damage_creature(zone, c.entity.guid, guid, 1_000_000)
          {c.entity.creature_id, c.entity.level}
        end

      hit = MapSet.union(hit, MapSet.new(targets))

      receive do
        {:sent, :server_path_soldier_holdout_end, data, verdict} ->
          assert verdict == :ok
          {data, hit}

        {:sent, op, _data, verdict} ->
          assert verdict == :ok, "#{op} rejected: #{inspect(verdict)}"
          fight(zone, guid, position, deadline, [op | seen], hit)
      after
        200 -> fight(zone, guid, position, deadline, seen, hit)
      end
    end
  end

  # ServerPathSoldierHoldoutEnd: {PathSoldierEvent, PlayerPathSoldierResult}.
  defp ending_reason(data) do
    r = PacketReader.new(data)
    {:ok, event, r} = PacketReader.read_bits(r, 14)
    {:ok, reason, _} = PacketReader.read_bits(r, 32)
    {event, reason}
  end

  describe "Soldier holdouts (Scripts.PathHoldout)" do
    test "a Holdout: status, waves, the boss wave, success completes the mission" do
      {zone, guid} = start(0, 9_101_001)
      Instance.path_mission(zone, guid, {:start_holdout, @holdout_yeti})

      status = await_packet(:server_path_soldier_holdout_status, 30_000)
      assert {:ok, 2, _} = PacketReader.read_bits(PacketReader.new(status), 14)

      _ = await_packet(:server_path_soldier_hold_out_next_wave, 30_000)

      {ending, _hit} =
        fight(
          zone,
          guid,
          {4157.45, -744.21, -5536.05},
          System.monotonic_time(:millisecond) + 120_000
        )

      r = PacketReader.new(ending)
      {:ok, 2, r} = PacketReader.read_bits(r, 14)
      assert {:ok, 9, _} = PacketReader.read_bits(r, 32)

      assert %{completed: true} = await_mission(@holdout_yeti)
      assert eventually(fn -> script(zone, "PathHoldout") == nil end, 2_000)
      assert MemoryStore.dump(9_101_001).missions[@holdout_yeti].completed
    end

    test "pressing F on the beacon (ClientActivateUnit) starts the holdout" do
      # The real client sends ClientActivateUnit, not ClientActivateUnitCast, for a
      # holdout beacon ("Press F to activate"): a tester's F did nothing before.
      {zone, guid} = start(0, 9_101_009)
      beacon = spawn_beacon(zone, 12_508)
      Instance.activate_unit(zone, guid, beacon, :plain)
      assert is_binary(await_packet(:server_path_soldier_holdout_status, 30_000))
    end

    test "a Timed holdout is won by lasting its time" do
      {zone, guid} = start(0, 9_101_002)
      Instance.path_mission(zone, guid, {:start_holdout, @holdout_timed})
      _ = await_packet(:server_path_soldier_holdout_status, 30_000)
      ending = await_packet(:server_path_soldier_holdout_end, 60_000)
      r = PacketReader.new(ending)
      {:ok, 13, r} = PacketReader.read_bits(r, 14)
      assert {:ok, 9, _} = PacketReader.read_bits(r, 32)
      assert %{completed: true} = await_mission(@holdout_timed)
    end

    test "a Holdout whose waves have no attacker is won once its last wave is out, not failed at its time limit" do
      # Mission 230 (a test island, PathSoldierEvent 1): no creature for any wave. Nothing can die to
      # clear a wave, so such a holdout used to end FailTimeOut (1) after maxEventTime with nothing to
      # fight (the day-one Exile Soldier, round 20261105T010550).
      {zone, guid} = start(0, 9_101_011, @test_island, position: {-147.1, -952.6, 127.6})
      Instance.path_mission(zone, guid, {:start_holdout, 230})
      _ = await_packet(:server_path_soldier_holdout_status, 30_000)
      ending = await_packet(:server_path_soldier_holdout_end, 60_000)
      r = PacketReader.new(ending)
      {:ok, 1, r} = PacketReader.read_bits(r, 14)
      assert {:ok, 9, _} = PacketReader.read_bits(r, 32)
      assert %{completed: true} = await_mission(230)
    end

    test "Conquer the Pell sends the Pell, and killing every wave wins it" do
      position = {5638.8, -1011.0, -2063.7}
      {zone, guid} = start(0, 9_101_013, @galeras, position: position, faction_id: 167)
      Instance.path_mission(zone, guid, {:start_holdout, 432})
      _ = await_packet(:server_path_soldier_holdout_status, 30_000)

      {ending, hit} = fight(zone, guid, position, System.monotonic_time(:millisecond) + 120_000)

      assert ending_reason(ending) == {74, 9}
      # The boss, Squall-Breaker, came with the Thundercall Pell.
      assert Enum.any?(hit, fn {creature, level} -> creature == 16_913 and level == 18 end),
             inspect(hit)
    end

    test "attackers no participant can attack are not spawned: a holdout of the faction's own people is won" do
      # A unit the participants cannot attack could never be killed, and the holdout ended FailTimeOut (the
      # day-one Exile Soldier, round 20261105T010550, 30 futile fights). Mission 662's attackers are Dominion
      # (faction 170), so a Dominion player (started directly) gets none of them.
      {zone, guid} = start(0, 9_101_012, @galeras, position: {4733.6, -863.7, -2092.5}, faction_id: 166)
      Instance.path_mission(zone, guid, {:start_holdout, 662})
      _ = await_packet(:server_path_soldier_holdout_status, 30_000)
      ending = await_packet(:server_path_soldier_holdout_end, 60_000)
      r = PacketReader.new(ending)
      {:ok, _event, r} = PacketReader.read_bits(r, 14)
      assert {:ok, 9, _} = PacketReader.read_bits(r, 32)
    end

    test "leaving the holdout fails it (FailLeaveArea) and the mission stays open" do
      {zone, guid} = start(0, 9_101_003)
      Instance.path_mission(zone, guid, {:start_holdout, @holdout_yeti})
      _ = await_packet(:server_path_soldier_holdout_status, 30_000)
      Instance.player_moved(zone, guid, {3900.0, -744.0, -5536.0}, nil)

      ending = await_packet(:server_path_soldier_holdout_end, 60_000)
      r = PacketReader.new(ending)
      {:ok, 2, r} = PacketReader.read_bits(r, 14)
      assert {:ok, 5, _} = PacketReader.read_bits(r, 32)

      refute Map.get(MemoryStore.dump(9_101_003).missions, @holdout_yeti, %{completed: false}).completed

      assert eventually(fn -> script(zone, "PathHoldout") == nil end, 2_000)
    end

    test "a second start while it runs joins instead" do
      {zone, guid} = start(0, 9_101_004)
      Instance.path_mission(zone, guid, {:start_holdout, @holdout_yeti})
      _ = await_packet(:server_path_soldier_holdout_status, 30_000)
      Instance.path_mission(zone, guid, {:start_holdout, @holdout_yeti})
      assert length(Enum.filter(script_list(zone), &(&1.name == "PathHoldout"))) == 1
      Instance.path_mission(zone, guid, {:cancel_holdout, @holdout_yeti})
      ending = await_packet(:server_path_soldier_holdout_end, 60_000)
      r = PacketReader.new(ending)
      {:ok, 2, r} = PacketReader.read_bits(r, 14)
      assert {:ok, 8, _} = PacketReader.read_bits(r, 32)
    end
  end

  # bez-450: Dominion Soldiers of every class found Levian Bay's holdouts 1261,
  # 1356 and 1361 started and ended but never completed. Every such end was a
  # failure (FailDeath 6, FailLeaveArea 5; the runs that won, 9, completed the
  # mission): the attackers took the beacon's level, and a captured beacon has no
  # Level stat, so it had the template's random 1-10 (level 9 and 10 attackers
  # against level 4 Soldiers in a level 5 holdout).
  describe "Levian Bay holdouts: levels, win and loss (bez-450)" do
    test "Fray in the Fog: the attackers fight at their Creature2 level, not the beacon's; the win completes the mission" do
      {zone, guid} = start_fray(9_101_050)
      # A level the random placeholder could give a captured beacon.
      beacon = spawn_beacon(zone, @fray_beacon, @fray_place, 10)
      Instance.activate_unit(zone, guid, beacon, :plain)

      _ = await_packet(:server_path_soldier_holdout_status, 30_000)
      _ = await_packet(:server_path_soldier_hold_out_next_wave, 30_000)

      {ending, hit} =
        fight(zone, guid, @fray_place, System.monotonic_time(:millisecond) + 120_000)

      assert ending_reason(ending) == {183, 9}

      plan = BezgelorData.Paths.holdout(@fray_in_the_fog)
      attackers = MapSet.new(for w <- plan.waves, {c, _} <- w.spawns, do: c)
      assert MapSet.subset?(attackers, MapSet.new(hit, &elem(&1, 0)))
      assert Enum.all?(hit, fn {_creature, level} -> level == 3 end), inspect(hit)

      assert %{completed: true} = await_mission(@fray_in_the_fog)
      assert MemoryStore.dump(9_101_050).missions[@fray_in_the_fog].completed
      assert eventually(fn -> script(zone, "PathHoldout") == nil end, 2_000)
    end

    test "Fray in the Fog: the only Soldier dying fails it (FailDeath) and the mission stays open" do
      {zone, guid} = start_fray(9_101_051)
      beacon = spawn_beacon(zone, @fray_beacon, @fray_place, 10)
      Instance.activate_unit(zone, guid, beacon, :plain)
      _ = await_packet(:server_path_soldier_holdout_status, 30_000)

      assert {:ok, :killed} = Instance.death_admin(zone, guid, :kill)
      _ = await_packet(:server_path_soldier_holdout_death, 30_000)
      assert ending_reason(await_packet(:server_path_soldier_holdout_end, 30_000)) == {183, 6}

      refute Map.get(MemoryStore.dump(9_101_051).missions, @fray_in_the_fog, %{completed: false}).completed

      assert eventually(fn -> script(zone, "PathHoldout") == nil end, 2_000)
    end

    test "a lost Fray in the Fog can be pressed again: the retry runs fresh and its win completes the mission" do
      {zone, guid} = start_fray(9_101_053)
      beacon = spawn_beacon(zone, @fray_beacon, @fray_place, 10)
      Instance.activate_unit(zone, guid, beacon, :plain)
      _ = await_packet(:server_path_soldier_holdout_status, 30_000)

      assert {:ok, :killed} = Instance.death_admin(zone, guid, :kill)
      assert ending_reason(await_packet(:server_path_soldier_holdout_end, 30_000)) == {183, 6}
      assert eventually(fn -> script(zone, "PathHoldout") == nil end, 2_000)
      refute Map.get(MemoryStore.dump(9_101_053).missions, @fray_in_the_fog, %{completed: false}).completed

      # What a person does after a loss: wake, heal, press F on the same beacon.
      assert {:ok, _} = Instance.death_admin(zone, guid, :revive)
      Instance.activate_unit(zone, guid, beacon, :plain)
      _ = await_packet(:server_path_soldier_holdout_status, 30_000)
      _ = await_packet(:server_path_soldier_hold_out_next_wave, 30_000)

      {ending, _hit} =
        fight(zone, guid, @fray_place, System.monotonic_time(:millisecond) + 120_000)

      assert ending_reason(ending) == {183, 9}
      assert %{completed: true} = await_mission(@fray_in_the_fog)
    end

    test "a unit spawned without a Level stat takes its Creature2 level" do
      {zone, _guid} = start_fray(9_101_052)
      [%{id: spawner}] = for s <- script_list(zone), s.name == "PathTestSpawner", do: s
      {x, y, z} = @fray_place

      # Several: the template's random 1-10 could give one of them 4 by chance.
      for i <- 1..6,
          do:
            Instance.scripts(
              zone,
              {:trigger, spawner, :on_signal, [{:spawn, @sky_beacon, {x + i, y, z}}, nil]}
            )

      units =
        eventually(
          fn ->
            case creatures_of(zone, @sky_beacon, @fray_place, 10.0) do
              units when length(units) == 6 -> units
              _ -> nil
            end
          end,
          2_000
        )

      assert Enum.map(units, & &1.entity.level) == List.duplicate(4, 6)
    end
  end

  defp start_fray(id),
    do: start(0, id, @levian_bay, position: @fray_place, faction_id: @dominion, level: 4)

  describe "Soldier beacons: Assassinate, Demolition, Rescue, SWAT (PathHooks)" do
    # Galeras (WorldZone 29): Soldier episode 51. "SWAT: EMP-athizing with
    # Spiderbots" (3181): beacon Creature2 53559, tool Spell4 58012 "EMP-athizer"
    # (derived), 9 Crimson Spiderbots (TargetGroup 8175).
    @galeras 29
    @swat 3181
    @swat_beacon 53_559
    @emp_athizer 58_012
    @crimson_spiderbot 18_901

    # The packets before the update that completes `mission`, and that update.
    defp completion_sequence(mission, seen \\ []) do
      receive do
        {:sent, :server_path_mission_update, data, verdict} ->
          assert verdict == :ok

          case mission_update(data) do
            %{id: ^mission, completed: true} = update -> {Enum.reverse(seen), update}
            _ -> completion_sequence(mission, seen)
          end

        {:sent, op, data, verdict} ->
          assert verdict == :ok, "#{op} rejected by the client: #{inspect(verdict)}"
          completion_sequence(mission, [{op, data} | seen])
      after
        60_000 -> flunk("#{mission} never completed")
      end
    end

    test "F on a SWAT beacon starts the mission and puts its gun on the tracker; finishing takes it away" do
      id = 9_101_011
      {zone, guid} = start(0, id, @galeras)
      beacon = spawn_beacon(zone, @swat_beacon)

      # The tester's case (2026-10-14): ClientActivateUnit on the beacon did nothing.
      Instance.activate_unit(zone, guid, beacon, :plain)
      assert %{completed: false, flags: 0, state: 1} = await_mission(@swat)

      assert %{spell: @emp_athizer, reason: 0, source: @swat, add: true} =
               shortcut(await_packet(:server_quest_spell_shortcut, 30_000))

      # The beacon speaks the mission's orders (what the client shows at the start).
      orders = PacketReader.new(await_packet(:server_path_soldier_trigger_orders_text_on_unit, 30_000))
      {:ok, @swat, orders} = PacketReader.read_bits(orders, 15)
      assert {:ok, ^beacon, _} = PacketReader.read_bits(orders, 32)

      assert MemoryStore.dump(id).missions[@swat].state_flags == 1

      # The tracker button (ClientCastObjectiveAbility) casts the gun now that it is on the tracker.
      bot = spawn_beacon(zone, @crimson_spiderbot)
      Instance.cast_objective_ability(zone, guid, %{spell4_id: @emp_athizer, target_id: bot, client_cast_id: 7})
      assert is_binary(await_packet(:server_spell_start, 30_000))

      # Using the beacon again only repeats the state (no second gun, no progress).
      Instance.activate_unit(zone, guid, beacon, :plain)
      assert %{completed: false, flags: 0, state: 1} = await_mission(@swat)

      for _ <- 1..9 do
        unit = spawn_beacon(zone, @crimson_spiderbot)
        Instance.damage_creature(zone, unit, guid, 1_000_000)
      end

      # The gun leaves the tracker before the completing update (the client still knows the mission).
      {before, %{flags: 9}} = completion_sequence(@swat)

      assert [%{spell: @emp_athizer, source: @swat, add: false}] =
               for({:server_quest_spell_shortcut, data} <- before, do: shortcut(data))

      # A completed mission's beacon does nothing.
      Instance.activate_unit(zone, guid, beacon, :plain)
      refute_receive {:sent, :server_path_mission_update, _, _}, 1_000
    end

    test "ClientActivateUnitCast on a checklist unit counts it once (Demolition 3172, Algoroc)" do
      # Units with an activate spell reach the zone as :cast (unit_activated), not :plain:
      # their path credit must still flow, and a unit counts once for a checklist.
      id = 9_101_015
      {zone, guid} = start(0, id, 13)
      beacon = spawn_beacon(zone, 53_241)
      Instance.activate_unit(zone, guid, beacon, :plain)
      assert %{completed: false, flags: 0, state: 1} = await_mission(3172)

      first = spawn_beacon(zone, 53_242)
      second = spawn_beacon(zone, 53_242)

      Instance.activate_unit(zone, guid, first, :cast)
      assert %{id: 3172, completed: false, flags: 0b1} = await_mission(3172)

      # The same unit again: no progress, no update.
      Instance.activate_unit(zone, guid, first, :cast)
      refute_receive {:sent, :server_path_mission_update, _, _}, 1_000

      Instance.activate_unit(zone, guid, second, :cast)
      assert %{id: 3172, completed: false, flags: 0b11} = await_mission(3172)
      assert MemoryStore.dump(id).missions[3172].objective_flags == 0b11
    end

    test "a spiderbot killed before the beacon counts nothing and leaves the beacon usable" do
      # The tester's second case (2026-10-14): a kill first started the mission silently,
      # and the client took the beacon's activation away.
      id = 9_101_014
      {zone, guid} = start(0, id, @galeras)
      bot = spawn_beacon(zone, @crimson_spiderbot)
      Instance.damage_creature(zone, bot, guid, 1_000_000)
      refute_receive {:sent, :server_path_mission_update, _, _}, 1_000
      refute Map.has_key?(MemoryStore.dump(id).missions, @swat)

      beacon = spawn_beacon(zone, @swat_beacon)
      Instance.activate_unit(zone, guid, beacon, :plain)
      assert %{completed: false, flags: 0, state: 1} = await_mission(@swat)
    end

    test "the gun can't be cast before the mission is started" do
      {zone, guid} = start(0, 9_101_012, @galeras)
      bot = spawn_beacon(zone, @crimson_spiderbot)
      Instance.cast_objective_ability(zone, guid, %{spell4_id: @emp_athizer, target_id: bot, client_cast_id: 7})
      refute_receive {:sent, :server_spell_start, _, _}, 1_000
    end

    test "a non-Soldier using the beacon starts nothing" do
      {zone, guid} = start(3, 9_101_013, @galeras)
      beacon = spawn_beacon(zone, @swat_beacon)
      Instance.activate_unit(zone, guid, beacon, :plain)
      refute_receive {:sent, :server_quest_spell_shortcut, _, _}, 1_000
    end
  end

  describe "admin (online character)" do
    test "state, complete and reset through the zone; reset sends no path log mid-session" do
      {zone, _guid} = start(0, 9_101_030)
      assert {:ok, %{active: 0, episode: 8}} = Instance.path_admin(zone, 9_101_030, :state)

      assert {:ok, %{missions: %{33 => %{completed: true}}}} =
               Instance.path_admin(zone, 9_101_030, {:complete_mission, 33})

      assert %{completed: true} = await_mission(33)

      assert {:ok, %{missions: %{33 => %{completed: false}}}} =
               Instance.path_admin(zone, 9_101_030, {:reset_mission, 33})

      # A fresh path log mid-session deletes the client's missions under the tracker
      # (client crash 2026-10-14): the reset shows at the next map entry instead.
      refute_receive {:sent, :server_path_initialise, _, _}, 500
      refute MemoryStore.dump(9_101_030).missions[33].completed
      assert {:error, :not_here} = Instance.path_admin(zone, 1, :state)
    end
  end

  describe "Explorer" do
    test "walking onto a vista's node completes it" do
      {zone, guid} = start(3, 9_101_010)
      Instance.player_moved(zone, guid, @vista_node, nil)
      assert %{completed: true, flags: 1} = await_mission(@vista)
    end

    test "the client's report is checked against where the player is" do
      {zone, guid} = start(3, 9_101_011)
      Instance.path_mission(zone, guid, {:progress_report, @vista, 0})
      refute_packet(:server_path_mission_update, 3_000)

      # Teleported next to it (no movement message), then reported.
      {world, instance} = zone

      :sys.replace_state(GenServer.whereis(Instance.via_tuple(world, instance)), fn state ->
        put_in(state.entities[guid].position, @vista_node)
      end)

      Instance.path_mission(zone, guid, {:progress_report, @vista, 0})
      assert %{completed: true} = await_mission(@vista)
    end
  end

  describe "Scientist" do
    test "the scanbot scans the player's target: percent, then the next scan" do
      {zone, guid} = start(2, 9_101_020)
      [%{id: spawner}] = for s <- script_list(zone), s.name == "PathTestSpawner", do: s

      Instance.path_mission(zone, guid, {:request_scanbot, 1})
      _ = await_packet(:server_path_scientist_scanbot_state, 30_000)

      Instance.scripts(
        zone,
        {:trigger, spawner, :on_signal,
         [{:spawn, @vitalium_crystal, {4160.0, -744.0, -5536.0}}, nil]}
      )

      [crystal | _] =
        eventually(
          fn -> creatures_of(zone, @vitalium_crystal, {4160.0, -744.0, -5536.0}, 10.0) end,
          2_000
        )

      Instance.set_target(zone, guid, crystal.entity.guid)

      assert %{completed: false, flags: 20} = await_mission(@scan_vitalium, 60_000)
      assert MemoryStore.dump(9_101_020).missions[@scan_vitalium].objective_flags == 20
    end

    # Production reports 285 and 348: the Scan button dismissed the bot. The client's path action
    # sends 0x015F while the bot is out (client function 0x140571200), and that is a scan request.
    test "the Scan button's message (0x015F) scans and keeps the scanbot" do
      {zone, guid} = start(2, 9_101_021)
      {world_id, instance_id} = zone
      [%{id: spawner}] = for s <- script_list(zone), s.name == "PathTestSpawner", do: s

      Instance.path_mission(zone, guid, {:request_scanbot, 1})
      _ = await_packet(:server_path_scientist_scanbot_state, 30_000)

      Instance.scripts(
        zone,
        {:trigger, spawner, :on_signal,
         [{:spawn, @vitalium_crystal, {4160.0, -744.0, -5536.0}}, nil]}
      )

      [crystal | _] =
        eventually(
          fn -> creatures_of(zone, @vitalium_crystal, {4160.0, -744.0, -5536.0}, 10.0) end,
          2_000
        )

      Instance.set_target(zone, guid, crystal.entity.guid)

      session = %{session_data: %{entity_guid: guid, world_id: world_id, instance_id: instance_id}}
      handler = BezgelorWorld.Handler.PathMissionHandler.DismissScanbotPathAction
      assert {:ok, _} = handler.handle(<<0>>, session)

      assert %{completed: false, flags: 20} = await_mission(@scan_vitalium, 60_000)

      # The bot is still out.
      state = :sys.get_state(GenServer.whereis(Instance.via_tuple(world_id, instance_id)))
      assert Map.has_key?(state.path_hooks.scanbots, guid)
    end
  end
end
