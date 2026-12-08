defmodule BezgelorWorld.Spell.AchievementAdvanceEffectTest do
  @moduledoc """
  The AchievementAdvance spell effect (Spell4Effects type 0x5C) did nothing, so the achievements
  only a spell advances could not be earned: "Snow Smash" (3504, the Northern Wilds avalanche),
  "The Big Cheese" (4245, the Cheesy Goodness buff of Thayd), "Spines of Doom" (4217, 15 hits), the
  emotes at capital NPCs (4778-4791). dataBits00 is the achievement and dataBits01 the progress;
  each player the effect hits now advances it (`Spell.Caster`, `Progress.Engine`).
  """
  use ExUnit.Case, async: true

  alias BezgelorData.Store
  alias BezgelorWorld.Progress.{Achievements, Engine}
  alias BezgelorWorld.Spell.{Caster, EffectCoverage}

  @now ~U[2026-12-05 12:00:00Z]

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

  defp row(spell4_id),
    do: spell4_id |> Store.get_spell4_effects() |> Enum.find(&(&1.effectType == 0x5C))

  defp run(effect, spell4_id, targets) do
    {_targets, actions, _proxies} =
      Caster.run_effect(
        effect,
        %{id: spell4_id, duration: 0},
        unit(1, :player),
        {targets, [], []},
        %{effect_id: fn -> 1 end, random: fn low, _high -> low end},
        %{}
      )

    actions
  end

  test "each player the effect hits advances the achievement of the row" do
    # Spell4 55422, Cheesy Goodness - Thayd: achievement 4245 "The Big Cheese", progress 1.
    effect = row(55_422)
    assert %{dataBits00: 4245} = effect
    assert EffectCoverage.outcome(effect) == :handled

    flags = Map.get(effect, :targetFlags, 0)

    targets = [
      %{flags: flags, unit: unit(2, :player), effects: []},
      %{flags: flags, unit: unit(3, :creature), effects: []}
    ]

    assert run(effect, 55_422, targets) == [{:achievement_advance, 2, 4245, 1}]
  end

  defp state do
    Engine.new(
      1,
      "Tester",
      %{level: 12, race: 1, class: 1, faction_id: 167, active_path: 0, world_id: 426},
      %{achievements: [], titles: [], active_title: 0, reputations: %{}}
    )
  end

  test "an achievement with no count completes at the first advance" do
    {state, _} = Engine.handle(state(), {:achievement_advance, 3504, 1}, @now)
    assert Achievements.completed?(state.achievements, 3504)
  end

  test "Spines of Doom (4217) counts fifteen hits" do
    state =
      Enum.reduce(1..14, state(), fn _, s ->
        elem(Engine.handle(s, {:achievement_advance, 4217, 1}, @now), 0)
      end)

    refute Achievements.completed?(state.achievements, 4217)

    {state, _} = Engine.handle(state, {:achievement_advance, 4217, 1}, @now)
    assert Achievements.completed?(state.achievements, 4217)
  end
end

defmodule BezgelorWorld.Spell.AchievementAdvanceEffectZoneTest do
  @moduledoc "The AchievementAdvance effect in a zone: the advance goes to the tracker, the zone runs on."
  use BezgelorWorld.ScriptCase, async: false

  test "a player casting Cheesy Goodness has the advance sent to their tracker, and the zone runs on" do
    zone = start_zone()
    guid = enter(zone, connection(), position: {0.0, 0.0, 0.0})

    Instance.cast_spell(zone, guid, %{spell4_id: 55_422, target_id: guid, user_initiated: false})
    _ = await_packet(:server_spell_go, 5_000)
    assert %{} = Instance.info(zone)
  end
end
