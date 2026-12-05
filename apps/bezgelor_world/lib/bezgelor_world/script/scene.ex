defmodule BezgelorWorld.Script.Scene do
  @moduledoc """
  A staged scene as data: units that hold, glide and turn between keyframes, with timed events on them and
  on the players. Pure functions over the scene as its data file has it (string keys);
  `BezgelorWorld.Script.ScenePlayer` plays one and answers the `/c scene` tuning commands.

      %{"units" => [%{"name" => "Announcer", "creature_id" => 68342,
                      "keys" => [%{"at_ms" => 0, "position" => [x, y, z], "look" => [x, y, z]}, ...],
                      "events" => [%{"at_ms" => 1500, "say" => 635784}, %{"at_ms" => 4500, "spell4_id" => 58852}]}, ...],
        "players" => %{"events" => [%{"at_ms" => 18000, "spell4_id" => 70371}]},
        "end_ms" => 20000}

  A unit is at its first key's pose until that key's time and at its last key's from then on. Between two
  keys its position and the point it looks at go from one to the other in a straight line, so a move and a
  turn that share two keys are one motion. Two keys with the same pose are a hold.

  An event of a unit is a spell it casts on itself (`"spell4_id"`: a flash), a visual effect played on it
  with no spell (`"visual_effect_id"`, a VisualEffect row: materialising, dissolving) or a line it says
  (`"say"`, a LocalizedText id: the client's text and voice-over). An event of the players is a spell each
  casts on itself for its visuals alone, a visual effect played on each, or the screen of each fading to black
  (`"fade"`: `"out"`, over the UI too, until `"in"` or the scene's end). `"end_ms"` is when the scene is over.

  ## The tuning paths

  `u<N>.key<I>.at|x|y|z|lx|ly|lz` (a key's time, position and look point), `u<N>.ev<J>` and `p.ev<J>` (the
  time of an event of unit N or of the players), `...ev<J>.spell` (its Spell4 id) and `end_ms`.
  """

  @type vec :: {float(), float(), float()}
  @step_ms 100

  @doc "The units of a scene."
  @spec units(map()) :: [map()]
  def units(scene), do: scene["units"] || []

  @doc "When the scene is over."
  @spec end_ms(map()) :: number()
  def end_ms(scene), do: scene["end_ms"] || 0

  @doc "A unit's keys, in order of time."
  @spec keys(map()) :: [map()]
  def keys(unit), do: Enum.sort_by(unit["keys"] || [], & &1["at_ms"])

  @doc "Where a unit is and the point it looks at, `t` ms into the scene; nil for a unit without keys."
  @spec pose(map(), number()) :: {vec(), vec()} | nil
  def pose(unit, t) do
    case keys(unit) do
      [] ->
        nil

      [first | _] = keys ->
        last = List.last(keys)

        cond do
          t <= first["at_ms"] ->
            of(first)

          t >= last["at_ms"] ->
            of(last)

          true ->
            [a, b] =
              keys
              |> Enum.chunk_every(2, 1, :discard)
              |> Enum.find(fn [a, b] -> t >= a["at_ms"] and t < b["at_ms"] end)

            f = (t - a["at_ms"]) / max(b["at_ms"] - a["at_ms"], 1)
            {pa, la} = of(a)
            {pb, lb} = of(b)
            {lerp(pa, pb, f), lerp(la, lb, f)}
        end
    end
  end

  @doc """
  The motions of a unit that are not over at `t`: `{index, from_ms, to_ms}` of each pair of keys whose poses
  differ, `from_ms` no earlier than `t`.
  """
  @spec motions(map(), number()) :: [{non_neg_integer(), number(), number()}]
  def motions(unit, t) do
    for {[a, b], i} <- unit |> keys() |> Enum.chunk_every(2, 1, :discard) |> Enum.with_index(),
        b["at_ms"] > t,
        of(a) != of(b),
        do: {i, max(a["at_ms"], t), b["at_ms"]}
  end

  @doc """
  The poses of a unit from `from` to `to` (scene ms), one every 100 ms of real time at `rate`:
  `[{real_ms_from_now, position, look}]`, the first at 0.
  """
  @spec samples(map(), number(), number(), number()) :: [{non_neg_integer(), vec(), vec()}]
  def samples(unit, from, to, rate) do
    real = max(round((to - from) / rate), 0)
    count = max(ceil(real / @step_ms), 1)

    for i <- 0..count do
      {position, look} = pose(unit, from + (to - from) * i / count)
      {round(real * i / count), position, look}
    end
  end

  @doc """
  The events of a unit (`owner`: its index) or of the players (`:players`), in the order of the data:
  `{index, at_ms, {:spell, spell4_id} | {:visual, visual_effect_id} | {:say, text_id}}`.
  """
  @spec events(map(), non_neg_integer() | :players) :: [
          {non_neg_integer(), number(), {:spell | :visual | :say, integer()}}
        ]
  def events(scene, owner) do
    for {event, j} <- Enum.with_index(get_in(scene, owner_keys(owner) ++ ["events"]) || []) do
      {j, event["at_ms"],
       cond do
         event["say"] -> {:say, event["say"]}
         event["visual_effect_id"] -> {:visual, event["visual_effect_id"]}
         event["fade"] -> {:fade, if(event["fade"] == "in", do: 1, else: 0)}
         event["screen_effect_id"] -> {:screen, event["screen_effect_id"]}
         true -> {:spell, event["spell4_id"]}
       end}
    end
  end

  @doc "Every owner of events: each unit's index, then the players."
  @spec owners(map()) :: [non_neg_integer() | :players]
  def owners(scene), do: Enum.to_list(0..(length(units(scene)) - 1)//1) ++ [:players]

  # -- tuning -------------------------------------------------------------------------------------

  @doc "The number at a tuning path, or `:error`."
  @spec get(map(), String.t()) :: {:ok, number()} | :error
  def get(scene, path) do
    with {:ok, keys} <- locate(scene, path),
         n when is_number(n) <- get_in(scene, keys) do
      {:ok, n}
    else
      _ -> :error
    end
  end

  @doc "The scene with the number at a tuning path set (times and spell ids are whole numbers, never below 0)."
  @spec put(map(), String.t(), number()) :: {:ok, map()} | :error
  def put(scene, path, value) do
    with {:ok, keys} <- locate(scene, path),
         n when is_number(n) <- get_in(scene, keys) do
      value = if whole?(path), do: max(round(value), 0), else: Float.round(value / 1, 2)
      scene = put_in(scene, keys, value)

      {:ok,
       Map.put(
         scene,
         "units",
         Enum.map(units(scene), &if(&1["keys"], do: Map.put(&1, "keys", keys(&1)), else: &1))
       )}
    else
      _ -> :error
    end
  end

  @doc "The scene with a key's position or look point (`what`: \"pos\" or \"look\") set, e.g. to where a tester stands."
  @spec put_point(map(), String.t(), String.t(), vec()) :: {:ok, map()} | :error
  def put_point(scene, key_path, what, {x, y, z}) when what in ["pos", "look"] do
    field = if what == "pos", do: "position", else: "look"

    with {:ok, keys} <- locate(scene, key_path <> ".x"),
         [_ | _] <- get_in(scene, Enum.drop(keys, -2) ++ [field]) do
      {:ok,
       put_in(scene, Enum.drop(keys, -2) ++ [field], Enum.map([x, y, z], &Float.round(&1 / 1, 2)))}
    else
      _ -> :error
    end
  end

  def put_point(_scene, _path, _what, _point), do: :error

  @doc "The scene with a key added to unit `n` at `at` ms, with the pose the unit has there."
  @spec add_key(map(), non_neg_integer(), number()) :: {:ok, map()} | :error
  def add_key(scene, n, at) do
    with %{} = unit <- Enum.at(units(scene), n),
         {{px, py, pz}, {lx, ly, lz}} <- pose(unit, at) do
      key = %{
        "at_ms" => max(round(at), 0),
        "position" => Enum.map([px, py, pz], &Float.round(&1, 2)),
        "look" => Enum.map([lx, ly, lz], &Float.round(&1, 2))
      }

      {:ok,
       put_unit(scene, n, Map.put(unit, "keys", keys(%{"keys" => [key | unit["keys"] || []]})))}
    else
      _ -> :error
    end
  end

  @doc "The scene without key `i` of unit `n` (a unit keeps one key)."
  @spec delete_key(map(), non_neg_integer(), non_neg_integer()) :: {:ok, map()} | :error
  def delete_key(scene, n, i) do
    case Enum.at(units(scene), n) do
      %{"keys" => keys} = unit when length(keys) > 1 and i < length(keys) ->
        {:ok, put_unit(scene, n, Map.put(unit, "keys", List.delete_at(keys(unit), i)))}

      _ ->
        :error
    end
  end

  @doc "The scene with an event of `owner` (a unit's index or `:players`) at `at` ms: a Spell4 id, `{:spell, id}` or `{:visual, id}`."
  @spec add_event(
          map(),
          non_neg_integer() | :players,
          number(),
          integer() | {:spell | :visual, integer()}
        ) ::
          {:ok, map()} | :error
  def add_event(scene, owner, at, spell) do
    if owner == :players or (is_integer(owner) and Enum.at(units(scene), owner) != nil) do
      holder = get_in(scene, owner_keys(owner)) || %{}

      event =
        case spell do
          {:visual, id} ->
            %{"at_ms" => max(round(at), 0), "visual_effect_id" => id}

          {:fade, n} ->
            %{"at_ms" => max(round(at), 0), "fade" => if(n == 1, do: "in", else: "out")}

          {:screen, id} ->
            %{"at_ms" => max(round(at), 0), "screen_effect_id" => id}

          {:spell, id} ->
            %{"at_ms" => max(round(at), 0), "spell4_id" => id}

          id ->
            %{"at_ms" => max(round(at), 0), "spell4_id" => id}
        end

      {:ok,
       put_holder(scene, owner, Map.put(holder, "events", (holder["events"] || []) ++ [event]))}
    else
      :error
    end
  end

  @doc "The scene without event `j` of `owner`."
  @spec delete_event(map(), non_neg_integer() | :players, non_neg_integer()) ::
          {:ok, map()} | :error
  def delete_event(scene, owner, j) do
    case owner != nil && get_in(scene, owner_keys(owner)) do
      %{"events" => events} = holder when j < length(events) ->
        {:ok, put_holder(scene, owner, Map.put(holder, "events", List.delete_at(events, j)))}

      _ ->
        :error
    end
  end

  @doc """
  The scene with every key and event of `owners` (unit indexes, `:players`; `:end` for the scene's end) whose
  time is from `from` to `to` ms moved by `delta` ms (never below 0): a section of the scene moved as one.
  """
  @spec shift(map(), number(), number(), number(), [non_neg_integer() | :players | :end]) :: map()
  def shift(scene, from, to, delta, owners) do
    move = fn list ->
      Enum.map(list || [], fn %{"at_ms" => at} = item ->
        if at >= from and at <= to, do: %{item | "at_ms" => max(round(at + delta), 0)}, else: item
      end)
    end

    units =
      for {unit, n} <- Enum.with_index(units(scene)) do
        if n in owners do
          unit = if unit["events"], do: Map.put(unit, "events", move.(unit["events"])), else: unit

          if unit["keys"],
            do: Map.put(unit, "keys", keys(%{"keys" => move.(unit["keys"])})),
            else: unit
        else
          unit
        end
      end

    scene = Map.put(scene, "units", units)

    scene =
      if :players in owners and get_in(scene, ["players", "events"]),
        do: update_in(scene, ["players", "events"], move),
        else: scene

    if :end in owners and end_ms(scene) >= from and end_ms(scene) <= to,
      do: Map.put(scene, "end_ms", max(round(end_ms(scene) + delta), 0)),
      else: scene
  end

  @doc "The owner a word names: `u<N>` a unit, `p` the players."
  @spec owner(String.t()) :: non_neg_integer() | :players | nil
  def owner("p"), do: :players

  def owner("u" <> n) do
    case Integer.parse(n) do
      {n, ""} when n >= 0 -> n
      _ -> nil
    end
  end

  def owner(_word), do: nil

  @doc "The word of an owner (`u<N>`, `p`)."
  @spec owner_word(non_neg_integer() | :players) :: String.t()
  def owner_word(:players), do: "p"
  def owner_word(n), do: "u#{n}"

  @doc "One line per key and event: what `/c scene show` prints."
  @spec describe(map()) :: [String.t()]
  def describe(scene) do
    unit_lines =
      for {unit, n} <- Enum.with_index(units(scene)),
          line <-
            ["u#{n} #{unit["name"] || "unnamed"} (creature #{unit["creature_id"]})"] ++
              for(
                {k, i} <- Enum.with_index(keys(unit)),
                do:
                  "u#{n}.key#{i} at #{k["at_ms"]} pos #{point(k["position"])} look #{point(k["look"])}"
              ) ++
              event_lines(scene, n),
          do: line

    unit_lines ++ event_lines(scene, :players) ++ ["end_ms #{end_ms(scene)}"]
  end

  defp event_lines(scene, owner) do
    for {j, at, what} <- events(scene, owner) do
      "#{owner_word(owner)}.ev#{j} at #{at} " <>
        case what do
          {:spell, id} -> "spell #{id}"
          {:visual, id} -> "visual effect #{id}"
          {:fade, 1} -> "fade back in"
          {:fade, _} -> "fade to black"
          {:screen, id} -> "full-screen effect #{id}"
          {:say, id} -> "says text #{id}"
        end
    end
  end

  # -- internals ----------------------------------------------------------------------------------

  defp of(%{"position" => [x, y, z], "look" => [lx, ly, lz]}),
    do: {{x / 1, y / 1, z / 1}, {lx / 1, ly / 1, lz / 1}}

  defp lerp({x1, y1, z1}, {x2, y2, z2}, f),
    do: {x1 + (x2 - x1) * f, y1 + (y2 - y1) * f, z1 + (z2 - z1) * f}

  defp point([x, y, z]), do: "#{x}, #{y}, #{z}"
  defp point(_), do: "?"

  defp put_unit(scene, n, unit),
    do: Map.put(scene, "units", List.replace_at(units(scene), n, unit))

  defp owner_keys(:players), do: ["players"]
  defp owner_keys(n), do: ["units", Access.at(n)]

  defp put_holder(scene, :players, holder), do: Map.put(scene, "players", holder)
  defp put_holder(scene, n, holder), do: put_unit(scene, n, holder)

  defp whole?(path),
    do: String.ends_with?(path, [".at", "_ms", ".spell"]) or Regex.match?(~r/\.ev\d+$/, path)

  @coordinates %{
    "x" => {"position", 0},
    "y" => {"position", 1},
    "z" => {"position", 2},
    "lx" => {"look", 0},
    "ly" => {"look", 1},
    "lz" => {"look", 2}
  }

  # The `get_in` keys of a tuning path. A unit's keys are addressed in order of time, so they are kept sorted.
  defp locate(scene, path) do
    case Regex.run(~r/^(u\d+|p)\.(key|ev)(\d+)(?:\.(\w+))?$/, path) do
      [_, "u" <> n, "key", i, field] ->
        n = String.to_integer(n)
        i = String.to_integer(i)

        with %{} = unit <- Enum.at(units(scene), n),
             true <- unit["keys"] == keys(unit) and i < length(unit["keys"]) do
          case {field, @coordinates[field]} do
            {"at", _} ->
              {:ok, ["units", Access.at(n), "keys", Access.at(i), "at_ms"]}

            {_, {name, at}} ->
              {:ok, ["units", Access.at(n), "keys", Access.at(i), name, Access.at(at)]}

            _ ->
              :error
          end
        else
          _ -> :error
        end

      [_, who, "ev", j | field] when field in [[], ["spell"]] ->
        j = String.to_integer(j)

        with owner when owner != nil <- owner(who),
             %{"events" => events} when j < length(events) <- get_in(scene, owner_keys(owner)) do
          event = Enum.at(events, j)

          id =
            Enum.find(
              ["visual_effect_id", "screen_effect_id"],
              "spell4_id",
              &event[&1]
            )

          {:ok,
           owner_keys(owner) ++ ["events", Access.at(j), if(field == [], do: "at_ms", else: id)]}
        else
          _ -> :error
        end

      _ ->
        if path == "end_ms" and is_number(scene[path]), do: {:ok, [path]}, else: :error
    end
  end
end
