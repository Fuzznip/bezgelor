defmodule BezgelorWorld.Spell.PropertyModifiers do
  @moduledoc """
  UnitPropertyModifier auras applied to a unit's properties, as NexusForever's
  `SpellPropertyModifier` and `UnitEntity.CalculatePropertyValue`:

    * effect dataBits00 is the Property, dataBits01 a priority (higher first),
      dataBits02 a percentage (multiplier), dataBits03 a flat value and
      dataBits04 a per-level flat value (floats as raw bits);
    * a parameter of type 18 (ItemBudget) adds a flat amount of the level
      budget x the property's UnitProperty2 valuePerPoint x the parameter's
      value, as the client works out the amount it shows (0x1404de840: the
      level budget 0x14041f1b0, times valuePerPoint, row offset 0x20, for a
      type 11 effect; 0x140566ad0 case 0x12 multiplies it by the parameter
      value), rounded as the tooltip shows it. Smoked Cubacon's buff 34816
      holds its whole amount there. Applied only to the food buffs
      (`Spell.FoodBuffs`, 32 effects of 16 spells): the rule is confirmed
      from the client code, but the other type 18 modifiers (187 effects)
      are not yet released and stay as they were;
    * a modifier is flat (plus level scaling) when dataBits03 or an item
      budget amount is set, else a percentage when dataBits02 is; level
      scaling applies alongside either.

  A modifier of an aura that holds stacks counts once per stack: the flat and
  per-level amounts times the stacks, a percentage as 1 + (percentage - 1) x
  stacks. Kinetic Rage (79757, up to 100 stacks) says "Each stack increases
  Melee Damage by 0.5% and reduces Lifesteal by 1.5%" (effects 217981 and
  217975; the tooltip reads the percentage with the `pctAdd` format). Adding
  the percentages rather than compounding them is our choice
  (docs/design/designed-values.md).

  Unlike NexusForever (whose removal is a TODO), modifiers end with their aura.
  """

  alias BezgelorData.Store
  alias BezgelorWorld.Spell.{DamageCalculator, FoodBuffs}

  # SpellEffectParameterType ItemBudget
  @item_budget 18

  @doc "The modifier fields an aura needs, from its Spell4Effects row."
  @spec from_effect(map()) :: map()
  def from_effect(effect) do
    property = Map.get(effect, :dataBits00, 0)

    %{
      property: property,
      priority: Map.get(effect, :dataBits01, 0),
      percentage: float(Map.get(effect, :dataBits02, 0)),
      flat: float(Map.get(effect, :dataBits03, 0)),
      per_level: float(Map.get(effect, :dataBits04, 0)),
      budget: budget_scale(effect, property)
    }
  end

  # valuePerPoint x the summed ItemBudget parameter values (0.0 without one).
  # Limited to the food buff spells: the general rule (client 0x1404de840)
  # is confirmed but not yet released for the other type 18 modifiers.
  defp budget_scale(effect, property) do
    food? = FoodBuffs.buff_spell?(Map.get(effect, :spellId, 0))

    values =
      for i <- 0..3,
          food?,
          Map.get(effect, :"parameterType0#{i}") == @item_budget,
          do: (Map.get(effect, :"parameterValue0#{i}") || 0) / 1

    case Enum.sum(values) do
      sum when sum == 0 ->
        0.0

      sum ->
        case Store.get(:unit_properties, property) do
          {:ok, %{valuePerPoint: per_point}} when is_number(per_point) -> per_point * sum
          _ -> 0.0
        end
    end
  end

  @doc """
  `properties` (`%{property => value}`) with the modifiers of `auras` applied
  for a unit at `level`. `default` gives a property's value when absent.
  """
  @spec apply(map(), [map()], pos_integer(), (non_neg_integer() -> number())) :: map()
  def apply(properties, auras, level, default \\ fn _ -> 0.0 end) do
    auras
    |> Enum.filter(&match?(%{modifier: %{}}, &1))
    |> Enum.map(&{&1.modifier, stacks(&1)})
    |> Enum.sort_by(fn {m, _stacks} -> m.priority end, :desc)
    |> Enum.reduce(properties, fn {m, stacks}, props ->
      value = Map.get_lazy(props, m.property, fn -> default.(m.property) end) / 1
      flat = m.flat + budget_amount(Map.get(m, :budget, 0.0), level)

      value =
        cond do
          flat != 0.0 -> value + flat * stacks
          m.percentage != 0.0 -> value * (1.0 + (m.percentage - 1.0) * stacks)
          true -> value
        end

      value = if m.per_level != 0.0, do: value + m.per_level * level * stacks, else: value
      Map.put(props, m.property, value)
    end)
  end

  defp stacks(aura) do
    case Map.get(aura, :stacks, 1) do
      n when is_integer(n) and n > 1 -> n
      _ -> 1
    end
  end

  defp budget_amount(scale, _level) when scale == 0, do: 0.0

  defp budget_amount(scale, level) do
    amount = DamageCalculator.level_budget(level) * scale
    if amount >= 0, do: Float.floor(amount + 0.5), else: Float.ceil(amount - 0.5)
  end

  defp float(bits) when is_integer(bits) do
    case <<bits::unsigned-32>> do
      <<f::float-32>> -> f
      _ -> 0.0
    end
  end

  defp float(_), do: 0.0
end
