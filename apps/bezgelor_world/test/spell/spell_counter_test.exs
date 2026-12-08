defmodule BezgelorWorld.Spell.SpellCounterTest do
  @moduledoc """
  SpellCounter (Spell4Effects 2, 200 rows: "[Neutralizer] ... - Counterspell", "[Nuker] ...") did
  nothing, so a creature's counterspell let the player's cast go on. It now stops the target's cast,
  as an interrupting crowd control does (`{:interrupt_cast, guid}`, `Spell.AuraEffects`).
  """
  use ExUnit.Case, async: true

  alias BezgelorData.Store
  alias BezgelorWorld.Spell.{Caster, EffectCoverage}

  # [Neutralizer] Ravenok - Counterspell
  @counterspell 4836

  # A player of the Exiles (166) and a creature of a faction hostile to them (171).
  defp unit(guid, type, opts \\ []) do
    %{
      guid: guid,
      type: type,
      entity_type: if(type == :player, do: 20, else: 0),
      faction: Keyword.get(opts, :faction, if(type == :player, do: 166, else: 171)),
      level: 12,
      health: 1000,
      max_health: 1000,
      alive?: Keyword.get(opts, :alive?, true),
      position: {0.0, 0.0, 0.0},
      vitals: %{},
      auras: [],
      spells: %{}
    }
  end

  defp run(target, spell4_id \\ @counterspell, caster \\ unit(1, :creature)) do
    effect = spell4_id |> Store.get_spell4_effects() |> Enum.find(&(&1.effectType == 2))
    assert EffectCoverage.outcome(effect) == :handled
    t = %{flags: Map.get(effect, :targetFlags, 0), unit: target, effects: []}

    {_targets, actions, _proxies} =
      Caster.run_effect(
        effect,
        %{id: spell4_id, duration: 0},
        caster,
        {[t], [], []},
        %{effect_id: fn -> 1 end, random: fn low, _high -> low end},
        %{}
      )

    actions
  end

  test "a counterspell stops the cast of the unit it hits" do
    assert {:interrupt_cast, 2} in run(unit(2, :player))
  end

  test "a dead unit is not countered" do
    refute Enum.any?(run(unit(2, :player, alive?: false)), &match?({:interrupt_cast, _}, &1))
  end

  test "a unit of the caster's own side is not countered" do
    refute Enum.any?(run(unit(2, :creature)), &match?({:interrupt_cast, _}, &1))
  end

  # Dash Forward (25295) carries a SpellCounter aimed at the dasher (targetFlags 1), its only effect,
  # as Sprint (1316), the other dashes and 75132 "Cancel Cast" do: a dash stops the dasher's own cast
  # (owner's retest of 2026-12-08, case I6: a cast went on through a dash, which retail did not allow).
  test "a dash stops the dasher's own cast" do
    player = unit(2, :player)
    assert {:interrupt_cast, 2} in run(player, 25_295, player)
  end

  test "a dead dasher's cast is not countered" do
    player = unit(2, :player, alive?: false)
    refute Enum.any?(run(player, 25_295, player), &match?({:interrupt_cast, _}, &1))
  end
end
