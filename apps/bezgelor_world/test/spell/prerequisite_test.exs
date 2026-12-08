defmodule BezgelorWorld.Spell.PrerequisiteTest do
  use ExUnit.Case, async: true

  alias BezgelorWorld.Spell.Prerequisite

  # Warrior auto-attack (Spell4 55543) proxy prerequisites, all AND, type 221:
  #   23082: 18309 (Relentless Strikes) and 39339 (Menacing Strike) not on the LAS
  #   23083: 18309 on the LAS
  #   23084: 18309 not on the LAS, 39339 on it
  @relentless 18309
  @menacing 39339

  test "no prerequisite is always met" do
    assert Prerequisite.met?(0, %{})
    assert Prerequisite.met?(nil, %{})
  end

  test "type 221 checks the Limited Action Set, with Equal/NotEqual and AND" do
    with_relentless = %{action_set: [@relentless, @menacing]}
    with_menacing = %{action_set: [@menacing]}
    neither = %{action_set: []}

    assert Prerequisite.met?(23083, with_relentless)
    refute Prerequisite.met?(23084, with_relentless)
    refute Prerequisite.met?(23082, with_relentless)

    refute Prerequisite.met?(23083, with_menacing)
    assert Prerequisite.met?(23084, with_menacing)
    refute Prerequisite.met?(23082, with_menacing)

    assert Prerequisite.met?(23082, neither)
  end

  test "type 221 is the action set, not known abilities" do
    refute Prerequisite.met?(23083, %{abilities: [@relentless], action_set: []})
  end

  # Comparison 3 is "greater than" in the client's evaluator (FUN_1404a2090:
  # `cmp r8d, r9d; seta`), not NexusForever's "greater than or equal".
  test "type 73 compares a vital: Rampage's 19411 is Kinetic Energy > 250 OR under 42908" do
    refute Prerequisite.met?(19411, %{vitals: %{}, auras: []})
    refute Prerequisite.met?(19411, %{vitals: %{6 => 250.0}, auras: []})
    assert Prerequisite.met?(19411, %{vitals: %{6 => 251.0}, auras: []})
    # The OR's other branch (type 15).
    assert Prerequisite.met?(19411, %{vitals: %{}, auras: [42908]})
  end

  test "type 15 is the spells a unit is under (none tracked yet)" do
    # Relentless Strikes' Kinetic Energy grant: not under 42908.
    assert Prerequisite.met?(24581, %{auras: []})
    refute Prerequisite.met?(24581, %{auras: [42908]})
    # Under 42908.
    refute Prerequisite.met?(19750, %{})
    assert Prerequisite.met?(19750, %{auras: [42908]})
  end

  test "type 59 counts an aura's stacks (Discharge's Power Charge, bez-dwi)" do
    # 33154: Power Charge 42569 stacks < 2; 32921: stacks == 2.
    assert Prerequisite.met?(33154, %{auras: [], aura_stacks: %{}})
    assert Prerequisite.met?(33154, %{auras: [42569], aura_stacks: %{42569 => 1}})
    refute Prerequisite.met?(33154, %{auras: [42569], aura_stacks: %{42569 => 2}})

    refute Prerequisite.met?(32921, %{auras: [42569], aura_stacks: %{42569 => 1}})
    assert Prerequisite.met?(32921, %{auras: [42569], aura_stacks: %{42569 => 2}})

    # Without :aura_stacks a listed aura counts 1.
    assert Prerequisite.met?(33154, %{auras: [42569]})
  end

  # 43686 (Mending Probes' preferred AoE targets): type 130, NotEqual, Spell4Group 743, the
  # group of the probes' HoT 41334. The client (0x1404a2bd8 -> 0x140469a70) looks for a spell of
  # the group on the unit that the other unit cast.
  test "type 130 is a spell of a group on the unit that the other unit (the caster) cast" do
    medic = %{guid: 7}
    mine = %{auras: [41_334], aura_casters: [{41_334, 7}]}
    another_medics = %{auras: [41_334], aura_casters: [{41_334, 8}]}

    refute Prerequisite.met?(43_686, mine, medic)
    assert Prerequisite.met?(43_686, another_medics, medic)
    assert Prerequisite.met?(43_686, %{auras: [], aura_casters: []}, medic)
    # Without the other unit, NotEqual holds, as in the client.
    assert Prerequisite.met?(43_686, mine)
  end

  test "unknown prerequisites and unhandled types fail, as in NexusForever" do
    refute Prerequisite.met?(999_999_999, %{action_set: []})

    # Find an entry using only an unhandled type (e.g. Level, 2).
    {:ok, entry} =
      BezgelorData.Store.list(:prerequisites)
      |> Enum.find(
        &(&1.prerequisiteTypeId0 == 2 and &1.prerequisiteTypeId1 == 0 and
            Map.get(&1, :flags, 0) == 0)
      )
      |> then(&{:ok, &1})

    refute Prerequisite.met?(entry.id, %{action_set: [], abilities: []})
  end

  # The fixes the semantic registry's client reading proved
  # (apps/bezgelor_data/priv/semantics/prerequisites.json; WildStar64.exe
  # 1.7.8.16042, evaluator FUN_1404a1ca0 / FUN_1404a2100).
  describe "as the client evaluates" do
    alias BezgelorWorld.Quest.QuestLog

    # AchievementState (0x14049f770): completion (1 or 0) compared with `value`.
    test "type 7 compares the achievement's completion with value (22592, 10053, 23127, 2239, 19791)" do
      none = %{achievements: MapSet.new()}

      # 22592: 1151, 1172, 1270 all "== 0" (no Novice Weaponsmith, Armorer, Outfitter).
      assert Prerequisite.met?(22592, none)
      refute Prerequisite.met?(22592, %{achievements: MapSet.new([1151])})

      # 10053: 1730 "== 1" (the Crimson Isle Ship Controls): unchanged.
      refute Prerequisite.met?(10053, none)
      assert Prerequisite.met?(10053, %{achievements: MapSet.new([1730])})

      # 23127: 4243 "!= 1": holds while it is not completed.
      assert Prerequisite.met?(23127, none)
      refute Prerequisite.met?(23127, %{achievements: MapSet.new([4243])})

      # 2239: 367 "== 3" can never be true.
      refute Prerequisite.met?(2239, none)
      refute Prerequisite.met?(2239, %{achievements: MapSet.new([367])})

      # 19791 (Bone Cage gossip): 3178 "== 0" AND BaseFaction 167.
      assert Prerequisite.met?(19791, %{achievements: MapSet.new(), faction: 167})
      refute Prerequisite.met?(19791, %{achievements: MapSet.new([3178]), faction: 167})
    end

    test "comparisons 3-6 are >, >=, <, <= (627: level 4/50, 391: 3/8, 76: 6/5, 4106: 5/1)" do
      assert Prerequisite.met?(627, %{level: 50})
      refute Prerequisite.met?(627, %{level: 49})
      refute Prerequisite.met?(391, %{level: 8})
      assert Prerequisite.met?(391, %{level: 9})
      assert Prerequisite.met?(76, %{level: 5})
      refute Prerequisite.met?(76, %{level: 6})
      # "level < 1" never holds; NexusForever's "<= 1" would at level 1.
      refute Prerequisite.met?(4106, %{level: 1})
    end

    test "type 177 (TrueLevel) is the unit's own level (27883: >= 30, the creature telegraphs' CC gate)" do
      assert Prerequisite.met?(27_883, %{level: 30})
      refute Prerequisite.met?(27_883, %{level: 29})
      # A unit that carries its true level apart is judged by it.
      refute Prerequisite.met?(27_883, %{level: 30, true_level: 12})
      # 26696 (quests 10642 and 10643): TrueLevel == 50.
      assert Prerequisite.met?(26_696, %{level: 50})
      refute Prerequisite.met?(26_696, %{level: 49})
    end

    test "QuestState 0 is a quest not taken, or botched, mentioned, abandoned or ignored (13264: 4834 Equal 0)" do
      assert Prerequisite.met?(13264, %{quests: QuestLog.new()})
      refute Prerequisite.met?(13264, %{quests: QuestLog.new([%{id: 4834, state: 1}])})
      refute Prerequisite.met?(13264, %{quests: QuestLog.new([%{id: 4834, state: 3}])})

      for state <- 4..7 do
        assert Prerequisite.met?(13264, %{quests: QuestLog.new([%{id: 4834, state: state}])}),
               "state #{state} reads as 0"
      end
    end

    test "OtherPrerequisite with comparison 0 is Equal (707: 705 OR 706, quest 2506 achieved or completed)" do
      done = %{quests: QuestLog.new([%{id: 2506, state: 3}])}
      assert Prerequisite.met?(705, done)
      assert Prerequisite.met?(707, done)
      refute Prerequisite.met?(707, %{quests: QuestLog.new()})
    end

    test "Path NotEqual (8910: path != 2)" do
      assert Prerequisite.met?(8910, %{path: 1})
      refute Prerequisite.met?(8910, %{path: 2})
    end

    test "TradeSkillProfession compares the unit's tier with the tier row's (8825: comparison 5, row 28)" do
      %{tradeSkillId: ts, tier: tier} = BezgelorData.Tradeskills.tier_row(28)
      assert Prerequisite.met?(8825, %{tradeskills: %{ts => tier - 1}})
      refute Prerequisite.met?(8825, %{tradeskills: %{ts => tier}})
    end

    test "trace/2 reports unhandled conditions without changing met?/2" do
      assert {:ok, 0, [{{2, _, _, _}, :unhandled}]} =
               Prerequisite.trace(
                 BezgelorData.Store.list(:prerequisites)
                 |> Enum.find(
                   &(&1.prerequisiteTypeId0 == 2 and &1.prerequisiteTypeId1 == 0 and &1.flags == 0)
                 )
                 |> Map.fetch!(:id),
                 %{}
               )
    end
  end

  # Types 117 and 118, decoded from the client's evaluator (FUN_1404a0540 and
  # FUN_1404a0590): an event the client knows, and an objective's status.
  describe "public event prerequisites" do
    test "117 is an event the player is in: Equal (7049: event 87), NotEqual (6967: event 81)" do
      assert Prerequisite.met?(7049, %{public_events: MapSet.new([87])})
      refute Prerequisite.met?(7049, %{public_events: MapSet.new([88])})
      refute Prerequisite.met?(6967, %{public_events: MapSet.new([81])})
      assert Prerequisite.met?(6967, %{public_events: MapSet.new([87])})
    end

    test "117 reads no value (7750: event 95 with a value of 1)" do
      assert Prerequisite.met?(7750, %{public_events: MapSet.new([95])})
      refute Prerequisite.met?(7750, %{public_events: MapSet.new()})
    end

    test "a unit that is in no event: 117 Equal fails, NotEqual holds, 118 reads status 0" do
      refute Prerequisite.met?(7049, %{})
      assert Prerequisite.met?(6967, %{})
      # 11834: objective 799 Equal 0 (Inactive); 11789: objective 399 NotEqual 0.
      assert Prerequisite.met?(11834, %{})
      refute Prerequisite.met?(11789, %{})
      # 7051: objective 212 Equal 1 (Active).
      refute Prerequisite.met?(7051, %{})
    end

    test "118 compares the objective's status: 0 Inactive, 1 Active, 2 Succeeded, 3 Failed" do
      active = %{public_event_objectives: %{212 => 1}}
      done = %{public_event_objectives: %{212 => 2}}

      assert Prerequisite.met?(7051, active)
      refute Prerequisite.met?(7051, done)

      # 7765: objective 248 Equal 2; 8263: objective 339 NotEqual 2; 9648: objective 605 Equal 3.
      assert Prerequisite.met?(7765, %{public_event_objectives: %{248 => 2}})
      refute Prerequisite.met?(7765, %{public_event_objectives: %{248 => 1}})
      refute Prerequisite.met?(8263, %{public_event_objectives: %{339 => 2}})
      assert Prerequisite.met?(8263, %{public_event_objectives: %{339 => 1}})
      assert Prerequisite.met?(9648, %{public_event_objectives: %{605 => 3}})
    end

    test "118 in an OR over objectives (7365: 78, 100 or 108 Active) and an AND (7111: not under 29067 and 60 Active)" do
      refute Prerequisite.met?(7365, %{})
      assert Prerequisite.met?(7365, %{public_event_objectives: %{100 => 1}})
      refute Prerequisite.met?(7365, %{public_event_objectives: %{100 => 2, 78 => 3}})
      assert Prerequisite.met?(7111, %{auras: [], public_event_objectives: %{60 => 1}})
      refute Prerequisite.met?(7111, %{auras: [29067], public_event_objectives: %{60 => 1}})
    end

    test "both types are evaluated, not unhandled, for a unit with or without events" do
      for id <- [7049, 6967, 7051, 8263],
          unit <- [%{}, %{public_events: MapSet.new([87]), public_event_objectives: %{212 => 1}}] do
        assert {:ok, _, [{_condition, result}]} = Prerequisite.trace(id, unit)
        assert is_boolean(result)
      end

      assert 117 in Prerequisite.handled_types()
      assert 118 in Prerequisite.handled_types()
      assert 120 in Prerequisite.handled_types()

      # 119 and 200 stay unhandled (registry: decoded, but the client objects' answers are unknown).
      for type <- [119, 200], do: refute(type in Prerequisite.handled_types())
    end

    # Type 120 (#312), FUN_1404a0760: the event is active and the team the player joined (the client's
    # PublicEvent:GetJoinedTeam) is `value`; 0 asks only for the active event.
    test "120: Gargantua's Lethargic persistence 38825 is event 852 on team 1 and in combat" do
      fighting = %{in_combat?: true, public_event_teams: %{852 => 1}}
      assert Prerequisite.met?(38_825, fighting)
      refute Prerequisite.met?(38_825, %{fighting | in_combat?: false})
      # another team, another event, no event
      refute Prerequisite.met?(38_825, %{fighting | public_event_teams: %{852 => 2}})
      refute Prerequisite.met?(38_825, %{fighting | public_event_teams: %{851 => 1}})
      refute Prerequisite.met?(38_825, %{in_combat?: true})

      assert {:ok, 0, [{{120, 1, 852, 1}, true}, {{28, 1, 0, 0}, true}]} =
               Prerequisite.trace(38_825, fighting)
    end

    test "120 with a faction team (19449: Exile and event 400 on team 3) and an OR of two events (19607)" do
      assert Prerequisite.met?(19_449, %{faction: 167, public_event_teams: %{400 => 3}})
      refute Prerequisite.met?(19_449, %{faction: 167, public_event_teams: %{400 => 2}})
      # 19607 (OR): event 396 on team 3, or event 397 on team 2
      assert Prerequisite.met?(19_607, %{public_event_teams: %{397 => 2}})
      assert Prerequisite.met?(19_607, %{public_event_teams: %{396 => 3}})
      refute Prerequisite.met?(19_607, %{public_event_teams: %{396 => 2, 397 => 3}})
    end
  end

  # Type 227, decoded from the client's evaluator (case 0xe3 -> FUN_14049d760 -> FUN_1403cdf50):
  # the AMP `objectId` is in the active action set's AMP id list; `value` is not read.
  describe "227 EldanAugmentation (the AMP gate of the level 16 class abilities)" do
    alias BezgelorData.Store

    # The Warrior's Power Link (Spell4 53599) is gated on AMP 98.
    defp power_link_gate do
      Store.get_class_spell_levels(1)
      |> Enum.find(&(&1.spell4Id == 53_599))
      |> Map.fetch!(:prerequisiteId)
    end

    test "holds when the AMP is among the unit's AMP ids, not otherwise" do
      id = power_link_gate()

      assert {:ok, %{prerequisiteTypeId0: 227, prerequisiteComparisonId0: 1, objectId0: 98}} =
               Store.get_prerequisite(id)

      assert Prerequisite.met?(id, %{amp_ids: [98]})
      assert Prerequisite.met?(id, %{amp_ids: [12, 98, 300]})
      refute Prerequisite.met?(id, %{amp_ids: [12, 300]})
      refute Prerequisite.met?(id, %{amp_ids: []})
      refute Prerequisite.met?(id, %{})
    end

    test "compares objectId, not value or the AMP's augment spell" do
      id = power_link_gate()
      {:ok, amp} = BezgelorData.Amps.get(98)
      refute Prerequisite.met?(id, %{amp_ids: [amp.spell4IdAugment]})
      refute Prerequisite.met?(id, %{amps: [amp.spell4IdAugment]})
    end

    test "every one of the 18 gates holds for exactly its own AMP" do
      gates =
        for class <- [1, 2, 3, 4, 5, 7],
            entry <- Store.get_class_spell_levels(class),
            entry.prerequisiteId != 0,
            {:ok, %{prerequisiteTypeId0: 227, objectId0: amp}} <- [
              Store.get_prerequisite(entry.prerequisiteId)
            ],
            do: {entry.prerequisiteId, amp}

      assert length(gates) == 18
      assert gates |> Enum.map(&elem(&1, 1)) |> Enum.uniq() |> length() == 18

      for {id, amp} <- gates do
        assert Prerequisite.met?(id, %{amp_ids: [amp]})
        refute Prerequisite.met?(id, %{amp_ids: List.delete(Enum.map(gates, &elem(&1, 1)), amp)})
      end
    end

    test "is a handled type, so the registry generalisation test does not call it unhandled" do
      assert {:ok, _, [{{227, 1, 98, _}, false}]} =
               Prerequisite.trace(power_link_gate(), %{amp_ids: []})

      assert {:ok, _, [{{227, 1, 98, _}, true}]} =
               Prerequisite.trace(power_link_gate(), %{amp_ids: [98]})
    end
  end
end
