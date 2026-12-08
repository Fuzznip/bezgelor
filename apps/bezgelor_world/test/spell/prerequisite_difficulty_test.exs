defmodule BezgelorWorld.Spell.PrerequisiteDifficultyTest do
  @moduledoc """
  Prerequisite type 143 (Difficulty: 0 normal, 1 veteran) on a row's target. Stormtalon's spell 39681 has two damage
  rows, 88261 for normal (target prerequisite 14409, difficulty = 0) and 186546 for veteran (14893, = 1). Before PR 864
  type 143 had no rule, so `Spell.Caster` did not check it (`target_apply?/3`: an unhandled condition never stops a hit)
  and both rows landed. With a rule, it is checked against the target: a player, who carries no encounter difficulty,
  met neither, so neither damage row landed on a player. The difficulty of the check is the encounter's: the target's
  when it has one, else that of the unit casting at it.
  """
  use ExUnit.Case, async: true

  alias BezgelorData.Store
  alias BezgelorWorld.Spell.Prerequisite

  @normal_row 88_261
  @veteran_row 186_546

  defp target_prerequisite(row_id) do
    row = Enum.find(Store.get_spell4_effects(39_681), &(&1.id == row_id))
    Map.fetch!(row, :prerequisiteIdTargetApply)
  end

  # What `Spell.Caster.target_apply?/3` asks.
  defp lands?(row_id, target, caster) do
    id = target_prerequisite(row_id)
    not Prerequisite.handled?(id) or Prerequisite.met?(id, target, caster)
  end

  @player %{guid: 1, position: {0.0, 0.0, 0.0}, rotation: {0.0, 0.0, 0.0}}

  test "the rows and their prerequisites are as the tables have them" do
    assert target_prerequisite(@normal_row) == 14_409
    assert target_prerequisite(@veteran_row) == 14_893
  end

  test "an encounter boss on normal hits a player with the normal row only" do
    boss = %{guid: 2, position: {0.0, 0.0, 5.0}, rotation: {0.0, 0.0, 0.0}, difficulty: 0}
    assert lands?(@normal_row, @player, boss), "the normal damage row does not land on a player"
    refute lands?(@veteran_row, @player, boss)
  end

  test "on veteran with the veteran row only" do
    boss = %{guid: 2, position: {0.0, 0.0, 5.0}, rotation: {0.0, 0.0, 0.0}, difficulty: 1}
    assert lands?(@veteran_row, @player, boss), "the veteran damage row does not land on a player"
    refute lands?(@normal_row, @player, boss)
  end

  # (Known limit: with no difficulty on either unit, a creature outside any encounter, the condition is unhandled and
  # neither row lands, where before PR 864 both did. Only boss spells carry these rows.)
  test "with no difficulty on either unit neither row lands" do
    creature = %{guid: 3, position: {0.0, 0.0, 5.0}, rotation: {0.0, 0.0, 0.0}}
    refute lands?(@normal_row, @player, creature)
    refute lands?(@veteran_row, @player, creature)
  end
end
