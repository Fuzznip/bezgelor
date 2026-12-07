defmodule BezgelorWorld.Spell.PrerequisiteTypesTest do
  @moduledoc """
  The prerequisite types the quest, activation and item paths read, each on real
  Prerequisite.tbl rows used by level 1-15 content (the evidence for each reading is in the
  moduledoc of `BezgelorWorld.Spell.Prerequisite`):

    * 14 ItemOnCharacter - rows 130 (item 2487, Equal) and 1627 (item 5896, NotEqual)
    * 22, 23, 33-36 QuestObjective0-5 - rows 8249 (quest 5616 objective 1 == 0), 13143 (quest 5851
      objective 1 > 3), 11193 / 11194 (quest 6604 objective 5)
    * 26 InSubZone - rows 1960 (WorldZone 35, Equal) and 4324 (WorldZone 19, NotEqual)
    * 37 RandomPercent - rows 514 (roll <= 10) and 650 (roll <= 50)
    * 40 Health - rows 24396 (health >= 30%, Medic Transfusion - Transfer 60902's lasting effects),
      315 (< 50%), 623 (<= 5%) and 934 (under spell 5481 AND <= 80%)
    * 43 IsObjectiveActive - row 36819 (quest 9087 objective 0 not the one the player is on)
    * 68 QuestObjective - rows 8939 (quest 5919 objective 0 complete) and 18511 (quest 4760 objective 0 not)
    * 102 SpellEffect102 - rows 5671 (not effect 45137), 5139 (effect 36886), 23266 (effect 135264, the
      Exile Anti-Air Cannon's activation)
    * 39 IsPlayer, 56 CCState, 77 AnyCCState, 95 Distance - the AMP proc conditions: 1050 (Sunder's
      "on a player"), 960 (not a player), 14859 (No Remorse's "Snared Foes", CC state 21), 37425
      (Entrapment's "Snared or Rooted", 21 OR 2), 11176 (not knocked down, 8), 36905 (Overpower's
      "any CC"), 36893 and 36895 (True Sight's 15-25 m and 25 m+)
  """
  use ExUnit.Case, async: true

  alias BezgelorData.Store
  alias BezgelorWorld.Quest.{Info, QuestLog}
  alias BezgelorWorld.Spell.Prerequisite

  @accepted 1
  @completed 3

  defp log(quests) do
    %{QuestLog.new() | quests: Map.new(quests, fn {id, state, progress} -> {id, %{id: id, state: state, flags: 0, objectives: progress, reset: nil}} end)}
  end

  defp conditions(id) do
    {:ok, _flags, conditions} = Prerequisite.trace(id, %{})
    for {condition, _} <- conditions, do: condition
  end

  describe "14 ItemOnCharacter" do
    test "Equal: the item is on the character" do
      assert [{14, 1, 0, 2487}] = conditions(130)
      assert Prerequisite.met?(130, %{items: MapSet.new([2487, 1])})
      refute Prerequisite.met?(130, %{items: MapSet.new([1])})
    end

    test "NotEqual: it is not" do
      assert [{14, 2, 0, 5896}] = conditions(1627)
      assert Prerequisite.met?(1627, %{items: MapSet.new()})
      refute Prerequisite.met?(1627, %{items: MapSet.new([5896])})
    end

    test "a unit that carries neither its items nor a character is not evaluated" do
      assert [{{14, 1, 0, 2487}, :unhandled}] = elem(Prerequisite.trace(130, %{}), 2)
    end
  end

  describe "39 IsPlayer, 56 CCState, 77 AnyCCState" do
    test "39: the unit is a player (Equal), or not (NotEqual)" do
      assert [{39, 1, 0, 0}] = conditions(1050)
      assert Prerequisite.met?(1050, %{type: :player, entity_type: 20})
      refute Prerequisite.met?(1050, %{type: :creature, entity_type: 0})
      assert [{39, 2, _, _}] = conditions(960)
      assert Prerequisite.met?(960, %{type: :creature, entity_type: 0})
      refute Prerequisite.met?(960, %{type: :player, entity_type: 20})
    end

    test "56: the unit is under CC state `value` (21 Snare, 2 Root, 8 Knockdown)" do
      assert [{56, 1, 0, 21}] = conditions(14859)
      assert Prerequisite.met?(14859, %{cc_states: [21]})
      refute Prerequisite.met?(14859, %{cc_states: [2]})
      refute Prerequisite.met?(14859, %{})

      # Entrapment's 37425 is OR: Snare or Root.
      assert Prerequisite.met?(37425, %{cc_states: [2]})
      refute Prerequisite.met?(37425, %{cc_states: [8]})

      assert [{56, 2, 0, 8}] = conditions(11176)
      assert Prerequisite.met?(11176, %{cc_states: [21]})
      refute Prerequisite.met?(11176, %{cc_states: [8]})
    end

    test "77: the unit is under any CC state" do
      assert [{77, 1, 0, 0}] = conditions(36905)
      assert Prerequisite.met?(36905, %{cc_states: [0]})
      refute Prerequisite.met?(36905, %{cc_states: []})
      refute Prerequisite.met?(36905, %{})
    end
  end

  describe "95 Distance" do
    defp at(distance), do: %{guid: 2, position: {distance, 0.0, 0.0}, rotation: {0.0, 0.0, 0.0}}

    test "the distance to the other unit against `value` (True Sight's 15-25 m and 25 m+)" do
      assert [{95, 4, 0, 15}, {95, 5, 0, 25}] = conditions(36893)
      me = %{position: {0.0, 0.0, 0.0}}

      assert Prerequisite.met?(36893, me, at(15.0))
      assert Prerequisite.met?(36893, me, at(24.9))
      refute Prerequisite.met?(36893, me, at(14.9))
      refute Prerequisite.met?(36893, me, at(25.0))

      assert Prerequisite.met?(36895, me, at(25.0))
      refute Prerequisite.met?(36895, me, at(20.0))
    end

    test "with no other unit only NotEqual holds" do
      refute Prerequisite.met?(36893, %{position: {0.0, 0.0, 0.0}})
      refute Prerequisite.met?(36895, %{position: {0.0, 0.0, 0.0}})
    end
  end

  describe "26 InSubZone" do
    test "the zone itself and the zones inside it meet Equal, others do not" do
      assert [{26, 1, 0, 35}] = conditions(1960)
      assert Prerequisite.met?(1960, %{world_zone_id: 35})

      {:ok, child} = Store.get(:zones, hd(for z <- Store.list(:zones), z.parent_zone_id == 35, do: z.id))
      assert Prerequisite.met?(1960, %{world_zone_id: child.id})

      refute Prerequisite.met?(1960, %{world_zone_id: 248})
    end

    test "NotEqual is the other way round" do
      assert [{26, 2, 0, 19}] = conditions(4324)
      refute Prerequisite.met?(4324, %{world_zone_id: 19})
      assert Prerequisite.met?(4324, %{world_zone_id: 248})
    end

    test "a unit without a zone is not evaluated" do
      assert [{_, :unhandled}] = elem(Prerequisite.trace(1960, %{}), 2)
    end
  end

  describe "37 RandomPercent" do
    test "a roll of 1 to 100 at or under the value" do
      assert [{37, 6, 0, 10}] = conditions(514)
      assert Prerequisite.met?(514, %{random_roll: 1})
      assert Prerequisite.met?(514, %{random_roll: 10})
      refute Prerequisite.met?(514, %{random_roll: 11})
      refute Prerequisite.met?(514, %{random_roll: 100})
    end

    test "drawn at random it holds about value percent of the time" do
      hits = Enum.count(1..2000, fn _ -> Prerequisite.met?(650, %{}) end)
      assert hits in 800..1200
    end
  end

  describe "43 IsObjectiveActive" do
    # Row 36819 (in Rogum 53147's visibility gate): objective 0 of "Touring Woodhaven" (9087) is
    # not the one the player is on. Its other two columns have type 0 and are skipped.
    test "NotEqual: the quest is not in the log, or its objective is done" do
      assert [{43, 2, 9087, 0}] = conditions(36_819)
      {:ok, info} = Info.get(9087)
      goals = Enum.map(info.objectives, &Info.max_progress/1)
      open = List.duplicate(0, length(goals))

      assert Prerequisite.met?(36_819, %{quests: QuestLog.new()})
      refute Prerequisite.met?(36_819, %{quests: log([{9087, @accepted, open}])})
      assert Prerequisite.met?(36_819, %{quests: log([{9087, @accepted, List.replace_at(open, 0, hd(goals))}])})
      assert Prerequisite.met?(36_819, %{quests: log([{9087, 2, goals}])})
    end
  end

  describe "68 QuestObjective" do
    test "Equal: objective 0 of quest 5919 is complete" do
      assert [{68, 1, 5919, 0}] = conditions(8939)
      {:ok, info} = Info.get(5919)
      goal = Info.max_progress(hd(info.objectives))

      refute Prerequisite.met?(8939, %{quests: QuestLog.new()})
      refute Prerequisite.met?(8939, %{quests: log([{5919, @accepted, [goal - 1]}])})
      assert Prerequisite.met?(8939, %{quests: log([{5919, @accepted, [goal]}])})
      assert Prerequisite.met?(8939, %{quests: log([{5919, @completed, [goal]}])})
    end

    test "NotEqual: objective 0 of quest 4760 is not complete" do
      assert [{68, 2, 4760, 0}] = conditions(18511)
      {:ok, info} = Info.get(4760)
      goal = Info.max_progress(hd(info.objectives))

      assert Prerequisite.met?(18511, %{quests: QuestLog.new()})
      assert Prerequisite.met?(18511, %{quests: log([{4760, @accepted, [0]}])})
      refute Prerequisite.met?(18511, %{quests: log([{4760, @accepted, [goal]}])})
      refute Prerequisite.met?(18511, %{quests: log([{4760, @completed, [goal]}])})
    end
  end

  describe "22, 23, 33-36 QuestObjective0-5" do
    test "23: objective 1 of quest 5616 has progress 0 (with the Accepted state of row 8249's first condition)" do
      assert [{6, 1, 5616, 1}, {23, 1, 5616, 0}] = conditions(8249)
      refute Prerequisite.met?(8249, %{quests: QuestLog.new()})
      assert Prerequisite.met?(8249, %{quests: log([{5616, @accepted, [1, 0]}])})
      refute Prerequisite.met?(8249, %{quests: log([{5616, @accepted, [1, 1]}])})
    end

    test "23 with Greater: objective 1 of quest 5851 above 3, and a Completed quest has every objective at its goal" do
      assert [{23, 3, 5851, 3}] = conditions(13143)
      {:ok, info} = Info.get(5851)
      goal = info.objectives |> Enum.at(1) |> Info.max_progress()

      refute Prerequisite.met?(13143, %{quests: log([{5851, @accepted, [0, 3]}])})
      assert Prerequisite.met?(13143, %{quests: log([{5851, @accepted, [0, 4]}])}) == (4 <= goal)
      assert Prerequisite.met?(13143, %{quests: log([{5851, @completed, [0, goal]}])}) == (goal > 3)
    end

    test "36: objective 5 of quest 6604 (the quest has three objectives, so its progress is 0)" do
      assert [{36, 1, 6604, 0}] = conditions(11193)
      assert [{36, 1, 6604, 1}] = conditions(11194)
      unit = %{quests: log([{6604, @accepted, [1, 1, 1]}])}
      assert Prerequisite.met?(11193, unit)
      refute Prerequisite.met?(11194, unit)
    end

    test "every type reads its own objective index (rows of the data with a quest that has that objective)" do
      for {type, index} <- [{22, 0}, {23, 1}, {33, 2}, {34, 3}, {35, 4}, {36, 5}] do
        {id, quest, value} = find_row(type, index)
        # progress equal to the value meets "Equal value", one more does not
        progress = fn n -> List.duplicate(0, index) ++ [n] end
        assert Prerequisite.met?(id, %{quests: log([{quest, @accepted, progress.(value)}])}), "row #{id} type #{type}"
        refute Prerequisite.met?(id, %{quests: log([{quest, @accepted, progress.(value + 1)}])}), "row #{id} type #{type}"
      end
    end
  end

  defp find_row(type, index) do
    Enum.find_value(Store.list(:prerequisites), fn row ->
      case conditions_of(row) do
        [{^type, 1, quest, value}] ->
          with {:ok, info} <- Info.get(quest),
               %{} = objective <- Enum.at(info.objectives, index),
               true <- value < Info.max_progress(objective) and not Info.dynamic?(objective) do
            {row.id, quest, value}
          else
            _ -> nil
          end

        _ ->
          nil
      end
    end) || flunk("no row of type #{type} for objective #{index}")
  end

  defp conditions_of(row) do
    for i <- 0..2,
        type = Map.get(row, :"prerequisiteTypeId#{i}", 0),
        type != 0,
        do:
          {type, Map.get(row, :"prerequisiteComparisonId#{i}"), Map.get(row, :"objectId#{i}"),
           Map.get(row, :"value#{i}")}
  end

  describe "102 SpellEffect102" do
    test "NotEqual: the Spell4Effects row 45137 (Spell4 27173, Drone - Tractor Beam) is not on the unit" do
      assert [{102, 2, 45137, 27173}] = conditions(5671)
      assert {:ok, %{spellId: 27173}} = Store.get(:spell4_effects, 45137)
      assert Prerequisite.met?(5671, %{auras: []})
      refute Prerequisite.met?(5671, %{auras: [27173]})
    end

    test "Equal: effect 36886 (Spell4 23202) is on it" do
      assert [{102, 1, 36886, 1}] = conditions(5139)
      assert {:ok, %{spellId: 23202}} = Store.get(:spell4_effects, 36886)
      refute Prerequisite.met?(5139, %{auras: []})
      assert Prerequisite.met?(5139, %{auras: [23202]})
    end

    test "the Exile Anti-Air Cannon (24298) can be activated by a player under effect 135264 (Spell4 56654)" do
      assert BezgelorWorld.DayOne.Knowledge.creature(24298).prerequisiteIdActivateSpell00 == 23266
      assert [{102, 1, 135_264, 0}] = conditions(23266)
      refute Prerequisite.met?(23266, %{auras: []})
      assert Prerequisite.met?(23266, %{auras: [56_654]})
    end
  end

  describe "40 Health" do
    test "24396 (>= 30%) gates the lasting effects of Medic Transfusion - Transfer (60902)" do
      assert [{40, 4, 0, 30}] = conditions(24396)
      assert {:ok, %{spellId: 60_902, prerequisiteIdCasterPersistence: 24_396}} = Store.get(:spell4_effects, 147_773)
      assert Prerequisite.met?(24396, %{health: 3_000, max_health: 10_000})
      assert Prerequisite.met?(24396, %{health: 10_000, max_health: 10_000})
      refute Prerequisite.met?(24396, %{health: 2_999, max_health: 10_000})
      refute Prerequisite.met?(24396, %{health: 0, max_health: 10_000})
    end

    test "315 is under 50%, 623 at most 5%" do
      assert [{40, 5, 0, 50}] = conditions(315)
      assert Prerequisite.met?(315, %{health: 4_999, max_health: 10_000})
      refute Prerequisite.met?(315, %{health: 5_000, max_health: 10_000})
      assert [{40, 6, 0, 5}] = conditions(623)
      assert Prerequisite.met?(623, %{health: 500, max_health: 10_000})
      refute Prerequisite.met?(623, %{health: 501, max_health: 10_000})
    end

    test "934 (AND) is spell 5481 on the unit and at most 80%" do
      assert [{15, 1, 0, 5481}, {40, 6, 0, 80}] = conditions(934)
      assert Prerequisite.met?(934, %{health: 8_000, max_health: 10_000, auras: [5481]})
      refute Prerequisite.met?(934, %{health: 8_001, max_health: 10_000, auras: [5481]})
      refute Prerequisite.met?(934, %{health: 8_000, max_health: 10_000, auras: []})
    end

    test "a unit with no maximum has no percentage; one without health is unhandled" do
      refute Prerequisite.met?(24396, %{health: 0, max_health: 0})
      assert {:ok, 0, [{{40, 4, 0, 30}, :unhandled}]} = Prerequisite.trace(24396, %{level: 1})
    end
  end

  describe "143 Difficulty" do
    # Gromka's Firebolt 76199 and her totems' Flamethrower 76209 gate their damage rows on the target:
    # 14409 (normal) and 14893 (veteran).
    test "a unit without a difficulty (a player hit by a boss) is in the content of the other unit" do
      assert Prerequisite.met?(14409, %{guid: 1}, %{guid: 2, difficulty: 0})
      refute Prerequisite.met?(14893, %{guid: 1}, %{guid: 2, difficulty: 0})
      assert Prerequisite.met?(14893, %{guid: 1}, %{guid: 2, difficulty: 1})
      refute Prerequisite.met?(14409, %{guid: 1}, %{guid: 2, difficulty: 1})
    end

    test "its own difficulty first; with neither it is not met" do
      refute Prerequisite.met?(14409, %{guid: 1, difficulty: 1}, %{guid: 2, difficulty: 0})
      refute Prerequisite.met?(14409, %{guid: 1}, %{guid: 2})
    end
  end

  test "the types that stay unhandled say so instead of passing: 27, 69, 160, 293" do
    for type <- [27, 69, 160, 293], do: refute(type in Prerequisite.handled_types())
    for type <- [14, 22, 23, 26, 33, 34, 35, 36, 37, 40, 68, 102], do: assert(type in Prerequisite.handled_types())
  end
end
