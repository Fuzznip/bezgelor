defmodule BezgelorWorld.StormtalonsLairFactionsTest do
  @moduledoc """
  Stormtalon's Lair's fighting units are enemies of both factions (owner on vm1, 2026-12-06: "STL's NPCs
  in the intro should all be enemy mobs").

  Every trash pack and boss of the lair is Creature2 faction 586 (Reviled
  towards Player, 165). The intro rush's Acolytes (17153/34689) and Disciples (17154/34690) are 587
  (its one relationship row: Neutral towards Player), so they stood yellow and
  never attacked, while objective 539 asks for 12 kills.
  Their spawns carry 586, the aggressive sibling under the same parent (585).

  The flavour units stay Friendly To All (219) as their Creature2 rows say: the intro High Priest
  (24315, "e539 - ... - Flavor"), the Sacrificial Candidate (47441), prisoners, cages and the like.
  """
  use ExUnit.Case, async: true

  alias BezgelorData.Instances
  alias BezgelorWorld.{CreatureProperties, Faction}

  @exile 166
  @dominion 167

  defp faction(spawn), do: spawn.faction1 || CreatureProperties.faction(spawn.creature_id)

  test "every pack member and boss of the lair is hostile to both factions, the intro zealots too" do
    stl = Instances.get("stormtalons-lair")

    fighters =
      for difficulty <- [:normal, :veteran],
          s <- Instances.spawns(stl, difficulty),
          s.role in ["boss", "miniboss", "add"] or Enum.find(stl["spawns"], &(&1["id"] == s.id))["pack"] != nil,
          do: s

    assert length(fighters) > 20
    assert Enum.count(fighters, &String.starts_with?(&1.id, "stl-intro-zealots")) == 24

    # The creature's view decides whether it attacks (`Zone.CreatureCombat.aggro_target`).
    for s <- fighters, player <- [@exile, @dominion] do
      assert Faction.disposition(faction(s), player) == :hostile,
             "#{s.id} (#{s.creature_id}) faction #{faction(s)} is not hostile to #{player}"
    end
  end

  test "the flavour units keep their Creature2 faction, Friendly To All" do
    stl = Instances.get("stormtalons-lair")

    for id <- ["stl-intro-high-priest", "stl-intro-candidate"] do
      s = Enum.find(Instances.spawns(stl, :normal), &(&1.id == id))
      assert s.faction1 == nil
      assert faction(s) == 219
    end
  end
end
