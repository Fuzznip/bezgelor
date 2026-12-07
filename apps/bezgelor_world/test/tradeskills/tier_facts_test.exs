defmodule BezgelorWorld.Tradeskills.TierFactsTest do
  @moduledoc """
  Production report 796: Tailor Wildspring in Thayd gave no materials. "Beginner Tailor Materials"
  (10296, no objectives, auto-complete, the materials are its reward) has prerequisite 8860: Tailor
  (tradeskill 21) at tier 1 or more (TradeskillTier 66, Prerequisite type 19). A quest accept reads
  the tiers from the player facts (`BezgelorWorld.Progress.PlayerCache`), which only a salvage
  filled: a player who learned Tailoring had no tiers there, the accept was refused and nothing came.
  The tiers now reach the facts when the tracker starts (world entry) and when a tradeskill is learned.
  """
  use BezgelorDb.DataCase

  alias BezgelorWorld.Progress
  alias BezgelorWorld.Progress.PlayerCache
  alias BezgelorWorld.Spell.{Prerequisite, Unit}
  alias BezgelorWorld.Tradeskills

  @tailor 21
  @cooking 2
  # Quest2 10296's prerequisiteId: Tailor at TradeskillTier 66 (tier 1) or above.
  @tailor_materials_prerequisite 8860

  setup do
    {_account, character} = account_with_character()
    character = %{id: character.id, name: character.name, level: 10}
    on_exit(fn -> Progress.stop(character.id) end)
    %{character: character}
  end

  defp tailor_tier(cid) do
    deadline = System.monotonic_time(:millisecond) + 2_000

    Stream.repeatedly(fn -> Map.get(PlayerCache.get(cid).tradeskills, @tailor) end)
    |> Enum.find(fn tier -> tier != nil or System.monotonic_time(:millisecond) > deadline end)
  end

  test "learning Tailoring meets Beginner Tailor Materials' prerequisite at once", %{character: c} do
    {:ok, _} = Progress.start_tracker(self(), c)
    refute Prerequisite.met?(@tailor_materials_prerequisite, Unit.player_facts(c))

    assert {:ok, _packets} = Tradeskills.learn(c, @tailor, 0)

    assert tailor_tier(c.id) == 1
    assert Prerequisite.met?(@tailor_materials_prerequisite, Unit.player_facts(c))
  end

  # The facts' tier of `tradeskill` once it is `expected` (the tracker handles the event on its own process).
  defp tier_becomes(cid, tradeskill, expected) do
    deadline = System.monotonic_time(:millisecond) + 2_000

    Stream.repeatedly(fn -> Map.get(PlayerCache.get(cid).tradeskills, tradeskill) end)
    |> Enum.find(fn tier -> tier == expected or System.monotonic_time(:millisecond) > deadline end)
  end

  test "the GM's /c tradeskill xp reaches the facts at once", %{character: c} do
    {:ok, _} = Progress.start_tracker(self(), c)
    assert {:ok, _packets} = Tradeskills.learn(c, @tailor, 0)
    assert tailor_tier(c.id) == 1

    # 270 XP is tier 2 (TradeskillTier requiredXp).
    assert :ok = Tradeskills.admin_set_xp(c.id, @tailor, 270)
    assert tier_becomes(c.id, @tailor, 2) == 2
  end

  test "the hobbies world entry grants after the tracker started reach the facts", %{character: c} do
    {:ok, _} = Progress.start_tracker(self(), c)
    # A call is handled after the tiers the start sent: a new character has none, cooking (2) included.
    {:ok, _} = Progress.state(c.id)
    refute Map.has_key?(PlayerCache.get(c.id).tradeskills, @cooking)

    Tradeskills.enter_world(c.id, 50)
    {:ok, _} = Progress.state(c.id)
    assert Map.has_key?(PlayerCache.get(c.id).tradeskills, @cooking)
  end

  test "a tailor entering the world meets it without learning anything again", %{character: c} do
    {:ok, _} = Progress.start_tracker(self(), c)
    assert {:ok, _packets} = Tradeskills.learn(c, @tailor, 0)
    assert tailor_tier(c.id) == 1
    Progress.stop(c.id)

    {:ok, _} = Progress.start_tracker(self(), c)
    assert tailor_tier(c.id) == 1
    assert Prerequisite.met?(@tailor_materials_prerequisite, Unit.player_facts(c))
  end
end
