defmodule BezgelorWorld.Scripts.ProtogamesAcademy.Gromka do
  @moduledoc """
  Gromka the Flamewitch (objective 4496; Creature2 67594 / 71319): the encounter block in
  `protogames-academy.json` plus her three stages and the Shield and Destroy cycle
  (`Scripts.ProtogamesAcademy.Cycle`: 35 s, interrupt armor 3, a 5 s Moment of Opportunity; a cast
  that completes kills everyone).
  Research: `docs/dungeons/protogames-academy.md`, `docs/research/2026-10-12-protogames-academy.md`.

    * **stage 1** (100%): Fire Totems (67609) stand about her from her spawn (a wipe takes them, and the next pull
      brings them back); from the pull they hold their Flamethrower (76209) on, each sweeping its cone round all the time (`extra.spin`);
    * **stage 2** (66%): she teleports to the far end of her room (Teleport (Bottom) 76206), the totems
      go, red Flame Waves cross the room (`Scripts.ProtogamesAcademy.FlameWave`): from the moment she begins her
      Teleport until the stage's Shield and Destroy ends, each of `extra.wave`'s rows sends a wave every
      `every_ms` from its `at`, facing its `to` across the room (the rows start on alternate sides);
    * **stage 3** (33%): she teleports back (Teleport (Top) 76207); six of the totems (not the bottom left
      and middle right ones) and the waves together. The totems hold their cone still (patch 2015-09-29:
      they no longer rotate in the final phase; a tester's review of reference videos).

  Each stage starts a Shield and Destroy; she never chases (a caster). The totems and waves belong to the
  cast: an interrupt that gets through takes them away, ends the shield (her Dispel, the cycle's `dispel`)
  and lets her attack, which she does not before (she opens with the cast). Her Teleport to the bottom lands
  where `extra.teleport_at` says (the unit's `teleport_to`).

  ## The totems

  The Flamethrower is a held cone (its damage row ticks every 0.5 s until removed) whose proxy is Random
  Spin (76210), a 50 / 50 choice of Spin Left (76211) and Spin Right (76212): ForcedMove rows of no
  distance that turn the totem `turns` times round in `ms` (veteran 1.5 in 60 s: dataBits08 and dataBits03,
  our reading; normal 0.3202 in 29 s, as a tester measured it on the client, against those rows' 3 in 180 s). Here the script turns each totem a step every 0.5 s
  (`{:turn, ...}`). Each totem casts the cone once and holds it on (`repeat_ms:`: its damage every 0.5 s in the
  one cast, placed where the totem then faces), so the client draws the cone once and does not redraw it.

  A stage's `totems` is a count (spread on a circle about her, each turning the way Random Spin picks) or
  a list of places, `{"at": [x, y, z], "yaw": radians, "spin": "left" | "right"}`, each turning its own
  way every run (a tester's review of reference videos: the same places and directions every run).

  The first time she appears (the map script's signal `opening`) she does not attack at once: she waits out Phineas's
  line as her assessment opens (CommunicatorMessages 7439, played as her objective opens) for `extra.opening_ms`, then
  attacks the nearest player, unless someone struck her or came within her aggro range before. Her totems light and turn
  as the line begins.

  Signals to the map script: `boss_engaged` / `boss_reset` / `boss_down`, `shield_failed`.
  """
  use BezgelorWorld.Script.Encounter

  alias BezgelorWorld.Script.{Context, Encounter}
  alias BezgelorWorld.Scripts.ProtogamesAcademy.Cycle

  @flamethrower 76_209
  @tick_ms 500
  # (her Teleport is a multiphase cast that moves her in its third phase, 1.2 s in: SpellPhase 19951-19954)
  @after_teleport_ms 1_500

  @impl true
  # (she spawns in combat: her auto-attack is off from the start, or she swings before `on_enter_combat` runs)
  def on_load(ctx) do
    Encounter.chain(super(ctx), ctx, fn ctx ->
      # (her swings reach `extra.attack_range`, not their Spell4's 200 m)
      reach = if is_number(args(ctx).extra["attack_range"]), do: [{:set_flags, :self, %{attack_range: args(ctx).extra["attack_range"]}}], else: []

      {teleport_places(ctx) ++ reach ++ [{:auto_attack, :self, false}] ++ first_totems(ctx),
       Map.merge(state(ctx), Map.merge(Cycle.fresh(), %{spot: "top", spins: %{}, standing: 1}))}
    end)
  end

  @impl true
  def on_enter_combat(target, ctx) do
    # (the totems light at the pull, not with her first cast; those of her spawn, or new ones after a wipe took them:
    # a tester on the client, 2026-12-07)
    Encounter.chain(super(target, ctx), ctx, fn ctx ->
      Encounter.chain(Cycle.schedule(ctx, :first), ctx, fn ctx ->
        s = state(ctx)
        totems = if Map.get(s, :standing) == 1 and Context.spawned(ctx, "totems") != [], do: [], else: first_totems(ctx)
        {[{:auto_attack, :self, false}] ++ totems ++ [{:cancel_timer, :flame}, {:timer, :flame, 0}], Map.put(s, :standing, 1)}
      end)
    end)
  end

  @impl true
  def on_damaged(attacker, amount, ctx), do: Encounter.chain(super(attacker, amount, ctx), ctx, &Cycle.schedule(&1, :phase))

  @impl true
  def on_timer(:cycle_begin, _data, ctx) do
    s = state(ctx)
    stage = stage(ctx, s.retry || s.phase)

    if s.retry == nil and stage["spot"] != s.spot do
      # (no swing as she goes: the Teleport has no cast bar, so nothing else holds her attacks in its 1.2 s; they come
      # back with the next interrupt that gets through)
      {[{:cancel_timer, :flame}, {:despawn, {:spawned, "totems"}}, {:auto_attack, :self, false}] ++
         teleport(ctx, stage["spot"]) ++ waves_go(stage) ++ [{:timer, :stage_go, @after_teleport_ms}],
       %{s | spot: stage["spot"], pending: true, spins: %{}} |> Map.merge(%{waves_on: stage["waves"] != nil, standing: nil})}
    else
      stage_go(ctx)
    end
  end

  def on_timer(:stage_go, _data, ctx), do: stage_go(ctx)
  def on_timer(:cycle_end, _data, ctx), do: Cycle.finish(ctx)

  # The totems' flame: lit once on each totem and held on (`repeat_ms`: its damage every tick in the one cast; cast
  # again each tick, the client drew the cone afresh each time, a flicker: a tester on the client, 2026-12-07), and
  # each turned a step every half second when the stage's totems turn.
  def on_timer(:flame, _data, ctx) do
    s = state(ctx)
    totems = for guid <- Context.spawned(ctx, "totems"), match?(%{alive?: true}, Context.creature(ctx, guid)), do: guid

    # (before the fight, only while Phineas opens it: `on_signal(:opening, ...)`)
    if (s.phase == nil and not Map.get(s, :opening, false)) or totems == [] do
      :ok
    else
      lit = Map.get(s, :lit, MapSet.new())
      light = for guid <- totems, guid not in lit, do: {:cast, guid, @flamethrower, nil, repeat_ms: @tick_ms}
      s = Map.put(s, :lit, MapSet.new(totems))
      step = if stage(ctx, s.phase || 1)["spin"], do: step(ctx), else: 0.0

      if step == 0.0 do
        {light, s}
      else
        spins = Map.new(totems, &{&1, Map.get_lazy(s.spins, &1, fn -> direction(ctx, &1) end)})
        turns = for guid <- totems, do: {:turn, guid, spins[guid] * step, @tick_ms}
        {light ++ turns ++ [{:timer, :flame, @tick_ms}], %{s | spins: spins}}
      end
    end
  end

  # A wave from every row while the stage's cast runs (or is about to: her Teleport).
  def on_timer(:waves, _data, ctx) do
    s = state(ctx)

    case {s.cycle != nil or s.pending, stage(ctx, s.phase)["waves"]} do
      {true, %{"every_ms" => every}} -> wave_spawn(ctx) ++ [{:timer, :waves, every}]
      _ -> :ok
    end
  end

  # Phineas's opening line is over: she attacks the nearest player, if nobody pulled her meanwhile.
  def on_timer(:opening, _data, ctx) do
    if state(ctx).engaged_at == nil, do: [{:settle, :self}], else: :ok
  end

  def on_timer(name, data, ctx), do: super(name, data, ctx)

  @impl true
  # (the map script, as she appears for the first time: she waits for Phineas's line, a tester on the client, 2026-12-07)
  # The totems light and turn as the line begins (a tester on the client, 2026-12-07).
  def on_signal(:opening, _data, ctx) do
    {[{:timer, :opening, args(ctx).extra["opening_ms"] || 0}, {:cancel_timer, :flame}, {:timer, :flame, 0}], Map.put(state(ctx), :opening, true)}
  end
  def on_signal(name, data, ctx), do: super(name, data, ctx)

  @impl true
  def on_interrupted(spell4_ids, ctx) do
    case Cycle.interrupted(ctx, spell4_ids) do
      {actions, s} -> {actions ++ clear() ++ [{:auto_attack, :self, args(ctx).auto_attack}], Map.merge(s, %{spins: %{}, standing: nil})}
      other -> other
    end
  end

  @impl true
  def on_evade(ctx), do: Encounter.chain(super(ctx), ctx, &reset(&1, true))

  @impl true
  def on_death(killer, ctx), do: Encounter.chain(super(killer, ctx), ctx, &reset(&1, false))

  # (a wipe sends her back to where she stands at the pull)
  defp reset(ctx, home?) do
    {actions, s} = Cycle.reset(ctx)
    home = if home? and state(ctx).spot != "top", do: teleport(ctx, "top"), else: []

    # (a wipe takes the totems away too, until the next pull: a tester on the client, 2026-12-07)
    {actions ++ clear() ++ [{:auto_attack, :self, false}] ++ home, Map.merge(s, %{spot: "top", spins: %{}, standing: nil, opening: false})}
  end

  # The first stage's totems, there from her spawn (unlit until the pull; a tester on the client, 2026-12-07), or
  # from the pull after a wipe.
  defp first_totems(ctx) do
    totems = stage(ctx, 1)["totems"]
    if totems?(totems), do: [{:despawn, {:spawned, "totems"}}] ++ totem_spawn(ctx, totems), else: []
  end

  # What a cast brought into the room goes.
  defp clear, do: [{:cancel_timer, :flame}, {:cancel_timer, :waves}, {:despawn, {:spawned, "totems"}}, {:despawn, {:spawned, "waves"}}]

  # The stage's waves begin (the first at once).
  defp waves_go(%{"waves" => %{"every_ms" => _}}), do: [{:cancel_timer, :waves}, {:timer, :waves, 0}]
  defp waves_go(_stage), do: []

  # The stage's totems and waves, and a Shield and Destroy.
  defp stage_go(ctx) do
    s = state(ctx)
    stage = stage(ctx, s.retry || s.phase)

    # (the stage's totems may stand already: the first stage's, from her spawn)
    standing? = Map.get(s, :standing) == (s.phase || 1) and Context.spawned(ctx, "totems") != []

    {totems, s} =
      cond do
        s.retry != nil or not totems?(stage["totems"]) ->
          {[], s}

        # (lit at the pull)
        standing? ->
          {[], s}

        true ->
          {[{:cancel_timer, :flame}, {:despawn, {:spawned, "totems"}}] ++ totem_spawn(ctx, stage["totems"]) ++ [{:timer, :flame, 0}],
           Map.merge(s, %{spins: %{}, standing: s.phase || 1})}
      end

    # (begun with her Teleport, when the stage had one)
    waves = if s.retry == nil and not Map.get(s, :waves_on, false), do: waves_go(stage), else: []

    Encounter.chain({totems ++ waves, Map.put(s, :waves_on, false)}, ctx, &Cycle.begin/1)
  end

  # A wave at the start of every row: a field unit (a Simple entity, `FlameWave`) facing the row's `to`, the way
  # it walks.
  defp wave_spawn(ctx) do
    wave = args(ctx).extra["wave"] || %{}
    opts = [tag: "waves", entity_type: 10] ++ if(wave["faction"], do: [faction: wave["faction"]], else: []) ++ if(wave["level"], do: [level: wave["level"]], else: [])

    for %{"at" => [x, y, z], "to" => [tx, ty, tz]} <- wave["rows"] || [], is_integer(wave["creature"]) do
      at = {x / 1, y / 1, z / 1}
      {:spawn, wave["creature"], at, opts ++ [yaw: BezgelorCore.Telegraph.angle_to(at, {tx / 1, ty / 1, tz / 1})]}
    end
  end

  defp totems?(n) when is_integer(n), do: n > 0
  defp totems?(places), do: is_list(places) and places != []

  defp totem_spawn(ctx, totems) do
    id = if Encounter.difficulty(ctx) == "veteran", do: 71_320, else: 67_609
    level = (Context.owner(ctx) || %{})[:level]
    opts = [tag: "totems", faction: 1322] ++ if(level, do: [level: level], else: [])

    case totems do
      n when is_integer(n) ->
        [{:spawn, id, {:around, :self, 10.0}, [count: n] ++ opts}]

      places ->
        for %{"at" => [x, y, z]} = place <- places, do: {:spawn, id, {x / 1, y / 1, z / 1}, opts ++ [yaw: (place["yaw"] || 0.0) / 1]}
    end
  end

  # Which way a totem turns: its place's `spin`, else Random Spin's choice (76210: 50 / 50). 1 is left
  # (anticlockwise from above), -1 right.
  defp direction(ctx, guid) do
    place =
      with places when is_list(places) <- stage(ctx, state(ctx).phase)["totems"],
           %{position: at} <- Context.creature(ctx, guid) do
        Enum.min_by(places, fn %{"at" => [x, y, z]} -> Context.distance(at, {x / 1, y / 1, z / 1}) end, fn -> nil end)
      else
        _ -> nil
      end

    case place do
      %{"spin" => "left"} -> 1
      %{"spin" => "right"} -> -1
      _ -> Enum.random([1, -1])
    end
  end

  # The yaw a totem turns in one step: `turns` times round in `ms`.
  defp step(ctx) do
    case args(ctx).extra["spin"] do
      %{"turns" => turns, "ms" => ms} when is_number(turns) and is_number(ms) and ms > 0 -> 2 * :math.pi() * turns * @tick_ms / ms
      _ -> 0.0
    end
  end

  # Where her Teleports land when not at their WorldLocation (`extra.teleport_at`: spot => place).
  defp teleport_places(ctx) do
    extra = args(ctx).extra

    places =
      for {spot, [x, y, z]} <- extra["teleport_at"] || %{}, spell = get_in(extra, ["teleport", spot]), is_integer(spell), into: %{},
        do: {spell, {x / 1, y / 1, z / 1}}

    if places == %{}, do: [], else: [{:set_flags, :self, %{teleport_to: places}}]
  end

  # Her Teleport to `spot` (`extra.teleport`: the spell that takes her there).
  defp teleport(ctx, spot) do
    case get_in(args(ctx).extra, ["teleport", spot]) do
      spell when is_integer(spell) -> [{:cast, :self, spell, :self}]
      _ -> []
    end
  end

  defp stage(ctx, phase), do: get_in(args(ctx).extra, ["stages", to_string(phase || 1)]) || %{}
end
