defmodule BezgelorWorld.Quest.SoldierActivateChecklistTest do
  @moduledoc """
  Objective types 27 and 28 name a PathSoldierActivate row; the client keeps them as a checklist
  (a bitmask, one bit per unit's QuestChecklistIdx) when the row's soldierActivateModeEnum is 1 or
  2 (WildStar64.exe FUN_1405517a0 reads the row through FUN_140223380).

  "Kidnappings" (4520, Tremor Ridge, Exile L7) objective 6181: open 6 cages (Creature2 13677,
  PathSoldierActivate 217, mode 1; the 14 cages are captured with indices 0 to 13). The server sent
  the count, so 6 cages read 0b110, two bits of six: 33 % (player reports 977, 1222, 1251, 1252).
  """
  use ExUnit.Case, async: true

  import Bitwise

  alias BezgelorProtocol.Packets.World.ServerQuestObjectiveUpdate
  alias BezgelorWorld.Quest.{Info, QuestLog}

  @quest 4520
  @objective 6181
  @cage 13_677

  defp cages_objective do
    {:ok, info} = Info.get(@quest)
    index = Enum.find_index(info.objectives, &(&1.id == @objective))
    {info, index, Enum.at(info.objectives, index)}
  end

  defp open(log, n, bit) do
    match? = fn quest_id, o -> quest_id == @quest and o.id == @objective end

    {:ok, log, events} =
      QuestLog.objective_update_by_unit(log, match?, 1, {{@cage, n}, 300_000}, bit)

    {log, for({:send, %ServerQuestObjectiveUpdate{completed: c}} <- events, do: c)}
  end

  test "6181 is a checklist (row 217, mode 1); a type 28 objective with no such row is not" do
    {_info, _index, objective} = cages_objective()
    assert %{type: 28, data: 217, count: 6} = objective
    assert Info.checklist?(objective)

    # 14973: type 28, data 159, no PathSoldierActivate row.
    refute Info.checklist?(%{type: 28, data: 159, count: 6})
    refute Info.checklist?(%{type: 28, data: 0, count: 1})
  end

  test "six cages opened read six bits: the bar reaches 100 %" do
    {info, index, _objective} = cages_objective()

    # The steps before the cages done, the cages and the last step not started.
    objectives =
      info.objectives
      |> Enum.with_index()
      |> Enum.map(fn {o, i} -> if i < index, do: Info.max_progress(o), else: 0 end)

    log = QuestLog.new([%{id: @quest, state: 1, flags: 2, objectives: objectives, reset: nil}])

    {log, sent} =
      Enum.reduce(0..5, {log, []}, fn n, {log, _} -> open(log, n, n * 2) end)

    assert Enum.at(log.quests[@quest].objectives, index) == 6
    [mask] = sent
    assert mask == 0b0101_0101_0101
    assert Enum.sum(for b <- 0..31, (mask >>> b &&& 1) == 1, do: 1) == 6
  end

  test "a log saved before the change shows its count as that many bits" do
    {_info, index, objective} = cages_objective()
    quest = %{id: @quest, objectives: List.replace_at([0, 0, 0, 0], index, 6)}
    mask = QuestLog.wire_progress(quest, objective, index)
    assert Enum.sum(for b <- 0..31, (mask >>> b &&& 1) == 1, do: 1) == 6
  end
end
