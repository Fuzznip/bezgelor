defmodule BezgelorWorld.Spell.SupportEffectsRavelTest do
  use ExUnit.Case, async: true

  alias BezgelorWorld.Spell.SupportEffects

  @ravel_signal 0x51

  # A RavelSignal row (signal 10785, as in Spell4 44214's ServerSpellGo) applied to one target.
  defp apply_ravel(spell_id) do
    target = %{unit: %{guid: 1}, effects: []}
    effect = %{dataBits00: 1, dataBits01: 10_785}

    {[applied], [], []} =
      SupportEffects.apply(@ravel_signal, effect, 7, target, 0, %{id: spell_id}, %{guid: 2}, [], {[target], [], []})

    applied
  end

  test "the Celestion portal's cast (Spell4 44214) lists no RavelSignal in its ServerSpellGo" do
    assert apply_ravel(44_214).effects == []
  end

  test "any other spell's RavelSignal row is listed as before" do
    assert [%{entry: %{dataBits01: 10_785}}] = apply_ravel(12_345).effects
  end
end
