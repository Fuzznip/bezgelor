defmodule BezgelorWorld.SightedPropUnitsTest do
  @moduledoc """
  "Wield the Lightning" (6169, Farside), player report 3341 (#2779): the power drills can't be reached. Their spawns come
  from Jabbithole's sightings (whole metres, no ActivePropId), and each stood unbound inside the map's own generator, a
  prop of the model the drill is drawn with. `tools/research/npe/prop_bindings.py` (`sighted_bindings`) binds every such
  unit to its prop.
  """
  use ExUnit.Case, async: true

  @moduletag :no_client_data

  alias BezgelorWorld.PropBindings

  @farside 1421
  @power_drill 44_567
  @generators [1_229_492, 1_232_804, 1_232_811, 1_232_812, 2_572_313, 2_572_317]

  setup_all do
    path = Path.join(:code.priv_dir(:bezgelor_data), "data/creature_spawns_jabbithole.json")

    worlds =
      for zone <- path |> File.read!() |> Jason.decode!() |> Map.fetch!("zone_spawns"),
          into: %{} do
        {zone["world_id"],
         for s <- zone["creature_spawns"] do
           %{
             creature_id: s["creature_id"],
             position: s["position"],
             rotation: s["rotation"],
             display_info: s["display_info"]
           }
         end}
      end

    %{worlds: worlds}
  end

  defp dist(a, b),
    do: a |> Enum.zip(b) |> Enum.map(fn {x, y} -> (x - y) ** 2 end) |> Enum.sum() |> :math.sqrt()

  test "each power drill of Farside is the map's generator it stands in", %{worlds: worlds} do
    drills =
      for d <- PropBindings.apply(worlds[@farside], @farside),
          d.creature_id == @power_drill,
          do: d

    assert Enum.sort(Enum.map(drills, & &1[:active_prop_id])) == @generators

    # On the pod, 5 m above the ground, where the map has the generator.
    assert [drill] = for(d <- drills, d.active_prop_id == 2_572_317, do: d)
    assert dist(drill.position, [2960.183, -657.13, -6130.126]) < 0.01
    assert drill.rotation != [0.0, 0.0, 0.0]
  end

  test "every binding of a sighted unit finds its spawn, moves it 1.5 m at most, and no prop has two units",
       %{worlds: worlds} do
    for {world, spawns} <- worlds do
      bound =
        for {from, to} <- Enum.zip(spawns, PropBindings.apply(spawns, world)),
            to[:active_prop_id],
            do: {from, to}

      assert length(bound) == length(Map.get(PropBindings.all(), world, [])), "world #{world}"

      assert Enum.filter(bound, fn {from, to} -> dist(from.position, to.position) > 1.501 end) ==
               []

      props = for {_, to} <- bound, do: to.active_prop_id
      assert props == Enum.uniq(props), "world #{world}"
    end
  end
end
