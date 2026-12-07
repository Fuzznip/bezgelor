defmodule BezgelorWorld.FieldKit.ReleaseNotesTest do
  @moduledoc """
  The shipped release notes (apps/bezgelor_world/priv/release_notes.json): the real file is checked
  for the rules the players read it under, a malformed file is rejected, an entry shows only the
  sections that have items, and the entries merge with the notices newest first, at most eight.
  """
  use ExUnit.Case, async: true
  @moduletag :no_client_data

  alias BezgelorWorld.BugReport.ReleaseNotes.Parser
  alias BezgelorWorld.BugReport.{News, ReleaseNotes}

  @repo_root Path.expand("../../../../", __DIR__)

  defp entry(attrs) do
    Map.merge(
      %{
        "date" => "2026-10-23",
        "title" => "A release",
        "fixed" => ["A fix."]
      },
      attrs
    )
  end

  defp file(entries), do: Jason.encode!(entries)

  defp items(entry), do: Enum.flat_map(entry.sections, & &1.items)

  describe "the shipped file" do
    test "parses to its entries, newest first, one per date" do
      entries = ReleaseNotes.entries()
      assert [_ | _] = entries
      dates = Enum.map(entries, & &1.date)
      assert dates == Enum.sort(dates, :desc)
      assert dates == Enum.uniq(dates)
    end

    test "every date is ISO 8601 and every entry has items in the sections, in order" do
      for e <- ReleaseNotes.entries() do
        assert {:ok, _} = Date.from_iso8601(e.date)
        assert e.title != ""
        assert [_ | _] = e.sections

        keys = Enum.map(e.sections, & &1.key)
        assert keys == Enum.filter([:new, :improved, :fixed, :known_issues], &(&1 in keys))
        for s <- e.sections, do: assert(s.items != [])
        assert length(items(e)) == length(e.server) + length(e.field_kit)
      end
    end

    test "no entry carries markup, an issue id, a commit hash or a name we do not publish" do
      raw = File.read!(Path.join(@repo_root, "apps/bezgelor_world/priv/release_notes.json"))
      refute raw =~ ~r/[<>&]/
      refute raw =~ ~r/\b(bez|bz)-[0-9a-z]+\b/i
      refute raw =~ ~r/\b([c]laude|[a]nthropic|ai|llm|llms)\b/i

      for e <- ReleaseNotes.entries(),
          text <- [e.title | Enum.flat_map(items(e), &[&1.text | List.wrap(&1.credit)])] do
        assert {:ok, ^text} = Parser.check_text(text, "test")
      end
    end

    test "an entry with a Known Issues section keeps its known issues there, not in its other sections" do
      raw =
        Path.join(@repo_root, "apps/bezgelor_world/priv/release_notes.json")
        |> File.read!()
        |> Jason.decode!()

      with_known = Enum.filter(raw, &Map.has_key?(&1, "known_issues"))
      assert with_known != []

      for e <- with_known,
          key <- ["new", "improved", "fixed"],
          item <- Map.get(e, key, []) do
        text = if is_binary(item), do: item, else: item["text"]
        refute text =~ ~r/\Aknown issue/i, "#{e["date"]} #{key}: #{text}"
      end

      for e <- with_known, text <- e["known_issues"] do
        assert is_binary(text), "a known issue is plain text, without a credit"
        refute text =~ ~r/\Aknown issue/i, "the section's heading names it: #{text}"
      end
    end

    test "the newest Field Kit version is the add-on's own version" do
      toc = File.read!(Path.join(@repo_root, "addons/BezgelorFieldKit/toc.xml"))
      [_, toc_version] = Regex.run(~r/Version="([\d.]+)"/, toc)

      newest =
        ReleaseNotes.entries()
        |> Enum.find(& &1.field_kit_version)

      assert newest.field_kit_version == toc_version,
             "release_notes.json has Field Kit #{newest.field_kit_version} but the add-on is " <>
               "#{toc_version}: add the release's entry (AGENTS.md, Release notes)"
    end
  end

  describe "the Markdown page" do
    # docs/players/release-notes.md is written by tools/release_notes.py (python3 -I ... --check is the
    # byte-for-byte check); here its releases and items must be the file's, in the file's order.
    test "lists the file's releases and items in order (the page is stale otherwise)" do
      page = File.read!(Path.join(@repo_root, "docs/players/release-notes.md"))
      entries = ReleaseNotes.entries()

      headings = Regex.scan(~r/^## (.+)$/m, page, capture: :all_but_first) |> List.flatten()
      assert headings == Enum.map(entries, &"#{&1.date}: #{ReleaseNotes.heading(&1)}")

      bullets = Regex.scan(~r/^- (.+)$/m, page, capture: :all_but_first) |> List.flatten()

      assert bullets == Enum.flat_map(entries, fn e -> Enum.map(items(e), &ReleaseNotes.plain/1) end),
             "docs/players/release-notes.md is stale: run python3 -I tools/release_notes.py"

      refute page =~ "### Server"
    end
  end

  describe "malformed files are rejected" do
    test "not JSON, and not an array" do
      assert {:error, "not JSON" <> _} = ReleaseNotes.parse("[")
      assert {:error, "the file must hold a JSON array" <> _} = ReleaseNotes.parse("{}")
    end

    test "a missing or bad date" do
      assert {:error, reason} = ReleaseNotes.parse(file([entry(%{"date" => "23 Oct"})]))
      assert reason =~ "entry 1: date"
      assert {:error, _} = ReleaseNotes.parse(file([entry(%{"date" => "2026-02-30"})]))
      assert {:error, _} = ReleaseNotes.parse(file([Map.delete(entry(%{}), "date")]))
    end

    test "an entry with no items" do
      assert {:error, reason} = ReleaseNotes.parse(file([entry(%{"fixed" => []})]))
      assert reason =~ "at least one item"

      assert {:error, _} =
               ReleaseNotes.parse(
                 file([
                   entry(%{"fixed" => [], "field_kit" => %{"version" => "1.1.9", "fixed" => []}})
                 ])
               )
    end

    test "an unknown key, which is most likely a typo or the old layout" do
      for key <- ["fixd", "server"] do
        assert {:error, reason} = ReleaseNotes.parse(file([entry(%{key => ["x"]})]))
        assert reason =~ "unknown keys #{key}"
      end
    end

    test "markup in any text or credit" do
      for text <- ["Fixed <b>this</b>.", "Mining & crafting.", "A > B."] do
        assert {:error, reason} = ReleaseNotes.parse(file([entry(%{"fixed" => [text]})]))
        assert reason =~ "markup"

        item = %{"text" => "A fix.", "credit" => text}
        assert {:error, reason} = ReleaseNotes.parse(file([entry(%{"fixed" => [item]})]))
        assert reason =~ "markup"
      end
    end

    test "a credited item without its credit, or with another key" do
      for item <- [%{"text" => "A fix."}, %{"text" => "A fix.", "credit" => "x", "who" => "y"}] do
        assert {:error, _} = ReleaseNotes.parse(file([entry(%{"fixed" => [item]})]))
      end
    end

    test "an issue id, a commit hash, and the AI names" do
      assert {:error, r1} =
               ReleaseNotes.parse(file([entry(%{"fixed" => ["Fixed in bez-9l2w."]})]))

      assert r1 =~ "issue id"

      assert {:error, r2} =
               ReleaseNotes.parse(file([entry(%{"fixed" => ["Fixed in 7c415826."]})]))

      assert r2 =~ "commit hash"

      for word <- ["Cl" <> "aude", "Anthr" <> "opic", "an AI", "an LLM"] do
        assert {:error, r} =
                 ReleaseNotes.parse(file([entry(%{"fixed" => ["Written by #{word}."]})]))

        assert r =~ "a name we do not publish"
      end
    end

    test "a line break, surrounding spaces, an empty string" do
      assert {:error, _} = ReleaseNotes.parse(file([entry(%{"fixed" => ["one\ntwo"]})]))
      assert {:error, _} = ReleaseNotes.parse(file([entry(%{"fixed" => [" padded"]})]))
      assert {:error, _} = ReleaseNotes.parse(file([entry(%{"fixed" => [""]})]))
    end

    test "a version that is not x.y.z" do
      bad = entry(%{"field_kit" => %{"version" => "1.1", "fixed" => ["x"]}})
      assert {:error, reason} = ReleaseNotes.parse(file([bad]))
      assert reason =~ "is not x.y.z"
      assert {:error, _} = ReleaseNotes.parse(file([entry(%{"version" => "v1"})]))
    end

    test "entries out of order, or a repeated date" do
      newer = entry(%{"date" => "2026-10-23"})
      older = entry(%{"date" => "2026-10-22"})
      assert {:error, reason} = ReleaseNotes.parse(file([older, newer]))
      assert reason =~ "newest first"
      assert {:error, _} = ReleaseNotes.parse(file([newer, newer]))
      assert {:ok, [_, _]} = ReleaseNotes.parse(file([newer, older]))
    end
  end

  describe "sections" do
    test "a section may have as many items as the release needs" do
      many = for n <- 1..30, do: "Fix number #{n}."
      assert {:ok, [entry]} = Parser.parse(file([entry(%{"fixed" => many})]))
      assert length(items(entry)) == 30
    end

    test "only those with items appear, named, in reading order" do
      attrs = %{"new" => ["A feature."], "version" => "1.1.0"}
      assert {:ok, [e]} = ReleaseNotes.parse(file([entry(attrs)]))
      assert Enum.map(e.sections, & &1.label) == ["New Features", "Fixes"]
      assert e.server == ["A feature.", "A fix."]
      assert ReleaseNotes.heading(e) == "1.1.0: A release"
      assert ReleaseNotes.body(e) == "New Features:\n- A feature.\nFixes:\n- A fix."
    end

    test "a credit travels with its line" do
      item = %{"text" => "A fix.", "credit" => "Reported by players"}
      assert {:ok, [e]} = ReleaseNotes.parse(file([entry(%{"fixed" => [item]})]))
      assert e.server == ["A fix. (Reported by players)"]
      assert ReleaseNotes.body(e) == "Fixes:\n- A fix. (Reported by players)"
    end

    test "Known Issues comes after Fixes; its lines say what they are where no heading shows" do
      attrs = %{
        "version" => "1.1.4",
        "known_issues" => ["There is no fall damage yet."],
        "new" => ["A feature."]
      }

      assert {:ok, [e]} = ReleaseNotes.parse(file([entry(attrs)]))
      assert Enum.map(e.sections, & &1.label) == ["New Features", "Fixes", "Known Issues"]
      assert Enum.map(e.sections, & &1.key) == [:new, :fixed, :known_issues]

      assert [%{text: "There is no fall damage yet.", credit: nil, field_kit: nil}] =
               List.last(e.sections).items

      # The body and the Markdown page put it under its heading; the News tab's plain list has none.
      assert ReleaseNotes.body(e) ==
               "New Features:\n- A feature.\nFixes:\n- A fix.\nKnown Issues:\n- There is no fall damage yet."

      assert e.server == ["A feature.", "A fix.", "Known issue: There is no fall damage yet."]
    end

    test "an entry may hold only known issues; an empty Known Issues section is not shown" do
      assert {:ok, [only]} =
               ReleaseNotes.parse(
                 file([entry(%{"fixed" => [], "known_issues" => ["Lifts sit offset."]})])
               )

      assert Enum.map(only.sections, & &1.label) == ["Known Issues"]

      assert {:ok, [none]} = ReleaseNotes.parse(file([entry(%{"known_issues" => []})]))
      assert Enum.map(none.sections, & &1.label) == ["Fixes"]
      assert ReleaseNotes.body(none) == "Fixes:\n- A fix."
    end

    test "a known issue is checked like any other line" do
      assert {:error, reason} =
               ReleaseNotes.parse(file([entry(%{"known_issues" => ["Fixed <b>soon</b>."]})]))

      assert reason =~ "markup"
      assert {:error, _} = ReleaseNotes.parse(file([entry(%{"known_issue" => ["x"]})]))
    end

    test "the Field Kit's items join the same sections and say they are its own" do
      attrs = %{"field_kit" => %{"version" => "1.0.1", "new" => ["Connects."]}}
      assert {:ok, [e]} = ReleaseNotes.parse(file([entry(attrs)]))
      assert Enum.map(e.sections, & &1.label) == ["New Features", "Fixes"]
      assert e.field_kit == ["Connects."]
      assert e.field_kit_version == "1.0.1"

      assert ReleaseNotes.body(e) ==
               "New Features:\n- Field Kit 1.0.1: Connects.\nFixes:\n- A fix."
    end
  end

  describe "merge/3" do
    defp notice(id, date, title \\ nil) do
      %{id: id, title: title || "Notice #{id}", body: "Text #{id}.", date: date}
    end

    defp shipped(date, title \\ nil) do
      {:ok, [e]} =
        ReleaseNotes.parse(
          file([entry(%{"date" => date, "title" => title || "Shipped #{date}"})])
        )

      e
    end

    test "newest first across notices and shipped entries" do
      merged =
        News.merge(
          [notice(1, "2026-10-20"), notice(2, "2026-10-22")],
          [shipped("2026-10-23"), shipped("2026-10-21")],
          8
        )

      assert Enum.map(merged, & &1.date) == ~w(2026-10-23 2026-10-22 2026-10-21 2026-10-20)
    end

    test "on the same date a shipped entry comes before a notice" do
      [first, second] = News.merge([notice(5, "2026-10-23")], [shipped("2026-10-23")], 8)
      assert first.id == "release-2026-10-23"
      assert second.id == 5
    end

    test "at most max in all" do
      notices = for n <- 1..6, do: notice(n, "2026-10-#{String.pad_leading("#{n}", 2, "0")}")
      shipped = [shipped("2026-10-23"), shipped("2026-10-22"), shipped("2026-10-21")]
      merged = News.merge(notices, shipped, 8)
      assert length(merged) == 8
      assert hd(merged).date == "2026-10-23"
    end

    test "a shipped entry has its parts and the body; a notice has empty parts" do
      [s, n] = News.merge([notice(3, "2026-10-20")], [shipped("2026-10-21")], 8)

      assert %{server: ["A fix."], field_kit: [], field_kit_version: nil} = s
      assert s.body == "Fixes:\n- A fix."
      assert %{server: [], field_kit: [], field_kit_version: nil, body: "Text 3."} = n
      assert %{id: 3, title: "Notice 3", date: "2026-10-20"} = n
    end
  end
end
