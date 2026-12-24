defmodule BezgelorWorld.Spell.ForcedActionTest do
  use ExUnit.Case, async: true

  alias BezgelorWorld.Spell.ForcedAction

  @moduletag :no_client_data

  @lethal %{
    id: 146_910,
    effectType: 24,
    dataBits00: 1,
    dataBits01: 4_294_967_295,
    dataBits03: 1_065_353_216,
    dataBits04: 2,
    dataBits05: 333
  }

  test "Lethal exposes the matching spell group only while its stealth buff is live" do
    assert ForcedAction.rule(@lethal) == {:lethal_stealth_crit, 333}
    refute ForcedAction.rule(%{@lethal | dataBits05: 334})
    refute ForcedAction.rule(%{@lethal | id: 230_421})

    auras = %{1 => %{forced_action: ForcedAction.rule(@lethal), expires_at: 60}}
    assert ForcedAction.lethal_crit_group(auras, 59) == 333
    refute ForcedAction.lethal_crit_group(auras, 60)
    refute ForcedAction.lethal_crit_group(%{}, 59)
  end

  # Row 230421 (Spell4 88014), as the client's table has it: the columns it leaves out are 0.
  @rive %{
    id: 230_421,
    spellId: 88_014,
    effectType: 24,
    durationTime: 5_000,
    dataBits00: 1,
    dataBits01: 10,
    dataBits03: 1_065_353_216,
    dataBits05: 63_050
  }

  test "Rive's follow-up names the next cast of its Spell4Base, while it lasts" do
    assert ForcedAction.rule(@rive) == {:next_cast_crit, {0, 63_050}}

    # The same shape on another row, a deflect, another chance, a spell group: not this rule.
    refute ForcedAction.rule(%{@rive | id: 228_321})
    refute ForcedAction.rule(Map.put(@rive, :dataBits02, 1))
    refute ForcedAction.rule(%{@rive | dataBits03: 1_056_964_608})
    refute ForcedAction.rule(Map.put(@rive, :dataBits04, 2))

    auras = %{
      1 => %{spell4_id: 88_014, forced_action: ForcedAction.rule(@rive), expires_at: 60},
      2 => %{spell4_id: 60_724, forced_action: ForcedAction.rule(@lethal), expires_at: 60},
      3 => %{spell4_id: 1, expires_at: 60}
    }

    assert ForcedAction.next_crits(auras, 59) == [{88_014, {0, 63_050}}]
    assert ForcedAction.next_crits(auras, 60) == []
  end
end
