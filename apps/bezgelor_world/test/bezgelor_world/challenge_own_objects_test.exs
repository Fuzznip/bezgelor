defmodule BezgelorWorld.ChallengeOwnObjectsTest do
  @moduledoc """
  Two Collect challenges share a reward pane that names only the first one's object, so the second one counted nothing.
  "Elemental Grab Bag" is 659 in the Exiles' Adaptation Research Annex and 661 in the Dominion's Primal Energy Lab; pane
  5013 names 659's Elemental Heart (39638). The client offers that one to an Exile only (its AnimState prerequisite
  15475) and 661's own (39656) to the Dominion only (15478), neither while its challenge is unlocked and not running.
  The world had 39638 in both labs, so a Dominion player could use none. "Feather in Your Cap" (1084) shares pane 8712
  with "Surveillance Scrounger" (1083), whose camera (57145) the pane names; its own Razorbeak Feathers are 57150.
  """
  use ExUnit.Case, async: false

  alias BezgelorData.Store
  alias BezgelorWorld.Challenge

  @exile_challenge 659
  @dominion_challenge 661
  @pane 5013
  @exile_heart 39_638
  @dominion_heart 39_656
  @feather_challenge 1084
  @feather_pane 8712
  @camera 57_145
  @feathers 57_150

  test "661's own heart is in its reward pane's group beside 659's" do
    assert {:ok, %{data0: @exile_heart, data1: 0}} = Store.get(:target_groups, @pane)
    assert Challenge.creature_groups(@exile_heart) == [@pane]
    assert Challenge.creature_groups(@dominion_heart) == [@pane]
  end

  test "1084's own feathers are in its reward pane's group beside 1083's camera" do
    assert {:ok, %{data0: @camera, data1: 0}} = Store.get(:target_groups, @feather_pane)
    assert Challenge.creature_groups(@camera) == [@feather_pane]
    assert Challenge.creature_groups(@feathers) == [@feather_pane]
  end

  test "a unit joins a pane only with its unit's use and only when the client offers it for the challenge" do
    # The Meteorite Fall of Bio-Dome 4 is used as the pane's (45161, challenge 427) and is not offered for 427.
    assert Challenge.creature_groups(45_961) == []

    # The Fruit Tree is offered for "Fruit of the Bloom" (517) and is not used as its pane's Fallen Fruit (33139) is.
    assert Challenge.creature_groups(34_462) == []
  end

  test "a use of the Dominion's heart counts for 661, one of the feathers for 1084" do
    for {challenge, unit} <- [
          {@dominion_challenge, @dominion_heart},
          {@feather_challenge, @feathers}
        ] do
      assert %{type: 5} = Challenge.info(challenge)

      {s, _} = Challenge.unlock(%Challenge{}, challenge, 0)
      {s, _} = Challenge.activate(s, challenge, 1_000, %{force: true})
      {s, _} = Challenge.event(s, {:activate, unit, Challenge.creature_groups(unit)}, 2_000)
      assert s.active[challenge].count == 1, "#{challenge}"
    end
  end

  test "each lab has the hearts of its own challenge" do
    {:ok, farside} = Store.get_creature_spawns(1421)

    at = fn heart ->
      for %{creature_id: ^heart, position: [x, _y, z]} <- farside.object_spawns, do: {x, z}
    end

    # The challenges' indicators, WorldLocation2 29863 and 29864.
    for {challenge, heart, other, seen} <- [
          {@exile_challenge, @exile_heart, @dominion_heart, 30},
          {@dominion_challenge, @dominion_heart, @exile_heart, 28}
        ] do
      {:ok, m} = Store.get(:world_locations, Challenge.info(challenge).indicator)
      near = fn {x, z} -> :math.sqrt((x - m.position0) ** 2 + (z - m.position2) ** 2) < 500 end
      assert Enum.count(at.(heart), near) == seen, "#{challenge}"
      refute Enum.any?(at.(other), near), "#{challenge}"
    end
  end
end
