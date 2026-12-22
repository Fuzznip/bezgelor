defmodule BezgelorWorld.Script.KelVorethTest.Spawner do
  @moduledoc false
  use BezgelorWorld.Script

  @impl true
  def on_signal(:spawn, {creature_id, position, level}, _ctx),
    do: [{:spawn, creature_id, position, tag: :boss, level: level, faction: 691}]

  def on_signal(:hurt, {amount, source}, _ctx), do: [{:hurt, :players, amount, source}]
  def on_signal(_name, _data, _ctx), do: :ok
end

defmodule BezgelorWorld.Script.KelVorethTest do
  @moduledoc """
  The Ruins of Kel Voreth to Level 2: the data (every boss, trash kit, objective and medal rule),
  the encounter scripts run in a real zone with the client oracle on every packet
  (`BezgelorWorld.ScriptCase`), the dungeon's map script (cages, challenges, timer bonus, doors)
  and the public event's medal rule. The data's timers are shortened where a test would wait
  for them; spells, targets, phases and thresholds are the JSON's.
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorData.Instances
  alias BezgelorWorld.PublicEvent
  alias BezgelorWorld.PublicEvent.Definitions
  alias BezgelorWorld.Script.{Encounter, Registry}
  alias BezgelorWorld.Script.KelVorethTest.Spawner
  alias BezgelorWorld.Scripts.RuinsOfKelVoreth, as: Dungeon

  @grond 32_534
  @grond_vet 32_535
  @gurka 33_049
  @drokk 32_536
  @drokk_vet 32_539
  @trogun 32_531
  @trogun_vet 32_533
  @sturdy 100_000_000

  defp doc, do: Instances.for_world(1336)
  defp script_of(e), do: get_in(e, ["script", "encounter"])
  defp labelled?(label), do: is_binary(label) and Regex.match?(~r/^(derived|reference|guess)/, label)

  # -- the data ------------------------------------------------------------------------------------

  describe "the data" do
    test "the four bosses and every trash kit have a labelled encounter script, bound to both difficulties" do
      assert Enum.map(doc()["encounters"], & &1["id"]) == ["grond", "gurka", "drokk", "trogun"]

      for e <- doc()["encounters"] ++ doc()["trash"] do
        assert labelled?(e["script"]["provenance"]), "#{e["id"]} label"
        assert is_binary(e["script"]["basis"]) and e["script"]["basis"] != ""
        assert is_map(script_of(e)), "#{e["id"]} has no script"

        for id <- Map.values(e["creature_id"]) do
          assert [{Encounter, %{creature_id: ^id}}] = Registry.lookup(:creature, id), "creature #{id} unbound"
        end
      end
    end

    test "every phase and ability carries a label and a basis; phase and ability names agree" do
      for e <- doc()["encounters"] ++ doc()["trash"], enc = script_of(e) do
        ids = Enum.map(enc["phases"], & &1["id"])

        for p <- enc["phases"], do: assert(labelled?(p["provenance"]) and is_binary(p["basis"]), "#{e["id"]} phase #{p["id"]}")

        for a <- enc["abilities"] do
          assert labelled?(a["provenance"]) and is_binary(a["basis"]), "#{e["id"]} ability #{a["name"]}"
          assert a["target"] in ["target", "self", "random_player", "nearest", "farthest", "all_players"]
          for ph <- a["phases"] || [], do: assert(ph in ids, "#{e["id"]} #{a["name"]} names phase #{inspect(ph)}")
        end
      end
    end

    test "the spells the scripts cast exist and belong to the encounter the basis names" do
      belong = %{
        "grond" => ~r/e444 - Grond/,
        "gurka" => ~r/e453 - (\(V\) )?Darkwitch Gurka/,
        "drokk" => ~r/e446 - Drokk/,
        "trogun" => ~r/e449 - (Kel Voreth - )?(Forgemaster )?Trogun/
      }

      for e <- doc()["encounters"], a <- script_of(e)["abilities"], spell <- spells_of(a["spell4_id"]), spell != nil do
        assert {:ok, row} = BezgelorData.Store.get(:spells, spell), "spell #{spell}"
        # (Gurka's Afflicted Soil is the Osun darkwitches' trash spell: open question 3 of the doc)
        pattern = if spell in [44_303, 63_506], do: ~r/Afflicted Soil/, else: belong[e["id"]]
        assert row.description =~ pattern, "#{e["id"]} #{a["name"]}: #{row.description}"
      end

      for e <- doc()["trash"], a <- script_of(e)["abilities"], spell <- spells_of(a["spell4_id"]) do
        assert {:ok, row} = BezgelorData.Store.get(:spells, spell)
        assert row.description =~ "Trash", "#{e["id"]} #{a["name"]}: #{row.description}"
      end
    end

    test "text ids, hazard creatures, adds and doors exist in the client data" do
      for e <- doc()["encounters"], enc = script_of(e) do
        for a <- walk(enc), is_integer(a["yell"]) or is_list(a["yell"]), id <- List.wrap(a["yell"]) do
          assert {:ok, text} = BezgelorData.get_text(id)
          assert text != ""
        end

        for a <- enc["abilities"], hz = a["hazard"], id <- per_difficulty(hz["creature"]),
            do: assert({:ok, _} = BezgelorData.Store.get_creature_full(id))
      end

      for d <- doc()["doors"], do: assert({:ok, _} = BezgelorData.Store.get_creature_full(d["creature_id"]))
    end

    test "difficulty maps resolve per creature: interrupt armor, Mutilate, thresholds, phases, enrage" do
      normal = spec_for(@grond)
      veteran = spec_for(@grond_vet)
      assert normal.difficulty == "normal" and veteran.difficulty == "veteran"
      assert normal.interrupt_armor == nil and veteran.interrupt_armor == 4
      assert normal.enrage == nil and veteran.enrage.after_ms == 420_000
      assert Enum.map(normal.phases, & &1.id) == [1, 2] and Enum.map(veteran.phases, & &1.id) == [1]
      assert "Bellow" in names(veteran) and "Bellow" not in names(normal)
      assert Enum.find(normal.abilities, &(&1.name == "Mutilate")).phases == [2]
      assert Enum.find(veteran.abilities, &(&1.name == "Mutilate")).phases == [1]

      assert spec_for(@drokk).interrupt_armor == 2 and spec_for(@drokk).moo_spell == 39_290
      # (sorted by threshold: the timed phases "3" and "5" at 0 are entered by their timers)
      assert Enum.map(spec_for(@drokk).phases, & &1.id) == ["1", "2", "4", "3", "5"]
      assert Enum.map(spec_for(@drokk_vet).phases, & &1.id) |> Enum.sort() == ["v1", "v2", "v3", "v4", "v5", "v6", "v7", "v8"]
      assert Enum.map(spec_for(@drokk_vet).phases, & &1.health_below) |> Enum.take(2) == [100.0, 83.0]

      # Trogun's forge phase: 60% on normal ([KVW]), 50% on veteran ([DU])
      assert Enum.find(spec_for(@trogun).phases, &(&1.id == 3)).health_below == 60.0
      assert Enum.find(spec_for(@trogun_vet).phases, &(&1.id == 3)).health_below == 50.0
      assert spec_for(@trogun).interrupt_armor == 2 and spec_for(@trogun_vet).interrupt_armor == 4
      assert spec_for(@trogun_vet).moo_spell == 51_596

      assert Enum.find(spec_for(@trogun).abilities, &(&1.name == "Volcanic Strike")).spell4_id == 51_970
      assert Enum.find(spec_for(@trogun_vet).abilities, &(&1.name == "Volcanic Strike")).spell4_id == 63_106
    end

    test "tuning: health from the creature formula (final build), a 0.08 damage scale on normal (the same finding as Stormtalon's Lair, #169)" do
      # Final-build health; Dulfy (2014) and Jabbithole (Drop 5) give 1.0M / 1.2M / 1.2M / 626k on veteran, an older era.
      for {normal, veteran, n_health, vet_health} <- [{@grond, @grond_vet, 341_284, 1_149_409}, {@drokk, @drokk_vet, 213_178, 1_396_409},
                                                      {@trogun, @trogun_vet, 248_048, 1_346_409}, {@gurka, 33_050, 170_642, 925_904}] do
        assert %{"normal" => %{health: nil, damage_scale: 0.08}} = spec_for(normal).tuning
        assert spec_for(veteran).tuning == spec_for(normal).tuning
        assert BezgelorWorld.CreatureProperties.max_health(normal, 25) == n_health
        assert BezgelorWorld.CreatureProperties.max_health(veteran, 50) == vet_health
      end
    end

    test "every optional objective of the event can reach its count with the creatures the instance spawns" do
      spawns = Instances.spawns(doc(), :normal)
      count = fn ids -> Enum.count(spawns, &(&1.creature_id in ids)) end
      objectives = BezgelorData.PublicEvents.template(161).objectives |> Map.new(&{&1.id, &1})
      credit = Definitions.get(161).credit

      for {id, %{kill: kill}} <- credit, kill != [], id not in [444, 446, 445, 453] do
        needed = objectives[id].count
        assert count.(normal_ids(kill)) >= needed, "objective #{id} needs #{needed}, the instance spawns #{count.(normal_ids(kill))}"
      end

      for {id, %{activate: act}} <- credit, act != [] do
        assert count.(act) >= objectives[id].count, "objective #{id}"
      end
    end

    test "Level 1: entrance portal, exit portal, start, no lockout, bosses and loot tier" do
      kinds = Enum.map(doc()["entrances"], & &1["kind"])
      assert "start" in kinds and "open_world_portal" in kinds and "exit_portal" in kinds
      assert doc()["lockout"]["period"] == "none"
      assert {:ok, %{direction: :enter, world_id: 1336}} = BezgelorWorld.Instances.portal(33_528)
      assert {:ok, %{direction: :exit}} = BezgelorWorld.Instances.portal(40_771)

      for id <- [32_534, 32_536, 32_531] do
        assert %{tier: :group_boss} = BezgelorWorld.Loot.Profile.for_creature(id, 25), "creature #{id}"
      end

      # Grond arrives with the event's phase 1, not at the start
      assert Enum.find(doc()["spawns"], &(&1["id"] == "kv-grond"))["phase"] == 1
      assert Instances.phase_spawns(doc(), :normal, 1) |> Enum.map(& &1.creature_id) == [@grond]
      assert Instances.phase_spawns(doc(), :veteran, 1) |> Enum.map(& &1.creature_id) == [@grond_vet]
    end
  end

  defp spells_of(%{} = by), do: Map.values(by)
  defp spells_of(nil), do: []
  defp spells_of(id), do: [id]

  defp normal_ids(ids), do: ids

  defp walk(enc) do
    (enc["on_aggro"] || []) ++
      (enc["on_death"] || []) ++ (enc["on_reset"] || []) ++ Enum.flat_map(enc["phases"], &(&1["on_enter"] || []))
  end

  defp names(spec), do: Enum.map(spec.abilities, & &1.name)

  defp spec_for(creature_id) do
    [{Encounter, spec}] = Registry.lookup(:creature, creature_id)
    spec
  end

  # -- the medals --------------------------------------------------------------------------------

  describe "the event's medals (points, like the other dungeons)" do
    defp event(statuses) do
      {e, _} = PublicEvent.new(BezgelorData.PublicEvents.template(161), Definitions.get(161), 0)

      objectives =
        Enum.reduce(statuses, e.objectives, fn {id, status}, acc -> Map.update!(acc, id, &%{&1 | status: status}) end)

      %{e | objectives: objectives}
    end

    @bosses [444, 446, 449]
    @optional [447, 448, 450, 451, 453, 456, 459, 461]
    @challenges [847, 975, 976, 977]

    defp done(ids), do: for(id <- ids, do: {id, :succeeded})

    test "the thresholds follow the launch rule: bronze bosses + optionals, silver + the 40-minute bonus, gold + the challenges" do
      assert Definitions.get(161).thresholds == [4250, 6750, 8350]
      assert PublicEvent.medal_points(event(done(@bosses))) == 1500
      assert PublicEvent.medal_points(event(done(@bosses ++ @optional))) == 4250
      assert PublicEvent.medal_points(event(done(@bosses ++ @optional ++ [3202]))) == 6750
      assert PublicEvent.medal_points(event(done(@bosses ++ @optional ++ [3202] ++ @challenges))) == 8350

      assert PublicEvent.medal_tier(event(done(@bosses)), 0) == 0
      assert PublicEvent.medal_tier(event(done(@bosses ++ @optional)), 0) == 1
      assert PublicEvent.medal_tier(event(done(@bosses ++ @optional ++ [3202])), 0) == 2
      assert PublicEvent.medal_tier(event(done(@bosses ++ @optional ++ [3202] ++ Enum.drop(@challenges, 1))), 0) == 2
      assert PublicEvent.medal_tier(event(done(@bosses ++ @optional ++ [3202] ++ @challenges)), 0) == 3
      # a late clear with every challenge is only bronze: the timer bonus is 2500 of the points
      assert PublicEvent.medal_tier(event(done(@bosses ++ @optional ++ @challenges)), 0) == 1
    end

    test "the definition holds the challenges unless a script fails them; the sequence and the phase" do
      d = Definitions.get(161)
      assert d.medal == :points
      assert d.hold_unless_failed == [845, 847, 975, 976, 977]
      assert d.sequence == [[445], [444], [446], [449]]
      assert d.phase_on == [%{phase: 1, on: {:succeeded, 445}}]
      # the other dungeons' events are still there
      assert Definitions.get(145).medal == :points
    end
  end

  # -- the zone: shared helpers --------------------------------------------------------------------

  defp per_difficulty(%{} = by), do: Map.values(by)
  defp per_difficulty(v), do: [v]

  defp spec(creature_id, opts) do
    spec = spec_for(creature_id)
    first = Keyword.get(opts, :first, 150)
    every = Keyword.get(opts, :every, 1_500)
    keep = Keyword.get(opts, :abilities)

    abilities =
      spec.abilities
      |> Enum.filter(&(keep == nil or &1.name in keep))
      |> Enum.with_index()
      |> Enum.map(fn {a, i} -> %{a | index: i, first_ms: first, every_ms: every, jitter_ms: 0} end)

    %{spec | abilities: abilities, auto_attack: Keyword.get(opts, :auto_attack, false), stationary: Keyword.get(opts, :stationary, true)}
  end

  defp join(zone, opts) do
    guid = enter(zone, connection(), opts)
    health = Keyword.get(opts, :health, @sturdy)
    :ok = Instance.update_entity(zone, guid, &%{&1 | health: health, max_health: health})
    guid
  end

  defp fight(creature_id, spec, boss_at, player_at, opts \\ []) do
    zone = start_zone(scripts: [{:map, :all, Spawner, nil}, {:creature, [creature_id], Encounter, spec}])
    player = join(zone, position: player_at, health: Keyword.get(opts, :health, @sturdy))
    level = Keyword.get(opts, :level, 25)
    Instance.scripts(zone, {:signal_maps, :spawn, {creature_id, boss_at, level}})

    guid =
      eventually(
        fn ->
          case creatures_of(zone, creature_id, boss_at, 5.0) do
            [c | _] -> c.entity.guid
            _ -> nil
          end
        end,
        3_000
      )

    assert guid, "the boss did not spawn: #{inspect(script_errors(zone), limit: 3)}"
    {zone, player, guid}
  end

  defp pull({zone, player, guid}) do
    {:ok, :damaged, _} = damage(zone, guid, player, 1)
    {zone, player, guid}
  end

  defp health_pct(zone, guid, player, pct) do
    c = Instance.get_creature(zone, guid)
    target = trunc(c.entity.max_health * pct / 100)
    {:ok, _, _} = damage(zone, guid, player, max(c.entity.health - target, 1))
  end

  defp state_of(zone, guid) do
    id = Enum.find(script_list(zone), &(&1.owner == guid and &1.module == Encounter)).id
    {:ok, state} = Instance.scripts(zone, {:state, id})
    state
  end

  defp player_health(zone, player) do
    {:ok, e} = Instance.get_entity(zone, player)
    e.health
  end

  defp armor_of(zone, guid) do
    Instance.get_creature(zone, guid).spawn_def
    |> Map.get(:stat_overrides, [])
    |> Enum.find_value(&if(&1.stat_id == 21, do: &1.value))
  end

  defp casts(zone), do: for({_, {:cast, :self, spell, _}} <- actions(zone), do: spell)

  defp capture_events(types \\ ~w(phase defeated reset enrage mechanic)a) do
    id = "kel-voreth-#{System.unique_integer([:positive])}"
    test = self()

    :telemetry.attach_many(
      id,
      for(t <- types, do: [:bezgelor, :encounter, t]),
      fn event, _m, meta, _ -> send(test, {:encounter_event, List.last(event), meta}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
  end

  defp flush do
    receive do
      {:sent, _, _, _} -> flush()
      {:connection_message, _} -> flush()
    after
      30 -> :ok
    end
  end

  # -- Grond ---------------------------------------------------------------------------------------

  describe "Grond the Corpsemaker" do
    test "normal: pulled, his rotation goes through the spell pipeline with telegraphs; below 40% Mutilate and the frenzy cry" do
      capture_events()
      spec = spec(@grond, abilities: ["Buck", "Thrash", "Mutilate"])
      {zone, player, guid} = fight(@grond, spec, {0.0, 0.0, 0.0}, {4.0, 0.0, 0.0}) |> pull()
      assert state_of(zone, guid).phase == 1
      assert armor_of(zone, guid) == nil, "no interrupt armor on normal"

      assert eventually(fn -> 40_118 in casts(zone) and 37_315 in casts(zone) end, 8_000), "Buck and Thrash: #{inspect(casts(zone))}"
      assert 37_223 not in casts(zone), "Mutilate is the second phase"
      await_spell_start([40_118, 37_315])

      health_pct(zone, guid, player, 35)
      assert state_of(zone, guid).phase == 2
      assert_action(zone, {:yell, :self, {:text_id, 344_233}})
      assert eventually(fn -> 37_223 in casts(zone) end, 8_000), "Mutilate below 40%"

      assert_receive {:encounter_event, :phase, %{name: "Grond the Corpsemaker", phase: 2, from_phase: 1, creature_id: @grond}}, 3_000
    end

    test "veteran: 4 interrupt armor, no frenzy phase, Bellow and the fleas, the soft enrage" do
      capture_events(~w(enrage)a)
      spec = spec(@grond_vet, abilities: ["Bellow", "Scratch Itch"], first: 150, every: 3_000)
      spec = %{spec | enrage: %{spec.enrage | after_ms: 1_500}}
      {zone, player, guid} = fight(@grond_vet, spec, {0.0, 0.0, 0.0}, {4.0, 0.0, 0.0}, level: 50)
      assert armor_of(zone, guid) == 4

      {:ok, :damaged, _} = damage(zone, guid, player, 1)
      health_pct(zone, guid, player, 35)
      assert state_of(zone, guid).phase == 1, "veteran has no 40% phase"

      assert eventually(fn -> 37_585 in casts(zone) end, 6_000), "Bellow"
      assert_action(zone, {:yell, :self, {:text_id, 302_425}}, 8_000)

      # four fleas of the veteran run (56485), each fixating a player
      assert eventually(fn -> length(creatures_of(zone, 56_485, {0.0, 0.0, 0.0}, 60.0)) >= 4 end, 8_000),
             "fleas: #{length(creatures_of(zone, 56_485, {0.0, 0.0, 0.0}, 60.0))}"

      assert_receive {:encounter_event, :enrage, %{name: "Grond the Corpsemaker", creature_id: @grond_vet}}, 4_000
      assert_action(zone, {:cast, :self, 38_051, _})
      assert_action(zone, {:signal, :map, "grond_enrage", _})
    end

    test "normal Scratch Itch brings three fleas" do
      spec = spec(@grond, abilities: ["Scratch Itch"], first: 150, every: 60_000)
      {zone, player, _guid} = fight(@grond, spec, {0.0, 0.0, 0.0}, {4.0, 0.0, 0.0}) |> pull()
      assert eventually(fn -> length(creatures_of(zone, 33_837, {0.0, 0.0, 0.0}, 60.0)) == 3 end, 8_000)
      assert player_health(zone, player) > 0
    end
  end

  # -- Gurka ---------------------------------------------------------------------------------------

  describe "Darkwitch Gurka" do
    test "Deadly Defilement puts a circle under every player, five times; the circle hurts whoever stays" do
      spec = spec(@gurka, abilities: ["Deadly Defilement"], first: 150, every: 60_000)
      # (in an instance: the circle's damage rows are one for each difficulty, Prerequisite type 143)
      zone = start_zone(scripts: [{:map, :all, Spawner, nil}, {:creature, [@gurka], Encounter, spec}], instance: %{kind: :dungeon, owner: nil, difficulty: 0, defeated: []})
      a = join(zone, id: 7_701, position: {10.0, 0.0, 0.0})
      _b = join(zone, id: 7_702, position: {-10.0, 0.0, 0.0})
      Instance.scripts(zone, {:signal_maps, :spawn, {@gurka, {0.0, 0.0, 0.0}, 25}})
      guid = eventually(fn -> with [c | _] <- creatures_of(zone, @gurka, {0.0, 0.0, 0.0}, 5.0), do: c.entity.guid end, 3_000)
      assert guid
      {:ok, :damaged, _} = damage(zone, guid, a, 1)

      # a hazard on each of the two players at once
      assert eventually(fn -> length(creatures_of(zone, 56_572, {0.0, 0.0, 0.0}, 30.0)) >= 2 end, 4_000)
      assert eventually(fn -> player_health(zone, a) < @sturdy end, 6_000), "the circle did not hurt"
      # ... and it repeats: the burst casts again `every` 2 s
      assert eventually(fn -> Enum.count(actions(zone), &match?({_, {:cast, {:spawned, _}, 44_304, _}}, &1)) >= 4 end, 9_000)
    end

    test "normal interrupt armor 2, veteran 4; veteran Blinding Dark only below 30%" do
      assert spec_for(@gurka).interrupt_armor == 2 and spec_for(33_050).interrupt_armor == 4
      vet = spec_for(33_050)
      dark = Enum.find(vet.abilities, &(&1.name == "Blinding Dark"))
      assert dark.spell4_id == 63_508 and dark.phases == [2]
      assert Enum.find(vet.phases, &(&1.id == 2)).health_below == 30.0
    end
  end

  # -- Drokk ---------------------------------------------------------------------------------------

  describe "Slavemaster Drokk" do
    test "interrupt armor 2 and a Moment of Opportunity of his own (39290: Vulnerability 7 s)" do
      spec = spec(@drokk, abilities: [])
      {zone, _player, guid} = fight(@drokk, spec, {0.0, 0.0, 0.0}, {4.0, 0.0, 0.0})
      assert armor_of(zone, guid) == 2
      assert Instance.get_creature(zone, guid).script_flags.moo_spell == 39_290
    end

    test "the Bombshell stage lasts 26 s on both difficulties (video: 25.7 s veteran after Reloaded), not 14 s" do
      for {creature, phase} <- [{@drokk, "2"}, {@drokk_vet, "v2"}] do
        %{on_enter: actions} = Enum.find(spec_for(creature).phases, &(&1.id == phase))
        assert Enum.any?(actions, &match?({:timer, {:enter_phase, _}, 26_000}, &1)), "#{creature} #{phase}: #{inspect(actions, limit: 4)}"
      end
    end

    test "Homing Barrage: a circle on a random player, four times; at 80% he vanishes, Bombshells detonate, and he returns" do
      capture_events()
      spec = spec(@drokk, abilities: ["Homing Barrage"], first: 150, every: 60_000)
      # The stage lasts 26 s (the test above); here 3 s, so the test does not wait it out.
      spec = %{spec | phases: for(p <- spec.phases, do: %{p | on_enter: for(a <- p.on_enter, do: with({:timer, {:enter_phase, _} = t, 26_000} <- a, do: {:timer, t, 3_000}))})}
      zone = start_zone(scripts: [{:map, :all, Spawner, nil}, {:creature, [@drokk], Encounter, spec}, {:creature, [35_538], BezgelorWorld.Scripts.RuinsOfKelVoreth.BombshellConstruct, nil}], instance: %{kind: :dungeon, owner: nil, difficulty: 0, defeated: []})
      player = join(zone, position: {4.0, 0.0, 0.0})
      Instance.scripts(zone, {:signal_maps, :spawn, {@drokk, {0.0, 0.0, 0.0}, 25}})
      guid = eventually(fn -> with [c | _] <- creatures_of(zone, @drokk, {0.0, 0.0, 0.0}, 5.0), do: c.entity.guid end, 3_000)
      {:ok, :damaged, _} = damage(zone, guid, player, 1)

      assert eventually(fn -> player_health(zone, player) < @sturdy end, 6_000), "Homing Barrage"

      health_pct(zone, guid, player, 78)
      assert state_of(zone, guid).phase == "2"
      # invulnerable while he is gone
      assert {:error, :invulnerable} = damage(zone, guid, player, 5)
      assert eventually(fn -> length(creatures_of(zone, 35_538, {600.0, -882.8, 930.0}, 60.0)) == 3 end, 3_000), "three Bombshells"
      assert eventually(fn -> 39_303 in (for({_, {:cast, _, s, _}} <- actions(zone), do: s)) end, 6_000), "Detonate"

      # the interlude ends by itself
      assert eventually(fn -> state_of(zone, guid).phase == "3" end, 6_000), "phase 3 after the interlude"
      assert {:ok, :damaged, _} = damage(zone, guid, player, 5)
      assert_receive {:encounter_event, :phase, %{phase: "3", from_phase: "2"}}, 1_000
    end
  end

  # -- Trogun --------------------------------------------------------------------------------------

  describe "Forgemaster Trogun" do
    test "the opening: invulnerable at the forge channeling Exanite Weapon, his cry, then phase 1" do
      spec = spec(@trogun, abilities: [])
      {zone, player, guid} = fight(@trogun, spec, {0.0, 0.0, 0.0}, {6.0, 0.0, 0.0})
      flush()
      {:ok, :damaged, _} = damage(zone, guid, player, 1)
      assert state_of(zone, guid).phase == 1
      assert {:error, :invulnerable} = damage(zone, guid, player, 5)
      assert_action(zone, {:cast, :self, 38_802, _})
      assert_action(zone, {:yell, :self, {:text_id, 470_862}})
      await_spell_start(38_802)
      # (17.6 s: the cast time of Exanite Weapon)
      assert eventually(fn -> state_of(zone, guid).phase == 2 end, 20_000), "phase 1 after the opening"
      assert {:ok, :damaged, _} = damage(zone, guid, player, 5)
    end

    test "Inferno is cast by a Fissure unit on the player (the logs' damage source), not by Trogun" do
      assert Enum.find(spec_for(@trogun).abilities, &(&1.name == "Inferno")).hazard.creature == 51_431
      assert Enum.find(spec_for(@trogun_vet).abilities, &(&1.name == "Inferno")).hazard.creature == 67_360

      spec = spec(@trogun, abilities: ["Inferno"], every: 4_000)
      {zone, player, guid} = fight(@trogun, spec, {0.0, 0.0, 0.0}, {6.0, 0.0, 0.0})
      flush()
      # (the pull: he may already have aggroed on the player and be invulnerable)
      damage(zone, guid, player, 1)
      assert eventually(fn -> state_of(zone, guid).phase == 2 end, 20_000)
      assert_action(zone, {:spawn, 51_431, {6.0, +0.0, +0.0}, _}, 3_000)
      assert 51_991 not in casts(zone), "Trogun cast Inferno himself"

      # Three Infernos, three Fissures standing (180 s each): each Fissure casts its own Inferno once, at itself.
      # (with one tag per ability, every standing Fissure recast each new Inferno at the oldest: 1 + 2 + 3 casts)
      fissures = fn -> Enum.count(actions(zone), &match?({_, {:spawn, 51_431, _, _}}, &1)) end
      assert eventually(fn -> fissures.() == 3 end, 10_000)
      starts = inferno_starts([], System.monotonic_time(:millisecond) + 2_500)
      assert fissures.() == 3
      assert length(starts) == 3, "Inferno casts: #{inspect(starts)}"
      assert Enum.all?(starts, &(&1.caster_id == &1.primary_target_id)), "a Fissure cast at another: #{inspect(starts)}"
      assert starts |> Enum.map(& &1.caster_id) |> Enum.uniq() |> length() == 3, "one Fissure cast twice"
    end

    test "a hazard stays its linger_ms, not the spell's length; gone hazards leave no tag behind" do
      # Wild Barrage 66359 (Crimelords, Hycrest) runs in phases; an earlier version stretched its hazard's 2300 ms
      # stay to every phase (twice the hits) in fights nobody checked. Its 2300 ms stand.
      base = spec(@trogun, abilities: ["Inferno"], every: 700)

      abilities =
        for a <- base.abilities,
            do: %{a | spell4_id: 66_359, hazard: %{a.hazard | linger_ms: 2_300}}

      {zone, player, guid} = fight(@trogun, %{base | abilities: abilities}, {0.0, 0.0, 0.0}, {6.0, 0.0, 0.0})
      flush()
      damage(zone, guid, player, 1)
      assert eventually(fn -> state_of(zone, guid).phase == 2 end, 20_000)
      assert_action(zone, {:timer, {:hazard, _}, 2_300}, 3_000)

      # Eight hazards in about 5.6 s, each gone 2.3 s after it came: at most four tags at any time.
      hazards = fn -> Enum.count(actions(zone), &match?({_, {:timer, {:hazard, _}, _}}, &1)) end
      assert eventually(fn -> hazards.() >= 8 end, 10_000)

      key = {:creature, guid, Encounter}
      tags = BezgelorWorld.Zone.Scripts.get(BezgelorWorld.Zone.ScriptHooks.scripts(BezgelorWorld.CombatCase.zone_state(zone)), key).spawned
      hazard_tags = for {{name, _}, _} <- tags, String.starts_with?(Atom.to_string(name), "hazard_"), do: name
      assert length(hazard_tags) <= 4, "#{hazards.()} hazards, #{length(hazard_tags)} tags kept"
    end

    test "Metal Maw Prime's Reckless Plasma Barrage (66608) stays long enough to land" do
      # Its hazard stayed 800 ms against the spell's 1500 ms: 0 of 10 missiles landed. Trogun's Inferno ability
      # carries it here, with the world boss's own hazard entry.
      plasma =
        Application.app_dir(:bezgelor_data, "priv/data/instances/world-bosses.json")
        |> File.read!()
        |> Jason.decode!()
        |> get_in(["instances", Access.all(), "encounters", Access.all(), "script", "encounter", "abilities"])
        |> List.flatten()
        |> Enum.filter(&(is_map(&1) and &1["spell4_id"] == 66_608 and is_map(&1["hazard"])))

      assert length(plasma) == 2
      [%{"hazard" => %{"creature" => creature, "linger_ms" => linger}} | _] = plasma

      base = spec(@trogun, abilities: ["Inferno"], every: 4_000)
      abilities = for a <- base.abilities, do: %{a | spell4_id: 66_608, hazard: %{a.hazard | creature: creature, linger_ms: linger}}
      {zone, player, guid} = fight(@trogun, %{base | abilities: abilities}, {0.0, 0.0, 0.0}, {6.0, 0.0, 0.0})
      damage(zone, guid, player, 1)
      assert eventually(fn -> state_of(zone, guid).phase == 2 end, 20_000)
      # Each missile's start, then its go (it landed) or nothing (its unit went first): count the goes.
      {starts, goes} = plasma_casts(MapSet.new(), [], System.monotonic_time(:millisecond) + 9_000)
      assert MapSet.size(starts) >= 2, "Plasma Barrage casts: #{MapSet.size(starts)}"
      assert Enum.count(goes, &MapSet.member?(starts, &1)) >= 1, "none of #{MapSet.size(starts)} landed (stay #{linger} ms)"
    end

    test "a pull that takes 1% does not skip the opening; phase 2 comes only from Exanite Weapon's end" do
      spec = spec(@trogun, abilities: ["Volcanic Strike"])
      {zone, player, guid} = fight(@trogun, spec, {0.0, 0.0, 0.0}, {6.0, 0.0, 0.0})
      flush()
      health_pct(zone, guid, player, 99)
      assert state_of(zone, guid).phase == 1, "the pull's own hit entered phase 2"
      assert {:error, :invulnerable} = damage(zone, guid, player, 5)
      Process.sleep(1_000)
      assert 51_970 not in casts(zone), "Volcanic Strike during the opening"
    end

    test "Forgemaster's Call sends six spheres; they roll to Trogun, and one that reaches him fails challenge 977 (Trogun Man!)" do
      # (without the opening's 17.6 s channel: the first phase is the plain fight)
      base = spec(@trogun, abilities: ["Forgemaster's Call"], first: 150, every: 60_000)
      spec = %{base | phases: Enum.map(base.phases, &%{&1 | on_enter: []})}
      forge = {-24.77, -736.46, 990.32}

      zone =
        start_zone(
          scripts: [
            {:map, :all, Spawner, nil},
            {:map, :all, Dungeon, nil},
            {:creature, [@trogun], Encounter, spec},
            {:creature, [53_854], BezgelorWorld.Scripts.RuinsOfKelVoreth.SphereOfPrimalFire, nil}
          ]
        )

      player = join(zone, position: {-24.77, -736.46, 1_000.0})
      Instance.scripts(zone, {:signal_maps, :spawn, {@trogun, forge, 25}})
      guid = eventually(fn -> with [c | _] <- creatures_of(zone, @trogun, forge, 5.0), do: c.entity.guid end, 3_000)
      {:ok, :damaged, _} = damage(zone, guid, player, 1)
      trigger(zone, "Forgemaster Trogun", :on_signal, [:phase, 2])
      assert eventually(fn -> length(creatures_of(zone, 53_854, forge, 200.0)) == 6 end, 8_000), "six spheres"

      # the lanes are around his forge: they reach Trogun, and the map script loses challenge 977
      assert eventually(fn -> lost?(zone, 977) end, 40_000), "challenge 977 lost"
      assert eventually(fn -> creatures_of(zone, 53_854, forge, 200.0) == [] end, 10_000), "the spheres are gone"
    end
  end

  # The ServerSpellStart of Inferno (51991) the player has seen, and sees until `deadline`.
  defp plasma_casts(starts, goes, deadline) do
    receive do
      {:sent, :server_spell_start, data, _} ->
        start = BezgelorWorld.Test.SpellPacketDecode.start(data)
        plasma_casts(if(start.spell4_id == 66_608, do: MapSet.put(starts, start.server_unique_id), else: starts), goes, deadline)

      {:sent, :server_spell_go, data, _} ->
        plasma_casts(starts, [BezgelorWorld.Test.SpellPacketDecode.go(data).server_unique_id | goes], deadline)
    after
      max(deadline - System.monotonic_time(:millisecond), 0) -> {starts, goes}
    end
  end

  defp inferno_starts(acc, deadline) do
    receive do
      {:sent, :server_spell_start, data, _} ->
        start = BezgelorWorld.Test.SpellPacketDecode.start(data)
        inferno_starts(if(start.spell4_id == 51_991, do: acc ++ [start], else: acc), deadline)
    after
      max(deadline - System.monotonic_time(:millisecond), 0) -> acc
    end
  end

  defp status_of(zone, objective) do
    case public_events(zone)[161] do
      %{objective_states: states} -> Enum.find_value(states, &if(&1.id == objective, do: &1.status))
      _ -> nil
    end
  end

  defp lost?(zone, objective) do
    case public_events(zone)[161] do
      %{objective_states: states} -> Enum.any?(states, &(&1.id == objective and &1.status == :failed))
      _ -> false
    end
  end

  # -- the dungeon's map script -------------------------------------------------------------------

  describe "the map script" do
    defp dungeon_zone(difficulty \\ 0) do
      zone = dungeon_zone_start(difficulty)
      assert eventually(fn -> public_events(zone)[161] end, 3_000), "event 161 did not start: #{inspect(script_errors(zone), limit: 4)} #{inspect(script_list(zone), limit: 6)}"
      zone
    end

    defp dungeon_zone_start(difficulty) do
      start_zone(
        scripts: [{:map, :all, Spawner, nil}, {:map, :all, Dungeon, nil}, {:public_event, [161], BezgelorWorld.Scripts.RuinsOfKelVoreth.Event, nil}],
        instance: %{kind: :dungeon, owner: nil, difficulty: difficulty, defeated: []}
      )
    end

    test "starts the event with its briefing open; the doors stand (Act 2 closed, Drokk open, forcefield closed)" do
      zone = dungeon_zone()
      assert eventually(fn -> public_events(zone)[161] end, 3_000)
      assert eventually(fn -> Enum.any?(public_events(zone)[161].objective_states, &(&1.id == 1695 and &1.status == :active)) end, 3_000)
      doors = creatures_of(zone, 32_779, {268.81, -915.3, 296.38}, 5.0)
      assert length(doors) == 1
      assert Enum.any?(actions(zone), &match?({_, {:door, {:spawned, {:door, 34_155}}, :open}}, &1))
      assert creatures_of(zone, 54_221, {615.94, -881.04, 976.97}, 5.0) != []
      assert creatures_of(zone, 32_777, {116.54, -873.84, 94.87}, 5.0) == [], "the Blood Pit gate is not spawned"
    end

    # GitHub #1948: [Dungeon] Into the Flames (9446) could not be handed in. Its receiver, the Toric Antevian
    # hologram 47082, had no spawn at the receiver location (WorldLocation2 45073, in this world), only one in
    # Auroria, where its activation prerequisite (event 161's objective 1695 Active, value 1) keeps it from being used.
    test "the receiver of Into the Flames stands at its receiver location, with the briefing open" do
      {receiver, at} = Dungeon.flames_receiver()
      assert receiver in BezgelorWorld.Quest.Relations.receivers(9446)
      assert {:ok, %{worldId: 1336, position0: x, position2: z}} = BezgelorData.Store.get_world_location(45_073)
      assert_in_delta x, elem(at, 0), 0.01
      assert_in_delta z, elem(at, 2), 0.01

      zone = dungeon_zone()
      assert [_] = creatures_of(zone, receiver, at, 1.0)
      assert eventually(fn -> status_of(zone, 1695) == :active end, 3_000)
    end

    # The receiver's activation (spell 1817) is gated by prerequisite 19203: type 118, objective 1695, equal to
    # value 1 (PublicEventStatus Active, 0 Inactive, 1 Active, 2 Succeeded, 3 Failed). The briefing stays Active
    # on entry, so the activation holds; once the briefing is Succeeded it would not (designed-values.md).
    test "the briefing is Active on entry, and the receiver's activation prerequisite 19203 holds" do
      zone = dungeon_zone()
      assert eventually(fn -> status_of(zone, 1695) == :active end, 3_000), "briefing status: #{inspect(status_of(zone, 1695))}"
      assert BezgelorWorld.Spell.Prerequisite.met?(19_203, %{public_event_objectives: %{1695 => 1}})
      refute BezgelorWorld.Spell.Prerequisite.met?(19_203, %{public_event_objectives: %{1695 => 2}})
    end

    test "Grond engaged: eight cages; a player who steps into one is clamped (Bone Clamp 40784), the cage is spent and challenge 975 is lost" do
      capture_events(~w(mechanic)a)
      zone = dungeon_zone()
      [first | _] = Dungeon.cage_points()
      {x, y, z} = first
      player = join(zone, position: {x + 20.0, y, z})
      assert eventually(fn -> public_events(zone)[161] end, 3_000)

      Instance.scripts(zone, {:signal_maps, "boss_engaged", %{"boss" => "grond"}})
      assert eventually(fn -> length(creatures_of(zone, 54_294, {195.4, -899.4, 225.7}, 80.0)) == 8 end, 3_000), "eight cages"
      refute lost?(zone, 975)

      Instance.player_moved(zone, player, {x, y, z}, {0.0, 0.0, 0.0})
      assert_action(zone, {:apply_aura, ^player, 40_784, _}, 4_000)
      assert eventually(fn -> lost?(zone, 975) end, 3_000), "975 Bone-Dancing lost"
      assert_receive {:encounter_event, :mechanic, %{mechanic: "bone_cage_player", name: "grond"}}, 2_000
      assert Enum.count(actions(zone), &match?({_, {:apply_aura, ^player, 40_784, _}}, &1)) == 1, "a spent cage does not clamp twice"

      # the fight ends: the cages go
      Instance.scripts(zone, {:signal_maps, "boss_reset", %{"boss" => "grond"}})
      assert eventually(fn -> creatures_of(zone, 54_294, {195.4, -899.4, 225.7}, 80.0) == [] end, 3_000)
    end

    # The Act 2 gate (Creature2 32779, CreationType 4, display group 24113: no model) stands in for a door the
    # client draws itself: the PRP_Door_Osun_A_000 prop 1382663 of the map's area files, the arena's north-east
    # door, where the stairs up to the rest of the dungeon start. A door unit with no ActivePropId leaves that
    # prop in its own shut state whatever the unit says: the gate stayed shut after Grond (issue 1257).
    test "a real kill of Grond opens the Act 2 gate, which stands on the map's door prop" do
      act2_prop = 1_382_663
      act2_at = {268.81, -915.3, 296.38}

      zone =
        start_zone(
          scripts: [
            {:map, :all, Spawner, nil},
            {:map, :all, Dungeon, nil},
            {:public_event, [161], BezgelorWorld.Scripts.RuinsOfKelVoreth.Event, nil},
            {:creature, [@grond], Encounter, spec(@grond, abilities: [])}
          ],
          instance: %{kind: :dungeon, owner: nil, difficulty: 0, defeated: []}
        )

      assert eventually(fn -> public_events(zone)[161] end, 3_000)
      player = join(zone, position: {199.0, -899.36, 225.65})

      gate = eventually(fn -> List.first(creatures_of(zone, 32_779, act2_at, 1.0)) end, 3_000)
      assert gate, "the Act 2 gate stands on its prop: #{inspect(Enum.map(creatures_of(zone, 32_779, act2_at, 2_000.0), & &1.entity.position))}"
      create = BezgelorProtocol.Packets.World.ServerEntityCreate.from_creature(gate)
      assert create.entity_type == BezgelorProtocol.Packets.World.ServerEntityCreate.door_type()
      assert create.active_prop_id == act2_prop
      open? = fn -> Instance.get_creature(zone, gate.entity.guid)[:door_open] == true end
      refute open?.(), "shut until Grond is down"

      Instance.scripts(zone, {:signal_maps, :spawn, {@grond, {195.41, -899.36, 225.65}, 25}})
      grond = eventually(fn -> with [c | _] <- creatures_of(zone, @grond, {195.41, -899.36, 225.65}, 5.0), do: c.entity.guid end, 3_000)
      assert grond, "Grond did not spawn: #{inspect(script_errors(zone), limit: 3)}"
      {:ok, :damaged, _} = damage(zone, grond, player, 1)
      refute open?.()

      c = Instance.get_creature(zone, grond)
      {:ok, :killed, _} = damage(zone, grond, player, c.entity.health + 10)
      assert eventually(open?, 3_000), "the Act 2 gate did not open after Grond's death"
    end

    test "a player's death loses Deathless in the Dungeon (845), once" do
      zone = dungeon_zone()
      _player = join(zone, position: {0.0, 0.0, 0.0}, health: 50)
      refute lost?(zone, 845)
      Instance.scripts(zone, {:signal_maps, :hurt, {5_000, nil}})
      assert eventually(fn -> lost?(zone, 845) end, 3_000), "845 lost"
      assert eventually(fn -> script_state(zone, "RuinsOfKelVoreth").deaths == 1 end, 2_000)
    end

    test "Trogun down: the event completes, the timer bonus holds in time, the medal and instance.completed carry the points" do
      Bezgelor.Events.TestHelpers.subscribe([:instance_completed])
      zone = dungeon_zone()
      _player = join(zone, position: {0.0, 0.0, 0.0})
      Instance.scripts(zone, {:signal_maps, "boss_down", %{"boss" => "trogun"}})

      assert eventually(fn -> public_events(zone)[161].status == :success end, 5_000), "the event did not complete"
      assert eventually(fn -> status_of(zone, 3_202) == :succeeded end, 2_000), "timer bonus"
      assert eventually(fn -> status_of(zone, 449) == :succeeded end, 2_000), "Trogun's objective"
      assert_receive {:event, :instance_completed, %{world_id: _, medal: medal, medal_points: points, deaths: 0, outcome: "success"}}, 5_000
      # (Trogun's objective, his challenge that opened with it, and the timer bonus: the run went straight to him, so
      # the other bosses' challenges never opened and earn nothing, event 161's `reveal`)
      assert points >= 500 + 400 + 2500 and medal in 0..3
    end

    test "Trogun's essence on the boss, a hit by the exo-lab defenses and by Homing Barrage lose their challenges" do
      zone = dungeon_zone()
      player = join(zone, position: {0.0, 0.0, 0.0})
      assert eventually(fn -> public_events(zone)[161] end, 3_000)

      Instance.scripts(zone, {:signal_maps, "trogun_stack", nil})
      assert eventually(fn -> lost?(zone, 977) end, 3_000)

      # Drokk engaged: the door behind the group closes; Homing Barrage (a hazard creature's hit) loses 976
      Instance.scripts(zone, {:signal_maps, "boss_engaged", %{"boss" => "drokk"}})
      assert_action(zone, {:door, {:spawned, {:door, 34_155}}, :close})
      Instance.scripts(zone, {:signal_maps, :spawn, {56_572, {5.0, 0.0, 0.0}, 25}})
      hazard = eventually(fn -> with [c | _] <- creatures_of(zone, 56_572, {5.0, 0.0, 0.0}, 3.0), do: c.entity.guid end, 3_000)
      refute lost?(zone, 976)
      trigger(zone, "RuinsOfKelVoreth", :on_creature_spell, [%{guid: hazard}, 39_342, [player]])
      assert eventually(fn -> lost?(zone, 976) end, 3_000), "976 lost"
      refute lost?(zone, 847)

      # a blast aimed by the map script hits: 847
      Instance.scripts(zone, {:signal_maps, :spawn, {33_090, {8.0, 0.0, 0.0}, 25}})
      assert eventually(fn -> creatures_of(zone, 33_090, {8.0, 0.0, 0.0}, 3.0) != [] end, 3_000)
      trigger(zone, "RuinsOfKelVoreth", :on_timer, [:blast, nil])
      blast = eventually(fn -> Enum.find(creatures_of(zone, 56_572, {0.0, 0.0, 0.0}, 3.0), &(&1.entity.guid != hazard)) end, 3_000)
      assert blast, "a blast was aimed at the player"
      trigger(zone, "RuinsOfKelVoreth", :on_creature_spell, [%{guid: blast.entity.guid}, 36_864, [player]])
      assert eventually(fn -> lost?(zone, 847) end, 3_000), "847 lost"

      # Drokk down: the forcefield opens
      Instance.scripts(zone, {:signal_maps, "boss_down", %{"boss" => "drokk"}})
      assert_action(zone, {:door, {:spawned, {:door, 54_221}}, :open})
    end

    test "the Eldan Phase Monitors (459) disable the blasts" do
      zone = dungeon_zone()
      assert eventually(fn -> public_events(zone)[161] end, 3_000)
      trigger(zone, "Event", :on_objective_status, [459, 5])
      assert eventually(fn -> script_state(zone, "RuinsOfKelVoreth")[:defenses_down] end, 3_000)
    end
  end
end
