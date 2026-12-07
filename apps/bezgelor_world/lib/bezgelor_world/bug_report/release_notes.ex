defmodule BezgelorWorld.BugReport.ReleaseNotes do
  @moduledoc """
  The release notes shipped with the server: `apps/bezgelor_world/priv/release_notes.json`, read at
  compile time (a malformed file stops the build, with the reason from `Parser.parse/1`).

  One entry per release or deploy day, newest first:

      {"date": "2026-10-23", "title": "short plain title", "version": "1.1.0",
       "new": ["plain sentence", ...],
       "improved": [{"text": "plain sentence", "credit": "Reported by players"}],
       "fixed": ["plain sentence", ...],
       "known_issues": ["plain sentence", ...],
       "field_kit": {"version": "1.1.9", "fixed": ["plain sentence", ...]}}

  `version` and each section may be left out; an entry needs at least one item. The sections read
  New Features, Improvements, Fixes, then Known Issues: what still does not work in the release, one
  plain sentence each, without a "Known issue:" prefix (the heading says it; the News tab's plain
  lists, which have no headings, add it). The text is for
  players: plain sentences, no issue ids, commit hashes, code names or markup. The website's page
  (`/community/release-notes`) reads `sections`, `tools/release_notes.py` writes the same entries as
  `docs/players/release-notes.md`, and the News tab and `/c news` read them through
  `BezgelorWorld.BugReport.News`.
  """

  alias BezgelorWorld.BugReport.ReleaseNotes.Parser

  @path Path.expand("../../../priv/release_notes.json", __DIR__)
  @external_resource @path

  @entries (case Parser.parse(File.read!(@path)) do
              {:ok, entries} -> entries
              {:error, reason} -> raise ArgumentError, "#{@path}: #{reason}"
            end)

  @typedoc "One line of a section; `field_kit` is the add-on version it belongs to, or nil."
  @type item :: %{text: String.t(), credit: String.t() | nil, field_kit: String.t() | nil}

  @typedoc """
  A checked entry: `date` (ISO 8601), `title`, the release `version` if it has one, its non-empty
  `sections` in reading order, the same items as plain lines (`server`: the game's, `field_kit`: the
  add-on's), and the Field Kit version.
  """
  @type entry :: %{
          date: String.t(),
          title: String.t(),
          version: String.t() | nil,
          sections: [
            %{key: :new | :improved | :fixed | :known_issues, label: String.t(), items: [item()]}
          ],
          server: [String.t()],
          field_kit: [String.t()],
          field_kit_version: String.t() | nil
        }

  @doc "The shipped entries, newest first. Checked when this module compiles."
  @spec entries() :: [entry()]
  def entries, do: @entries

  @doc "Checks the JSON text of a release notes file (see `Parser.parse/1`)."
  defdelegate parse(json), to: Parser

  @doc "The entry's title, after its version when it has one."
  @spec heading(entry()) :: String.t()
  def heading(%{version: nil, title: title}), do: title
  def heading(%{version: version, title: title}), do: "#{version}: #{title}"

  @doc """
  The entry's plain body: each section that has items, its name and then one bullet a line
  ("Fixes:" then "- ..."). Older add-ons and `/c news` show this text.
  """
  @spec body(entry()) :: String.t()
  def body(entry) do
    entry.sections
    |> Enum.flat_map(fn s -> [s.label <> ":" | Enum.map(s.items, &("- " <> plain(&1)))] end)
    |> Enum.join("\n")
  end

  @doc "An item as one line of plain text, naming the Field Kit when it is the add-on's."
  @spec plain(item()) :: String.t()
  def plain(%{field_kit: nil} = item), do: Parser.line(item)
  def plain(%{field_kit: version} = item), do: "Field Kit #{version}: " <> Parser.line(item)
end
