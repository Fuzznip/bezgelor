defmodule BezgelorWorld.Spell.DamageCalculatorTest do
  use ExUnit.Case, async: true

  alias BezgelorWorld.Spell.DamageCalculator

  # Kick's damage effect (Spell4Effects 140383): multiplier 1.0 (dataBits00 =
  # 1.0f), AssaultPower x 0.0656 + SupportPower x 0.0656 + PerLevel x 4.16.
  @kick_damage %{
    id: 140_383,
    spellId: 58591,
    targetFlags: 4,
    effectType: 8,
    damageType: 1,
    dataBits00: 1_065_353_216,
    parameterType00: 12,
    parameterType01: 13,
    parameterType02: 10,
    parameterValue00: 0.0656,
    parameterValue01: 0.0656,
    parameterValue02: 4.16
  }

  @player %{level: 3, health: 300, max_health: 300, properties: %{}}
  @mob %{level: 3, health: 250, max_health: 250, shield: 0, max_shield: 0, properties: %{}}

  # Variance roll 100% and every chance roll fails.
  defp fixed(variance \\ 100, chance_roll \\ 9_999) do
    fn
      95, 103 -> variance
      1, 10_000 -> chance_roll
    end
  end

  test "base damage follows the effect's parameters" do
    # round(0 AP + 0 SP) + (0 + 3 x 4.16) x 1.0 = 12.48 -> 12
    assert DamageCalculator.base_damage(@player, @mob, @kick_damage) == 12

    strong = %{@player | properties: %{35 => 1_000.0}}
    # The client rounds the stat part half away from zero (EffectValue,
    # 0x140566d40): round(1000 x 0.25 x 0.0656 = 16.4) = 16; 16 + 12.48 = 28.48 -> 28
    assert DamageCalculator.base_damage(strong, @mob, @kick_damage) == 28
  end

  # Kick (58591) is a spell of school 1 (Spell4Base.school): the attacker's
  # DamageDealtMultiplierMelee (UnitProperty2 138) scales what it deals.
  test "the multiplier of the spell's school scales the damage dealt, not the effect value" do
    strong = %{@player | properties: %{35 => 4_000.0}}
    raging = %{strong | properties: Map.put(strong.properties, 138, 1.25)}

    assert DamageCalculator.school_multiplier(strong, @kick_damage) == 1.0
    assert DamageCalculator.school_multiplier(raging, @kick_damage) == 1.25
    # Ranged (139) and Spell (140) are other schools'; an effect of no known spell has none.
    assert DamageCalculator.school_multiplier(%{strong | properties: %{139 => 2.0, 140 => 2.0}}, @kick_damage) == 1.0
    assert DamageCalculator.school_multiplier(raging, Map.delete(@kick_damage, :spellId)) == 1.0

    assert DamageCalculator.base_damage(raging, @mob, @kick_damage) ==
             DamageCalculator.base_damage(strong, @mob, @kick_damage)

    {:hit, plain} = DamageCalculator.calculate(strong, @mob, @kick_damage, random: fixed())
    {:hit, more} = DamageCalculator.calculate(raging, @mob, @kick_damage, random: fixed())
    assert_in_delta more.raw_damage / plain.raw_damage, 1.25, 0.02
  end

  test "a plain hit" do
    assert {:hit, d} = DamageCalculator.calculate(@player, @mob, @kick_damage, random: fixed())

    assert d == %{
             damage_type: 1,
             combat_result: 2,
             raw_damage: 12,
             raw_scaled_damage: 12,
             adjusted_damage: 12,
             shield_absorb_amount: 0,
             absorbed_amount: 0,
             glance_amount: 0,
             target_vulnerable: false
           }
  end

  test "variance scales the damage between 95% and 102%" do
    attacker = %{@player | properties: %{35 => 10_000.0}}
    base = DamageCalculator.base_damage(attacker, @mob, @kick_damage)

    {:hit, low} = DamageCalculator.calculate(attacker, @mob, @kick_damage, random: fixed(95))
    {:hit, high} = DamageCalculator.calculate(attacker, @mob, @kick_damage, random: fixed(102))

    assert low.adjusted_damage == trunc(base * 0.95)
    assert high.adjusted_damage == trunc(base * 1.02)
  end

  test "armor mitigates (50 / level x 0.008 x armor / 100, capped at 75%)" do
    armored = %{@mob | properties: %{42 => 300.0}}
    attacker = %{@player | properties: %{35 => 10_000.0}}
    base = DamageCalculator.base_damage(attacker, armored, @kick_damage)

    {:hit, d} = DamageCalculator.calculate(attacker, armored, @kick_damage, random: fixed())
    # 50 / 3 x 0.008 x 300 / 100 = 0.4
    assert d.adjusted_damage == round(base * 0.6)

    tank = %{@mob | properties: %{42 => 100_000.0}}
    {:hit, d} = DamageCalculator.calculate(attacker, tank, @kick_damage, random: fixed())
    assert d.adjusted_damage == round(base * 0.25)
  end

  test "deflect" do
    dodgy = %{@mob | properties: %{101 => 0.5}}

    assert :deflect ==
             DamageCalculator.calculate(@player, dodgy, @kick_damage, random: fixed(100, 1))
  end

  test "crit uses the 150% severity multiplier" do
    critter = %{@player | properties: %{102 => 0.5, 35 => 10_000.0}}
    base = DamageCalculator.base_damage(critter, @mob, @kick_damage)

    assert {:hit, %{combat_result: 1, adjusted_damage: dmg}} =
             DamageCalculator.calculate(critter, @mob, @kick_damage, random: fixed(100, 1))

    assert dmg == round(base * 1.5)
  end

  test "shields absorb up to ShieldMitigationMax of the damage" do
    shielded = %{@mob | shield: 5, properties: %{175 => 0.5}}

    {:hit, d} = DamageCalculator.calculate(@player, shielded, @kick_damage, random: fixed())
    assert d.shield_absorb_amount == 5
    assert d.adjusted_damage == 7
  end

  test "effects without a damage multiplier deal only their stat damage" do
    effect = %{effectType: 4, damageType: 1}
    assert DamageCalculator.base_damage(@player, @mob, effect) == 0
  end

  # -- the client's rating routine (0x140453b60) ------------------------------------

  describe "rating values (the client's formula)" do
    test "crit: 0.0025 x 50 / level percent per point, linear to the 30% soft cap" do
      # Level 50: 1500 rating is 3.75 percentage points (NexusForever: 375%).
      assert_in_delta DamageCalculator.rating_value(1231, 50, 1_500, 0.0), 0.0375, 1.0e-9
      # The soft cap is reached at 12000 rating (30%).
      assert_in_delta DamageCalculator.rating_value(1231, 50, 12_000, 0.0), 0.30, 1.0e-9
      # Lower levels get more per point.
      assert_in_delta DamageCalculator.rating_value(1231, 10, 100, 0.05), 0.05 + 0.0125, 1.0e-9
    end

    test "above the soft cap returns diminish and level off" do
      at_cap = DamageCalculator.rating_value(1231, 50, 12_000, 0.0)
      above = DamageCalculator.rating_value(1231, 50, 20_000, 0.0)
      far = DamageCalculator.rating_value(1231, 50, 1_000_000, 0.0)
      assert above > at_cap
      # Linear would be 50%; the curve gives less.
      assert above < 0.50
      # It levels off at 30 + k x pi x 7000 / 2 percent = 57.49%.
      assert_in_delta far, (30 + 0.0025 * :math.pi() * 7000 / 2) / 100, 0.005
    end

    test "armor is on the curve from the first point (soft cap 0), capped at 75%" do
      # The values the client's character sheet shows at level 50.
      assert_in_delta DamageCalculator.rating_value(1234, 50, 1_500, 0.0), 0.116, 0.001
      assert_in_delta DamageCalculator.rating_value(1234, 50, 6_000, 0.0), 0.364, 0.001
      assert_in_delta DamageCalculator.rating_value(1234, 50, 12_000, 0.0), 0.535, 0.001
      assert DamageCalculator.rating_value(1234, 1, 1_000_000, 0.0) == 0.75
    end

    test "a value never goes below 0 or above its hard cap" do
      assert DamageCalculator.rating_value(1235, 10, -50_000, 0.0) == 0.0
      assert DamageCalculator.rating_value(1235, 1, 50_000_000, 0.9) == 1.0
    end
  end

  describe "strikethrough, armor pierce, crit deflect and mitigation, vulnerability" do
    defp only_rolls(chance_roll), do: fn
      95, 103 -> 100
      1, 10_000 -> chance_roll
    end

    test "strikethrough takes from the victim's deflect" do
      dodgy = %{@mob | properties: %{101 => 0.10}}
      # Roll 900 of 10000: under 10% deflect, deflected.
      assert :deflect == DamageCalculator.calculate(@player, dodgy, @kick_damage, random: only_rolls(900))
      # 6% strikethrough leaves 4%: the same roll hits.
      striker = %{@player | properties: %{104 => 0.06}}
      assert {:hit, _} = DamageCalculator.calculate(striker, dodgy, @kick_damage, random: only_rolls(900))
    end

    test "strikethrough beyond the victim's deflect pierces armor" do
      armored = %{@mob | properties: %{42 => 300.0, 101 => 0.0}}
      attacker = %{@player | properties: %{35 => 10_000.0, 102 => 0.0}}
      {:hit, plain} = DamageCalculator.calculate(attacker, armored, @kick_damage, random: only_rolls(9_999))

      piercer = put_in(attacker.properties[104], 0.5)
      {:hit, pierced} = DamageCalculator.calculate(piercer, armored, @kick_damage, random: only_rolls(9_999))

      base = DamageCalculator.base_damage(attacker, armored, @kick_damage)
      mitigation = DamageCalculator.mitigation(armored, 1)
      assert plain.adjusted_damage == round(base * (1 - mitigation))
      assert pierced.adjusted_damage == round(base * (1 - mitigation * 0.5))
    end

    test "critical mitigation shrinks the crit bonus; crit deflect takes from crit chance" do
      critter = %{@player | properties: %{102 => 0.5, 35 => 10_000.0}}
      base = DamageCalculator.base_damage(critter, @mob, @kick_damage)
      tough = %{@mob | properties: %{157 => 0.5}}

      {:hit, d} = DamageCalculator.calculate(critter, tough, @kick_damage, random: only_rolls(1))
      assert d.combat_result == 1
      assert d.adjusted_damage == round(base * 1.25)

      # 50% crit chance less 50% crit deflect: never crits.
      deflector = %{@mob | properties: %{105 => 0.5}}
      {:hit, d} = DamageCalculator.calculate(critter, deflector, @kick_damage, random: only_rolls(1))
      assert d.combat_result == 2
    end

    test "a vulnerable victim (Moment of Opportunity) takes 50% more, and the log says so" do
      attacker = %{@player | properties: %{35 => 10_000.0, 102 => 0.0}}
      {:hit, plain} = DamageCalculator.calculate(attacker, @mob, @kick_damage, random: only_rolls(9_999))
      vulnerable = Map.put(@mob, :cc_states, [9])
      {:hit, d} = DamageCalculator.calculate(attacker, vulnerable, @kick_damage, random: only_rolls(9_999))

      assert d.target_vulnerable
      refute plain.target_vulnerable
      assert d.adjusted_damage == round(plain.adjusted_damage * 1.5)
    end
  end

  describe "the client's effect value formula (EffectValue 0x140565600)" do
    # Proven by the client differential (test/semantics/effect_differential_test.exs);
    # these pin each rule on its own.

    test "the stat part rounds half away from zero" do
      effect = %{effectType: 8, damageType: 1, dataBits00: 1_065_353_216, parameterType00: 12, parameterValue00: 1.0}
      # 0.25 per Assault Rating point: 65.6 -> 16.4 -> 16, 66 -> 16.5 -> 17
      assert DamageCalculator.stat_part(%{@player | properties: %{35 => 65.6}}, effect) == 16.0
      assert DamageCalculator.stat_part(%{@player | properties: %{35 => 66.0}}, effect) == 17.0
    end

    test "Absorption reads no dataBits in the formula; dataBits01 is a flat float amount" do
      # Spell4Effects 70396: "Grants $(eff=70396.data01raw) Absorb" = 1500
      # (dataBits00 1.0f, dataBits01 1500.0f, no parameters).
      effect = %{effectType: 29, damageType: 0, dataBits00: 1_065_353_216, dataBits01: 1_153_138_688}
      assert DamageCalculator.base_value(@player, @player, effect) == 0.0
      assert DamageCalculator.absorb_flat(effect) == 1500
      # Before: (1_153_138_688 + 0) x 1.0 absorb.
      refute DamageCalculator.base_damage(@player, @player, effect) > 1500
    end

    test "heals use at least 1x the caster's damage dealt multiplier; damage doesn't" do
      heal = %{effectType: 10, damageType: 0, dataBits00: 1_065_353_216, dataBits01: 100}
      damage = %{heal | effectType: 8}
      weak = %{@player | properties: %{140 => 0.5}}
      assert DamageCalculator.base_value(weak, @mob, heal) == 100.0
      assert DamageCalculator.base_value(weak, @mob, damage) == 50.0
    end

    test "parameter type 18 multiplies the level budget" do
      assert_in_delta DamageCalculator.level_budget(1), 5.3, 1.0e-6
      assert_in_delta DamageCalculator.level_budget(20), 11.0, 1.0e-6
      assert_in_delta DamageCalculator.level_budget(50), 20.0, 1.0e-6
      effect = %{effectType: 8, damageType: 1, dataBits00: 1_065_353_216, parameterType00: 18, parameterValue00: 2.0}
      # Before: the parameter's value squared (4).
      assert_in_delta DamageCalculator.base_value(%{@player | level: 20}, @mob, effect), 22.0, 1.0e-6
    end

    test "a creature's stat part is capped by GameFormula 712; a player's isn't" do
      effect = %{effectType: 8, damageType: 1, dataBits00: 1_065_353_216, parameterType00: 12, parameterValue00: 1.0}
      # level 1: cap = (1 x 70 + 100) x 1.0 = 170; stat part 0.25 x 2000 = 500
      creature = %{type: :creature, level: 1, properties: %{35 => 2000.0}}
      player = Map.put(creature, :type, :player)
      assert DamageCalculator.base_value(player, @mob, effect) == 500.0
      expected = (1 + (1 - :math.exp(-(500 - 170) / 170))) * 170
      assert_in_delta DamageCalculator.base_value(creature, @mob, effect), expected, 1.0e-6
    end
  end
end
