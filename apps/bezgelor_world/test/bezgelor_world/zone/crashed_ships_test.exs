defmodule BezgelorWorld.Zone.CrashedShipsTest do
  @moduledoc """
  What stands aboard the two crashed ships of Western Grimvault (`crashed_ships.json`, issues 2536 and 3267): the
  targets of their quests, on the right ship, and the enemies.
  """
  use ExUnit.Case, async: true

  alias BezgelorWorld.DesignedSpawns

  @world 1061
  # Inside, the two ships lie under the ground: every floor is below this height.
  @under_ground -1300.0
  # The Fist of Azrion is west of this x, the Widowmaker 500 m east of it.
  @between 1680.0

  # {quest, creatures that count for its step, how many it needs, ship}
  @targets [
    {7681, [38_200], 1, :azrion},
    {7682, [38_149], 1, :azrion},
    {7682, [38_120], 1, :azrion},
    {7683, [37_856, 50_579], 15, :azrion},
    {7684, [46_450], 1, :azrion},
    {7685, [42_057], 1, :azrion},
    {7693, [39_218], 1, :azrion},
    {7693, [39_589], 1, :azrion},
    {8021, [40_897], 1, :azrion},
    {8025, [50_989], 6, :azrion},
    {8025, [51_030], 6, :azrion},
    {8095, [40_389], 1, :widowmaker},
    {8096, [46_859], 1, :widowmaker},
    {8096, [40_392], 1, :widowmaker},
    {8097, [40_491, 58_526], 15, :widowmaker},
    {8098, [46_817], 1, :widowmaker},
    {8099, [46_952], 1, :widowmaker},
    {8831, [47_678], 1, :widowmaker},
    {8831, [47_682], 1, :widowmaker},
    {8844, [47_597], 1, :widowmaker},
    {8848, [51_176], 6, :widowmaker},
    {8848, [51_319], 6, :widowmaker}
  ]

  for {quest, creatures, needed, ship} <- @targets do
    test "quest #{quest}: #{needed} of #{inspect(creatures)} aboard, and none anywhere else" do
      spawns = spawns(unquote(creatures))
      assert length(spawns) >= unquote(needed)
      assert Enum.reject(spawns, &(aboard(&1) == unquote(ship))) == []
    end
  end

  test "the enemies of the two ships stand in the same places, 500 m apart" do
    # The dead of either crew: Mutated and Infested Troopers aboard the Widowmaker, Legionnaires aboard the other.
    twin = %{46_468 => 46_467, 46_465 => 46_463}

    places = fn ship, dx ->
      for s <- aboard_units(), aboard(s) == ship, s.quest_id == 0 do
        [x, y, z] = s.position
        {Map.get(twin, s.creature_id, s.creature_id), round((x + dx) * 10), round(y * 10), round(z * 10)}
      end
      |> Enum.sort()
    end

    azrion = places.(:azrion, 500.0)
    assert length(azrion) > 200
    assert azrion == places.(:widowmaker, 0.0)
  end

  defp aboard_units, do: Enum.filter(DesignedSpawns.for_world(@world), &(&1.label =~ "Jabbithole" and aboard(&1) != nil))

  defp spawns(creatures), do: Enum.filter(DesignedSpawns.for_world(@world), &(&1.creature_id in creatures))

  defp aboard(%{position: [x, y, _]}) do
    cond do
      y > @under_ground or x > 2_100.0 or x < 1_150.0 -> nil
      x < @between -> :azrion
      true -> :widowmaker
    end
  end
end
