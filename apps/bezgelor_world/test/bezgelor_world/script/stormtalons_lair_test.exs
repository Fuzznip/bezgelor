defmodule BezgelorWorld.Script.StormtalonsLairTest do
  @moduledoc """
  Stormtalon's Lair in a real zone instance of world 382 (normal): the map
  script, the encounter modules and their JSON blocks, public event 145. The
  bosses are driven with damage and real crowd control (Warrior Kick) rather
  than waiting for their rotations; every packet the fake players receive is
  checked by the client oracle when it is available.
  """
  use BezgelorWorld.ScriptCase, async: false

  import BezgelorWorld.CombatCase, only: [cast: 4]
  import Bitwise

  alias BezgelorWorld.Script.{Context, Encounter, Registry}
  alias BezgelorWorld.Scripts.StormtalonsLair
  alias BezgelorWorld.Scripts.StormtalonsLair.{Aethros, BladeWind}

  @world 382
  @blade_wind 17_160
  @aethros 17_166
  @stormtalon 17_163
  @channeler 17_173
  @gust 17_316
  @wisp 36_598
  @kick 38_017
  @bound [17_160, 33_405, 17_166, 32_703, 17_163, 33_406, 24_474, 34_711, 33_361, 33_362, 17_173, 34_702, 36_598, 67_379, 17_316, 34_707,
          31_592, 34_712, 36_707]

  defp start_lair(opts \\ []) do
    creature_bindings = for id <- @bound, {m, a} <- Registry.lookup(:creature, id), do: {:creature, [id], m, a}
    map = {:map, [@world], StormtalonsLair, %{miniboss: Keyword.get(opts, :miniboss, :breeze_binder)}}

    start_zone(
      world_id: @world,
      instance_id: 900_000 + System.unique_integer([:positive]),
      instance: %{kind: :dungeon, difficulty: 0, owner: {:solo, 1}},
      scripts: [map | creature_bindings]
    )
  end

  defp alive(zone, id, position \\ {0.0, 0.0, 150.0}) do
    zone |> creatures_of(id, position, 2_000.0) |> Enum.filter(&(&1.ai.state != :dead))
  end

  defp one!(zone, id) do
    [c] = eventually(fn -> match(alive(zone, id)) end, 3_000) || flunk("no live #{id}")
    c
  end

  defp match([_ | _] = list), do: list
  defp match(_), do: nil

  defp health_to(zone, guid, player, pct) do
    c = Instance.get_creature(zone, guid)
    target = trunc(c.entity.max_health * pct / 100)
    {:ok, _, _} = damage(zone, guid, player, c.entity.health - target)
  end

  defp kill(zone, guid, player) do
    c = Instance.get_creature(zone, guid)
    damage(zone, guid, player, c.entity.health + 10)
  end

  defp state_of(zone, guid) do
    id = Enum.find(script_list(zone), &(&1.owner == guid and &1.module != BezgelorWorld.Scripts.StormtalonsLair.Channeler)).id
    {:ok, state} = Instance.scripts(zone, {:state, id})
    state
  end

  defp objective(zone, id) do
    case public_events(zone)[145] do
      %{objective_states: states} -> Enum.find_value(states, &(&1.id == id && &1.status))
      _ -> nil
    end
  end

  defp flags(zone, guid), do: Map.get(Instance.get_creature(zone, guid), :script_flags, %{})

  defp auras(zone, guid),
    do: Instance.get_creature(zone, guid) |> Map.get(:auras, %{}) |> Map.values() |> Enum.map(& &1.spell4_id)

  defp warrior(zone, n, position),
    do: enter(zone, connection(), id: 7_800 + n, position: position, login: false, character: [level: 20, class: 1])

  test "the data: encounter modules and tuning bound to both difficulties, event 145 defined" do
    assert [{BladeWind, %{tuning: %{"normal" => %{health: 117_600}}}}] = Registry.lookup(:creature, 17_160)
    assert [{BladeWind, _}] = Registry.lookup(:creature, 33_405)
    assert [{Aethros, _}] = Registry.lookup(:creature, 32_703)
    assert [{Encounter, %{name: "Arcanist Breeze-Binder" <> _}}] = Registry.lookup(:creature, 24_474)
    definition = BezgelorWorld.PublicEvent.Definitions.get(145)
    assert definition.medal == :points
    assert definition.scope == :instance
    assert 842 in definition.hold_unless_failed
  end

  test "an instance loads: event 145 runs, one miniboss, doors, no Stormtalon yet, Blade-Wind at his tuned health" do
    zone = start_lair(miniboss: :drift_catcher)
    _player = warrior(zone, 1, {15.8, 8.9, -5.3})

    assert eventually(fn -> match?(%{145 => %{status: :active}}, public_events(zone)) end, 3_000)
    assert objective(zone, 539) == :active
    assert objective(zone, 3201) == :active
    assert objective(zone, 842) == :active

    assert [_] = alive(zone, 33_361)
    assert alive(zone, 24_474) == []
    assert alive(zone, @stormtalon) == []
    for door <- [35_180, 36_078, 36_079, 40_735], do: assert([_] = alive(zone, door))

    blade_wind = one!(zone, @blade_wind)
    assert blade_wind.entity.max_health == 117_600
    for c <- alive(zone, @channeler), do: assert(flags(zone, c.entity.guid)[:invulnerable])
  end

  test "Blade-Wind: barrier at 60%, strikes break Channeler barriers, wisps, phase 3, the door and the miniboss" do
    zone = start_lair()
    player = warrior(zone, 1, {-80.0, -11.5, 123.0})
    bw = one!(zone, @blade_wind).entity.guid

    {:ok, :damaged, _} = damage(zone, bw, player, 1)
    assert eventually(fn -> state_of(zone, bw).phase == 1 end, 2_000)

    health_to(zone, bw, player, 59)
    assert state_of(zone, bw).phase == 2
    assert flags(zone, bw)[:invulnerable]
    assert_action(zone, {:cast, :self, 36_601, _})

    channelers = alive(zone, @channeler)
    assert length(channelers) == 4
    # Static Field on him for phase 2; Shock's damage tier (Prerequisite type 76) reads the
    # Channelers alive from his counter 13638.
    assert eventually(fn -> 40_598 in auras(zone, bw) end, 1_000)
    assert eventually(fn -> flags(zone, bw)[:counters] == %{13_638 => 4} end, 1_000)

    for {c, n} <- Enum.with_index(channelers, 1) do
      guid = c.entity.guid
      # Players see the barrier: Sonic Barrier 26613 on the Channeler, cast as phase 2 began.
      assert eventually(fn -> 26_613 in auras(zone, guid) end, 1_000)
      # A strike lands on the Channeler: its barrier drops for 8.5 s, and the opening (63171) shows.
      trigger(zone, "Blade-Wind the Invoker", :on_timer, [:strike_land, c.entity.position])
      assert eventually(fn -> not Map.get(flags(zone, guid), :invulnerable, false) end, 1_000)
      assert eventually(fn -> a = auras(zone, guid); 63_171 in a and 26_613 not in a end, 1_000)

      if n == 1 do
        # The opening ends: the barrier is back; the next strike opens it again.
        %{id: id} = Enum.find(script_list(zone), &(&1.owner == guid and &1.module == BezgelorWorld.Scripts.StormtalonsLair.Channeler))
        Instance.scripts(zone, {:trigger, id, :on_timer, [:barrier, nil]})
        assert eventually(fn -> 26_613 in auras(zone, guid) and flags(zone, guid)[:invulnerable] end, 1_000)
        trigger(zone, "Blade-Wind the Invoker", :on_timer, [:strike_land, c.entity.position])
        assert eventually(fn -> 26_613 not in auras(zone, guid) and not flags(zone, guid)[:invulnerable] end, 1_000)
      end
      {:ok, :killed, _} = kill(zone, guid, player)
      assert eventually(fn -> state_of(zone, bw).down == n end, 2_000)
      if n < 4, do: assert(eventually(fn -> flags(zone, bw)[:counters] == %{13_638 => 4 - n} end, 1_000))
    end

    # 2 + 5 + 1 + 1 wisps (reference counts).
    assert eventually(fn -> length(alive(zone, @wisp)) == 9 end, 2_000)
    assert state_of(zone, bw).phase == 3
    refute flags(zone, bw)[:invulnerable]
    assert eventually(fn -> 40_598 not in auras(zone, bw) end, 1_000)

    {:ok, :killed, _} = kill(zone, bw, player)
    assert eventually(fn -> Instance.get_creature(zone, hd(alive(zone, 35_180)).entity.guid)[:door_open] end, 2_000)
    assert eventually(fn -> objective(zone, 556) == :active end, 2_000)
    assert eventually(fn -> objective(zone, 312) == :succeeded end, 2_000)
  end

  # The Stone Walls (35180, 40735, 36078, 36079) have no model (Creature2DisplayInfo 21780): each is a door unit
  # that stands in for a wall the client draws itself, the four PRP_Walls_Generic_BossIndicator_Hexagon_001 props
  # of the lair's layout (STR_Micro_Earthrender_000_DGN_Stormtalon, dressing 3, placed as prop 49347). Unbound,
  # the client keeps every one of those walls shut whatever the unit says: Blade-Wind's way on never opened.
  @walls %{
    35_180 => {(5485 <<< 32) ||| 49_347, {-120.61, 5.82, 103.98}},
    40_735 => {(5513 <<< 32) ||| 49_347, {-137.84, -21.11, 216.9}},
    36_078 => {(5508 <<< 32) ||| 49_347, {26.25, -40.86, 177.72}},
    36_079 => {(5507 <<< 32) ||| 49_347, {102.27, 0.54, 305.33}}
  }

  test "the Stone Walls stand on the map's boss walls; a one-hit kill of Blade-Wind opens his" do
    zone = start_lair()
    player = warrior(zone, 1, {-80.0, -11.5, 123.0})

    for {door, {prop, {x, y, z}}} <- @walls do
      assert [unit] = alive(zone, door)
      create = BezgelorProtocol.Packets.World.ServerEntityCreate.from_creature(unit)
      assert create.entity_type == BezgelorProtocol.Packets.World.ServerEntityCreate.door_type()
      assert {door, create.active_prop_id} == {door, prop}
      assert Context.distance(unit.entity.position, {x, y, z}) < 0.1
    end

    door_open? = fn id -> Instance.get_creature(zone, hd(alive(zone, id)).entity.guid)[:door_open] == true end
    refute door_open?.(35_180)
    assert door_open?.(40_735)
    # The wall at the top of the ramp (prop 5507) is the way into Stormtalon's arena: shut, nobody could reach the
    # volume that summons him (owner on vm1, build f2ddf45c61: "an invisible wall before the last boss").
    assert door_open?.(36_079)

    # `/c script damage 100` from full health: he dies before any phase.
    bw = one!(zone, @blade_wind).entity.guid
    {:ok, :killed, _} = kill(zone, bw, player)
    assert eventually(fn -> door_open?.(35_180) end, 2_000)
    refute door_open?.(36_078)
  end

  # A wipe in phase 2 with a Channeler struck just before it: the Channeler still dies after the reset
  # (its 8.5 s barrier window outlives the wipe). The room must come back whole: four Channelers at
  # their posts, all behind their barrier, and Blade-Wind's count of dead Channelers at 0.
  test "a wipe in phase 2 resets the Channelers, even one that dies after the reset" do
    zone = start_lair()
    player = warrior(zone, 1, {-80.0, -11.5, 123.0})
    bw = one!(zone, @blade_wind).entity.guid

    {:ok, :damaged, _} = damage(zone, bw, player, 1)
    health_to(zone, bw, player, 59)
    assert state_of(zone, bw).phase == 2

    [first, second | _] = alive(zone, @channeler)
    trigger(zone, "Blade-Wind the Invoker", :on_timer, [:strike_land, first.entity.position])
    assert eventually(fn -> not Map.get(flags(zone, first.entity.guid), :invulnerable, false) end, 1_000)
    {:ok, :killed, _} = kill(zone, first.entity.guid, player)
    assert eventually(fn -> state_of(zone, bw).down == 1 end, 2_000)

    # The second is struck, then the group wipes, then the second dies.
    trigger(zone, "Blade-Wind the Invoker", :on_timer, [:strike_land, second.entity.position])
    assert eventually(fn -> not Map.get(flags(zone, second.entity.guid), :invulnerable, false) end, 1_000)
    trigger(zone, "Blade-Wind the Invoker", :on_evade, [])
    assert eventually(fn -> state_of(zone, bw).phase == nil end, 2_000)
    # Whichever lands first: the reset's barrier (the hit is refused) or the hit (it dies after the reset).
    _ = kill(zone, second.entity.guid, player)
    # A death signal from the fight that reaches him after the reset does not count.
    trigger(zone, "Blade-Wind the Invoker", :on_signal, [:channeler_down, second.entity.guid])

    assert eventually(fn -> length(alive(zone, @channeler)) == 4 end, 3_000)
    assert eventually(fn -> state_of(zone, bw).down == 0 end, 2_000)
    assert eventually(fn -> Enum.all?(alive(zone, @channeler), &flags(zone, &1.entity.guid)[:invulnerable]) end, 2_000)
    assert alive(zone, @wisp) == []
  end

  # Fails if the wipe restores only the invulnerable flag: the struck Channeler would keep showing
  # the opening (63171) and no Sonic Barrier (26613) for the rest of its 8.5 s.
  test "a wipe puts a struck Channeler's barrier aura back and takes its opening away" do
    zone = start_lair()
    player = warrior(zone, 1, {-80.0, -11.5, 123.0})
    bw = one!(zone, @blade_wind).entity.guid

    {:ok, :damaged, _} = damage(zone, bw, player, 1)
    health_to(zone, bw, player, 59)
    assert state_of(zone, bw).phase == 2

    [c | _] = alive(zone, @channeler)
    guid = c.entity.guid
    trigger(zone, "Blade-Wind the Invoker", :on_timer, [:strike_land, c.entity.position])
    assert eventually(fn -> 63_171 in auras(zone, guid) and 26_613 not in auras(zone, guid) end, 1_000)

    trigger(zone, "Blade-Wind the Invoker", :on_evade, [])
    assert eventually(fn -> 26_613 in auras(zone, guid) and 63_171 not in auras(zone, guid) end, 2_000)
    assert flags(zone, guid)[:invulnerable]
  end

  test "tuning: the JSON's damage scale reaches the boss's spell unit (damage-dealt multipliers 141-143)" do
    zone = start_lair()
    bw = one!(zone, @blade_wind)
    default = BezgelorWorld.CreatureProperties.properties(@blade_wind, 20)[143]
    scale = Registry.lookup(:creature, @blade_wind) |> hd() |> elem(1) |> get_in([:tuning, "normal", :damage_scale])
    assert scale < 1.0

    for p <- [141, 142, 143],
        do: assert_in_delta(BezgelorWorld.Spell.Unit.from_creature(bw).properties[p], default * scale, 0.001)
  end

  test "a strike that misses the Channelers in phase 2 loses Stormchaser" do
    zone = start_lair()
    player = warrior(zone, 1, {-80.0, -11.5, 123.0})
    bw = one!(zone, @blade_wind).entity.guid
    {:ok, :damaged, _} = damage(zone, bw, player, 1)
    health_to(zone, bw, player, 59)

    trigger(zone, "Blade-Wind the Invoker", :on_timer, [:strike_land, {-60.0, -11.5, 160.0}])
    assert eventually(fn -> objective(zone, 2380) == :failed end, 2_000)
  end

  test "Aethros's Thunderbolt: none before the first Gusts, 10 s after each Gust phase, then about every 32 s (retail logs)" do
    doc = BezgelorData.Instances.for_world(382)
    aethros = Enum.find(doc["encounters"], &(&1["id"] == "aethros"))
    bolt = Enum.find(aethros["script"]["encounter"]["abilities"], &(&1["name"] == "Thunderbolt"))
    assert %{"phases" => [3, 5], "first_ms" => 10_000, "every_ms" => 32_000} = bolt
  end

  test "Aethros: Air Shift and Gusts, Tempest broken by interrupts, the second cycle's twisters, his death opens the way" do
    zone = start_lair()
    {ax, ay, az} = aethros_at = {-52.71, -48.69, 220.79}
    players = for n <- 1..6, do: warrior(zone, n, {ax - 2.0 - n * 0.3, ay, az})
    [p1 | _] = players
    {first, second} = Enum.split(players, 3)
    a = one!(zone, @aethros).entity.guid

    {:ok, :damaged, _} = damage(zone, a, p1, 1)
    health_to(zone, a, p1, 74)
    assert state_of(zone, a).stage == :gusts
    assert flags(zone, a)[:invulnerable]
    assert eventually(fn -> length(alive(zone, @gust, aethros_at)) == 3 end, 2_000)
    assert eventually(fn -> objective(zone, 2487) == :active end, 2_000)

    for g <- alive(zone, @gust, aethros_at), do: kill(zone, g.entity.guid, p1)
    assert eventually(fn -> state_of(zone, a).stage == :tempest end, 2_000)
    assert_action(zone, {:cast, :self, 39_682, _})
    assert_action(zone, {:push, _, _})

    # Three Kicks: two take his interrupt armor (2), the third interrupts.
    interrupt(zone, first, a)
    assert eventually(fn -> state_of(zone, a).stage == :fight end, 3_000)
    assert state_of(zone, a).phase == 3

    # 35% (retail logs; not 25%): the second cycle, then the twisters.
    health_to(zone, a, p1, 40)
    assert state_of(zone, a).stage == :fight
    health_to(zone, a, p1, 34)
    assert state_of(zone, a).stage == :gusts
    for g <- eventually(fn -> match(alive(zone, @gust, aethros_at)) end, 2_000), do: kill(zone, g.entity.guid, p1)
    assert eventually(fn -> state_of(zone, a).stage == :tempest end, 2_000)
    # (Kick's cooldown: the other three.)
    interrupt(zone, second, a)
    assert eventually(fn -> state_of(zone, a).phase == 5 end, 3_000)
    assert eventually(fn -> length(alive(zone, 31_592, aethros_at)) == 2 end, 2_000)

    {:ok, :killed, _} = kill(zone, a, p1)
    assert eventually(fn -> alive(zone, 31_592, aethros_at) == [] end, 2_000)
    assert eventually(fn -> objective(zone, 313) == :succeeded end, 2_000)
    assert script_state(zone, "StormtalonsLair").aethros_dead
  end

  # Stormtalon's Thunder Call: `:timer` fires the "Thunder Call / Static Wave"
  # ability (2 in the JSON; a boss in the middle of a cast puts it off, so until the
  # call starts); otherwise its signal (after an interrupt the MoO stuns him for
  # the rest of the channel, and the timer would wait that out).
  defp thunder_call(zone, st, how \\ :signal) do
    fire =
      if how == :timer,
        do: fn -> trigger(zone, "Stormtalon", :on_timer, [{:ability, 2}, nil]) end,
        else: fn -> trigger(zone, "Stormtalon", :on_signal, ["static_wave", nil]) end

    assert eventually(fn -> fire.() && state_of(zone, st).wave != false end, 3_000)
  end

  defp interrupt(zone, players, boss) do
    {bx, by, bz} = Instance.get_creature(zone, boss).entity.position
    offset = BezgelorWorld.CombatCase.ahead({0.0, 0.0, 0.0}, 0.0, 2.5)

    for p <- players do
      {ox, _, oz} = offset
      Instance.player_moved(zone, p, {bx - ox, by, bz - oz}, {0.0, 0.0, 0.0})
    end

    Process.sleep(100)
    for p <- players, do: cast(zone, p, @kick, boss)
  end

  test "a completed Tempest wipes the group" do
    zone = start_lair()
    {ax, ay, az} = {-52.71, -48.69, 220.79}
    p1 = warrior(zone, 1, {ax - 3.0, ay, az})
    a = one!(zone, @aethros).entity.guid
    {:ok, :damaged, _} = damage(zone, a, p1, 1)
    health_to(zone, a, p1, 74)
    for g <- eventually(fn -> match(alive(zone, @gust, {ax, ay, az})) end, 2_000), do: kill(zone, g.entity.guid, p1)
    assert eventually(fn -> state_of(zone, a).stage == :tempest end, 2_000)

    trigger(zone, "Aethros", :on_timer, [:tempest_end, nil])
    assert eventually(fn -> match?({:ok, %{health: 0}}, Instance.get_entity(zone, p1)) end, 2_000)
    assert eventually(fn -> objective(zone, 842) == :failed end, 2_000)
  end

  test "Stormtalon: summoned in the arena, Static Wave interrupted or exploding, Eye of the Storm, the end" do
    zone = start_lair()
    arena = StormtalonsLair.arena()
    {x, y, z} = arena
    players = for n <- 1..6, do: warrior(zone, n, {x - 40.0 - n, y, z})
    [p1 | _] = players

    # Not before Aethros dies.
    trigger(zone, "StormtalonsLair", :on_signal, [:arena_entered, p1])
    assert alive(zone, @stormtalon, arena) == []
    a = one!(zone, @aethros).entity.guid
    {:ok, :killed, _} = kill(zone, a, p1)

    # Walking into the arena volume summons him (objective 540).
    Instance.player_moved(zone, p1, {x + 5.0, y, z}, {0.0, 0.0, 0.0})
    st = eventually(fn -> match(alive(zone, @stormtalon, arena)) end, 5_000) || flunk("Stormtalon was not summoned")
    st = hd(st).entity.guid
    assert eventually(fn -> objective(zone, 540) == :succeeded end, 2_000)
    assert eventually(fn -> objective(zone, 314) == :active end, 2_000)

    {:ok, :damaged, _} = damage(zone, st, p1, 1)
    # Static Wave comes on a timer (retail logs: ~14 s, then every ~35 s), not at a health.
    health_to(zone, st, p1, 86)
    refute state_of(zone, st).wave
    thunder_call(zone, st, :timer)
    assert state_of(zone, st).wave
    assert_action(zone, {:cast, :self, 39_633, _})
    # Thunder Call proxies Static Wave: its window opens when it executes.
    assert eventually(fn -> state_of(zone, st).wave == true end, 5_000)

    # Three Kicks against interrupt armor 2 (a fourth to spare).
    # (A Kick can miss while he turns: two spare players kick if the wave still runs.)
    {first, spare} = Enum.split(players, 4)
    interrupt(zone, first, st)

    unless eventually(fn -> state_of(zone, st).wave == false end, 2_000),
      do: interrupt(zone, spare, st)

    assert eventually(fn -> state_of(zone, st).wave == false end, 3_000)

    # The second wave runs out: the explosion.
    health_to(zone, st, p1, 60)
    thunder_call(zone, st)
    assert eventually(fn -> state_of(zone, st).wave == true end, 5_000)
    trigger(zone, "Stormtalon", :on_timer, [:wave_end, nil])
    assert_action(zone, {:cast, :self, 40_014, _})
    refute state_of(zone, st).wave

    # Bring the dead back for the end.
    for p <- players, match?({:ok, %{health: 0}}, Instance.get_entity(zone, p)), do: Instance.resurrect(zone, p, 1)

    health_to(zone, st, p1, 49)
    assert state_of(zone, st).eye
    assert_action(zone, {:auto_attack, :self, false})
    # A Lightning Rod 5 s after the Eye's Thunder Call, and after each Thunder Call in it.
    assert_action(zone, {:timer, :rod, 5_000})
    trigger(zone, "Stormtalon", :on_timer, [:rod, nil])
    assert_action(zone, {:cast, :self, 39_793, _})
    # In the Eye, Static Wave is replaced ([DU]): the timer's Thunder Call is the Eye's own
    # (39800: damage and knockdown, no wave), then a rod; no Thunder Call 39633, no wave.
    calls = fn id -> Enum.count(actions(zone), &match?({_, {:cast, :self, ^id, _}}, &1)) end
    {waves, eye_calls} = {calls.(39_633), calls.(39_800)}
    trigger(zone, "Stormtalon", :on_signal, ["static_wave", nil])
    assert eventually(fn -> calls.(39_800) == eye_calls + 1 end, 2_000)
    assert eventually(fn -> Enum.count(actions(zone), &match?({_, {:timer, :rod, 5_000}}, &1)) >= 2 end, 2_000)
    Process.sleep(300)
    assert calls.(39_633) == waves
    assert state_of(zone, st).wave == false

    {:ok, :killed, _} = kill(zone, st, p1)
    assert eventually(fn -> match?(%{145 => %{status: :success}}, public_events(zone)) or public_events(zone)[145] == nil end, 3_000)
    assert eventually(fn -> match(alive(zone, 40_770, arena)) end, 2_000)
    assert script_state(zone, "StormtalonsLair").complete
  end

  test "challenges: Stormtalon's Lightning Strike and the twisters lose theirs" do
    zone = start_lair()
    player = warrior(zone, 1, {15.8, 8.9, -5.3})
    caster = %{guid: 1, type: :creature, creature_id: @stormtalon}

    trigger(zone, "StormtalonsLair", :on_creature_spell, [caster, 39_596, [player]])
    trigger(zone, "StormtalonsLair", :on_creature_spell, [caster, 39_648, [player]])
    assert eventually(fn -> objective(zone, 2382) == :failed and objective(zone, 844) == :failed end, 2_000)
    # A spell that hit nobody changes nothing.
    trigger(zone, "StormtalonsLair", :on_creature_spell, [caster, 39_596, []])
    assert objective(zone, 2381) == :active
  end
end
