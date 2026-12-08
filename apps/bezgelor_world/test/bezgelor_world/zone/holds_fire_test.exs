defmodule BezgelorWorld.Zone.HoldsFireTest do
  @moduledoc """
  Units that should not attack the players passing them (reports 609 and 628), with the client's
  own tables and the captured spawns: a designed stand-in for a kill target (Captain Thokov in the
  Tremor Ridge settlement) and the other side's quest NPCs where both factions share a place (Krag
  Studrok and Huntress Kezzia in Whitevale) hold their fire until hit
  (`Zone.CreatureCombat.holds_fire?/1`). Corpses are `Zone.SceneProps`' (test/spell/corpses_test.exs).
  """
  use ExUnit.Case, async: false

  alias BezgelorData.Store
  alias BezgelorWorld.{DesignedSpawns, Faction}
  alias BezgelorWorld.Spell.Unit
  alias BezgelorWorld.Zone.{CreatureCombat, Creatures}

  @algoroc_world 51
  @exile 167
  @dominion 166

  # Captain Thokov, "Finish Him!" (3770): placed by a guess in Tremor Ridge (designed_spawns.json).
  @thokov 13_147
  # Krag Studrok (Exile quest giver of 5529) and Huntress Kezzia (Dominion, 5716), Whitevale.
  @krag 24_654
  @kezzia 25_026

  defp spawned(world, spawn_def) do
    {1, cs} = Creatures.load_spawns(Creatures.new(world), spawns: [spawn_def])
    [c] = Map.values(cs.creatures)
    c
  end

  defp captured(world, creature_id) do
    {:ok, zone} = Store.get_creature_spawns(world)
    Enum.find(zone.creature_spawns, &(&1.creature_id == creature_id))
  end

  defp player(c, faction) do
    {x, y, z} = c.entity.position

    %{
      alive?: true,
      position: {x + 3.0, y, z},
      hit_radius: 0.5,
      level: Map.get(c.entity, :level) || 10,
      faction: faction
    }
  end

  defp aggro(c, faction),
    do: CreatureCombat.aggro_target(c, %{1 => player(c, faction)}, c.entity.position)

  describe "a designed stand-in for a kill target" do
    test "Captain Thokov holds his fire in Tremor Ridge, yet can be fought" do
      thokov = Enum.find(DesignedSpawns.for_world(@algoroc_world), &(&1.creature_id == @thokov))
      assert thokov, "no designed spawn of Captain Thokov"
      assert thokov.stand_in

      c = spawned(@algoroc_world, thokov)
      assert CreatureCombat.holds_fire?(c)
      assert aggro(c, @exile) == nil

      # Still a kill target the player can hit.
      unit = Unit.from_creature(c)
      assert Unit.attackable?(unit)
      assert Faction.units_hostile?(%{type: :player, faction: @exile}, unit)

      # Without the flag the same unit aggroes: the flag is what holds it.
      plain = spawned(@algoroc_world, %{thokov | stand_in: false})
      assert aggro(plain, @exile) == 1
    end

    test "only guessed kill placements are stand-ins" do
      spawns = DesignedSpawns.all() |> Map.values() |> List.flatten()
      stand_ins = Enum.filter(spawns, & &1.stand_in)

      # 22 since the instance-boss rule: Wrathbone (67944), a guessed kill placement beside the
      # Protogames Recruiter, is no longer placed (fix/protogames-stray-boss).
      assert length(stand_ins) == 22
      assert Enum.all?(stand_ins, &(&1.label =~ "has no marker"))
    end
  end

  describe "the other side's quest NPCs in a shared place" do
    test "Krag Studrok does not attack a Dominion player, nor Huntress Kezzia an Exile" do
      krag = spawned(@algoroc_world, captured(@algoroc_world, @krag))
      kezzia = spawned(@algoroc_world, captured(@algoroc_world, @kezzia))

      # Each is hostile to the other faction by the tables...
      assert Faction.disposition(Unit.from_creature(krag).faction, @dominion) == :hostile
      assert Faction.disposition(Unit.from_creature(kezzia).faction, @exile) == :hostile

      # ...and holds its fire.
      assert CreatureCombat.holds_fire?(krag)
      assert aggro(krag, @dominion) == nil
      assert aggro(kezzia, @exile) == nil

      # A script (script flags) keeps the plain rules: then each attacks on sight, as reported.
      assert aggro(Map.put(krag, :script_flags, %{}), @dominion) == 1
      assert aggro(Map.put(kezzia, :script_flags, %{}), @exile) == 1
    end
  end
end
