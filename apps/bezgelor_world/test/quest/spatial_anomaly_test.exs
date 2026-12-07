defmodule BezgelorWorld.Quest.SpatialAnomalyTest do
  @moduledoc """
  Spatial Anomaly (5684, Crimson Isle): its only step, 8476 "Follow the Spatial Anomaly and Try to
  Catch It", completes at a marker beside Researcher Zum on a plateau 75 m above the ground, and
  nothing in the client data leads up there (production reports 26, 114, 126, 182; bez-012g).

  The first design lifted the player to the plateau; the owner's retest on vm1 found "no platform,
  no one to turn the quest into" there (the client shows no floor). Everything now happens on the
  ground: the Tier 1 discovery spot (WorldLocation2 24644) completes the step, Zum has a second
  spawn beside it, and `/c tp next` goes to the ground spot, not to the marker in the air.
  """
  use ExUnit.Case, async: true

  alias BezgelorData.Store
  alias BezgelorWorld.{DesignedSpawns, ObjectiveTeleports}
  alias BezgelorWorld.Quest.{Info, ObjectiveRules, QuestLog}
  alias BezgelorWorld.TeleportShortcuts, as: Shortcuts

  @world 870
  @zum 25_378
  @spot 24_644
  # Where reports 114 and 126 stood, 1.5 m from the discovery indicator 11254.
  @foot {-7715.4, -936.1, -602.4}
  # The ground below Zum's marker, 25 m from the foot: outside the spot's 15 m radius.
  @far_ground {-7660.0, -941.0, -460.0}
  @plateau {-7690.9, -863.6, -596.6}

  defp objective do
    {:ok, info} = Info.get(5684)
    Enum.find(info.objectives, &(&1.id == 8476))
  end

  defp snapshot(position, world_id),
    do:
      {:ok,
       %{
         log: %QuestLog{
           quests: %{
             5684 => %{id: 5684, state: 1, flags: 0, objectives: [0, 0, 0, 0], reset: nil}
           }
         },
         position: position,
         world_id: world_id
       }}

  defp next_from(position, world_id \\ @world) do
    session = %{world_id: world_id, entity: %{position: position}}

    assert {:go, location, _text, _} =
             Shortcuts.run(["next", "5684"], session, snapshot: snapshot(position, world_id))

    location
  end

  test "the step has its own marker (the plateau) and the designed spot at the foot, the spot first" do
    assert 18_214 in objective().locations
    assert 24_644 in objective().locations
    assert hd(objective().locations) == @spot
  end

  test "standing at the foot of the plateau completes the step; the ground far from it does not" do
    assert ObjectiveRules.at_location?(objective(), @world, @foot)
    refute ObjectiveRules.at_location?(objective(), @world, @far_ground)
  end

  test "the ground under the map marker completes the step, where players are sent (reports 683, 951)" do
    # The map shows 18214, 75 m up: a player runs to its x and z and stands on the terrain there,
    # 26 m from the discovery spot. Also a player stopped short of it, and one partway up the rock.
    for position <- [
          {-7690.9, -939.0, -596.6},
          {-7690.9, -939.0, -560.0},
          {-7660.0, -935.0, -610.0},
          {-7700.0, -900.0, -590.0}
        ] do
      assert ObjectiveRules.at_location?(objective(), @world, position), inspect(position)
    end

    # Not beyond 40 m of the marker, not far under the ground, not in another world.
    refute ObjectiveRules.at_location?(objective(), @world, {-7690.9, -939.0, -551.0})
    refute ObjectiveRules.at_location?(objective(), @world, {-7690.9, -1000.0, -596.6})
    refute ObjectiveRules.at_location?(objective(), 51, {-7690.9, -939.0, -596.6})
  end

  test "the plateau marker still completes it for a player who is up there" do
    assert ObjectiveRules.at_location?(objective(), @world, @plateau)
  end

  test "there is no lift any more: nothing moves the player when the step completes" do
    assert Map.get(ObjectiveTeleports.all().by_quest, 5684, []) == []
  end

  test "Researcher Zum has a spawn on the ground beside the discovery spot, as well as his capture in the air" do
    {:ok, spot} = Store.get_world_location(@spot)
    {:ok, %{creature_spawns: captured}} = Store.get_creature_spawns(@world)
    up = Enum.find(captured, &(&1.creature_id == @zum))
    assert up
    {_, up_y, _} = List.to_tuple(up.position)
    assert up_y > spot.position1 + 50.0

    assert [zum] =
             Enum.filter(
               DesignedSpawns.for_world(@world),
               &(&1.creature_id == @zum and &1.quest_id == 5684)
             )

    {x, y, z} = List.to_tuple(zum.position)
    assert abs(y - spot.position1) < 1.0
    assert :math.sqrt(:math.pow(x - spot.position0, 2) + :math.pow(z - spot.position2, 2)) < 6.0
  end

  test "/c tp next goes to the ground spot, whether the player is on the ground or in another world" do
    for {position, world} <- [
          {@far_ground, @world},
          {{-7500.0, -940.0, -300.0}, @world},
          {{0.0, 0.0, 0.0}, 51}
        ] do
      location = next_from(position, world)
      {:ok, spot} = Store.get_world_location(@spot)
      assert location.world_id == @world

      {_, y, _} = location.position

      assert abs(y - spot.position1) < 1.0,
             "went to y #{y} from #{inspect(position)} in world #{world}"
    end
  end
end
