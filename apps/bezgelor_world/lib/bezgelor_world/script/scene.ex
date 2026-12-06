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

  A unit with `"smooth": true` goes through its keys on a curve (a natural cubic spline over each run of keys at
  different places: through every key, C2 as a curve, at each key at its time, with no jump in speed), not in straight
  lines; its `"walls"` (planes of three points each, `"wall_margin_m"`) are not crossed. A unit with `"still": true` is moved with no movement of its own (no run or walk animation: it stands on
  something that carries it). An event with `"emote_id"` is an animation of the unit (an Emotes row, played once as a
  player's emote is); one with `"stand_emote_id"` puts the unit in the stand state of an Emotes row (the animation
  a creature holds; 0: idle again).

  An event of a unit is a spell it casts on itself (`"spell4_id"`: a flash), a visual effect played on it
  with no spell (`"visual_effect_id"`, a VisualEffect row: materialising, dissolving) or a line it says
  (`"say"`, a LocalizedText id: the client's text and voice-over). An event of the players is a spell each
  casts on itself for its visuals alone, a visual effect played on each, or the screen of each fading to black
  (`"fade"`: `"out"`, over the UI too, until `"in"` or the scene's end). `"end_ms"` is when the scene is over. `"mark_ms"` (optional) is
  a time in it that the script acts at (in a real run, `ScenePlayer.timer/4` says `{:mark, play}` then).

  ## The tuning paths

  `u<N>.key<I>.at|x|y|z|lx|ly|lz` (a key's time, position and look point), `u<N>.ev<J>` and `p.ev<J>` (the
  time of an event of unit N or of the players), `...ev<J>.spell` (its Spell4 id), `end_ms` and `mark_ms`.
  """

  @type vec :: {float(), float(), float()}
  @step_ms 100

  @doc "The units of a scene."
  @spec units(map()) :: [map()]
  def units(scene) do
    units = scene["units"] || []

    # (a unit that `rides` another has that unit's keys, `below_m` under it: a platform under the one who stands on it)
    Enum.map(units, fn
      %{"rides" => n} = unit when is_integer(n) ->
        down = (unit["below_m"] || 0) / 1
        lower = fn [x, y, z] -> [x, y - down, z] end

        case Enum.at(units, n) do
          %{"keys" => keys} = ridden when is_list(keys) -> unit |> Map.put("still", ridden["still"] == true) |> Map.put("smooth", ridden["smooth"] == true) |> Map.put("walls", ridden["walls"] || []) |> Map.put("wall_margin_m", ridden["wall_margin_m"] || 0) |> Map.put("keys", Enum.map(keys, &%{&1 | "position" => lower.(&1["position"]), "look" => lower.(&1["look"])}))
          _ -> unit
        end

      unit ->
        unit
    end)
  end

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

      [_ | _] = keys when is_map_key(unit, "smooth") and :erlang.map_get("smooth", unit) == true ->
        smooth_pose(keys, t, for(w <- unit["walls"] || [], do: {w, (unit["wall_margin_m"] || 0) / 1}))

      [_ | _] = keys ->
        [first | _] = keys = facing(keys)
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
    for {[a, b], i} <- unit |> keys() |> facing() |> Enum.chunk_every(2, 1, :discard) |> Enum.with_index(),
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
         event["emote_id"] -> {:emote, event["emote_id"]}
         event["stand_emote_id"] -> {:stance, event["stand_emote_id"]}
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

  @doc """
  The scene with key `i` of unit `n` facing the way the unit travels (`on`), or its look point again. Such a
  key (`"ahead": true`) looks #{10} m along the line to the next key at another place (the last one: along
  the line it came by), level; between two of them the heading turns evenly from one line to the next.
  """
  @spec put_ahead(map(), non_neg_integer(), non_neg_integer(), boolean()) :: {:ok, map()} | :error
  def put_ahead(scene, n, i, on) do
    case Enum.at(scene["units"] || [], n) do
      %{"keys" => keys} = unit when is_list(keys) and i < length(keys) and not is_map_key(unit, "rides") ->
        key = Enum.at(keys(unit), i)
        key = if on, do: Map.put(key, "ahead", true), else: Map.delete(key, "ahead")
        {:ok, put_unit(scene, n, Map.put(unit, "keys", List.replace_at(keys(unit), i, key)))}

      _ ->
        :error
    end
  end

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

          {:emote, id} ->
            %{"at_ms" => max(round(at), 0), "emote_id" => id}

          {:stance, id} ->
            %{"at_ms" => max(round(at), 0), "stand_emote_id" => id}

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

    scene =
      if :end in owners and end_ms(scene) >= from and end_ms(scene) <= to,
        do: Map.put(scene, "end_ms", max(round(end_ms(scene) + delta), 0)),
        else: scene

    # (the scene's mark is of the scene, as its end is)
    case scene["mark_ms"] do
      mark when is_number(mark) and mark >= from and mark <= to ->
        if :end in owners, do: Map.put(scene, "mark_ms", max(round(mark + delta), 0)), else: scene

      _ ->
        scene
    end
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
                  "u#{n}.key#{i} at #{k["at_ms"]} pos #{point(k["position"])} " <>
                    if(k["ahead"], do: "faces its travel", else: "look #{point(k["look"])}")
              ) ++
              event_lines(scene, n),
          do: line

    unit_lines ++ event_lines(scene, :players) ++ for(m <- [scene["mark_ms"]], is_number(m), do: "mark_ms #{m}") ++ ["end_ms #{end_ms(scene)}"]
  end

  defp event_lines(scene, owner) do
    for {j, at, what} <- events(scene, owner) do
      "#{owner_word(owner)}.ev#{j} at #{at} " <>
        case what do
          {:spell, id} -> "spell #{id}"
          {:visual, id} -> "visual effect #{id}"
          {:emote, id} -> "emote #{id}"
          {:stance, 0} -> "stands idle again"
          {:stance, id} -> "stand state of emote #{id}"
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

  @ahead_m 10

  # -- a smooth unit --------------------------------------------------------------------------------
  #
  # A unit with `"smooth": true` goes through its keys on a curve: over each run of keys at different places (a hold,
  # two keys at one place, ends a run) a natural cubic spline through the places, of the distance along the run (the
  # straight distances between the keys): it passes through every key and its direction and curvature are continuous
  # (C2 as a curve). How far along it is at a time is a monotone cubic through the keys' times: it is at each key at
  # the key's time, its speed has no jump, and it starts and ends a run at rest. A key that faces its travel looks
  # along the curve. `"walls"` (planes, each three points) are not crossed: a place nearer one than
  # `"wall_margin_m"` is moved out to it.

  defp smooth_pose(keys, t, walls) do
    walls = sided(walls, hd(keys))
    place = fn keys, t -> keys |> place(t) |> inside(walls) end
    along = fn keys, t -> along(keys, t, place) end
    first = hd(keys)
    last = List.last(keys)
    t = t |> max(first["at_ms"]) |> min(last["at_ms"])
    straight = facing(keys)

    look_at = fn i ->
      key = Enum.at(keys, i)
      (key["ahead"] == true && along.(keys, key["at_ms"])) || elem(of(Enum.at(straight, i)), 1)
    end

    i = Enum.find_index(Enum.chunk_every(keys, 2, 1, :discard), fn [a, b] -> t >= a["at_ms"] and t < b["at_ms"] end)

    case i do
      nil ->
        n = if t <= first["at_ms"], do: 0, else: length(keys) - 1
        {place.(keys, t), look_at.(n)}

      i ->
        a = Enum.at(keys, i)
        b = Enum.at(keys, i + 1)
        f = (t - a["at_ms"]) / max(b["at_ms"] - a["at_ms"], 1)
        between = lerp(look_at.(i), look_at.(i + 1), f)
        look = if a["ahead"] == true and b["ahead"] == true, do: along.(keys, t) || between, else: between
        {place.(keys, t), look}
    end
  end

  # The walls of a smooth unit (`"walls"`: each three points of a plane, with `"wall_margin_m"` kept clear of it): as
  # `{point, unit normal toward the unit's first key, margin}`.
  defp sided(walls, first) do
    {start, _} = of(first)

    for {[a, b, c], margin} <- walls do
      [a, b, c] = Enum.map([a, b, c], fn [x, y, z] -> {x / 1, y / 1, z / 1} end)
      {nx, ny, nz} = cross(minus(b, a), minus(c, a))
      d = :math.sqrt(nx * nx + ny * ny + nz * nz)
      n = {nx / d, ny / d, nz / d}
      n = if dot(minus(start, a), n) < 0, do: {-nx / d, -ny / d, -nz / d}, else: n
      {a, n, margin}
    end
  end

  # A place kept on its side of every wall: one that is past a wall, or nearer than the margin, is moved straight out
  # to the margin.
  defp inside(place, walls) do
    Enum.reduce(walls, place, fn {a, {nx, ny, nz} = n, margin}, {x, y, z} = p ->
      d = dot(minus(p, a), n)
      if d < margin, do: {x + nx * (margin - d), y + ny * (margin - d), z + nz * (margin - d)}, else: p
    end)
  end

  defp minus({x1, y1, z1}, {x2, y2, z2}), do: {x1 - x2, y1 - y2, z1 - z2}
  defp dot({x1, y1, z1}, {x2, y2, z2}), do: x1 * x2 + y1 * y2 + z1 * z2
  defp cross({x1, y1, z1}, {x2, y2, z2}), do: {y1 * z2 - z1 * y2, z1 * x2 - x1 * z2, x1 * y2 - y1 * x2}

  # The point `@ahead_m` along the curve's level direction at `t`; nil where it stands still.
  defp along(keys, t, place) do
    {x1, _, z1} = place.(keys, t - 25)
    {x2, _, z2} = place.(keys, t + 25)
    {dx, dz} = {x2 - x1, z2 - z1}
    d = :math.sqrt(dx * dx + dz * dz)

    if d < 0.01 do
      nil
    else
      {x, y, z} = place.(keys, t)
      {x + dx / d * @ahead_m, y, z + dz / d * @ahead_m}
    end
  end

  # Where the curve is at `t`.
  defp place(keys, t) do
    t = t |> max(hd(keys)["at_ms"]) |> min(List.last(keys)["at_ms"])
    pairs = Enum.chunk_every(keys, 2, 1, :discard)
    i = Enum.find_index(pairs, fn [a, b] -> t >= a["at_ms"] and t < b["at_ms"] end)

    cond do
      i == nil ->
        elem(of(if(t <= hd(keys)["at_ms"], do: hd(keys), else: List.last(keys))), 0)

      not moves?(Enum.at(pairs, i)) ->
        elem(of(Enum.at(keys, i)), 0)

      true ->
        # (the run of moving pairs around pair i)
        from = Enum.reduce_while((i - 1)..0//-1, i, fn j, acc -> if moves?(Enum.at(pairs, j)), do: {:cont, j}, else: {:halt, acc} end)
        to = Enum.reduce_while((i + 1)..(length(pairs) - 1)//1, i, fn j, acc -> if moves?(Enum.at(pairs, j)), do: {:cont, j}, else: {:halt, acc} end)
        run = Enum.slice(keys, from..(to + 1))
        times = Enum.map(run, &(&1["at_ms"] / 1))
        points = Enum.map(run, fn k -> Enum.map(k["position"], &(&1 / 1)) end)

        # (how far along the run each key is, by the straight distances between them: the curve is a spline of that
        # distance, so its shape does not depend on the keys' times)
        along = points |> Enum.chunk_every(2, 1, :discard) |> Enum.scan(0.0, fn [a, b], acc -> acc + max(gap(a, b), 0.001) end)
        along = [0.0 | along]
        u = eased(times, along, t)
        [xs, ys, zs] = for n <- 0..2, do: Enum.map(points, &Enum.at(&1, n))
        {spline(along, xs, u), spline(along, ys, u), spline(along, zs, u)}
    end
  end

  defp gap([x1, y1, z1], [x2, y2, z2]), do: :math.sqrt((x2 - x1) ** 2 + (y2 - y1) ** 2 + (z2 - z1) ** 2)

  # The distance along a run at `t`: through each key's (time, distance), never going back, with no jump in speed at a
  # key and at rest at both ends of the run (a monotone cubic, Fritsch and Carlson's).
  defp eased(times, along, t) do
    pairs = Enum.zip(times, along)
    secants = for [{t0, u0}, {t1, u1}] <- Enum.chunk_every(pairs, 2, 1, :discard), do: (u1 - u0) / max(t1 - t0, 1.0)

    inner =
      for [a, b] <- Enum.chunk_every(secants, 2, 1, :discard) do
        if a * b <= 0, do: 0.0, else: 2 * a * b / (a + b)
      end

    slopes = [0.0] ++ inner ++ [0.0]
    n = length(times) - 1
    i = (Enum.find_index(Enum.chunk_every(times, 2, 1, :discard), fn [a, b] -> t >= a and t <= b end) || n - 1) |> min(n - 1) |> max(0)
    {t0, u0} = Enum.at(pairs, i)
    {t1, u1} = Enum.at(pairs, i + 1)
    h = max(t1 - t0, 1.0)
    x = min(max((t - t0) / h, 0.0), 1.0)
    {m0, m1} = {Enum.at(slopes, i) * h, Enum.at(slopes, i + 1) * h}
    # (a slope more than three times the secant would overshoot: held to it)
    limit = 3 * abs(u1 - u0)
    {m0, m1} = {min(m0, limit), min(m1, limit)}
    (2 * x ** 3 - 3 * x ** 2 + 1) * u0 + (x ** 3 - 2 * x ** 2 + x) * m0 + (-2 * x ** 3 + 3 * x ** 2) * u1 + (x ** 3 - x ** 2) * m1
  end

  defp moves?([a, b]), do: a["position"] != b["position"]

  # A natural cubic spline through (times, values) at `t` (second derivative 0 at both ends).
  defp spline(times, values, t) do
    n = length(times) - 1
    h = for [a, b] <- Enum.chunk_every(times, 2, 1, :discard), do: max(b - a, 1.0e-6)
    slope = for {[a, b], hi} <- Enum.zip(Enum.chunk_every(values, 2, 1, :discard), h), do: (b - a) / hi

    # (the second derivatives at the inner knots: a tridiagonal system, solved forward then back)
    m =
      if n < 2 do
        List.duplicate(0.0, n + 1)
      else
        rows =
          for i <- 1..(n - 1) do
            {Enum.at(h, i - 1), 2 * (Enum.at(h, i - 1) + Enum.at(h, i)), Enum.at(h, i), 6 * (Enum.at(slope, i) - Enum.at(slope, i - 1))}
          end

        {forward, _} =
          Enum.map_reduce(rows, {0.0, 0.0}, fn {a, b, c, d}, {c_prev, d_prev} ->
            den = b - a * c_prev
            row = {c / den, (d - a * d_prev) / den}
            {row, row}
          end)

        inner =
          forward
          |> Enum.reverse()
          |> Enum.reduce([], fn {c, d}, acc -> [d - c * (List.first(acc) || 0.0) | acc] end)

        [0.0] ++ inner ++ [0.0]
      end

    i = (Enum.find_index(Enum.chunk_every(times, 2, 1, :discard), fn [a, b] -> t >= a and t <= b end) || n - 1) |> min(n - 1) |> max(0)
    {x0, hi} = {Enum.at(times, i), Enum.at(h, i)}
    a = (x0 + hi - t) / hi
    b = (t - x0) / hi
    a * Enum.at(values, i) + b * Enum.at(values, i + 1) + ((a * a * a - a) * Enum.at(m, i) + (b * b * b - b) * Enum.at(m, i + 1)) * hi * hi / 6
  end

  # The keys with the look point of each that faces its travel (`"ahead"`) worked out.
  defp facing(keys) do
    if Enum.any?(keys, & &1["ahead"]) do
      places = Enum.map(keys, & &1["position"])

      for {key, i} <- Enum.with_index(keys) do
        with true <- key["ahead"] == true,
             [x, y, z] = at = key["position"],
             {dx, dz} when {dx, dz} != {0.0, 0.0} <- heading(at, Enum.drop(places, i + 1)) || heading_from(at, Enum.take(places, i)) do
          d = :math.sqrt(dx * dx + dz * dz)
          %{key | "look" => [x + dx / d * @ahead_m, y, z + dz / d * @ahead_m]}
        else
          _ -> key
        end
      end
    else
      keys
    end
  end

  # (the level direction from `at` to the first of `places` that is somewhere else)
  defp heading([x, _, z], places) do
    Enum.find_value(places, fn [px, _, pz] ->
      if abs(px - x) > 0.01 or abs(pz - z) > 0.01, do: {(px - x) / 1, (pz - z) / 1}
    end)
  end

  defp heading_from(at, before) do
    case heading(at, Enum.reverse(before)) do
      {dx, dz} -> {-dx, -dz}
      nil -> nil
    end
  end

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
              ["visual_effect_id", "screen_effect_id", "emote_id", "stand_emote_id"],
              "spell4_id",
              &event[&1]
            )

          {:ok,
           owner_keys(owner) ++ ["events", Access.at(j), if(field == [], do: "at_ms", else: id)]}
        else
          _ -> :error
        end

      _ ->
        if path in ["end_ms", "mark_ms"] and is_number(scene[path]), do: {:ok, [path]}, else: :error
    end
  end
end
