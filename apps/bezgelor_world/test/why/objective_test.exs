defmodule BezgelorWorld.Why.ObjectiveTest do
  @moduledoc """
  `/c why quest` (`BezgelorWorld.Why.Objective`): for each step of a quest, what it counts, what
  it still waits for, the units involved and where they are (near, hidden by the quest state,
  elsewhere in the area, defeated for now, in another world, nowhere), what blocks it, the known
  issues of the quest, and the tester details kept out of the player's words
  (docs/design/player-commands.md).
  """
  use ExUnit.Case, async: true

  import Bitwise
  import BezgelorWorld.WhyFixtures

  alias BezgelorWorld.Quest.{Info, QuestLog}
  alias BezgelorWorld.Why.Objective

  @kill_creature 2
  @sequential 0x02
  @hidden 0x08

  # A quest whose first step is "kill N of a creature" (N > 1), visible, not sequential.
  defp kill_quest do
    find_quest(fn _q, info ->
      case info.objectives do
        [%{type: @kill_creature, count: n, data: data, flags: flags} | _] ->
          n > 1 and data > 0 and (flags &&& (@sequential ||| @hidden)) == 0

        _ ->
          false
      end
    end)
  end

  # A quest whose second step follows the first (sequential), both visible.
  defp sequential_quest do
    find_quest(fn _q, info ->
      case info.objectives do
        [%{flags: f0} = first, %{flags: f1} | _] ->
          (f1 &&& @sequential) != 0 and (f0 &&& @hidden) == 0 and (f1 &&& @hidden) == 0 and
            not Info.optional?(first)

        _ ->
          false
      end
    end)
  end

  defp in_progress(id, progress \\ 0), do: log([{id, 1, progress}])

  # The objective's creature is `creature`; it spawns in `worlds`.
  defp opts(creature, worlds, extra \\ []) do
    [
      creatures: fn _objective -> [creature] end,
      spawn_worlds: fn _ids -> if(worlds == [], do: %{}, else: %{creature => worlds}) end
    ] ++ extra
  end

  defp first_step(result), do: hd(result.objectives)

  test "a step that is a holdout says that its waves count" do
    for holdout <- BezgelorData.QuestHoldouts.all() do
      {:ok, info} = Info.get(holdout.quest_id)
      step = Enum.find_index(info.objectives, &(&1.id == holdout.objective_id))

      {:ok, result} =
        Objective.explain(holdout.quest_id, step, snap(%{log: in_progress(holdout.quest_id)}))

      assert result.answer == :nothing_wrong, holdout.name
      assert inspect(first_step(result)) =~ "defeat the waves of attackers", holdout.name

      # (standing at the memorial starts nothing: the text names who does)
      counts = inspect(first_step(result), printable_limit: :infinity)
      assert counts =~ "Using Chronicler Holt starts them" == (holdout.quest_id == 4023), holdout.name

      # (the map marks the entrance of the Exo-Lab, 160 m above the consoles)
      place =
        case holdout.objective_id do
          6751 -> "at Exo-Lab Door Control Console 1."
          6852 -> "at Exo-Lab Door Control Console 2."
          _ -> "at the place marked on your map."
        end

      assert counts =~ place, holdout.name
    end
  end

  describe "a step in progress" do
    test "says what it counts, how many are left and that the creatures are near you" do
      {id, _title, info} = kill_quest()
      [o | _] = info.objectives
      creature = o.data
      # One kill: a dynamic step keeps its progress in per mille (QuestLog).
      one = if Info.dynamic?(o), do: div(1000, o.count), else: 1

      snap =
        snap(%{
          log: in_progress(id, one),
          nearby: [%{guid: 900, creature_id: creature, name: "Some Beast", distance: 31.6}],
          counts: %{creature => %{alive: 3, dead: 1, nearest: 31.6}}
        })

      {:ok, result} = Objective.explain(id, 0, snap, opts(creature, [426]))
      step = first_step(result)

      assert result.state == "in_progress"
      assert step.counts =~ "It counts when you defeat"
      expected =
        if Info.dynamic?(o) do
          # A dynamic step reads as a percentage (kills are weighted by rank).
          done = div(one, 10)
          "Still to do: #{100 - done}% more (#{done}% so far; tougher enemies count for more)."
        else
          "Still to do: #{o.count - 1} more (1 of #{o.count} so far)."
        end

      assert hd(step.waiting) == expected
      assert [%{status: "near", distance: 31.6, text: near}] = step.units
      assert near =~ "near you (the closest is 32 m away)"
      refute step.blocked
      assert result.answer == :nothing_wrong

      lines = Objective.lines(result)
      assert hd(lines) =~ "About step 1 of"
      assert Enum.any?(lines, &(&1 =~ "/c bug"))

      refute Enum.any?(lines, &(&1 =~ "objective #{o.id}")),
             "internals stay out of the player's words"
    end

    test "Vital Harvest explains how to feed the farmers after collecting the berries" do
      {:ok, result} = Objective.explain(6215, 1, snap(%{log: in_progress(6215, 1), world_id: 22}))
      [step] = Objective.data(result).objectives

      assert step.counts =~ "Bingberry Toss"
      assert step.counts =~ "quest tracker"
      assert step.counts =~ "target an unfed Famished Farmer within 5 m"
      assert Enum.any?(Objective.lines(result), &(&1 =~ step.counts))
    end

    test "the units' places: elsewhere in the area, defeated for now, another world, nowhere" do
      {id, _title, info} = kill_quest()
      creature = hd(info.objectives).data
      base = %{log: in_progress(id)}

      here = snap(Map.put(base, :counts, %{creature => %{alive: 2, dead: 0, nearest: 140.2}}))
      {:ok, r} = Objective.explain(id, 0, here, opts(creature, [426]))
      assert [%{status: "here", text: text}] = first_step(r).units
      assert text =~ "2 in this area, not near you (the closest is 140 m away)"

      dead = snap(Map.put(base, :counts, %{creature => %{alive: 0, dead: 4, nearest: nil}}))
      {:ok, r} = Objective.explain(id, 0, dead, opts(creature, [426]))
      assert [%{status: "dead", text: text}] = first_step(r).units
      assert text =~ "all defeated for now"

      away = snap(base)
      {:ok, r} = Objective.explain(id, 0, away, opts(creature, [870]))
      assert [%{status: "elsewhere", text: text}] = first_step(r).units
      assert text =~ "not in this world; found in"
      refute first_step(r).blocked

      {:ok, r} = Objective.explain(id, 0, away, opts(creature, []))
      assert [%{status: "no_spawn"}] = first_step(r).units
      assert first_step(r).blocked
      assert Enum.any?(first_step(r).waiting, &(&1 =~ "cannot be done yet"))
      assert r.answer == :blocked
    end

    test "a creature the player's quest state hides is named as hidden" do
      {id, _title, info} = kill_quest()
      creature = hd(info.objectives).data

      snap =
        snap(%{
          log: in_progress(id),
          nearby: [%{guid: 901, creature_id: creature, name: "Some Beast", distance: 12.0}],
          hidden: MapSet.new([901])
        })

      {:ok, r} = Objective.explain(id, 0, snap, opts(creature, [426]))
      assert [%{status: "hidden", text: text}] = first_step(r).units
      assert text =~ "hidden"
      assert first_step(r).blocked
    end

    test "a step that follows another says which one it waits for" do
      {id, _title, _info} = sequential_quest()
      {:ok, r} = Objective.explain(id, 1, snap(%{log: in_progress(id)}), opts(1, []))
      step = first_step(r)
      assert step.index == 1
      assert [wait] = step.waiting
      assert wait =~ "It starts after step 1"
      refute step.blocked
    end

    test "every visible step when no step is named; a step the quest does not have is an error" do
      {id, _title, info} = kill_quest()
      {:ok, r} = Objective.explain(id, nil, snap(%{log: in_progress(id)}), opts(1, []))
      visible = Enum.count(info.objectives, &(not Info.hidden?(&1)))
      assert length(r.objectives) == visible
      assert hd(Objective.lines(r)) =~ "About "

      assert {:error, :no_step} = Objective.explain(id, 9, snap(), opts(1, []))
      assert :error = Objective.explain(999_999_999, nil, snap(), opts(1, []))
    end

    test "an equip step says which item to equip (Celestion Mining Expedition 9031, \"Equip the $(item=12631)\")" do
      {:ok, r} = Objective.explain(9031, 1, snap(%{log: in_progress(9031)}), opts(1, []))
      step = first_step(r)
      assert step.counts =~ "It counts when you equip"
      refute step.unknown
    end
  end

  describe "the quest around the steps" do
    test "a quest you do not have says whether you can take it, and lists no steps" do
      {id, _title, _info} = open_quest()
      {:ok, r} = Objective.explain(id, nil, snap(), opts(1, []))
      assert r.state == "not_taken"
      assert r.objectives == []
      assert hd(r.quest_lines) =~ "You do not have"
    end

    test "a level-gated quest you do not have says what stops you" do
      {id, _title, info} = level_gated_quest()
      {:ok, r} = Objective.explain(id, nil, snap(), opts(1, []))
      assert r.answer == :blocked
      assert Enum.any?(r.quest_lines, &(&1 =~ "needs level #{Info.field(info, :preq_level)}"))
    end

    test "a finished quest says where to hand it in, and every step is done" do
      {id, _title, _info} = kill_quest()
      {:ok, r} = Objective.explain(id, nil, snap(%{log: log([{id, 2, 0}])}), opts(1, []))
      assert r.state == "ready"
      assert hd(r.quest_lines) =~ "Every step of"
      assert Enum.all?(r.objectives, & &1.done)
    end

    test "a quest handed in says so" do
      {id, _title, _info} = kill_quest()
      {:ok, r} = Objective.explain(id, nil, snap(%{log: log([{id, 3, 0}])}), opts(1, []))
      assert r.state == "done"
    end
  end

  describe "known issues and details" do
    test "a known issue of the whole quest shows on every step; one of a step only on that step" do
      {id, _title, _info} = sequential_quest()

      whole = %{
        bead_id: "bz-1",
        quest_id: id,
        objectives: [],
        summary: "The quest may not start.",
        workaround: nil,
        gm_workaround: nil
      }

      step2 = %{
        bead_id: "bz-2",
        quest_id: id,
        objectives: [1],
        summary: "Step two may not count.",
        workaround: "Skip it: hand the quest in.",
        gm_workaround: nil
      }

      other = %{whole | bead_id: "bz-3", quest_id: id + 1}
      known = [whole, step2, other]

      {:ok, r0} =
        Objective.explain(id, 0, snap(%{log: in_progress(id)}), opts(1, [], known: known))

      assert Enum.map(r0.known, & &1.bead_id) == ["bz-1"]

      {:ok, r1} =
        Objective.explain(id, 1, snap(%{log: in_progress(id)}), opts(1, [], known: known))

      assert Enum.map(r1.known, & &1.bead_id) == ["bz-1", "bz-2"]
      assert r1.answer == :blocked

      lines = Objective.lines(r1)

      assert Enum.any?(
               lines,
               &(&1 =~ "Known issue in" and &1 =~ "(step 2): Step two may not count.")
             )

      assert Enum.any?(lines, &(&1 =~ "What you can do: Skip it: hand the quest in."))

      data = Objective.data(r1)
      refute Enum.any?(data.known, &Map.has_key?(&1, :bead_id)), "the bead id stays on the server"
    end

    test "details only for testers: in lines with details?, in data only when asked" do
      {id, _title, info} = kill_quest()
      o = hd(info.objectives)
      {:ok, r} = Objective.explain(id, 0, snap(%{log: in_progress(id)}), opts(o.data, [426]))

      refute Enum.any?(Objective.lines(r, false), &(&1 =~ "objective #{o.id}"))
      assert Enum.any?(Objective.lines(r, true), &(&1 =~ "objective #{o.id}, type #{o.type}"))

      assert Objective.data(r, false).details == nil
      refute Map.has_key?(hd(Objective.data(r, false).objectives), :details)
      assert [_ | _] = Objective.data(r, true).details
      assert [_ | _] = hd(Objective.data(r, true).objectives).details
      assert Jason.encode!(Objective.data(r, true))
    end
  end

  describe "creature_ids/3" do
    test "the creatures of one step, or of every step" do
      {id, _title, info} = kill_quest()
      fun = fn o -> [o.id] end
      assert Objective.creature_ids(id, 0, creatures: fun) == [hd(info.objectives).id]

      assert Objective.creature_ids(id, nil, creatures: fun) ==
               Enum.uniq(Enum.map(info.objectives, & &1.id))

      assert Objective.creature_ids(999_999_999, nil, creatures: fun) == []
    end
  end

  test "QuestLog's view of the fixture agrees: the step is active" do
    {id, _title, _info} = kill_quest()
    assert QuestLog.objective_active?(in_progress(id), id, 0)
  end
end
