defmodule BezgelorWorld.Combat.ReputationOverrideAggroTest do
  @moduledoc """
  A creature does not start a fight with a player whose ReputationModify aura makes them friendly
  or neutral with the creature's faction: "Settler Buff - Auroria Tract 1 - Canimid No Aggro"
  (spell 31078) gives +32000 with the Canimids' faction (882) for 15 minutes. A creature of another
  faction still aggroes.
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorCore.{AI, Entity}
  alias BezgelorWorld.Zone.CreatureCombat

  @canimid 882

  defp creature(faction) do
    %{
      entity: %Entity{
        guid: 1,
        type: :creature,
        creature_id: 11_441,
        level: 3,
        health: 100,
        max_health: 100,
        position: {0.0, 0.0, 0.0}
      },
      ai: AI.new({0.0, 0.0, 0.0}, wander_enabled: false),
      spawn_def: %{faction1: faction, faction2: faction, entity_type: 0},
      spawn_position: {0.0, 0.0, 0.0},
      script_flags: %{aggro_range: 15.0}
    }
  end

  defp player(overrides),
    do: %{
      position: {3.0, 0.0, 0.0},
      hit_radius: 1.0,
      faction: 167,
      alive?: true,
      level: 3,
      connection: nil,
      unseen: MapSet.new(),
      reputation_overrides: overrides
    }

  test "no aggro from a creature of the faction the override makes friendly" do
    origin = {0.0, 0.0, 0.0}
    assert CreatureCombat.aggro_target(creature(@canimid), %{10 => player(%{})}, origin) == 10

    assert CreatureCombat.aggro_target(
             creature(@canimid),
             %{10 => player(%{@canimid => 32_000.0})},
             origin
           ) == nil

    # Another hostile faction (Hycrest Watch, 759) is not covered by it.
    assert CreatureCombat.aggro_target(creature(759), %{10 => player(%{@canimid => 32_000.0})}, origin) ==
             10
  end
end
