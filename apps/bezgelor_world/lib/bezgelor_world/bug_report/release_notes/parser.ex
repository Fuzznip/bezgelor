defmodule BezgelorWorld.BugReport.ReleaseNotes.Parser do
  @moduledoc """
  Reads and checks `priv/release_notes.json` (`BezgelorWorld.BugReport.ReleaseNotes`). Used at compile
  time for the shipped file and by the tests for malformed files, so it depends on nothing else of
  the server.
  """

  # The sections of an entry, in the order players read them. Known Issues lists what still does not
  # work, after the fixes; an entry without it reads as before.
  @sections [
    new: "New Features",
    improved: "Improvements",
    fixed: "Fixes",
    known_issues: "Known Issues"
  ]
  @section_keys Enum.map(@sections, fn {key, _} -> Atom.to_string(key) end)
  @keys ["date", "title", "version", "field_kit" | @section_keys]
  @field_kit_keys ["version" | @section_keys]
  @item_keys ["text", "credit"]
  @max_text 240

  @doc "Parses the JSON text of a release notes file: `{:ok, entries}` (checked, newest first) or `{:error, reason}`."
  def parse(json) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, list} when is_list(list) -> check_all(list)
      {:ok, _not_a_list} -> {:error, "the file must hold a JSON array of entries"}
      {:error, %Jason.DecodeError{} = e} -> {:error, "not JSON: #{Exception.message(e)}"}
    end
  end

  defp check_all(list) do
    with {:ok, entries} <- check_entries(list, 1, []),
         :ok <- check_order(entries) do
      {:ok, entries}
    end
  end

  defp check_entries([], _n, acc), do: {:ok, Enum.reverse(acc)}

  defp check_entries([raw | rest], n, acc) do
    case check_entry(raw) do
      {:ok, entry} -> check_entries(rest, n + 1, [entry | acc])
      {:error, reason} -> {:error, "entry #{n}: #{reason}"}
    end
  end

  defp check_order(entries) do
    dates = Enum.map(entries, & &1.date)

    if dates == Enum.sort(dates, :desc) and dates == Enum.uniq(dates) do
      :ok
    else
      {:error, "the entries must be newest first, one per date"}
    end
  end

  defp check_entry(%{} = raw) do
    with :ok <- known_keys(raw, @keys, "entry"),
         {:ok, date} <- check_date(raw["date"]),
         {:ok, title} <- check_text(raw["title"], "title"),
         {:ok, version} <- check_optional_version(raw["version"]),
         {:ok, own} <- check_sections(raw, nil),
         {:ok, kit, kit_version} <- check_field_kit(Map.get(raw, "field_kit")),
         :ok <- at_least_one(own, kit) do
      {:ok,
       %{
         date: date,
         title: title,
         version: version,
         sections: sections(own, kit),
         server: lines(own),
         field_kit: lines(kit),
         field_kit_version: kit_version
       }}
    end
  end

  defp check_entry(_), do: {:error, "an entry must be a JSON object"}

  # The items of each section found in `map`, as `%{key => [item]}`; `kit` is the Field Kit version
  # the items belong to (nil for the game's own).
  defp check_sections(map, kit) do
    Enum.reduce_while(@sections, {:ok, %{}}, fn {key, _label}, {:ok, acc} ->
      name = Atom.to_string(key)

      case check_items(Map.get(map, name, []), name, kit) do
        {:ok, items} -> {:cont, {:ok, Map.put(acc, key, items)}}
        error -> {:halt, error}
      end
    end)
  end

  # Only the sections that have items, in order.
  defp sections(own, kit) do
    for {key, label} <- @sections,
        items = Map.get(own, key, []) ++ Map.get(kit, key, []),
        items != [] do
      %{key: key, label: label, items: items}
    end
  end

  # The same items as plain lines in section order (the News tab's lists), credits in brackets. The
  # News tab draws these lists without section headings, so a known issue says what it is.
  defp lines(by_section) do
    for {key, _} <- @sections, item <- Map.get(by_section, key, []), do: list_line(key, item)
  end

  defp list_line(:known_issues, item), do: "Known issue: " <> line(item)
  defp list_line(_key, item), do: line(item)

  @doc "An item as one line of plain text: its text, with the credit in brackets."
  def line(%{text: text, credit: nil}), do: text
  def line(%{text: text, credit: credit}), do: "#{text} (#{credit})"

  defp known_keys(map, allowed, where) do
    case Map.keys(map) -- allowed do
      [] -> :ok
      unknown -> {:error, "#{where} has unknown keys #{Enum.join(unknown, ", ")}"}
    end
  end

  defp check_date(date) when is_binary(date) do
    case Date.from_iso8601(date) do
      {:ok, _} -> {:ok, date}
      _ -> bad_date(date)
    end
  end

  defp check_date(date), do: bad_date(date)

  defp bad_date(date), do: {:error, "date #{inspect(date)} is not an ISO 8601 date (YYYY-MM-DD)"}

  defp check_field_kit(nil), do: {:ok, %{}, nil}

  defp check_field_kit(%{} = part) do
    with :ok <- known_keys(part, @field_kit_keys, "field_kit"),
         {:ok, version} <- check_version(part["version"], "field_kit version"),
         {:ok, by_section} <- check_sections(part, version) do
      {:ok, by_section, version}
    end
  end

  defp check_field_kit(_), do: {:error, "field_kit must be an object"}

  defp check_optional_version(nil), do: {:ok, nil}
  defp check_optional_version(version), do: check_version(version, "version")

  defp check_version(version, where) when is_binary(version) do
    if version =~ ~r/\A\d+\.\d+\.\d+\z/,
      do: {:ok, version},
      else: {:error, "#{where} #{inspect(version)} is not x.y.z"}
  end

  defp check_version(version, where), do: {:error, "#{where} #{inspect(version)} is not x.y.z"}

  defp check_items(items, _where, _kit) when not is_list(items),
    do: {:error, "items must be a list"}

  defp check_items(items, where, kit) do
    items
    |> Enum.reduce_while({:ok, []}, fn item, {:ok, acc} ->
      case check_item(item, where, kit) do
        {:ok, checked} -> {:cont, {:ok, [checked | acc]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      error -> error
    end
  end

  # An item is its text, or `{"text": ..., "credit": ...}` when it names who it came from.
  defp check_item(%{} = item, where, kit) do
    with :ok <- known_keys(item, @item_keys, where),
         {:ok, text} <- check_text(item["text"], where),
         {:ok, credit} <- check_text(item["credit"], where <> " credit") do
      {:ok, %{text: text, credit: credit, field_kit: kit}}
    end
  end

  defp check_item(item, where, kit) do
    with {:ok, text} <- check_text(item, where) do
      {:ok, %{text: text, credit: nil, field_kit: kit}}
    end
  end

  defp at_least_one(own, kit) do
    if Enum.all?(Map.values(own) ++ Map.values(kit), &(&1 == [])),
      do: {:error, "an entry needs at least one item"},
      else: :ok
  end

  @doc """
  Plain text for players: non-empty, one line, no markup, no issue ids, no commit hashes and no
  names we do not publish. Returns `{:ok, text}` or `{:error, reason}`.
  """
  def check_text(text, where) when is_binary(text) do
    cond do
      String.trim(text) == "" ->
        {:error, "empty text in #{where}"}

      text != String.trim(text) ->
        {:error, "text with surrounding spaces in #{where}: #{inspect(text)}"}

      String.length(text) > @max_text ->
        {:error, "text longer than #{@max_text} characters in #{where}"}

      String.contains?(text, ["\n", "\r", "\t"]) ->
        {:error, "text with a line break in #{where}"}

      String.match?(text, ~r/[<>&]/) ->
        {:error, "markup characters in #{where}: #{inspect(text)}"}

      String.match?(text, ~r/\b(bez|bz)-[0-9a-z]+\b/i) ->
        {:error, "an issue id in #{where}: #{inspect(text)}"}

      hash_like?(text) ->
        {:error, "a commit hash in #{where}: #{inspect(text)}"}

      String.match?(text, ~r/\b([c]laude|[a]nthropic|ai|llm|llms)\b/i) ->
        {:error, "a name we do not publish in #{where}: #{inspect(text)}"}

      true ->
        {:ok, text}
    end
  end

  def check_text(text, where), do: {:error, "#{where} must be text, got #{inspect(text)}"}

  # A word of 7 to 40 lowercase hex digits with both a digit and a letter (a commit abbreviation).
  defp hash_like?(text) do
    text
    |> String.split(~r/[^0-9A-Za-z]+/, trim: true)
    |> Enum.any?(fn w ->
      String.match?(w, ~r/\A[0-9a-f]{7,40}\z/) and String.match?(w, ~r/\d/) and
        String.match?(w, ~r/[a-f]/)
    end)
  end
end
