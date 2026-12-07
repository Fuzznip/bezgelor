defmodule BezgelorWorld.Path.ScanTargetsReferenceTest do
  @moduledoc """
  Scientist scan missions whose targets the tables do not name were given creatures by a name guess
  (`tools/tbl_extractor/path_mission_targets.py`), and some creatures a mission counted on retail were
  left out: "BIOLOGY: Skeech Physiology" (648) did not count the Coldburrow Xenobreeder (36884).
  Jabbithole recorded each mission's creatures; `scan_targets_reference.json`
  (`tools/ground_truth/jabbithole_scan_targets.py`) adds them, and a mission keeps every target it had.
  """
  use ExUnit.Case, async: true

  alias BezgelorData.Paths

  defp file(name),
    do:
      Path.join(Application.app_dir(:bezgelor_data, "priv/data"), name)
      |> File.read!()
      |> Jason.decode!()

  test "Skeech Physiology counts the Coldburrow Xenobreeder, and the Skeech it counted before" do
    targets = Paths.scan_targets(648)
    assert 36_884 in targets

    assert Enum.all?(
             file("path_mission_targets.json")["scans"]["648"]["creatures"],
             &(&1 in targets)
           )

    assert 36_884 in Paths.scan_reference(648)
  end

  test "every mission keeps its derived targets and gains the recorded ones" do
    derived = file("path_mission_targets.json")["scans"]
    reference = file("scan_targets_reference.json")

    assert reference["provenance"] == "reference"

    for {mission, entry} <- derived do
      targets = MapSet.new(Paths.scan_targets(String.to_integer(mission)))
      recorded = get_in(reference, ["missions", mission, "creatures"]) || []

      assert MapSet.subset?(MapSet.new(entry["creatures"]), targets),
             "mission #{mission} lost a target"

      assert MapSet.subset?(MapSet.new(recorded), targets),
             "mission #{mission} misses a recorded target"
    end

    for mission <- Map.keys(reference["missions"]), do: assert(Map.has_key?(derived, mission))
  end

  test "the file holds ids only: no creature names are carried" do
    for {mission, entry} <- file("scan_targets_reference.json")["missions"] do
      assert Map.keys(entry) == ["creatures"], "mission #{mission}"
      assert Enum.all?(entry["creatures"], &is_integer/1), "mission #{mission}"
    end
  end

  test "the recorded creatures are Creature2 rows" do
    for {_mission, %{"creatures" => ids}} <- file("scan_targets_reference.json")["missions"],
        id <- ids,
        do: assert({:ok, _} = BezgelorData.Store.get_creature_full(id), "creature #{id}")
  end
end
