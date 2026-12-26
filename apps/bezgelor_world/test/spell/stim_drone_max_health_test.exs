defmodule BezgelorWorld.Spell.StimDroneMaxHealthTest do
  @moduledoc """
  Stim Drone (GitHub #2911): "Restore $(eff=86849.input0pct) health and grant a Boost to yourself. Boost: Increases your
  Maximum Health by $(eff=86849.input0pct)" (text 324048; 511251 to 511258 for the higher tiers). The Boost's row has the
  parameters of the heal's row beside it: a share of Assault Power and of Support Power, and 16.59 a level. Its
  dataBits02 is 1.0, no change.
  """
  use BezgelorDb.DataCase

  import BezgelorWorld.{CombatCase, DefensiveEffectsCase}

  alias BezgelorData.Store
  alias BezgelorWorld.Spell.PropertyModifiers
  alias BezgelorWorld.Zone.Instance

  @max_health 7
  @assault_rating 35
  @support_rating 36

  # {tier, spell, its Boost, the Boost's row, the share of each power}
  @tiers [
    {0, 39_565, 39_566, 86_849, 0.19},
    {1, 59_602, 59_610, 142_959, 0.22},
    {2, 59_603, 59_611, 142_961, 0.25},
    {3, 59_604, 59_612, 142_963, 0.28},
    {4, 59_605, 59_613, 142_965, 0.31},
    {5, 59_606, 59_614, 142_967, 0.34},
    {6, 59_607, 59_615, 142_969, 0.37},
    {7, 59_608, 59_616, 142_971, 0.40},
    {8, 59_609, 59_617, 142_973, 0.43}
  ]

  for {tier, spell, boost, row, share} <- @tiers do
    test "Tier #{tier} raises the Stalker's maximum health for its 10 s and heals into it" do
      {spell, boost, row} = {unquote(spell), unquote(boost), unquote(row)}
      {zone, _world} = start_zone()

      stalker =
        enter_player(zone, 6_200_000 + System.unique_integer([:positive]), class: 5, level: 50)

      set_ratings(zone, stalker, 4_000.0, 2_000.0)
      before = player(zone, stalker).max_health
      assert player(zone, stalker).health == before

      cast(zone, stalker, {:spell4, spell})

      assert eventually(fn -> Enum.any?(auras(zone, stalker), &(&1.effect_id == row)) end)
      assert [%{duration: 10_000}] = Enum.filter(auras(zone, stalker), &(&1.effect_id == row))

      # Assault Rating 4,000 is 1,000 power and Support Rating 2,000 is 500; 50 levels of 16.59 are 829.5.
      gain = unquote(share) * 1_500 + 829.5
      assert_in_delta player(zone, stalker).max_health - before, gain, 1.0

      # The heal lands 10 ms after the Boost, so a Stalker at full health gains health from it.
      assert eventually(fn -> player(zone, stalker).health > before end)

      expire_spell_auras(zone, stalker, boost)
      assert player(zone, stalker).max_health == before
      assert player(zone, stalker).health == before
    end
  end

  test "each part of the amount counts: Assault Power, Support Power and level" do
    for {_tier, _spell, _boost, row, share} <- @tiers do
      assert_in_delta gain(row, 0.0, 0.0, 50), 829.5, 0.001
      assert_in_delta gain(row, 4_000.0, 0.0, 50), 829.5 + share * 1_000, 0.001
      assert_in_delta gain(row, 0.0, 4_000.0, 50), 829.5 + share * 1_000, 0.001
      assert_in_delta gain(row, 0.0, 0.0, 20), 331.8, 0.001
    end
  end

  test "rows that are not the Boost keep their amounts" do
    # Healing Salve Tier 8 counts Support Power alone.
    assert gain(129_904, 4_000.0, 0.0, 50) == 0.0
    assert gain(129_904, 4_000.0, 2_000.0, 50) == 500.0

    # Red Alert, a maximum health row with a Support Power parameter that is not checked against its tooltip.
    assert gain(86_047, 4_000.0, 2_000.0, 50) == 0.0

    # The same columns in a row of another id.
    {:ok, row} = Store.get(:spell4_effects, 86_849)
    assert gain(%{row | id: 1}, 4_000.0, 2_000.0, 50) == 0.0

    # Tier 8's Armor row beside the Boost stays a percentage (12%).
    assert_in_delta gain(142_978, 4_000.0, 2_000.0, 50), 1_200.0, 0.01
  end

  # What the modifier of a row adds to a property of 10,000.
  defp gain(id, assault, support, level) when is_integer(id) do
    {:ok, row} = Store.get(:spell4_effects, id)
    gain(row, assault, support, level)
  end

  defp gain(row, assault, support, level) do
    caster = %{
      level: level,
      properties: %{@assault_rating => assault, @support_rating => support}
    }

    modifier = PropertyModifiers.from_effect(row, caster)
    property = modifier.property

    PropertyModifiers.apply(%{property => 10_000.0}, [%{modifier: modifier}], level)[property] -
      10_000.0
  end

  # The unit's ratings, and full health at the maximum its properties give it.
  defp set_ratings({world, instance}, guid, assault, support) do
    :sys.replace_state(Instance.via_tuple(world, instance), fn state ->
      state = put_in(state.player_info[guid].properties[@assault_rating], assault)
      state = put_in(state.player_info[guid].properties[@support_rating], support)
      health = trunc(state.player_info[guid].properties[@max_health])
      update_in(state.entities[guid], &%{&1 | health: health, max_health: health})
    end)
  end

  defp auras(zone, guid), do: Map.values(zone_state(zone).player_info[guid][:auras] || %{})
end
