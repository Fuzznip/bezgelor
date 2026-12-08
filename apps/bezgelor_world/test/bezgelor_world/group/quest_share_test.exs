defmodule BezgelorWorld.Group.QuestShareTest do
  @moduledoc """
  `QuestShare.answer/5` on the zone state's standing offers. The real client answers a
  ServerQuestShared with ClientQuestShareResult QuestId 0 (captured 2026-12-06), so quest 0
  answers the recipient's latest offer; an answer naming a quest still answers that one.
  """
  use ExUnit.Case, async: true

  alias BezgelorWorld.Group.QuestShare

  @recipient 101
  @sharer 202
  @now 1_000_000

  # Two standing offers: quest 4847 offered first, quest 3480 later (it expires last).
  defp state(offers \\ %{4847 => {@sharer, @now + 60_000}, 3480 => {@sharer, @now + 120_000}}),
    do: %{quest_shares: %{@recipient => offers}}

  test "quest 0 accepts the latest offer and leaves the other standing" do
    assert {:accept, 3480, state} = QuestShare.answer(state(), @recipient, 0, true, @now)
    assert state.quest_shares == %{@recipient => %{4847 => {@sharer, @now + 60_000}}}
  end

  test "quest 0 declined removes only the latest offer" do
    assert {:ignore, state} = QuestShare.answer(state(), @recipient, 0, false, @now)
    assert state.quest_shares == %{@recipient => %{4847 => {@sharer, @now + 60_000}}}
  end

  test "the last offer answered clears the recipient's entry" do
    one = state(%{4847 => {@sharer, @now + 60_000}})
    assert {:accept, 4847, state} = QuestShare.answer(one, @recipient, 0, true, @now)
    assert state.quest_shares == %{}
  end

  test "an answer naming a quest answers that offer" do
    assert {:accept, 4847, state} = QuestShare.answer(state(), @recipient, 4847, true, @now)
    assert Map.keys(state.quest_shares[@recipient]) == [3480]
  end

  test "an expired offer accepted with quest 0 is dropped, not accepted" do
    old = state(%{4847 => {@sharer, @now - 1}})
    assert {:ignore, state} = QuestShare.answer(old, @recipient, 0, true, @now)
    assert state.quest_shares == %{}
  end

  test "quest 0 with no offer standing is ignored" do
    assert {:ignore, state} = QuestShare.answer(%{}, @recipient, 0, true, @now)
    assert state == %{}
  end
end
