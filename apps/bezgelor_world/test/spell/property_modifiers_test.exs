defmodule BezgelorWorld.Spell.PropertyModifiersTest do
  use ExUnit.Case, async: true
  @moduletag :no_client_data

  alias BezgelorWorld.Spell.PropertyModifiers

  defp bits(f), do: :binary.decode_unsigned(<<f::float-32>>)

  defp aura(fields), do: %{modifier: PropertyModifiers.from_effect(fields)}

  test "flat, percentage and per-level modifiers, highest priority first" do
    # Property 35 (AssaultRating)
    flat = aura(%{dataBits00: 35, dataBits01: 1, dataBits03: bits(50.0)})
    pct = aura(%{dataBits00: 35, dataBits01: 2, dataBits02: bits(1.5)})
    level = aura(%{dataBits00: 35, dataBits01: 0, dataBits04: bits(2.0)})

    # Priority 2 (x1.5) first, then +50, then +2 per level (level 3).
    assert %{35 => 206.0} = PropertyModifiers.apply(%{35 => 100.0}, [flat, pct, level], 3)
  end

  # Kinetic Rage (79757): "Each stack increases Melee Damage by 0.5% and reduces Lifesteal by
  # 1.5%" (effects 217981: property 138 x 1.005; 217975: property 137 - 0.015).
  test "a modifier of an aura that holds stacks counts once per stack" do
    melee = Map.put(aura(%{dataBits00: 138, dataBits01: 3, dataBits02: bits(1.005)}), :stacks, 50)

    lifesteal =
      Map.put(aura(%{dataBits00: 137, dataBits01: 1, dataBits03: bits(-0.015)}), :stacks, 50)

    assert %{138 => multiplier, 137 => steal} =
             PropertyModifiers.apply(%{138 => 1.0, 137 => 1.0}, [melee, lifesteal], 50)

    assert_in_delta multiplier, 1.25, 0.0001
    assert_in_delta steal, 0.25, 0.0001

    # One stack, or an aura that does not say: once.
    one = aura(%{dataBits00: 138, dataBits01: 3, dataBits02: bits(1.005)})

    assert %{138 => once} =
             PropertyModifiers.apply(%{138 => 1.0}, [one, Map.put(one, :stacks, 1)], 50)

    assert_in_delta once, 1.005 * 1.005, 0.0001
  end

  test "auras without modifiers and absent properties (defaults) are handled" do
    assert PropertyModifiers.apply(%{1 => 5.0}, [%{cc_state: 8}], 1) == %{1 => 5.0}

    m = aura(%{dataBits00: 7, dataBits03: bits(10.0)})
    assert %{7 => 110.0} = PropertyModifiers.apply(%{}, [m], 1, fn 7 -> 100.0 end)
  end
end
