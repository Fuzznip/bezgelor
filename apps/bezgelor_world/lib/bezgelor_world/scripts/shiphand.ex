defmodule BezgelorWorld.Scripts.Shiphand do
  @moduledoc """
  What the shiphand missions have in common: the 1 to 5 player instanced missions the group finder runs (the final client
  calls them expeditions): They Came from Fragment Zero!, Infestation, Rage Logic, Space Madness, Deep Space Exploration and
  The Gauntlet. (Evil from the Ether and Outpost M-13 are the older scripts of the same shape.)

  NexusForever's script for each is an `EventBaseContentMapScript` with one line: create the map's public event on load, put
  every player on its team, finish the match when the event finishes. All the gameplay is in the event's objectives (client
  data) and the creatures of its phases. So here a shiphand is

    * its **event definition** (`public_event_expeditions.json`): the order of the objectives, which creature completes which,
      which phase begins when (`BezgelorWorld.PublicEvent`);
    * its **instance document** (`instances/<slug>.json`): the creatures of each phase, the bosses' encounter scripts, the
      entrance, and a `shiphand` block for what else the mission does (below);
    * a **map script** (`use BezgelorWorld.Scripts.Shiphand, world: ..., event: ..., name: ...`) and an **event script**
      (`use BezgelorWorld.Scripts.Shiphand.Phases, world: ..., event: ...`): two lines each. They start the event on load, report its
      end to the group finder, count the group's deaths, emit `instance.completed` per player, bring a phase's creatures in, and do
      what the `shiphand` block says. No objective, creature, spell or place is named in the code: they are all in the data
      (GitHub #242).

  ## The `shiphand` block (written by `tools/research/shiphand_*.py`; every entry has a provenance and a basis)

    * `start_event` - the event started on load when it is not the mission's own (Rage Logic's vehicle choice, 213);
    * `events` - `%{"213" => %{"on_success" => %{"start" => 214, "teleport" => 24756}}}`: what the end of an event before the
      mission's own does;
    * `teleports` - `%{"2" => wl}`: the group is taken to a WorldLocation2 when a phase begins;
    * `phase_auras` - `%{"2" => [spell]}`: every player gets these auras when a phase begins (the Skeech ambush's root);
    * `join_auras` - `[spell]`: a player who joins gets them (Fragment Zero's low gravity);
    * `death_spawns` - `[%{creatures, spawn, aggro}]`: what comes out of a creature that dies (the Xenobite eggs' hatchlings);
    * `waves` - `[%{id, creatures, sites, pack, every_ms, cap, start, stop, aggro}]`: a pack of creatures appears at a site every
      `every_ms` while fewer than `cap` stand, from `start` (`"load"`, or an objective status) until `stop` (the Skeech hordes);
    * `holdouts` - `[%{id, start, site, radius, gap_ms, aggro, advance, waves | variants}]`: waves one after the other (the next comes in
      `gap_ms` after the one before is dead; `waves` is a list of waves, each a list of `%{creature, count}`; `variants` is a list of such
      lists, one of which is drawn when the holdout begins); each wave cleared advances `advance`'s objective (Space Madness's
      lab waves and air scrubbers);
    * `auras` - `[%{id, points, range, spell, every_ms, start, stop}]`: every `every_ms` each player within `range` of a point gets the
      spell, from `start` until `stop` (Infestation's open vents: Bio Contamination);
    * `escort` - a creature that runs along a path, waits for the group and is met by waves on the way (Captain Hugo);
    * `guide` - the same walk for a creature the phase already spawned (`adopt`), which stays where it ends (Fragment Zero's
      friendly Skeech leads the group to the ambush, the objective that starts the ambush counts the group there);
    * `projections` - `[%{creature, at, yaw, start, stop}]`: a unit that stands at a WorldLocation2 from `start` until `stop`
      (Fragment Zero's Life-Overseer projections, which the group follows from the ambush to each wing); one of each at a
      time, and none is left when the event ends.

  Logging `[Shiphand]`; telemetry `[:bezgelor, :shiphand, :started | :finished | :wave | :escort]`; event stream `instance.completed`.
  """

  require Logger

  alias BezgelorData.Instances
  alias BezgelorWorld.Script.Context
  alias BezgelorWorld.Scripts.Expedition

  @holdout_tick_ms 2_000

  defmacro __using__(opts) do
    world = Keyword.fetch!(opts, :world)
    event = Keyword.fetch!(opts, :event)
    name = Keyword.fetch!(opts, :name)

    quote do
      use BezgelorWorld.Script, map: unquote(world)

      alias BezgelorWorld.Scripts.Shiphand

      @shiphand_world unquote(world)
      @shiphand_event unquote(event)
      @shiphand_name unquote(name)

      @doc "The mission's public event."
      def public_event, do: @shiphand_event

      @impl true
      def on_load(ctx), do: Shiphand.load(ctx, @shiphand_world, @shiphand_event, @shiphand_name)

      @impl true
      def on_add_to_map(entity, ctx), do: Shiphand.joined(ctx, @shiphand_world, entity)

      @impl true
      def on_public_event_finish(event, result, ctx),
        do:
          Shiphand.event_finished(
            ctx,
            @shiphand_world,
            @shiphand_event,
            @shiphand_name,
            event,
            result
          )

      @impl true
      def on_public_event_objective(event, objective, status, count, ctx),
        do: Shiphand.objective(ctx, @shiphand_world, event, objective, status, count)

      @impl true
      def on_unit_death(unit, killer, ctx), do: Shiphand.died(ctx, @shiphand_world, unit, killer)

      @impl true
      def on_timer(name, data, ctx), do: Shiphand.timer(ctx, @shiphand_world, name, data)

      defoverridable on_load: 1,
                     on_add_to_map: 2,
                     on_public_event_finish: 3,
                     on_public_event_objective: 5,
                     on_unit_death: 3,
                     on_timer: 3
    end
  end

  @doc "The `shiphand` block of a world's instance document (empty when there is none)."
  @spec config(non_neg_integer()) :: map()
  def config(world), do: (Instances.for_world(world) || %{})["shiphand"] || %{}

  # -- the map script -------------------------------------------------------------------

  @doc "On load: start the mission's public event (or the block's `start_event`), and the waves that begin with the instance."
  def load(ctx, world, event, name) do
    cfg = config(world)
    start = cfg["start_event"] || event
    instance = Context.instance(ctx)

    Logger.info("[Shiphand] #{name} started (#{inspect(instance && instance.owner)})",
      zone_id: world
    )

    :telemetry.execute([:bezgelor, :shiphand, :started], %{count: 1}, %{
      world_id: world,
      event_id: start,
      name: name
    })

    waves =
      for w <- cfg["waves"] || [],
          into: %{},
          do: {w["id"], %{running: w["start"] in [nil, "load"], n: 0}}

    timers =
      for w <- cfg["waves"] || [],
          w["start"] in [nil, "load"],
          do: {:timer, {:wave, w["id"]}, w["every_ms"]}

    auras =
      for a <- cfg["auras"] || [],
          into: %{},
          do: {a["id"], %{running: a["start"] in [nil, "load"]}}

    aura_timers =
      for a <- cfg["auras"] || [],
          a["start"] in [nil, "load"],
          do: {:timer, {:aura, a["id"]}, a["every_ms"]}

    holdout_timers =
      for h <- cfg["holdouts"] || [],
          h["start"] in [nil, "load"],
          do: {:timer, {:holdout, h["id"]}, @holdout_tick_ms}

    {[{:public_event, :start, start}] ++ timers ++ aura_timers ++ holdout_timers,
     %{
       started_at: Context.now(ctx),
       deaths: 0,
       waves: waves,
       auras: auras,
       holdouts: %{},
       escort: nil,
       guide: nil
     }}
  end

  @doc "A player joined the map: the block's `join_auras`."
  def joined(_ctx, world, %{type: :player, guid: guid}) do
    for spell <- config(world)["join_auras"] || [], do: {:apply_aura, guid, spell}
  end

  def joined(_ctx, _world, _entity), do: :ok

  @doc """
  An event ended. The mission's own event: the group finder is told and `instance.completed` goes out for each player. Another event
  of the block's `events` (Rage Logic's vehicle choice): what its success starts and where it takes the group.
  """
  def event_finished(ctx, world, main, name, main, result),
    do: finish(ctx, world, main, name, result)

  def event_finished(_ctx, world, _main, _name, event, result) do
    case get_in(config(world), ["events", to_string(event), "on_success"]) do
      %{} = next when result == :success ->
        ((next["start"] && [{:public_event, :start, next["start"]}]) || []) ++
          ((next["teleport"] && [{:teleport, :players, {:world_location, next["teleport"]}}]) ||
             [])

      _ ->
        :ok
    end
  end

  @doc "Something died: a player (counted), or a creature that leaves another (the block's `death_spawns`)."
  def died(ctx, _world, %{type: :player}, _killer) do
    s = Context.state(ctx) || %{}
    {[], Map.put(s, :deaths, (s[:deaths] || 0) + 1)}
  end

  def died(ctx, world, %{creature_id: _id} = unit, _killer) do
    case death_spawns(ctx, world, config(world), unit) do
      [] -> :ok
      actions -> actions
    end
  end

  def died(_ctx, _world, _unit, _killer), do: :ok

  defp death_spawns(ctx, world, cfg, %{creature_id: id, position: position})
       when not is_nil(position) do
    for d <- cfg["death_spawns"] || [], id in (d["creatures"] || []) do
      {:spawn, creature(d["spawn"], difficulty(ctx)), position,
       spawn_opts(ctx, world, d, :death_spawn)}
    end
  end

  defp death_spawns(_ctx, _world, _cfg, _unit), do: []

  @doc "An objective of an event changed: the block's waves start and stop, its escort starts."
  def objective(ctx, world, event, objective, status, _count) do
    cfg = config(world)
    s = Context.state(ctx) || %{}

    {actions, waves} =
      Enum.reduce(cfg["waves"] || [], {[], s[:waves] || %{}}, fn w, {acc, waves} ->
        state = Map.get(waves, w["id"], %{running: false, n: 0})

        cond do
          trigger?(w["start"], event, objective, status) and not state.running ->
            {acc ++ [{:timer, {:wave, w["id"]}, w["every_ms"]}],
             Map.put(waves, w["id"], %{state | running: true})}

          trigger?(w["stop"], event, objective, status) and state.running ->
            {acc ++ [{:cancel_timer, {:wave, w["id"]}}],
             Map.put(waves, w["id"], %{state | running: false})}

          true ->
            {acc, waves}
        end
      end)

    {aura_actions, auras} =
      Enum.reduce(cfg["auras"] || [], {[], s[:auras] || %{}}, fn a, {acc, auras} ->
        state = Map.get(auras, a["id"], %{running: false})

        cond do
          trigger?(a["start"], event, objective, status) and not state.running ->
            {acc ++ [{:timer, {:aura, a["id"]}, a["every_ms"]}],
             Map.put(auras, a["id"], %{running: true})}

          trigger?(a["stop"], event, objective, status) and state.running ->
            {acc ++ [{:cancel_timer, {:aura, a["id"]}}],
             Map.put(auras, a["id"], %{running: false})}

          true ->
            {acc, auras}
        end
      end)

    {holdout_actions, holdouts} =
      Enum.reduce(cfg["holdouts"] || [], {[], s[:holdouts] || %{}}, fn h, {acc, holdouts} ->
        if trigger?(h["start"], event, objective, status) and not Map.has_key?(holdouts, h["id"]) do
          variants = h["variants"] || [h["waves"]]

          {acc ++ [{:timer, {:holdout, h["id"]}, @holdout_tick_ms}],
           Map.put(holdouts, h["id"], %{
             wave: 0,
             variant: Enum.random(variants),
             next_at: 0,
             running: true
           })}
        else
          {acc, holdouts}
        end
      end)

    {escort_actions, escort} =
      escort_trigger(ctx, world, :escort, cfg["escort"], event, objective, status, s[:escort])

    {guide_actions, guide} =
      escort_trigger(ctx, world, :guide, cfg["guide"], event, objective, status, s[:guide])

    {projection_actions, standing} =
      projections(ctx, world, cfg["projections"], event, objective, status, s[:projections])

    result =
      actions ++
        aura_actions ++ holdout_actions ++ escort_actions ++ guide_actions ++ projection_actions

    if result == [] and waves == s[:waves] and escort == s[:escort] and guide == s[:guide],
      do: :ok,
      else:
        {result,
         Map.merge(s, %{
           waves: waves,
           auras: auras,
           holdouts: holdouts,
           escort: escort,
           guide: guide,
           projections: standing
         })}
  end

  # A projection stands at its place from its `start` until its `stop` (Fragment Zero's Life-Overseer projections, which the
  # group follows from the ambush to each wing: the client shows each while its visibility prerequisite holds). It is put up
  # once: an objective reports `active` again on every count it makes (each of the ambush's eight kills), and each report
  # used to put up another copy on the same spot (retest A27, 1.1.4: "5 copies on top of each other"). `standing`: the
  # creature ids of the projections up now.
  defp projections(ctx, world, list, event, objective, status, standing) do
    Enum.reduce(list || [], {[], standing || MapSet.new()}, fn p, {acc, standing} ->
      id = p["creature"]
      tag = {:projection, id}

      cond do
        trigger?(p["start"], event, objective, status) and not MapSet.member?(standing, id) ->
          spawn =
            {:spawn, creature(id, difficulty(ctx)), position(p["at"]),
             %{tag: tag, aggro: false, yaw: (p["yaw"] || 0.0) / 1}
             |> then(&if(p["faction"], do: Map.put(&1, :faction, p["faction"]), else: &1))
             |> then(&if(l = level(world, ctx), do: Map.put(&1, :level, l), else: &1))}

          {acc ++ [spawn], MapSet.put(standing, id)}

        trigger?(p["stop"], event, objective, status) ->
          {acc ++ [{:despawn, {:spawned, tag}}], MapSet.delete(standing, id)}

        true ->
          {acc, standing}
      end
    end)
  end

  # The event is over (done, failed or reset): no projection is left standing.
  defp projections_down(world) do
    for p <- config(world)["projections"] || [],
        do: {:despawn, {:spawned, {:projection, p["creature"]}}}
  end

  defp trigger?(%{"event" => e, "objective" => o, "status" => st}, event, objective, status),
    do: e == event and o == objective and st == to_string(status)

  defp trigger?(_, _, _, _), do: false

  @doc "A timer: a wave is due, the escort looks round."
  def timer(ctx, world, {:wave, id}, _data), do: wave(ctx, world, id)
  def timer(ctx, world, {:aura, id}, _data), do: aura(ctx, world, id)
  def timer(ctx, world, {:holdout, id}, _data), do: holdout(ctx, world, id)

  def timer(ctx, world, :escort, _data),
    do: escort_tick(ctx, world, :escort, config(world)["escort"])

  def timer(ctx, world, :guide, _data),
    do: escort_tick(ctx, world, :guide, config(world)["guide"])

  def timer(_ctx, _world, _name, _data), do: :ok

  # -- waves ----------------------------------------------------------------------------

  defp wave(ctx, world, id) do
    cfg = config(world)
    s = Context.state(ctx) || %{}

    with %{} = w <- Enum.find(cfg["waves"] || [], &(&1["id"] == id)),
         %{running: true, n: n} = state <- get_in(s, [:waves, id]) do
      difficulty = difficulty(ctx)
      tag = String.to_atom("wave_#{id}")

      alive =
        Enum.count(Context.spawned(ctx, tag), fn guid ->
          match?(%{alive?: true}, Context.creature(ctx, guid))
        end)

      again = {:timer, {:wave, id}, w["every_ms"]}

      if alive >= (w["cap"] || 12) do
        {[again], s}
      else
        sites = w["sites"]
        site = Enum.at(sites, rem(n, length(sites)))
        center = position(site)
        pack = Enum.take(Stream.cycle(w["creatures"]), w["pack"] || 3)
        points = ring(center, w["radius"] || 4.0, length(pack))

        spawns =
          for {c, p} <- Enum.zip(pack, points),
              do: {:spawn, creature(c, difficulty), p, spawn_opts(ctx, world, w, tag)}

        :telemetry.execute([:bezgelor, :shiphand, :wave], %{count: length(pack)}, %{
          world_id: world,
          wave: id,
          n: n + 1
        })

        {spawns ++ [again], put_in(s, [:waves, id], %{state | n: n + 1})}
      end
    else
      _ -> :ok
    end
  end

  # -- holdouts -------------------------------------------------------------------------

  defp holdout(ctx, world, id) do
    s = Context.state(ctx) || %{}

    with %{} = h <- Enum.find(config(world)["holdouts"] || [], &(&1["id"] == id)),
         %{running: true, wave: wave, variant: variant, next_at: next_at} = state <-
           get_in(s, [:holdouts, id]) do
      now = Context.now(ctx)
      tag = String.to_atom("holdout_#{id}")

      alive =
        Enum.count(Context.spawned(ctx, tag), fn guid ->
          match?(%{alive?: true}, Context.creature(ctx, guid))
        end)

      again = {:timer, {:holdout, id}, @holdout_tick_ms}
      advance = h["advance"]

      spawn_wave = fn ->
        center = position(h["site"])
        list = Enum.at(variant, wave)

        kinds =
          Enum.flat_map(list, fn %{"creature" => c, "count" => n} ->
            List.duplicate(creature(c, difficulty(ctx)), n)
          end)

        spawns =
          for {c, p} <- Enum.zip(kinds, ring(center, h["radius"] || 10.0, length(kinds))),
              do: {:spawn, c, p, spawn_opts(ctx, world, h, tag)}

        :telemetry.execute([:bezgelor, :shiphand, :wave], %{count: length(kinds)}, %{
          world_id: world,
          wave: id,
          n: wave + 1
        })

        {spawns ++ [again], put_in(s, [:holdouts, id], %{state | wave: wave + 1, next_at: 0})}
      end

      cond do
        # still fighting
        alive > 0 ->
          {[again], s}

        # the first wave
        wave == 0 ->
          spawn_wave.()

        # a wave is dead and not yet counted: it counts, and the next one is due after the gap
        next_at == 0 ->
          counted =
            (advance &&
               [
                 {:public_event, :advance, advance["event"], advance["objective"],
                  advance["amount"] || 1}
               ]) || []

          if wave >= length(variant) do
            {counted, put_in(s, [:holdouts, id], %{state | running: false})}
          else
            {counted ++ [again],
             put_in(s, [:holdouts, id], %{state | next_at: now + (h["gap_ms"] || 3_000)})}
          end

        # the gap has passed
        now >= next_at ->
          spawn_wave.()

        true ->
          {[again], s}
      end
    else
      _ -> :ok
    end
  end

  # -- auras ----------------------------------------------------------------------------

  defp aura(ctx, world, id) do
    s = Context.state(ctx) || %{}

    with %{} = a <- Enum.find(config(world)["auras"] || [], &(&1["id"] == id)),
         %{running: true} <- get_in(s, [:auras, id]) do
      points = Enum.map(a["points"], &position/1)
      range = (a["range"] || 10.0) / 1

      hit =
        for p <- Context.players(ctx),
            p.alive?,
            Enum.any?(points, &(Context.distance(p.position, &1) <= range)),
            do: {:apply_aura, p.guid, a["spell"]}

      {hit ++ [{:timer, {:aura, id}, a["every_ms"]}], s}
    else
      _ -> :ok
    end
  end

  # -- the escorts ---------------------------------------------------------------------
  #
  # An escort walks along its `path` with the group: `escort` (Captain Hugo) is spawned when its objective starts and is removed
  # at the end of its path. `guide` (Fragment Zero's friendly Skeech) is already on the map (the phase that starts with its objective
  # spawns it: `adopt`); it walks the group to the ambush and stays there (`stay`). Its `stop` ends the walk.

  defp escort_trigger(ctx, world, name, %{"start" => start} = e, event, objective, status, nil) do
    if trigger?(start, event, objective, status) do
      difficulty = difficulty(ctx)

      spawn =
        if e["adopt"],
          do: [],
          else: [
            {:spawn, creature(e["creature"], difficulty), position(hd(e["path"])),
             %{tag: name, faction: e["faction"], level: level(world, ctx), yaw: 0.0}}
          ]

      Logger.info("[Shiphand] #{name} #{inspect(e["creature"])} sets off", zone_id: world)
      :telemetry.execute([:bezgelor, :shiphand, :escort], %{leg: 0}, %{event: "started"})

      {spawn ++
         [
           {:set_flags, escort_ref(name, e, ctx), %{passive: true}},
           {:timer, name, e["tick_ms"] || 2_000}
         ], %{leg: 0}}
    else
      {[], nil}
    end
  end

  defp escort_trigger(
         _ctx,
         _world,
         name,
         %{"stop" => stop},
         event,
         objective,
         status,
         %{} = escort
       ) do
    if trigger?(stop, event, objective, status),
      do: {[{:cancel_timer, name}], :done},
      else: {[], escort}
  end

  defp escort_trigger(_ctx, _world, _name, _e, _event, _objective, _status, escort),
    do: {[], escort}

  # The creature an escort's actions name: the one the phase spawned (`adopt`), or the one this escort spawned.
  defp escort_ref(_name, %{"adopt" => true} = e, ctx),
    do: {:creature_id, creature(e["creature"], difficulty(ctx))}

  defp escort_ref(name, _e, _ctx), do: {:spawned, name}

  defp escort_tick(ctx, world, name, %{} = e) do
    s = Context.state(ctx) || %{}
    again = {:timer, name, e["tick_ms"] || 2_000}

    case {s[name], Context.creatures(ctx, creature(e["creature"], difficulty(ctx)))} do
      {%{leg: leg} = escort, [runner | _]} ->
        escort_walk(ctx, world, name, e, s, escort, leg, runner)

      # the adopted creature is not on the map yet (the phase that spawns it has not begun): look again
      {%{}, []} ->
        if e["adopt"], do: {[again], s}, else: :ok

      _ ->
        :ok
    end
  end

  defp escort_tick(_ctx, _world, _name, _e), do: :ok

  defp escort_walk(ctx, world, name, e, s, escort, leg, runner) do
    again = {:timer, name, e["tick_ms"] || 2_000}
    ref = escort_ref(name, e, ctx)
    path = e["path"]
    target = position(Enum.at(path, leg + 1))
    near = Context.players_in_range(ctx, runner.position, e["near"] || 45.0)

    cond do
      near == [] ->
        {[{:stop, ref}, again], s}

      Context.distance(runner.position, target) < (e["arrive"] || 5.0) ->
        next = leg + 1
        last? = next + 1 >= length(path)

        waves =
          for c <- get_in(e, ["waves", to_string(next)]) || [],
              do:
                {:spawn, creature(c, difficulty(ctx)), ring(target, 8.0, 3),
                 spawn_opts(ctx, world, %{"aggro" => true}, :escort_wave)}

        if last? do
          :telemetry.execute([:bezgelor, :shiphand, :escort], %{leg: next}, %{event: "arrived"})
          {[if(e["stay"], do: {:stop, ref}, else: {:despawn, ref})], Map.put(s, name, :done)}
        else
          ahead = position(Enum.at(path, next + 1))

          {waves ++ [{:move_to, ref, ahead, e["speed"] || 6.0}, again],
           Map.put(s, name, %{escort | leg: next})}
        end

      runner.ai_state in [:idle, :aware] ->
        {[{:move_to, ref, target, e["speed"] || 6.0}, again], s}

      true ->
        {[again], s}
    end
  end

  # -- the end --------------------------------------------------------------------------

  @doc "The mission ended: the group finder is told, `instance.completed` goes out for each player."
  def finish(ctx, world, event, name, result) do
    s = Context.state(ctx) || %{}
    elapsed_s = div(max(Context.now(ctx) - (s[:started_at] || Context.now(ctx)), 0), 1000)
    pe = BezgelorWorld.Zone.PublicEvents.get(ctx.z).events[event]
    medal = if pe && result == :success, do: BezgelorWorld.PublicEvent.medal_tier(pe, 0), else: 0
    points = if pe, do: BezgelorWorld.PublicEvent.medal_points(pe), else: 0
    outcome = if result == :success, do: :success, else: :failure

    for p <- Context.players(ctx) do
      Bezgelor.Events.emit(:instance_completed, %{
        character_id: p.character_id,
        world_id: world,
        difficulty: BezgelorWorld.Script.Encounter.difficulty(ctx),
        duration_s: elapsed_s,
        medal: medal,
        medal_points: points,
        deaths: s[:deaths] || 0,
        outcome: to_string(outcome)
      })
    end

    :telemetry.execute(
      [:bezgelor, :shiphand, :finished],
      %{duration_s: elapsed_s, deaths: s[:deaths] || 0, medal: medal},
      %{world_id: world, event_id: event, name: name, outcome: outcome}
    )

    Logger.info(
      "[Shiphand] #{name} finished: #{outcome}, medal #{medal}, #{elapsed_s} s, #{s[:deaths] || 0} deaths",
      zone_id: world
    )

    {projections_down(world) ++ [{:match, :finish, outcome}, {:cancel_timers}],
     Map.put(s, :projections, MapSet.new())}
  end

  # -- the event script -----------------------------------------------------------------

  @doc """
  The actions that begin a phase: its creatures (the instance document's spawns of that phase at the instance's difficulty,
  `Scripts.Expedition.phase_actions/3`), the block's teleport and auras.
  """
  def phase(world, phase, ctx) do
    cfg = config(world)
    key = to_string(phase)

    Expedition.phase_actions(world, phase, difficulty(ctx)) ++
      ((cfg["teleports"][key] && [{:teleport, :players, {:world_location, cfg["teleports"][key]}}]) ||
         []) ++
      for(spell <- cfg["phase_auras"][key] || [], do: {:apply_aura, :players, spell})
  end

  @doc "`:normal` or `:veteran`."
  def difficulty(ctx) do
    case BezgelorWorld.Script.Encounter.difficulty(ctx) do
      "veteran" -> :veteran
      _ -> :normal
    end
  end

  # -- helpers --------------------------------------------------------------------------

  # A creature id of the data: one id, or `%{"normal" => n, "veteran" => v}`.
  defp creature(%{} = ids, :veteran), do: ids["veteran"] || ids["normal"]
  defp creature(%{} = ids, _), do: ids["normal"] || ids["veteran"]
  defp creature(id, _), do: id

  defp level(world, ctx) do
    key =
      if difficulty(ctx) == :veteran, do: "veteran_creature_level", else: "normal_creature_level"

    get_in(Instances.for_world(world) || %{}, ["level", key])
  end

  defp spawn_opts(ctx, world, w, tag) do
    %{tag: tag, aggro: w["aggro"] == true}
    |> then(&if(w["faction"], do: Map.put(&1, :faction, w["faction"]), else: &1))
    |> then(&if(l = level(world, ctx), do: Map.put(&1, :level, l), else: &1))
  end

  # A position of the data: [x, y, z] or a WorldLocation2 id.
  defp position([x, y, z]), do: {x / 1, y / 1, z / 1}

  defp position(id) when is_integer(id) do
    {:ok, w} = BezgelorData.get_world_location(id)
    {w.position0 / 1, w.position1 / 1, w.position2 / 1}
  end

  defp ring({x, y, z}, radius, count) do
    for i <- 0..(count - 1) do
      a = 2 * :math.pi() * i / count
      {x + radius * :math.cos(a), y, z + radius * :math.sin(a)}
    end
  end
end

defmodule BezgelorWorld.Scripts.Shiphand.Phases do
  @moduledoc """
  The event script of a shiphand mission: `use BezgelorWorld.Scripts.Shiphand.Phases, world: 3180, event: 680`. A phase of the
  event brings its creatures in and does what the instance document's `shiphand` block says (`Shiphand.phase/3`).
  """
  defmacro __using__(opts) do
    world = Keyword.fetch!(opts, :world)
    event = Keyword.fetch!(opts, :event)

    quote do
      use BezgelorWorld.Script, public_event: unquote(event)

      @impl true
      def on_public_event_phase(phase, ctx),
        do: BezgelorWorld.Scripts.Shiphand.phase(unquote(world), phase, ctx)
    end
  end
end
