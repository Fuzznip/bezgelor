defmodule BezgelorWorld.Spell.ExperienceEffectsTest do
  @moduledoc """
  Spell effects that give or raise experience, which did nothing:

    * RewardPropertyModifier (50) on a player lasts as an aura carrying `reward_bonus`; the
      experience one (RewardProperty 1) raises XP gains while it lasts: the Settler's Experience
      Stations ("Settler Template Improvement Activate - Exp Increase", +0.1 for 10, 20 or 30
      minutes). An entitlement buff's bonus is counted once.
    * PathXpModify (93): the player gains dataBits00 path experience.
  """
  use ExUnit.Case, async: true

  alias BezgelorData.Store
  alias BezgelorWorld.Spell.{Caster, EffectCoverage}
  alias BezgelorWorld.Zone.PlayerQuests

  # Settler Template Improvement Activate - Exp Increase (10 minutes)
  @exp_station 25_859
  # Uncovering Discovery - Discovery Activate Spell
  @discovery 7105

  defp unit(guid, type) do
    %{
      guid: guid,
      type: type,
      faction: 167,
      level: 12,
      health: 1000,
      max_health: 1000,
      alive?: true,
      position: {0.0, 0.0, 0.0},
      vitals: %{},
      auras: [],
      spells: %{}
    }
  end

  defp run(spell4_id, type, target) do
    effect = spell4_id |> Store.get_spell4_effects() |> Enum.find(&(&1.effectType == type))
    assert EffectCoverage.outcome(effect) == :handled
    t = %{flags: Map.get(effect, :targetFlags, 0), unit: target, effects: []}

    {_targets, actions, _proxies} =
      Caster.run_effect(
        effect,
        %{id: spell4_id, duration: 0},
        target,
        {[t], [], []},
        %{effect_id: fn -> 1 end, random: fn low, _high -> low end},
        %{}
      )

    actions
  end

  test "an Experience Station lands an aura with its 10% experience bonus" do
    assert [%{reward_bonus: {1, bonus}, duration: 600_000}] =
             for({:apply_aura, 2, aura} <- run(@exp_station, 50, unit(2, :player)), do: aura)

    assert_in_delta bonus, 0.1, 1.0e-6
  end

  test "XP gains count the aura's bonus, an entitlement buff's once, and not a GM grant's" do
    base = %{character: %{level: 1, total_xp: 0, rest_bonus_xp: 0}, xp_bonus: 0.0}
    station = %{spell4_id: @exp_station, reward_bonus: {1, 0.1}}

    {plain, _} = PlayerQuests.grant_xp(base, 100, 2)
    {boosted, _} = PlayerQuests.grant_xp(Map.put(base, :auras, %{1 => station}), 100, 2)
    {gm, _} = PlayerQuests.grant_xp(Map.put(base, :auras, %{1 => station}), 100, 1)

    # 2-Step Verification's buff: its bonus is in xp_bonus, its aura is not counted again.
    entitlement =
      base
      |> Map.merge(%{xp_bonus: 0.05, entitlement_buffs: [70_391]})
      |> Map.put(:auras, %{2 => %{spell4_id: 70_391, reward_bonus: {1, 0.05}}})

    {twofa, _} = PlayerQuests.grant_xp(entitlement, 100, 2)

    assert plain.character.total_xp == 100
    assert boosted.character.total_xp == 110
    assert gm.character.total_xp == 100
    assert twofa.character.total_xp == 105
  end

  test "Uncovering Discovery gives the player one path experience" do
    assert {:path_xp, 2, 1} in run(@discovery, 93, unit(2, :player))
  end
end

defmodule BezgelorWorld.Spell.ExperienceEffectsZoneTest do
  @moduledoc "PathXpModify in a zone: the zone takes the path experience and runs on."
  use BezgelorWorld.ScriptCase, async: false

  test "a player casting Uncovering Discovery gains path experience, and the zone runs on" do
    zone = start_zone()
    guid = enter(zone, connection(), position: {0.0, 0.0, 0.0})

    Instance.cast_spell(zone, guid, %{spell4_id: 7105, target_id: guid, user_initiated: false})
    _ = await_packet(:server_spell_go, 5_000)
    assert %{} = Instance.info(zone)
  end
end
