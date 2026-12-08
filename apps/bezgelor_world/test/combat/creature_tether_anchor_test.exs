defmodule BezgelorWorld.Combat.CreatureTetherAnchorTest do
  @moduledoc """
  An unscripted creature does not cast a Tether whose anchor is a unit of its own that the server
  does not place (`Zone.CreatureAbilityRotation.anchor_missing?/1`).

  The Algoroc Shoveljaw Boulderback (Creature2 2409) and Shoveljaw Crusher (61554) list Loftite Lob
  (Spell4 53275): a 20 s Tether (CCStateSet, CCState 20) whose CCStateAdditionalData row 146
  names the Loftite Tether (Creature2 51942, "Loftitle Lob - Loftite Tether") as `dataInt00`, an
  8 m leash ("Tethered. Destroy the tether object to free yourself."). With no Loftite Tether
  placed, `Spell.Tether` anchored the leash on the boulderback itself, and the player's client
  held the player within 8 m of a creature that digs into the ground: players were taken under
  the terrain with it (Discord report of 2026-12-07, every Shoveljaw Boulderback).

  The server places such anchors (`Zone.TetherAnchors`,
  `config :bezgelor_world, :creature_tether_anchors`, on by default): the ability is cast again.
  Switched off, the stopgap of 1.1.5 comes back: the ability is held back. A Tether naming a unit
  that is no Creature2 is held back either way.
  """
  # The switch is global.
  use ExUnit.Case, async: false

  alias BezgelorData.Store
  alias BezgelorWorld.Zone.{CreatureAbilityRotation, CreatureCombat}

  @boulderback 2409
  @crusher 61554
  @loftite_lob 53275

  setup do
    on_exit(fn -> Application.delete_env(:bezgelor_world, :creature_tether_anchors) end)
  end

  defp casts(id),
    do: for(a <- CreatureAbilityRotation.for_creature(id, CreatureCombat.auto_attacks(id)), do: a.spell4_id)

  test "Loftite Lob names its anchor unit, the Loftite Tether" do
    assert BezgelorWorld.Spell.Tether.anchor_creature(@loftite_lob) == 51_942
  end

  test "with anchors placed (the default), the Shoveljaw Boulderback and Crusher cast Loftite Lob" do
    {:ok, lob} = Store.get(:spells, @loftite_lob)
    refute CreatureAbilityRotation.anchor_missing?(lob)

    for id <- [@boulderback, @crusher] do
      assert @loftite_lob in casts(id), "creature #{id} does not cast Loftite Lob"
      refute @loftite_lob in CreatureAbilityRotation.held_back(id, CreatureCombat.auto_attacks(id))
    end
  end

  test "switched off (the stopgap), the Shoveljaw Boulderback and Crusher do not cast Loftite Lob" do
    Application.put_env(:bezgelor_world, :creature_tether_anchors, false)
    {:ok, lob} = Store.get(:spells, @loftite_lob)
    assert CreatureAbilityRotation.anchor_missing?(lob)

    for id <- [@boulderback, @crusher] do
      refute @loftite_lob in casts(id), "creature #{id} casts Loftite Lob"
      assert @loftite_lob in CreatureAbilityRotation.held_back(id, CreatureCombat.auto_attacks(id))
      # Its other abilities stay.
      assert casts(id) != [], "creature #{id} lost every ability"
    end
  end

  test "a tether with no anchor unit named (Tether Mine, row 193) is not held back" do
    # Tether Mine's tether 38861 (its row 84111): Tether, CCStateAdditionalData 193 (dataInt00 0, 3 m).
    assert %{dataInt00: 0} = Store.cc_state_additional_data(193)
    {:ok, mine} = Store.get(:spells, 38_861)

    for on <- [true, false] do
      Application.put_env(:bezgelor_world, :creature_tether_anchors, on)
      refute CreatureAbilityRotation.anchor_missing?(mine)
    end
  end
end
