defmodule BezgelorData.Holotable do
  @moduledoc """
  Holotable change files (`docs/design/holotable.md`): reading, checking,
  applying and summarising them.

  A change file proposes placements for one instance. Files live at
  `priv/data/instances/holotable/<slug>/*.json`; `BezgelorData.Instances`
  applies them, in name order, to the instance it reads. A change that names
  something that is not there, or whose `was` no longer matches, is skipped and
  logged: nothing is overwritten silently.

  Documents are the decoded JSON (string keys).
  """

  require Logger

  alias BezgelorData.{DataDir, InstanceMaps, Names, Store}

  @format "bezgelor.holotable"
  @version 1
  @settings_file "designed_holotable.json"

  @ops ~w(add update remove confirm note)
  @kinds ~w(spawn door)
  @seen ~w(reference derived guess)
  @height_sources ~w(nearby typed none)
  @lists %{"spawn" => "spawns", "door" => "doors"}
  @fields %{
    "spawn" => ~w(creature_id position yaw role encounter pack entity_type),
    "door" => ~w(creature_id position yaw opens_on_objective)
  }
  @evidence ~w(seen video seconds note layer_hidden height_source height_from_m)
  # Positions and facings in the instance files carry two decimals.
  @tolerance 0.011

  @doc "The values Holotable uses (`designed_holotable.json`)."
  @spec settings() :: map()
  def settings do
    case :persistent_term.get({__MODULE__, :settings}, nil) do
      nil ->
        doc = DataDir.resolve(@settings_file) |> File.read!() |> Jason.decode!()
        :persistent_term.put({__MODULE__, :settings}, doc)
        doc

      doc ->
        doc
    end
  end

  def format, do: @format
  def version, do: @version
  def fields(kind), do: Map.fetch!(@fields, kind)

  # -- files ---------------------------------------------------------------------

  @doc "Where committed change files live (`:holotable_dir` overrides, for tests)."
  @spec dir() :: String.t()
  def dir do
    Application.get_env(:bezgelor_data, :holotable_dir) ||
      Application.app_dir(:bezgelor_data, "priv/data/instances/holotable")
  end

  @doc "The committed change files, of one instance or of all, in the order they apply."
  @spec files(String.t()) :: [String.t()]
  def files(slug \\ "*"),
    do: dir() |> Path.join("#{slug}/*.json") |> Path.wildcard() |> Enum.sort()

  @doc "A change file's text as a document, or why it cannot be read. Does not check its changes."
  @spec decode(binary()) :: {:ok, map()} | {:error, String.t()}
  def decode(text) when is_binary(text) do
    limit = settings()["limits"]["file_bytes"]

    cond do
      byte_size(text) > limit ->
        {:error, "the file is larger than #{div(limit, 1024)} KiB"}

      true ->
        case Jason.decode(text) do
          {:ok, %{"format" => @format, "version" => @version, "changes" => changes} = doc}
          when is_list(changes) ->
            {:ok, doc}

          {:ok, %{"format" => @format, "version" => version}} when version != @version ->
            {:error, "version #{inspect(version)} is not one this server knows (#{@version})"}

          {:ok, _} ->
            {:error, "not a #{@format} file"}

          {:error, _} ->
            {:error, "not valid JSON"}
        end
    end
  end

  # -- applying ------------------------------------------------------------------

  @doc "The instance with its committed change files applied; skipped changes are logged."
  @spec apply_files(map()) :: map()
  def apply_files(%{"slug" => slug} = instance) do
    Enum.reduce(files(slug), instance, fn path, instance ->
      name = "#{slug}/#{Path.basename(path)}"

      with {:ok, text} <- File.read(path),
           {:ok, %{"instance" => ^slug} = doc} <- decode(text) do
        {instance, skipped} = apply_document(instance, doc, name)

        for {index, why} <- skipped,
            do: Logger.warning("[Holotable] #{name}: change #{index} skipped: #{why}")

        instance
      else
        other ->
          Logger.warning("[Holotable] #{name} not applied: #{describe(other)}")
          instance
      end
    end)
  end

  def apply_files(instance), do: instance

  defp describe({:error, why}), do: inspect(why)
  defp describe({:ok, doc}), do: "it is for #{inspect(doc["instance"])}"

  @doc """
  The instance with a document's changes applied in order, and the changes that
  could not be, as `{number, reason}` (the first change is 1). `file` names the
  document in the basis of what it places.
  """
  @spec apply_document(map(), map(), String.t()) :: {map(), [{pos_integer(), String.t()}]}
  def apply_document(instance, doc, file) do
    videos = videos(doc)

    {instance, skipped} =
      doc["changes"]
      |> Enum.with_index(1)
      |> Enum.reduce({instance, []}, fn {change, number}, {instance, skipped} ->
        case change_problems(change, videos) do
          [] ->
            case apply_change(instance, change, file, videos) do
              {:ok, instance} -> {instance, skipped}
              {:error, why} -> {instance, [{number, why} | skipped]}
            end

          [why | _] ->
            {instance, [{number, why} | skipped]}
        end
      end)

    {instance, Enum.reverse(skipped)}
  end

  defp apply_change(instance, %{"op" => "note"}, _file, _videos), do: {:ok, instance}

  defp apply_change(
         instance,
         %{"op" => "add", "kind" => kind, "set" => set} = change,
         file,
         videos
       ) do
    list = instance[@lists[kind]] || []

    cond do
      not placed?(set["position"]) ->
        {:error, "it has no height"}

      kind == "spawn" and Enum.any?(list, &(&1["id"] == change["id"])) ->
        {:error, "a spawn called #{change["id"]} is already there"}

      kind == "door" and find(list, kind, change["id"], set) != nil ->
        {:error, "that door is already there"}

      true ->
        entry =
          set
          |> Map.merge(provenance(change, file, videos))
          |> then(
            &if kind == "spawn",
              do: &1 |> Map.put("id", change["id"]) |> with_entity_type(),
              else: &1
          )

        {:ok, Map.put(instance, @lists[kind], list ++ [entry])}
    end
  end

  defp apply_change(instance, %{"op" => op, "kind" => kind} = change, file, videos) do
    list = instance[@lists[kind]] || []
    was = change["was"] || %{}

    case find(list, kind, change["id"], was) do
      nil ->
        {:error, "#{target_name(change)} is not there"}

      index ->
        entry = Enum.at(list, index)

        case Enum.find(was, fn {field, value} -> not same?(entry[field], value) end) do
          {field, value} ->
            {:error,
             "#{field} of #{target_name(change)} is #{inspect(entry[field])} now, not #{inspect(value)}"}

          nil ->
            case op do
              "confirm" ->
                {:ok, instance}

              "remove" ->
                {:ok, Map.put(instance, @lists[kind], List.delete_at(list, index))}

              "update" ->
                if Map.has_key?(change["set"], "position") and
                     not placed?(change["set"]["position"]) do
                  {:error, "it has no height"}
                else
                  updated =
                    entry
                    |> Map.merge(change["set"])
                    |> Map.merge(provenance(change, file, videos))

                  {:ok, Map.put(instance, @lists[kind], List.replace_at(list, index, updated))}
                end
            end
        end
    end
  end

  # A spawn is named by its id; a door has none, so by its creature and where it stood.
  defp find(list, "spawn", id, _was), do: Enum.find_index(list, &(&1["id"] == id))

  defp find(list, "door", _id, %{"creature_id" => creature, "position" => position}),
    do:
      Enum.find_index(
        list,
        &(same?(&1["creature_id"], creature) and same?(&1["position"], position))
      )

  defp find(_list, _kind, _id, _was), do: nil

  defp target_name(%{"kind" => "spawn", "id" => id}), do: "spawn #{id}"

  defp target_name(%{"kind" => "door", "was" => %{"creature_id" => id}}),
    do: "door #{inspect(id)}"

  defp target_name(%{"kind" => kind}), do: "that #{kind}"

  defp same?(a, b) when is_number(a) and is_number(b), do: abs(a - b) <= @tolerance

  defp same?(a, b) when is_list(a) and is_list(b),
    do: length(a) == length(b) and Enum.zip(a, b) |> Enum.all?(fn {x, y} -> same?(x, y) end)

  defp same?(a, b), do: a == b

  defp placed?([x, y, z]), do: is_number(x) and is_number(y) and is_number(z)
  defp placed?(_), do: false

  defp provenance(%{"evidence" => evidence}, file, videos) do
    source =
      case videos[evidence["video"]] do
        nil -> nil
        url -> "#{url}#{timestamp(evidence["seconds"])}"
      end

    basis =
      ["Holotable change #{file}", evidence["note"], source]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join(": ")

    %{"provenance" => evidence["seen"], "basis" => basis}
  end

  @doc "`\" at 3:34\"` for 214 seconds, \"\" without a time."
  def timestamp(seconds) when is_integer(seconds),
    do: " at #{div(seconds, 60)}:#{String.pad_leading(to_string(rem(seconds, 60)), 2, "0")}"

  def timestamp(_), do: ""

  # The kind of unit the server creates: the creature's own, as for the designed spawns
  # (`entity_types` in the settings), unless the change says.
  defp with_entity_type(%{"entity_type" => type} = entry) when is_integer(type), do: entry

  defp with_entity_type(entry) do
    id =
      case entry["creature_id"] do
        %{} = ids -> ids["normal"] || ids["veteran"]
        id -> id
      end

    rules = settings()["entity_types"]

    with {:ok, creature} <- Store.get(:creatures, id),
         raw = Map.get(creature, :creation_type, 0),
         type = Map.get(rules["captured"], to_string(raw), raw),
         true <- type in rules["unit"] and type != 0 do
      Map.put(entry, "entity_type", type)
    else
      _ -> entry
    end
  end

  # -- checking ------------------------------------------------------------------

  @doc """
  Everything wrong with a document against the instance it names (without that
  document applied): `[]` when the server would apply all of it.
  """
  @spec problems(map(), map() | nil) :: [String.t()]
  def problems(_doc, nil), do: ["there is no such instance"]

  def problems(doc, instance) do
    case document_problems(doc, instance) do
      [] ->
        videos = videos(doc)

        shape =
          doc["changes"]
          |> Enum.with_index(1)
          |> Enum.flat_map(fn {change, number} ->
            case change_problems(change, videos) do
              [] -> Enum.map(data_problems(change, instance), &"change #{number}: #{&1}")
              problems -> Enum.map(problems, &"change #{number}: #{&1}")
            end
          end)

        {_instance, skipped} = apply_document(instance, doc, "check")

        unapplied =
          for {number, why} <- skipped,
              not Enum.any?(shape, &String.starts_with?(&1, "change #{number}:")),
              do: "change #{number}: #{why}"

        shape ++ unapplied

      problems ->
        problems
    end
  end

  defp document_problems(doc, instance) do
    limits = settings()["limits"]
    changes = doc["changes"]
    videos = doc["videos"] || []

    [
      {doc["format"] == @format, "format is not #{@format}"},
      {doc["version"] == @version, "version is not #{@version}"},
      {doc["instance"] == instance["slug"],
       "it is for #{inspect(doc["instance"])}, not #{instance["slug"]}"},
      {text?(doc["title"], limits["title"]),
       "the title must be 1 to #{limits["title"]} characters"},
      {is_list(changes) and changes != [], "there are no changes"},
      {not is_list(changes) or length(changes) <= limits["changes"],
       "more than #{limits["changes"]} changes"},
      {is_list(videos) and length(videos) <= limits["videos"],
       "more than #{limits["videos"]} videos"},
      {is_list(videos) and Enum.all?(videos, &video?/1),
       "every video needs an id and an https link"},
      {Map.keys(doc) -- ~w(format version instance title videos changes) == [],
       "it has fields a change file does not"}
    ]
    |> Enum.reject(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
  end

  defp video?(%{"id" => id, "url" => url}) when is_binary(id) and is_binary(url), do: https?(url)
  defp video?(_), do: false

  @doc "Whether a link may be stored: an `https` URL with a host."
  def https?(url) when is_binary(url) and byte_size(url) <= 500 do
    case URI.new(url) do
      {:ok, %URI{scheme: "https", host: host}} when is_binary(host) and host != "" -> true
      _ -> false
    end
  end

  def https?(_), do: false

  @doc "A document's well-formed videos, `%{id => url}`."
  @spec videos(map()) :: %{String.t() => String.t()}
  def videos(%{"videos" => videos}) when is_list(videos),
    do:
      for(%{"id" => id, "url" => url} = video <- videos, video?(video), into: %{}, do: {id, url})

  def videos(_), do: %{}

  defp text?(value, limit),
    do: is_binary(value) and String.trim(value) != "" and String.length(value) <= limit

  @doc """
  What is wrong with one change's shape, whatever the instance holds (`videos`:
  the document's, by id).
  """
  @spec change_problems(term(), map()) :: [String.t()]
  def change_problems(%{"op" => op} = change, videos) when op in @ops do
    kind = change["kind"]

    cond do
      op == "note" ->
        note_problems(change, videos)

      kind not in @kinds ->
        ["kind must be spawn or door"]

      true ->
        placement_problems(change, op, kind) ++ evidence_problems(change["evidence"], videos)
    end
  end

  def change_problems(%{"op" => op}, _), do: ["unknown op #{inspect(op)}"]
  def change_problems(_, _), do: ["it is not a change"]

  defp placement_problems(change, op, kind) do
    set = change["set"]
    was = change["was"]

    allowed =
      ~w(op kind id evidence map_zone_id) ++
        if(op in ~w(add update), do: ["set"], else: []) ++ if(op == "add", do: [], else: ["was"])

    unknown =
      for field <- Map.keys(change) -- allowed, do: "#{op} has no field #{field}"

    id =
      cond do
        kind == "door" ->
          []

        op == "add" and not new_id?(change["id"]) ->
          ["a new spawn's id must look like ht-abc123-1"]

        not is_binary(change["id"]) ->
          ["it names no spawn"]

        true ->
          []
      end

    body =
      case op do
        "add" ->
          field_problems(set, kind) ++
            for field <- ~w(creature_id position),
                not (is_map(set) and Map.has_key?(set, field)),
                do: "add needs #{field}"

        "update" ->
          field_problems(set, kind) ++
            cond do
              not is_map(was) ->
                ["update needs was"]

              not is_map(set) ->
                []

              missing = Enum.find(Map.keys(set), &(not Map.has_key?(was, &1))) ->
                ["was is missing #{missing}"]

              true ->
                []
            end

        _ ->
          if is_map(was) and Map.has_key?(was, "position"),
            do: [],
            else: ["#{op} needs was with the position"]
      end

    door =
      if kind == "door" and op != "add" and not (is_map(was) and Map.has_key?(was, "creature_id")),
        do: ["was must name the door's creature_id"],
        else: []

    unknown ++ id ++ body ++ door
  end

  defp new_id?(id), do: is_binary(id) and Regex.match?(~r/\Aht-[a-z0-9-]{1,40}\z/, id)

  defp field_problems(set, kind) when is_map(set) and map_size(set) > 0 do
    Enum.flat_map(set, fn {field, value} ->
      cond do
        field not in @fields[kind] -> ["a #{kind} has no field #{field}"]
        valid?(field, value) -> []
        true -> ["#{field} cannot be #{inspect(value)}"]
      end
    end)
  end

  defp field_problems(_, _), do: ["set is empty"]

  defp valid?("creature_id", id) when is_integer(id), do: id > 0

  defp valid?("creature_id", %{} = ids),
    do:
      map_size(ids) > 0 and
        Enum.all?(ids, fn {k, v} -> k in ~w(normal veteran) and is_integer(v) and v > 0 end)

  # A missing height is a kept draft that cannot be applied, not a malformed one.
  defp valid?("position", [x, y, z]),
    do: coordinate?(x) and (is_nil(y) or coordinate?(y)) and coordinate?(z)

  defp valid?("yaw", yaw), do: is_number(yaw) and abs(yaw) <= 360
  defp valid?("role", role), do: is_nil(role) or role in settings()["roles"]
  defp valid?("encounter", value), do: is_nil(value) or text?(value, 60)
  defp valid?("pack", value), do: is_nil(value) or text?(value, 60)
  defp valid?("entity_type", type), do: type in settings()["entity_types"]["unit"]
  defp valid?("opens_on_objective", id), do: is_nil(id) or (is_integer(id) and id > 0)
  defp valid?(_, _), do: false

  defp coordinate?(n), do: is_number(n) and abs(n) <= 100_000

  defp evidence_problems(%{} = evidence, videos) do
    limit = settings()["limits"]["note"]
    note = evidence["note"]
    video = evidence["video"]

    [
      {Map.keys(evidence) -- @evidence == [], "evidence has fields it does not know"},
      {evidence["seen"] in @seen, "evidence.seen must be reference, derived or guess"},
      {is_nil(note) or (is_binary(note) and String.length(note) <= limit),
       "the note is longer than #{limit} characters"},
      {is_nil(video) or Map.has_key?(videos, video), "it names a video the file does not list"},
      {is_nil(evidence["seconds"]) or
         (is_integer(evidence["seconds"]) and evidence["seconds"] >= 0),
       "seconds must be a whole number"},
      {evidence["layer_hidden"] in [nil, true, false], "layer_hidden must be true or false"},
      {evidence["height_source"] in [nil | @height_sources],
       "height_source must be nearby, typed or none"},
      {is_nil(evidence["height_from_m"]) or is_number(evidence["height_from_m"]),
       "height_from_m must be a number"},
      {evidence["seen"] != "reference" or Map.has_key?(videos, video) or
         (is_binary(note) and String.trim(note) != ""),
       "a reference change needs a video link or a note naming the source"},
      {evidence["seen"] != "derived" or (is_binary(note) and String.trim(note) != ""),
       "a derived change needs a note saying what it was worked out from"}
    ]
    |> Enum.reject(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
  end

  defp evidence_problems(_, _), do: ["it has no evidence"]

  defp note_problems(change, videos) do
    unknown =
      for field <- Map.keys(change) -- ~w(op id target map_zone_id position evidence),
          do: "note has no field #{field}"

    evidence = change["evidence"]

    text =
      if is_map(evidence) and is_binary(evidence["note"]) and String.trim(evidence["note"]) != "",
        do: [],
        else: ["a note needs words"]

    place =
      if is_nil(change["position"]) or valid?("position", change["position"]),
        do: [],
        else: ["position cannot be that"]

    unknown ++
      text ++ place ++ evidence_problems(Map.put_new(evidence || %{}, "seen", "guess"), videos)
  end

  # What only the game's data can say: the creature exists and the place is on a map.
  defp data_problems(%{"set" => set}, instance) when is_map(set) do
    creature =
      if DataDir.available?() do
        for id <- creature_ids(set["creature_id"]),
            match?(:error, Store.get(:creatures, id)),
            do: "creature #{id} does not exist"
      else
        []
      end

    place =
      case set["position"] do
        [x, _, z] ->
          levels = InstanceMaps.levels(instance["world_id"])

          if levels == [] or Enum.any?(levels, &on?(&1, {x, z})),
            do: [],
            else: ["(#{x}, #{z}) is outside every map level of the instance"]

        _ ->
          []
      end

    creature ++ place
  end

  defp data_problems(_, _), do: []

  defp on?(level, point) do
    {u, v} = InstanceMaps.to_image(level, point)
    u >= 0 and u <= 1 and v >= 0 and v <= 1
  end

  defp creature_ids(id) when is_integer(id), do: [id]
  defp creature_ids(%{} = ids), do: Map.values(ids)
  defp creature_ids(_), do: []

  # -- heights -------------------------------------------------------------------

  @doc """
  The height of the nearest known position within `height_radius_m` of `{x, z}`
  on a level: what the instance places there, and the client's world locations.
  `{:ok, y, metres_away}` or `:none`. A height is never invented.
  """
  @spec height_near(map(), non_neg_integer(), {number(), number()}) ::
          {:ok, number(), float()} | :none
  def height_near(%{"world_id" => world_id} = instance, level_id, {x, z}) do
    radius = settings()["height_radius_m"]

    known =
      Enum.flat_map(~w(spawns doors objectives), fn key ->
        for %{"position" => [_, y, _] = position} <- instance[key] || [],
            is_number(y),
            do: position
      end) ++
        Enum.map(
          BezgelorData.world_locations_for_world(world_id),
          &[&1.position0, &1.position1, &1.position2]
        )

    near =
      for [px, py, pz] <- known,
          distance = :math.sqrt((px - x) ** 2 + (pz - z) ** 2),
          distance <= radius,
          do: {distance, py, {px, py, pz}}

    near
    |> Enum.sort()
    |> Enum.find(fn {_, _, position} -> level_or_main(world_id, position) == level_id end)
    |> case do
      {distance, y, _} -> {:ok, y, Float.round(distance / 1, 1)}
      nil -> :none
    end
  end

  # A position whose level is unknown counts for the main level, where it is drawn.
  defp level_or_main(world_id, position) do
    case InstanceMaps.level_of(world_id, position) do
      {:ok, id} -> id
      :unknown -> with [%{id: id} | _] <- InstanceMaps.levels(world_id), do: id
    end
  end

  # -- summary -------------------------------------------------------------------

  @doc """
  What a reviewer reads, as Markdown: each change, how far something moved, its
  source, and whether it is independent evidence (made with our layer hidden and
  landing on what the server already has).
  """
  @spec summary(map(), map()) :: String.t()
  def summary(doc, instance) do
    videos = videos(doc)
    changes = doc["changes"]
    counts = Enum.frequencies_by(changes, & &1["op"])

    head =
      for {op, word} <- [
            {"add", "added"},
            {"update", "changed"},
            {"remove", "removed"},
            {"confirm", "confirmed"},
            {"note", "noted"}
          ],
          n = counts[op],
          do: "#{n} #{word}"

    lines =
      changes
      |> Enum.with_index(1)
      |> Enum.map(fn {change, number} -> "#{number}. " <> line(change, instance, videos) end)

    independent = Enum.count(changes, &(independent(&1, instance) == true))

    """
    ## Holotable: #{doc["title"]}

    Instance: #{instance["name"] || doc["instance"]}. #{Enum.join(head, ", ")}. Independent confirmations: #{independent}.

    #{Enum.join(lines, "\n")}
    """
  end

  defp line(%{"op" => "note"} = change, _instance, videos),
    do:
      "Note#{if change["target"], do: " on #{change["target"]}"}: #{escape(change["evidence"]["note"])}#{source(change["evidence"], videos)}"

  defp line(%{"op" => op, "kind" => kind} = change, instance, videos) do
    set = change["set"] || %{}
    was = change["was"] || %{}
    evidence = change["evidence"] || %{}

    creature =
      set["creature_id"] || was["creature_id"] || current(instance, change)["creature_id"]

    subject = "#{kind} #{change["id"]} #{creature_text(creature)}" |> String.replace("  ", " ")

    what =
      case op do
        "add" -> "Add #{subject} at #{position_text(set["position"])}"
        "update" -> "Change #{subject}: #{changed(set, was)}"
        "remove" -> "Remove #{subject} from #{position_text(was["position"])}"
        "confirm" -> "Confirm #{subject} at #{position_text(was["position"])}"
      end

    height =
      cond do
        op in ~w(add update) and Map.has_key?(set, "position") and not placed?(set["position"]) ->
          " **No height: it cannot be applied.**"

        evidence["height_source"] == "nearby" and is_number(evidence["height_from_m"]) ->
          " Height borrowed from #{evidence["height_from_m"]} m away."

        true ->
          ""
      end

    agreement =
      case independent(change, instance) do
        true -> " **Independent**: placed with our layer hidden."
        false -> " Not independent: our layer was visible."
        :new -> ""
      end

    "#{what}. Seen: #{evidence["seen"]}.#{height}#{agreement}#{note(evidence)}#{source(evidence, videos)}"
  end

  defp changed(set, was) do
    Enum.map_join(set, "; ", fn
      {"position", to} ->
        case {was["position"], to} do
          {[x1, _, z1], [x2, _, z2]} ->
            "moved #{Float.round(:math.sqrt((x2 - x1) ** 2 + (z2 - z1) ** 2) / 1, 1)} m (flat) to #{position_text(to)}"

          _ ->
            "position #{position_text(to)}"
        end

      {field, to} ->
        "#{field} #{inspect(was[field])} to #{inspect(to)}"
    end)
  end

  # `true` or `false` for a change that agrees with something the server already has
  # (a confirmation, or a placement within the match radius of the same creature),
  # by whether our layer was hidden; `:new` for anything else. Compared flat: a
  # borrowed height would agree with itself.
  defp independent(%{"op" => "confirm"} = change, _instance),
    do: change["evidence"]["layer_hidden"] == true

  defp independent(
         %{"op" => op, "kind" => kind, "set" => %{"position" => [x, _, z]} = set} = change,
         instance
       )
       when op in ~w(add update) do
    radius = settings()["match_radius_m"]
    creature = set["creature_id"] || current(instance, change)["creature_id"]

    lands_on =
      Enum.any?(instance[@lists[kind]] || [], fn
        %{"position" => [px, _, pz]} = entry ->
          entry["id"] != change["id"] and creature != nil and
            Enum.any?(creature_ids(creature), &(&1 in creature_ids(entry["creature_id"]))) and
            :math.sqrt((px - x) ** 2 + (pz - z) ** 2) <= radius

        _ ->
          false
      end)

    if lands_on, do: change["evidence"]["layer_hidden"] == true, else: :new
  end

  defp independent(_, _), do: :new

  defp current(instance, %{"kind" => kind, "id" => id}) when is_binary(id),
    do: Enum.find(instance[@lists[kind]] || [], %{}, &(&1["id"] == id))

  defp current(_, _), do: %{}

  defp creature_text(nil), do: ""

  defp creature_text(creature) do
    case creature_ids(creature) do
      [id | _] = ids -> "(#{Names.name(:creature, id)}, #{Enum.join(ids, "/")})"
      [] -> ""
    end
  end

  defp position_text([x, y, z]), do: "(#{x}, #{y || "?"}, #{z})"
  defp position_text(_), do: "(unknown)"

  defp note(%{"note" => note}) when is_binary(note) and note != "", do: " “#{escape(note)}”"
  defp note(_), do: ""

  defp source(evidence, videos) do
    case videos[evidence["video"]] do
      nil -> ""
      url -> " [source](#{url})#{timestamp(evidence["seconds"])}"
    end
  end

  # A note is a stranger's words in a Markdown summary: no links, HTML, mentions or new lines.
  defp escape(text) do
    text
    |> String.replace(~r/\s+/, " ")
    |> String.replace(~r/([\\`*_\[\]<>#|])/, "\\\\\\1")
    |> String.replace("@", "@​")
    |> String.replace("://", ":​//")
  end
end
