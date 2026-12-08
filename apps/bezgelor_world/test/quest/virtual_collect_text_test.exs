defmodule BezgelorWorld.Quest.VirtualCollectTextTest do
  @moduledoc """
  A VirtualCollect (32) objective with no TargetGroup and no unit the client ties to it
  (Creature2 `questAnimStateId`, `anim_stand_in?/2`) names where its virtual item comes from only
  in its text. "Tresayne's Late Arrival" (7759) asks to "Jump through $m(creature=58900) to charge
  the $(creature=58867)"; another asks to "Collect $vitem=1173 by killing $(creature=27743)".
  Nothing counted them, so such a step could not be done.
  """
  use ExUnit.Case, async: true

  alias BezgelorWorld.Quest.{Info, ObjectiveRules, Relations}

  defp objective(quest_id, objective_id) do
    {:ok, info} = Info.get(quest_id)
    Enum.find(info.objectives, &(&1.id == objective_id))
  end

  defp counts?(o, event = {_kind, creature_id}),
    do: ObjectiveRules.matches?(o, event, Relations.target_groups(creature_id))

  test "using a creature the text names counts (Tresayne's Late Arrival 7759)" do
    {:ok, row} = BezgelorData.Store.get_quest_objective(18_016)
    o = %{id: 18_016, type: row.type, data: row.data, target_group: 0}
    assert o.type == 32
    assert counts?(o, {:activate, 58_900})
    assert counts?(o, {:activate, 58_867})
    refute counts?(o, {:activate, 75_485})
  end

  test "an objective whose unit drops the item as loot is not counted by the text (So, Ye Wanna Be a Pirate)" do
    clothesline = objective(10_592, 21_460)
    assert ObjectiveRules.looted?(clothesline)
    refute counts?(clothesline, {:activate, 75_485})
  end

  test "killing the creature the text names counts (Collect $vitem=1173 by killing Leander Blackburn)" do
    {:ok, row} = BezgelorData.Store.get_quest_objective(18_496)
    o = %{id: 18_496, type: row.type, data: row.data, target_group: 0}
    assert counts?(o, {:kill, 27_743})
    refute counts?(o, {:kill, 27_737})
  end

  test "an objective with a TargetGroup still counts only its group" do
    # "Gather supplies from the Exile Supply Crates": TargetGroup 4372 = crate 12919.
    o = %{id: 0, type: 32, data: 1, target_group: 4372}
    assert counts?(o, {:activate, 12_919})
    refute counts?(o, {:activate, 75_485})
  end
end
