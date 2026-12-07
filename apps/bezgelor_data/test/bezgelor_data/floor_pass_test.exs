defmodule BezgelorData.FloorPassTest do
  @moduledoc """
  Guessed spawns stand on the floor (tools/spawn_heights/floor_pass.py) and Iruki Boldbeard faces the group.
  The pass's evidence (terrain heights) is generated from the client and not in the repository; the pass's
  `--check` reruns it where the terrain files exist. These tests hold its result.
  """
  use ExUnit.Case, async: true
  @moduletag :no_client_data

  alias BezgelorData.Instances

  @data Path.expand("../../priv/data", __DIR__)

  defp raw_spawns do
    instance =
      for doc <- Instances.all(), s <- doc["spawns"] || [], do: {doc["slug"], s}

    designed =
      for s <- Path.join(@data, "designed_spawns.json") |> File.read!() |> Jason.decode!() |> Map.fetch!("spawns"),
          do: {"designed_spawns", s}

    instance ++ designed
  end

  # The owner on vm1: "Iruki Boldbeard is floating 4 m off the ground" and "facing 90 degrees to the left".
  # He stood at his objective's marker WL48346: y -972.7, 1.31 m above the terrain under him (-974.01;
  # Invulnotron and the room's markers stand within 0.1-0.3 m of the same terrain), and he faced the marker's
  # own facing, 141.3 degrees. The group is put at WL48842 (-24400.12, -974.67, -28977.07) for his
  # assessment, 51 m south-west of him; facing it is 49.7 degrees (the client's yaw: atan2(-dx, -dz)), as
  # Invulnotron in the same room faces it from his marker (50.4).
  test "Protogames Academy: Iruki Boldbeard stands on the floor and faces the group's arrival point" do
    pa = Instances.get("protogames-academy")

    for difficulty <- [:normal, :veteran] do
      assert %{position: {x, y, z}, yaw: yaw} = Enum.find(Instances.spawns(pa, difficulty), &(&1.id == "pa-iruki"))
      assert_in_delta y, -974.01, 0.1, "Iruki stands at y #{y}, the terrain under him is -974.01"

      {gx, _, gz} = {-24_400.12, -974.67, -28_977.07}
      facing = :math.atan2(-(gx - x), -(gz - z))
      off = :math.atan2(:math.sin(yaw - facing), :math.cos(yaw - facing)) * 180 / :math.pi()
      assert abs(off) < 2, "Iruki faces #{Float.round(off, 1)} degrees away from the arrival point"
    end

    iruki = Enum.find(pa["spawns"], &(&1["id"] == "pa-iruki"))
    assert %{"was" => -972.7, "provenance" => "derived", "basis" => _} = iruki["height"]
    assert %{"was" => 141.3, "provenance" => "derived", "basis" => _} = iruki["facing"]
  end

  test "every lowered spawn is a guess, keeps its old height, and was above its floor by more than 1 m" do
    lowered = for {file, s} <- raw_spawns(), is_map(s["height"]), do: {file, s}
    assert length(lowered) > 100

    for {file, s} <- lowered do
      [_, y, _] = s["position"]
      h = s["height"]
      assert s["provenance"] == "guess", "#{file} #{s["id"]}: only guessed spawns are lowered"
      assert h["provenance"] == "derived" and is_binary(h["basis"]), "#{file} #{s["id"]}"
      assert h["was"] - y > 1.0 and h["was"] - y <= 30.0, "#{file} #{s["id"]}: #{h["was"]} -> #{y}"
    end
  end
end
