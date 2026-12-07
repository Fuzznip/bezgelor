defmodule BezgelorData.HolotableTest do
  @moduledoc """
  Holotable change files (docs/design/holotable.md): what is refused and why,
  what the server does with a good one, and what the summary calls independent.
  Needs the client tables (creatures, map levels, locations).
  """
  use ExUnit.Case, async: false

  alias BezgelorData.{Holotable, Instances}

  @slug "skullcano"
  @tugga [508.51, -978.86, -367.9]
  @totem 32_664

  setup do
    dir = Path.join(System.tmp_dir!(), "bezgelor_holotable_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, @slug))
    Application.put_env(:bezgelor_data, :holotable_dir, dir)
    Instances.reload()

    on_exit(fn ->
      Application.delete_env(:bezgelor_data, :holotable_dir)
      File.rm_rf!(dir)
      Instances.reload()
    end)

    %{dir: dir, instance: Instances.source(@slug)}
  end

  defp evidence(extra \\ %{}),
    do:
      Map.merge(
        %{"seen" => "reference", "note" => "seen in a recorded run", "layer_hidden" => true},
        extra
      )

  defp add(extra \\ %{}) do
    Map.merge(
      %{
        "op" => "add",
        "kind" => "spawn",
        "id" => "ht-test-1",
        "set" => %{
          "creature_id" => @totem,
          "position" => [510.0, -978.86, -370.0],
          "role" => "trash"
        },
        "evidence" => evidence()
      },
      extra
    )
  end

  defp move(extra \\ %{}) do
    Map.merge(
      %{
        "op" => "update",
        "kind" => "spawn",
        "id" => "sk-tugga",
        "was" => %{"position" => @tugga},
        "set" => %{"position" => [505.0, -978.86, -366.0]},
        "evidence" => evidence()
      },
      extra
    )
  end

  defp doc(changes, extra \\ %{}) do
    Map.merge(
      %{
        "format" => "bezgelor.holotable",
        "version" => 1,
        "instance" => @slug,
        "title" => "A test",
        "changes" => changes
      },
      extra
    )
  end

  defp commit(dir, name, doc), do: File.write!(Path.join([dir, @slug, name]), Jason.encode!(doc))

  defp spawn_by_id(id),
    do: Enum.find(Instances.spawns(Instances.get(@slug), :normal), &(&1.id == id))

  defp spawn_ids, do: Enum.map(Instances.get(@slug)["spawns"], & &1["id"])

  describe "reading" do
    test "refuses what is not a change file, with the reason" do
      for {text, reason} <- [
            {"{", "not valid JSON"},
            {"{}", "not a bezgelor.holotable file"},
            {Jason.encode!(doc([], %{"version" => 2})), "version 2"},
            {String.duplicate(" ", 262_145), "larger than 256 KiB"}
          ] do
        assert {:error, message} = Holotable.decode(text)
        assert message =~ reason
      end
    end

    test "reads what it wrote" do
      document = doc([add()])
      assert Holotable.decode(Jason.encode!(document)) == {:ok, document}
    end
  end

  describe "checking" do
    test "a good document has no problems", %{instance: instance} do
      door = Enum.find(instance["doors"], & &1["creature_id"])

      changes = [
        add(),
        move(),
        %{
          "op" => "confirm",
          "kind" => "door",
          "was" => Map.take(door, ["creature_id", "position"]),
          "evidence" => evidence()
        },
        %{"op" => "note", "target" => "objective:321", "evidence" => %{"note" => "two totems"}}
      ]

      assert Holotable.problems(doc(changes), instance) == []
    end

    test "each kind of fault is refused with a message naming it", %{instance: instance} do
      set = add()["set"]

      cases = [
        {doc([add()], %{"instance" => "datascape"}), "it is for \"datascape\""},
        {doc([add()], %{"title" => " "}), "title"},
        {doc([]), "there are no changes"},
        {doc([add()], %{"extra" => 1}), "fields a change file does not"},
        {doc([add()], %{"videos" => [%{"id" => "v1", "url" => "http://example.com/a"}]}),
         "https link"},
        {doc([add()], %{"videos" => [%{"id" => "v1", "url" => "javascript:alert(1)"}]}),
         "https link"},
        {doc([%{"op" => "paint"}]), "unknown op"},
        {doc([add(%{"kind" => "dragon"})]), "kind must be"},
        {doc([add(%{"id" => "sk-tugga"})]), "id must look like"},
        {doc([add(%{"set" => Map.put(set, "mood", "grim")})]), "no field mood"},
        {doc([add(%{"set" => Map.put(set, "role", "wizard")})]), "role cannot be"},
        {doc([add(%{"set" => Map.delete(set, "creature_id")})]), "add needs creature_id"},
        {doc([add(%{"set" => Map.put(set, "creature_id", 999_999_999)})]), "does not exist"},
        {doc([add(%{"set" => Map.put(set, "position", [90_000.0, 0.0, 90_000.0])})]),
         "outside every map level"},
        {doc([add(%{"set" => Map.put(set, "position", [510.0, nil, -370.0])})]), "no height"},
        {doc([move(%{"id" => "sk-nobody"})]), "spawn sk-nobody is not there"},
        {doc([move(%{"was" => %{"position" => [1.0, 2.0, 3.0]}})]), "not [1.0, 2.0, 3.0]"},
        {doc([move(%{"was" => %{}})]), "was is missing position"},
        {doc([add(), add()]), "already there"},
        {doc([add(%{"evidence" => %{"seen" => "rumour"}})]), "reference, derived or guess"},
        {doc([add(%{"evidence" => %{"seen" => "derived"}})]), "a derived change needs a note"},
        {doc([add(%{"evidence" => %{"seen" => "reference"}})]), "needs a video link or a note"},
        {doc([add(%{"evidence" => evidence(%{"video" => "v9"})})]),
         "a video the file does not list"},
        {doc([add(%{"evidence" => evidence(%{"note" => String.duplicate("a", 501)})})]),
         "longer than 500"},
        {doc([%{"op" => "note", "evidence" => %{"note" => " "}}]), "a note needs words"}
      ]

      for {document, expected} <- cases do
        problems = Holotable.problems(document, instance)
        assert Enum.any?(problems, &(&1 =~ expected)), "#{expected}: #{inspect(problems)}"
      end
    end

    test "a document for no instance is refused" do
      assert Holotable.problems(doc([add()]), nil) == ["there is no such instance"]
    end

    test "the committed change files would all apply" do
      Application.delete_env(:bezgelor_data, :holotable_dir)

      for path <- Holotable.files() do
        assert {:ok, _} = Mix.Tasks.Bezgelor.Holotable.Check.check(path), path
      end
    end
  end

  describe "the server" do
    test "spawns an added creature, moves a moved one and omits a removed one", %{
      dir: dir,
      instance: instance
    } do
      victim = Enum.find(instance["spawns"], &(&1["id"] != "sk-tugga"))

      removal = %{
        "op" => "remove",
        "kind" => "spawn",
        "id" => victim["id"],
        "was" => Map.take(victim, ["position"]),
        "evidence" => evidence()
      }

      commit(dir, "2026-11-30-a.json", doc([add(), move(), removal]))
      Instances.reload()

      assert %{creature_id: @totem, position: {510.0, -978.86, -370.0}, role: "trash"} =
               spawn_by_id("ht-test-1")

      assert spawn_by_id("sk-tugga").position == {505.0, -978.86, -366.0}
      refute victim["id"] in spawn_ids()

      added = Enum.find(Instances.get(@slug)["spawns"], &(&1["id"] == "ht-test-1"))
      assert added["provenance"] == "reference"
      assert added["basis"] =~ "skullcano/2026-11-30-a.json"
      assert added["basis"] =~ "seen in a recorded run"
      assert Instances.validate(Instances.get(@slug)) == []
    end

    test "applies files in name order, so a later one builds on an earlier one", %{dir: dir} do
      later =
        move(%{
          "was" => %{"position" => [505.0, -978.86, -366.0]},
          "set" => %{"yaw" => 90.0, "position" => @tugga}
        })

      later =
        put_in(
          later,
          ["was", "yaw"],
          Enum.find(Instances.source(@slug)["spawns"], &(&1["id"] == "sk-tugga"))["yaw"]
        )

      commit(dir, "b.json", doc([later]))
      commit(dir, "a.json", doc([move()]))
      Instances.reload()

      assert spawn_by_id("sk-tugga").position == List.to_tuple(@tugga)
      assert_in_delta spawn_by_id("sk-tugga").yaw, :math.pi() / 2, 1.0e-9
    end

    test "skips a stale change and a missing height, and says why", %{
      dir: dir,
      instance: instance
    } do
      stale = move(%{"was" => %{"position" => [1.0, 2.0, 3.0]}})
      unplaced = add(%{"set" => %{"creature_id" => @totem, "position" => [510.0, nil, -370.0]}})
      document = doc([stale, unplaced, add(%{"id" => "ht-test-2"})])

      # The reasons the loader logs.
      assert {_, [{1, first}, {2, "it has no height"}]} =
               Holotable.apply_document(instance, document, "a.json")

      assert first =~ "position of spawn sk-tugga is"

      commit(dir, "a.json", document)
      Instances.reload()

      assert spawn_by_id("sk-tugga").position == List.to_tuple(@tugga)
      assert "ht-test-2" in spawn_ids()
      refute "ht-test-1" in spawn_ids()
    end

    test "ignores a file that cannot be read or belongs elsewhere", %{
      dir: dir,
      instance: instance
    } do
      File.write!(Path.join([dir, @slug, "a.json"]), "{")
      commit(dir, "b.json", doc([add()], %{"instance" => "datascape"}))

      Instances.reload()

      assert length(Instances.get(@slug)["spawns"]) == length(instance["spawns"])
    end

    test "changes and removes a door named by its creature and place", %{
      dir: dir,
      instance: instance
    } do
      [door | _] = instance["doors"]
      was = Map.take(door, ["creature_id", "position", "yaw"])

      turned = %{
        "op" => "update",
        "kind" => "door",
        "was" => was,
        "set" => %{"yaw" => 45},
        "evidence" => evidence()
      }

      commit(dir, "a.json", doc([turned]))
      Instances.reload()
      assert hd(Instances.get(@slug)["doors"])["yaw"] == 45

      gone = %{
        "op" => "remove",
        "kind" => "door",
        "was" => Map.put(was, "yaw", 45),
        "evidence" => evidence()
      }

      commit(dir, "b.json", doc([gone]))
      Instances.reload()
      assert length(Instances.get(@slug)["doors"]) == length(instance["doors"]) - 1
    end
  end

  describe "heights" do
    test "come from the nearest known position on the level", %{instance: instance} do
      assert {:ok, y, away} = Holotable.height_near(instance, 20, {508.0, -367.0})
      assert_in_delta y, -978.86, 3.0
      assert away < 2.0
    end

    test "are never invented", %{instance: instance} do
      assert Holotable.height_near(instance, 20, {-1_400.0, -1_200.0}) == :none
      # The right place, the wrong level.
      assert Holotable.height_near(instance, 73, {508.0, -367.0}) == :none
    end
  end

  describe "the summary" do
    test "calls a placement independent only when our layer was hidden", %{instance: instance} do
      confirm = fn hidden ->
        %{
          "op" => "confirm",
          "kind" => "spawn",
          "id" => "sk-tugga",
          "was" => %{"position" => @tugga},
          "evidence" => evidence(%{"layer_hidden" => hidden})
        }
      end

      onto = fn hidden ->
        add(%{
          "set" => %{"creature_id" => 24_493, "position" => [510.0, -900.0, -368.0]},
          "evidence" =>
            evidence(%{
              "layer_hidden" => hidden,
              "height_source" => "nearby",
              "height_from_m" => 12.5
            })
        })
      end

      hidden = Holotable.summary(doc([confirm.(true), onto.(true)]), instance)
      assert hidden =~ "Independent confirmations: 2"
      assert hidden =~ "Height borrowed from 12.5 m away"

      visible = Holotable.summary(doc([confirm.(false), onto.(false)]), instance)
      assert visible =~ "Independent confirmations: 0"
      assert visible =~ "Not independent: our layer was visible"

      # Something new agrees with nothing, whatever was hidden.
      assert Holotable.summary(doc([add()]), instance) =~ "Independent confirmations: 0"
    end

    test "says what moves how far, and keeps a stranger's words plain", %{instance: instance} do
      words = "<img src=x> [click](https://evil.example) @someone\n## heading"
      video = %{"id" => "v1", "url" => "https://www.youtube.com/watch?v=abc"}

      change =
        move(%{"evidence" => evidence(%{"note" => words, "video" => "v1", "seconds" => 214})})

      summary = Holotable.summary(doc([change], %{"videos" => [video]}), instance)

      assert summary =~ "moved 4.0 m (flat)"
      assert summary =~ "[source](https://www.youtube.com/watch?v=abc) at 3:34"
      refute summary =~ ~r/(?<!\\)<img/
      refute summary =~ "](https://evil"
      refute summary =~ "@someone"
      refute summary =~ "\n## heading"
    end
  end
end
