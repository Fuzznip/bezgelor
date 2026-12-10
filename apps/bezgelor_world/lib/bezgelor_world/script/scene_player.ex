defmodule BezgelorWorld.Script.ScenePlayer do
  @moduledoc """
  Plays a staged scene (`BezgelorWorld.Script.Scene`) for a script and answers the `/c scene` tuning
  commands for it. The script keeps the play state this module gives it (`new/0`) in its own state, sends
  on the timers named `{:scene, ...}` (`timer/4`) and the signal `"scene"` (`command/6`), and applies the
  actions it gets back.

  The scene's units are spawned with the tags `{:scene_unit, n}`. While it plays, a timer starts each
  motion of a unit (`{:pose, ...}` through the samples of the motion), each event (a unit casts a spell on
  itself or says a line; every player casts a spell on itself) and the end. A real run (`start/3`) ends
  with `{:ended, actions, play}` for the script to go on from; a preview (the tuning commands) stops at
  the end, never ends the scene for the script, and can be put at any time, paused, slowed and changed
  while a tester watches. A tester's changes stay in the play state (`scene/2`) until the server restarts.

  ## `/c scene`

      play [ms] | pause | seek <ms> | step <ms> | rate <x> | stop | show | reset | dump
      use <name> | list    (a script with several scenes: which one the other words are for)
      set <path> <value> | nudge <path> <delta> | here <u<N>.key<I>> pos|look
      shift <from ms> <to ms> <delta ms> [u<N>,p,end]
      addkey <u<N>> <ms> | delkey <u<N>.key<I>> | ahead <u<N>.key<I>> [on|off]
      addev <u<N>|p> <ms> <effect> | delev <u<N>|p>.ev<J> | try <u<N>|p> <effect> | clear [spell4]

  An `<effect>` is a Spell4 id, `v<id>` for a VisualEffect id played with no spell, `m<id>` (units only) for an
  animation of the unit (an Emotes row, once), `a<id>` (units only) for the stand state of an Emotes row (`a0`: idle again), or (players only)
  `f<ms>` for the screen going to black over that long or `e<id>` for a FullScreenEffect row.

  The paths are `Scene`'s. With `ui` first (the Scene Tuner add-on) the answer is the scene's state in
  lines the add-on reads: `[scene:clock] <ms> <rate> <playing 0|1> <end ms> <mark ms or -1>`, `[scene:unit] <n> <name>
  <at,x,y,z,lx,ly,lz,ahead 0|1;...> <at,s|v|t,id;...>` (a unit's keys and its events: `s` a spell, `v` a visual effect, `t` a line),
  `[scene:count] <units>` (before the units: the add-on forgets any it has beyond that), `[scene:scenes] <the one at hand>
  <name,name,...>` (a script with several, `opts[:scenes]`), `[scene:players] <events>`, `[scene:spells] <id=name;...>` (the scene's `"effect_choices"`, when asked
  with `state`) and `[scene:msg] <text>`. An empty list is `-`.
  """

  require Logger

  alias BezgelorProtocol.Packets.World.Chat.ServerChat
  alias BezgelorWorld.Script.Scene

  @usage "Usage: /c scene play [ms] | pause | seek <ms> | step <ms> | rate <x> | stop | show | reset | dump | set <path> <value> | nudge <path> <delta> | shift <from> <to> <delta> [u1,p,end] | " <>
           "here <u1.key2> pos|look | addkey <u1> <ms> | delkey <u1.key2> | ahead <u1.key2> [on|off] | addev <u1|p> <ms> <spell4|v<visual>> | delev <u1.ev0> | try <u1|p> <spell4|v<visual>> | clear [spell4]. " <>
           "Paths: u1.key2.at|x|y|z|lx|ly|lz, u1.ev0, u1.ev0.spell, p.ev0, end_ms, mark_ms."

  @type play :: %{clock: map() | nil, staged: boolean(), tuned: map() | nil}

  @doc "The play state of a scene nobody has started."
  @spec new() :: play()
  def new, do: %{clock: nil, staged: false, tuned: nil}

  @doc "The scene as a tester has changed it, else as the data has it."
  @spec scene(play(), map()) :: map()
  def scene(play, default), do: play.tuned || default

  @doc "Is the scene playing for real (not a preview)?"
  @spec real?(play()) :: boolean()
  def real?(play), do: match?(%{clock: %{preview: false}}, play)

  @doc "The actions that take the scene's full-screen effects off the players: for after a real run's end (the move that follows it)."
  @spec screens_off(map()) :: [tuple()]
  def screens_off(scene) do
    for {_, _, {kind, id}} <- Scene.events(scene, :players),
        kind in [:screen, :visual, :fade],
        uniq: true do
      case kind do
        :screen -> {:screen_effect_end, :players, id}
        :visual -> {:visual_effect_end, :players, id}
        :fade -> {:fade_end, :players}
      end
    end
    |> Enum.uniq()
  end

  @doc "The actions that remove the scene's units."
  @spec unstage(map()) :: [tuple()]
  def unstage(scene),
    do: for({_unit, n} <- Enum.with_index(Scene.units(scene)), do: {:despawn, {:spawned, tag(n)}})

  @doc "Play the scene for real from its start: `{actions, play}`. It ends with `timer/4` returning `{:ended, ...}`."
  @spec start(play(), map(), integer()) :: {[tuple()], play()}
  def start(play, scene, now), do: start(play, scene, now, [])

  @doc """
  As `start/3`; with `keep: true` the scene's units that are there already (`hold/3`) stay and play on from
  where they stand, with no second appearing.
  """
  @spec start(play(), map(), integer(), keyword()) :: {[tuple()], play()}
  def start(%{staged: true} = play, scene, now, keep: true),
    do: run(play, scene, 0, 1.0, true, false, now)

  def start(play, scene, now, _opts) do
    {actions, play} = run(%{play | staged: false}, scene, 0, 1.0, true, false, now)
    {unstage(scene) ++ actions, play}
  end

  @doc "Put the scene's units at its start and leave them there (nothing runs): `{actions, play}`."
  @spec hold(play(), map(), integer()) :: {[tuple()], play()}
  def hold(play, scene, now) do
    {actions, play} = run(%{play | staged: false}, scene, 0, 1.0, false, true, now)
    {unstage(scene) ++ actions, play}
  end

  @doc """
  Put the scene's units where it ends and leave them there, as a real run leaves them (nothing runs, and the scene is
  not playing): `{actions, play}`. For a script that starts past the scene (a tester's `goto`).
  """
  @spec rest(play(), map(), integer()) :: {[tuple()], play()}
  def rest(play, scene, now) do
    {actions, play} = run(%{play | staged: false}, scene, Scene.end_ms(scene), 1.0, false, true, now)
    {unstage(scene) ++ actions, %{play | clock: nil}}
  end

  @doc "Stop the scene, whatever it does: its timers, its units and its screen effects go. `{actions, play}` (a tester's changes stay)."
  @spec stop(play(), map()) :: {[tuple()], play()}
  def stop(play, scene),
    do: {cancel(scene) ++ unstage(scene) ++ screens_off(scene), %{play | clock: nil, staged: false}}

  @doc """
  A `{:scene, ...}` timer of the script: `{actions, play}`, `{:ended, actions, play}` when a real run is
  over (its units are gone), or nil for a timer that is not the scene's or no longer means anything.
  """
  @spec timer(term(), play(), map(), integer()) ::
          {[tuple()], play()} | {:ended, [tuple()], play()} | {:mark, play()} | nil
  def timer({:scene, :glide, n, i}, %{clock: %{playing: true, rate: rate}} = play, scene, now) do
    with %{} = unit <- Enum.at(Scene.units(scene), n),
         {_, from, to} <- Enum.find(Scene.motions(unit, time(play, now)), &(elem(&1, 0) == i)) do
      samples = Scene.samples(unit, from, to, rate)

      # (a unit that is `still` is carried: it makes no movement of its own on the way)
      pose = if unit["still"] == true, do: {:pose, {:spawned, tag(n)}, samples, :still}, else: {:pose, {:spawned, tag(n)}, samples}
      {[pose], play}
    else
      _ -> nil
    end
  end

  def timer(
        {:scene, :event, owner, j},
        %{clock: %{playing: true, rate: rate}} = play,
        scene,
        _now
      ) do
    case Enum.find(Scene.events(scene, owner), &(elem(&1, 0) == j)) do
      {_, at, what} ->
        # (the words are made whether or not the level logs them: a kind with no word must not stop the event)
        word = effect_word(what)
        Logger.debug("[Scene] #{inspect(owner)} event #{j} at #{at} ms: #{word}")
        {perform(owner, what, rate), play}

      nil ->
        nil
    end
  end

  # (the scene's mark, `mark_ms`: a real run tells the script; a preview has nothing to do at it)
  def timer({:scene, :mark}, %{clock: %{preview: false, playing: true}} = play, _scene, _now), do: {:mark, play}

  def timer({:scene, :end}, %{clock: %{preview: false}} = play, scene, _now),
    do: {:ended, unstage(scene), %{play | clock: nil, staged: false}}

  def timer({:scene, :end}, %{clock: %{preview: true} = clock} = play, scene, now),
    do:
      {screens_off(scene),
       %{play | clock: %{clock | t: time(play, now), at: now, playing: false}}}

  def timer(_name, _play, _scene, _now), do: nil

  @doc """
  A `/c scene` command (`data`: the signal's, with `:args`, the GM's guid `:gm` and `:position`) for the
  scene `default` (as the data has it): `{actions, play}`. `opts[:name]` names the file `dump` writes.
  """
  @spec command([String.t()], map(), play(), map(), integer(), keyword()) :: {[tuple()], play()}
  def command(["ui" | args], data, play, default, now, opts) do
    {actions, play} = tune(args, data, play, default, now, opts)
    said = for {:packet, _, %ServerChat{text: "[scene] " <> text}} <- actions, do: text
    quiet = Enum.reject(actions, &match?({:packet, _, %ServerChat{text: "[scene] " <> _}}, &1))

    lines =
      if(args in [["show"], ["state"]], do: [], else: Enum.take(said, -1))
      |> Enum.map(&("[scene:msg] " <> &1))

    # (a script with several scenes: which one this is, and the others, for the add-on's list)
    scenes =
      case opts[:scenes] do
        {current, names} -> ["[scene:scenes] #{current} #{Enum.join(names, ",")}"]
        _ -> []
      end

    {quiet ++ Enum.flat_map(scenes ++ state_lines(play, scene(play, default), now) ++ lines, &raw(data, &1)),
     play}
  end

  def command(args, data, play, default, now, opts),
    do: tune(args, data, play, default, now, opts)

  # -- playing ------------------------------------------------------------------------------------

  defp tag(n), do: {:scene_unit, n}

  # The scene time now: it runs at `rate` from where it was last set.
  defp time(%{clock: %{playing: true, t: t, at: at, rate: rate}}, now), do: t + (now - at) * rate
  defp time(%{clock: %{t: t}}, _now), do: t
  defp time(_play, _now), do: 0

  # Put the scene at `t` and, when `playing?`, let it run from there at `rate`: its units appear when they are not
  # there, each is put at its pose, and the timers of what is still to come are set (each motion, each event, the end).
  defp run(play, scene, t, rate, playing?, preview?, now) do
    units = Enum.with_index(Scene.units(scene))
    appear = if play.staged, do: [], else: stage(scene, t)

    poses =
      for {unit, n} <- units,
          {position, look} <- List.wrap(Scene.pose(unit, t)),
          do: if(unit["still"] == true, do: {:pose, {:spawned, tag(n)}, [{0, position, look}], :still}, else: {:pose, {:spawned, tag(n)}, [{0, position, look}]})

    wait = fn at -> max(round((at - t) / rate), 1) end

    cues =
      if playing? do
        for(
          {unit, n} <- units,
          {i, from, _to} <- Scene.motions(unit, t),
          do: {:timer, {:scene, :glide, n, i}, wait.(from)}
        ) ++
          for(
            owner <- Scene.owners(scene),
            {j, at, _what} <- Scene.events(scene, owner),
            at >= t,
            do: {:timer, {:scene, :event, owner, j}, wait.(at)}
          ) ++
          for(m <- [scene["mark_ms"]], is_number(m), m >= t, m < Scene.end_ms(scene), do: {:timer, {:scene, :mark}, wait.(m)}) ++
          [{:timer, {:scene, :end}, wait.(Scene.end_ms(scene))}]
      else
        []
      end

    {cancel(scene) ++ appear ++ poses ++ cues,
     %{
       play
       | staged: true,
         clock: %{t: t, at: now, rate: rate, playing: playing?, preview: preview?}
     }}
  end

  # (a unit looks at its point from the start: a unit's forward is -Z at yaw 0; `run` then tilts it)
  defp stage(scene, t) do
    for {%{"creature_id" => id} = unit, n} <- Enum.with_index(Scene.units(scene)),
        {{x, _, z} = position, {lx, _, lz}} <- List.wrap(Scene.pose(unit, t)) do
      # (`birth`: the create flag that asks the client for the unit's own appearing visual, unless the unit says no)
      # (`faction`: a unit that is somebody's enemy by its own row stands in a scene as this faction's)
      faction = if is_integer(unit["faction"]), do: [faction: unit["faction"]], else: []

      {:spawn, id, position,
       [tag: tag(n), yaw: :math.atan2(-(lx - x), -(lz - z)), birth: unit["birth"] != false] ++ faction}
    end
  end

  defp cancel(scene) do
    [{:cancel_timer, {:scene, :end}}, {:cancel_timer, {:scene, :mark}}] ++
      for(
        {unit, n} <- Enum.with_index(Scene.units(scene)),
        i <- 0..length(unit["keys"] || []),
        do: {:cancel_timer, {:scene, :glide, n, i}}
      ) ++
      for(
        owner <- Scene.owners(scene),
        j <- 0..length(Scene.events(scene, owner)),
        do: {:cancel_timer, {:scene, :event, owner, j}}
      )
  end

  # An event: every player casts the spell on itself; a unit casts it on itself, or says its line (the client's text by
  # its id, for the voice-over, and the words as an NPC say; a line has one speed, so only at full speed).
  defp perform(:players, {:spell, spell}, _rate), do: [{:visual, :players, spell}]

  defp perform(n, {:spell, spell}, _rate) when is_integer(n),
    do: [{:cast, {:spawned, tag(n)}, spell, :self}]

  defp perform(n, {:say, text_id}, rate) when is_integer(n) and rate == 1.0 do
    case BezgelorData.get_text(text_id) do
      {:ok, text} ->
        words = text |> String.replace(~r/\$\(self\.visual=\d+\)/, "") |> String.trim()
        [{:say, {:spawned, tag(n)}, {:line, text_id}}, {:say, {:spawned, tag(n)}, words}]

      _ ->
        []
    end
  end

  # (a visual effect with no spell: the client plays the VisualEffect row on each)
  defp perform(:players, {:visual, id}, _rate), do: [{:visual_effect, :players, id}]

  defp perform(n, {:visual, id}, _rate) when is_integer(n),
    do: [{:visual_effect, {:spawned, tag(n)}, id}]

  # (an animation of the unit: an Emotes row)
  defp perform(n, {:emote, id}, _rate) when is_integer(n), do: [{:emote, {:spawned, tag(n)}, id}]

  # (the stand state of an Emotes row: StandState 7 with the emote, as the rows that change the stand state name it;
  # 0: State0, standing idle)
  defp perform(n, {:stance, 0}, _rate) when is_integer(n), do: [{:stand_state, {:spawned, tag(n)}, 3}]
  # (idle first: a unit already in this emote's stand state, from an earlier play or a try, would not start it again)
  defp perform(n, {:stance, id}, _rate) when is_integer(n),
    do: [{:stand_state, {:spawned, tag(n)}, 3}, {:stand_state, {:spawned, tag(n)}, 7, id}]

  # (each player's screen goes to black over that long)
  defp perform(:players, {:fade, 1}, _rate), do: [{:fade_end, :players}]
  defp perform(:players, {:fade, _}, _rate), do: [{:fade, :players}]
  # (a FullScreenEffect row over each player's screen)
  defp perform(:players, {:screen, id}, _rate), do: [{:screen_effect, :players, id}]

  defp perform(_owner, _what, _rate), do: []

  # The effect a word names: a Spell4 id, or `v<id>` a VisualEffect id.
  defp effect("v" <> id) do
    case Integer.parse(id) do
      {id, ""} when id > 0 -> {:visual, id}
      _ -> nil
    end
  end

  defp effect("m" <> id) do
    case Integer.parse(id) do
      {id, ""} when id > 0 -> {:emote, id}
      _ -> nil
    end
  end

  defp effect("a" <> id) do
    case Integer.parse(id) do
      {id, ""} when id >= 0 -> {:stance, id}
      _ -> nil
    end
  end

  defp effect("e" <> id) do
    case Integer.parse(id) do
      {id, ""} when id > 0 -> {:screen, id}
      _ -> nil
    end
  end

  defp effect("f" <> ms) do
    case Integer.parse(ms) do
      {n, ""} when n in [0, 1] -> {:fade, n}
      _ -> nil
    end
  end

  defp effect(word) do
    case number(word) do
      n when is_number(n) and n > 0 -> {:spell, round(n)}
      _ -> nil
    end
  end

  defp effect_word({:visual, id}), do: "visual effect #{id}"
  defp effect_word({:emote, id}), do: "emote #{id}"
  defp effect_word({:stance, 0}), do: "idle stand state"
  defp effect_word({:stance, id}), do: "stand state of emote #{id}"
  defp effect_word({:fade, 1}), do: "fade back in"
  defp effect_word({:fade, _}), do: "fade to black"
  defp effect_word({:screen, id}), do: "full-screen effect #{id}"
  defp effect_word({:spell, id}), do: "spell #{id}"
  defp effect_word({:say, id}), do: "line #{id}"
  defp effect_word(other), do: inspect(other)

  # A scene wound forward a little (a step, a slow drag: up to 2 s at once) plays the spells it passes. Wound back, or
  # far, it plays nothing; a line is never played by winding.
  defp crossing({actions, play}, scene, from, to) when to > from and to - from <= 2_000 do
    passed =
      for owner <- Scene.owners(scene),
          {_j, at, {kind, _} = what} when kind in [:spell, :visual] <- Scene.events(scene, owner),
          at > from and at <= to,
          action <- perform(owner, what, 1.0),
          do: action

    {actions ++ passed, play}
  end

  defp crossing(result, _scene, _from, _to), do: result

  # A scene with `"restage": true` played from its start makes its units anew, so that each appears again (its birth
  # sequence, which the client plays once, when the unit is created); nil for any other.
  defp again(play, %{"restage" => true} = scene, 0, rate, now) do
    {actions, play} = run(%{play | staged: false}, scene, 0, rate, true, true, now)
    {unstage(scene) ++ actions, play}
  end

  defp again(_play, _scene, _from, _rate, _now), do: nil

  # -- the commands -------------------------------------------------------------------------------

  defp tune(_args, data, %{clock: %{preview: false}} = play, _default, _now, _opts),
    do: {tell(data, "The scene is playing for real: wait for it to end."), play}

  defp tune(args, data, play, default, now, opts) do
    scene = scene(play, default)
    t = time(play, now)
    rate = (play.clock && play.clock.rate) || 1.0
    playing? = (play.clock && play.clock.playing) || false
    at = fn scene, t, playing?, rate -> run(play, scene, t, rate, playing?, true, now) end
    # (a change is seen at once: the scene is put again where it is, with the change)
    changed = fn
      # (a scene that is there to place a unit's appearing, `"replay_on_change"`: each change makes its units anew and
      # plays it from the start, so the appearing is seen at the new place at once)
      {:ok, %{"replay_on_change" => true} = scene}, said ->
        {actions, play} = run(%{play | tuned: scene, staged: false}, scene, 0, rate, true, true, now)
        {unstage(scene) ++ actions ++ tell(data, said), play}

      {:ok, scene}, said ->
        {actions, play} = run(%{play | tuned: scene}, scene, t, rate, playing?, true, now)
        {actions ++ tell(data, said), play}

      :error, _said ->
        {tell(data, "No such value. " <> @usage), play}
    end

    case {args, Enum.map(args, &number/1)} do
      {["play"], _} ->
        from = if t >= Scene.end_ms(scene), do: 0, else: t

        with_reply(
          again(play, scene, from, rate, now) || at.(scene, from, true, rate),
          data,
          "Playing from #{round(from)} ms at #{rate}x."
        )

      {["play", _], [_, from]} when from == 0 and is_map_key(scene, "restage") ->
        with_reply(
          again(play, scene, 0, rate, now) || at.(scene, 0, true, rate),
          data,
          "Playing from 0 ms at #{rate}x."
        )

      {["play", _], [_, from]} when is_number(from) ->
        with_reply(
          at.(scene, from, true, rate),
          data,
          "Playing from #{round(from)} ms at #{rate}x."
        )

      {["pause"], _} ->
        with_reply(at.(scene, t, false, rate), data, "Paused at #{round(t)} ms.")

      {["seek", _], [_, to]} when is_number(to) ->
        with_reply(
          at.(scene, max(to, 0), false, rate) |> crossing(scene, t, max(to, 0)),
          data,
          "At #{round(max(to, 0))} ms."
        )

      {["step", _], [_, by]} when is_number(by) ->
        with_reply(
          at.(scene, max(t + by, 0), false, rate) |> crossing(scene, t, max(t + by, 0)),
          data,
          "At #{round(max(t + by, 0))} ms."
        )

      {["rate", _], [_, x]} when is_number(x) and x > 0 ->
        with_reply(at.(scene, t, playing?, x / 1), data, "Rate #{x / 1}x.")

      {["stop"], _} ->
        {cancel(scene) ++
           unstage(scene) ++ screens_off(scene) ++ tell(data, "The scene's units are gone."),
         %{play | clock: nil, staged: false}}

      {["show"], _} ->
        {Enum.flat_map(
           Scene.describe(scene) ++
             ["At #{round(t)} ms, rate #{rate}x, #{if playing?, do: "playing", else: "paused"}."],
           &tell(data, &1)
         ), play}

      # (the effects the add-on offers: it asks when it opens)
      {["state"], _} ->
        choices =
          Enum.map_join(scene["effect_choices"] || [], ";", fn [id, name] ->
            "#{id}=#{String.replace(name, " ", "_")}"
          end)

        {raw(data, "[scene:spells] " <> blank(choices)), play}

      {["set", path, _], [_, _, value]} when is_number(value) ->
        changed.(Scene.put(scene, path, value), "#{path} = #{value}")

      {["nudge", path, _], [_, _, by]} when is_number(by) ->
        case Scene.get(scene, path) do
          {:ok, value} ->
            changed.(
              Scene.put(scene, path, value + by),
              "#{path} = #{Float.round((value + by) / 1, 2)}"
            )

          :error ->
            changed.(:error, nil)
        end

      {["here", key, what], _} ->
        case data[:position] || data["position"] do
          {x, y, z} ->
            changed.(
              Scene.put_point(scene, key, what, {x, y, z}),
              "#{key} #{what} = #{Float.round(x / 1, 2)}, #{Float.round(y / 1, 2)}, #{Float.round(z / 1, 2)}"
            )

          _ ->
            changed.(:error, nil)
        end

      # (a section of the scene moved as one: every key and event from..to, of the owners named or of everything)
      {["shift", _, _, _ | who], [_, from, to, delta | _]}
      when is_number(from) and is_number(to) and is_number(delta) and length(who) <= 1 ->
        owners =
          case who do
            [] ->
              Scene.owners(scene) ++ [:end]

            [words] ->
              for word <- String.split(words, ","),
                  owner = if(word == "end", do: :end, else: Scene.owner(word)),
                  owner != nil,
                  do: owner
          end

        changed.(
          {:ok, Scene.shift(scene, from, to, delta, owners)},
          "#{round(from)}..#{round(to)} ms moved by #{round(delta)} ms."
        )

      {["addkey", who, _], [_, _, ms]} when is_number(ms) ->
        case Scene.owner(who) do
          n when is_integer(n) ->
            changed.(Scene.add_key(scene, n, ms), "#{who}: a key at #{round(ms)} ms.")

          _ ->
            changed.(:error, nil)
        end

      {["ahead", key | on], _} when on in [[], ["on"], ["off"]] ->
        case Regex.run(~r/^u(\d+)\.key(\d+)$/, key) do
          [_, n, i] ->
            {n, i} = {String.to_integer(n), String.to_integer(i)}
            was = match?(%{"ahead" => true}, scene |> Scene.units() |> Enum.at(n, %{}) |> Scene.keys() |> Enum.at(i))
            on = if on == [], do: not was, else: on == ["on"]

            changed.(
              Scene.put_ahead(scene, n, i, on),
              if(on, do: "#{key} faces the way it travels.", else: "#{key} looks at its point again.")
            )

          _ ->
            changed.(:error, nil)
        end

      {["delkey", key], _} ->
        case Regex.run(~r/^u(\d+)\.key(\d+)$/, key) do
          [_, n, i] ->
            changed.(
              Scene.delete_key(scene, String.to_integer(n), String.to_integer(i)),
              "#{key} deleted."
            )

          _ ->
            changed.(:error, nil)
        end

      {["addev", who, _, word], [_, _, ms, _]} when is_number(ms) ->
        case {Scene.owner(who), effect(word)} do
          {owner, what} when owner == nil or what == nil ->
            changed.(:error, nil)

          {owner, what} ->
            changed.(
              Scene.add_event(scene, owner, ms, what),
              "#{who}: #{effect_word(what)} at #{round(ms)} ms."
            )
        end

      {["delev", event], _} ->
        case Regex.run(~r/^(u\d+|p)\.ev(\d+)$/, event) do
          [_, who, j] ->
            changed.(
              Scene.delete_event(scene, Scene.owner(who), String.to_integer(j)),
              "#{event} deleted."
            )

          _ ->
            changed.(:error, nil)
        end

      # (a visual that stays on the players: every spell the scene puts on anyone, offers or was tried is taken off them)
      {["clear"], _} ->
        spells = scene_spells(scene) ++ Map.get(play, :tried, [])

        {Enum.map(Enum.uniq(spells), &{:remove_aura, :players, &1}) ++
           [{:fade_end, :players}] ++
           Enum.map([2, 7, 19], &{:screen_effect_end, :players, &1}) ++
           Enum.map(
             scene_visuals(scene) ++ Map.get(play, :tried_visuals, []),
             &{:visual_effect_end, :players, &1}
           ) ++
           tell(data, "The scene's effects are taken off the players."), play}

      {["clear", _], [_, spell]} when is_number(spell) ->
        {[{:remove_aura, :players, round(spell)}] ++
           tell(data, "Spell #{round(spell)} is taken off the players."), play}

      {["try", who, word], _} ->
        case {Scene.owner(who), effect(word)} do
          {owner, what} when owner == nil or what == nil ->
            {tell(data, @usage), play}

          {owner, what} when owner == :players or play.staged ->
            tried = for({:spell, id} <- [what], do: id) ++ Map.get(play, :tried, [])

            {perform(owner, what, 1.0) ++
               tell(data, "#{String.capitalize(effect_word(what))} on #{who}."),
             play
             |> Map.put(:tried, Enum.uniq(tried))
             |> Map.put(
               :tried_visuals,
               Enum.uniq(
                 for({:visual, id} <- [what], do: id) ++ Map.get(play, :tried_visuals, [])
               )
             )}

          _ ->
            {tell(data, "The scene's units are not there: /c scene seek 0."), play}
        end

      {["reset"], _} ->
        {actions, play} = run(%{play | tuned: nil}, default, t, rate, playing?, true, now)
        {cancel(scene) ++ actions ++ tell(data, "The scene is as the data has it."), play}

      {["dump"], _} ->
        path = dump_path(opts[:name] || "scene")

        File.write!(
          path,
          Jason.encode!(Map.take(scene, ["units", "players", "end_ms", "mark_ms"]), pretty: true)
        )

        Logger.info("[Scene] #{opts[:name] || "scene"} written to #{path}")
        {tell(data, "Written to #{path} on the server."), play}

      _ ->
        {tell(data, @usage), play}
    end
  end

  # (the visual effects the scene puts on the players or offers: `clear` ends them)
  defp scene_visuals(scene) do
    Enum.uniq(
      for({_, _, {:visual, id}} <- Scene.events(scene, :players), do: id) ++
        for(
          ["v" <> id, _name] <- scene["effect_choices"] || [],
          {id, ""} <- [Integer.parse(id)],
          do: id
        )
    )
  end

  defp scene_spells(scene) do
    for(owner <- Scene.owners(scene), {_, _, {:spell, id}} <- Scene.events(scene, owner), do: id) ++
      for([id, _name] <- scene["effect_choices"] || [], is_integer(id), do: id)
  end

  # In the checkout's untracked `.tmp/scenes` when the server runs from one, else the system's temporary directory.
  defp dump_path(name) do
    local = Path.join([File.cwd!(), ".tmp", "scenes"])

    dir =
      if File.dir?(Path.join(File.cwd!(), ".tmp")) and File.mkdir_p(local) == :ok,
        do: local,
        else: System.tmp_dir!()

    Path.join(dir, "#{name}.json")
  end

  # The scene for the add-on: its clock, a line per unit (name, keys, events) and the players' events.
  defp state_lines(play, scene, now) do
    clock = play.clock || %{rate: 1.0, playing: false}

    events = fn owner ->
      Scene.events(scene, owner)
      |> Enum.map_join(";", fn
        {_, at, {:spell, id}} -> "#{at},s,#{id}"
        {_, at, {:visual, id}} -> "#{at},v,#{id}"
        {_, at, {:emote, id}} -> "#{at},m,#{id}"
        {_, at, {:stance, id}} -> "#{at},a,#{id}"
        {_, at, {:fade, ms}} -> "#{at},f,#{ms}"
        {_, at, {:screen, id}} -> "#{at},e,#{id}"
        {_, at, {:say, id}} -> "#{at},t,#{id}"
      end)
      |> blank()
    end

    [
      "[scene:clock] #{round(time(play, now))} #{clock.rate} #{if clock.playing, do: 1, else: 0} #{Scene.end_ms(scene)} #{if is_number(scene["mark_ms"]), do: scene["mark_ms"], else: -1}",
      "[scene:count] #{length(Scene.units(scene))}"
    ] ++
      for {unit, n} <- Enum.with_index(Scene.units(scene)) do
        keys =
          Enum.map_join(Scene.keys(unit), ";", fn k ->
            Enum.join([k["at_ms"] | k["position"] ++ k["look"]] ++ [if(k["ahead"], do: 1, else: 0)], ",")
          end)

        "[scene:unit] #{n} #{String.replace(unit["name"] || "Unit #{n}", " ", "_")} #{blank(keys)} #{events.(n)}"
      end ++ ["[scene:players] #{events.(:players)}"]
  end

  defp blank(""), do: "-"
  defp blank(text), do: text

  defp with_reply({actions, play}, data, text), do: {actions ++ tell(data, text), play}

  # A System chat line to the tester who typed the command.
  @doc "The actions that tell the tester of a `/c scene` command (`data`: the signal's) something."
  @spec tell(map(), String.t()) :: [tuple()]
  def tell(data, text), do: raw(data, "[scene] " <> text)

  defp raw(data, text) do
    case data[:gm] || data["gm"] do
      guid when is_integer(guid) -> [{:packet, guid, ServerChat.system(text)}]
      _ -> []
    end
  end

  defp number(word) do
    case Float.parse(to_string(word)) do
      {n, ""} -> n
      _ -> nil
    end
  end
end
