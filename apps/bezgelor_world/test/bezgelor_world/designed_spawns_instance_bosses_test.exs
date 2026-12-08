defmodule BezgelorWorld.DesignedSpawnsInstanceBossesTest do
  @moduledoc """
  A dungeon boss belongs in its dungeon. Production report 1783 (and report 1077 before it): Wrathbone
  (67944), the last boss of Protogames Academy, stood in Gallow (Algoroc, world 51) beside the Protogames
  Recruiter, aggroed level 10 players at the pod and was killed there over and over. The designed spawns
  had put him there: "Wrathbone Must Fall" (quest 9798) asks for his defeat with no map marker, and the
  generator's guess for a kill target without one is a spot around the quest giver. The boss of an
  instance's encounter is spawned by the instance (`BezgelorData.Instances`), never by an open-world
  guess.
  """
  use ExUnit.Case, async: true

  alias BezgelorData.Instances
  alias BezgelorWorld.DesignedSpawns

  @algoroc 51
  @wrathbone [67944, 71226]

  # Encounter boss Creature2 id => the instance world that spawns it.
  defp encounter_bosses do
    for instance <- Instances.all(),
        {creature_id, _encounter} <- Instances.encounter_creatures(instance),
        into: %{},
        do: {creature_id, instance["world_id"]}
  end

  test "Wrathbone has no designed spawn in Algoroc" do
    assert for(s <- DesignedSpawns.for_world(@algoroc), s.creature_id in @wrathbone, do: s.position) == []
  end

  test "no guessed open-world spawn stands in for an instance's encounter boss" do
    bosses = encounter_bosses()

    strays =
      for {world_id, spawns} <- DesignedSpawns.all(),
          s <- spawns,
          home = Map.get(bosses, s.creature_id),
          home != nil and home != world_id,
          String.ends_with?(s.label || "", ": guess"),
          do: {world_id, s.creature_id, s.label}

    assert strays == []
  end
end
