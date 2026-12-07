defmodule BezgelorWorld.Scripts.ProtogamesAcademy.Gromka do
  @moduledoc """
  Gromka the Flamewitch (objective 4496; Creature2 67594 / 71319): the encounter block in
  `protogames-academy.json` plus her three stages and the Shield and Destroy cycle
  (`Scripts.ProtogamesAcademy.Cycle`: 35 s, interrupt armor 3, a 5 s Moment of Opportunity; a cast
  that completes kills everyone).
  Research: `docs/dungeons/protogames-academy.md`, `docs/research/2026-10-12-protogames-academy.md`.

    * **stage 1** (100%): Fire Totems (67609) stand about her and hold their Flamethrower (76209) on,
      each sweeping its cone round all the time (`extra.spin`);
    * **stage 2** (66%): she teleports to the far end of her room (Teleport (Bottom) 76206), the totems
      go, red Flame Waves cross the room from both sides (`Scripts.ProtogamesAcademy.FlameWave`: a pair
      at `extra.wave`'s places, `first_ms` into the stage's cast and every `every_ms` while it runs);
    * **stage 3** (33%): she teleports back (Teleport (Top) 76207); totems and waves together. The totems
      hold their cone still (patch 2015-09-29: they no longer rotate in the final phase).

  Each stage starts a Shield and Destroy; she never chases (a caster). The totems and waves belong to the
  cast: an interrupt that gets through takes them away, ends the shield (her Dispel, the cycle's `dispel`)
  and lets her attack, which she does not before (she opens with the cast). Her Teleport to the bottom lands
  where `extra.teleport_at` says (the unit's `teleport_to`).

  ## The totems

  The Flamethrower is a held cone (its damage row ticks every 0.5 s until removed) whose proxy is Random
  Spin (76210), a 50 / 50 choice of Spin Left (76211) and Spin Right (76212): ForcedMove rows of no
  distance that turn the totem `turns` times round in `ms` (normal 3 in 180 s, veteran 1.5 in 60 s;
  dataBits08 and dataBits03, our reading). Here the script turns each totem a step every 0.5 s
  (`{:turn, ...}`) and casts the cone again at each step, as the Flame Waves do with their field.

  A stage's `totems` is a count (spread on a circle about her, each turning the way Random Spin picks) or
  a list of places, `{"at": [x, y, z], "yaw": radians, "spin": "left" | "right"}`, each turning its own
  way every run (a tester's review of reference videos: the same places and directions every run).

  Signals to the map script: `boss_engaged` / `boss_reset` / `boss_down`, `shield_failed`.
  """
  use BezgelorWorld.Script.Encounter

  alias BezgelorWorld.Script.{Context, Encounter}
  alias BezgelorWorld.Scripts.ProtogamesAcademy.Cycle

  @flamethrower 76_209
  @tick_ms 500
  @first_flame_ms 1_000
  # (her Teleport is a multiphase cast that moves her in its third phase, 1.2 s in: SpellPhase 19951-19954)
  @after_teleport_ms 1_500

  @impl true
  def on_load(ctx), do: Encounter.chain(super(ctx), ctx, fn ctx -> {teleport_places(ctx), Map.merge(state(ctx), Map.merge(Cycle.fresh(), %{spot: "top", spins: %{}}))} end)

  @impl true
  def on_enter_combat(target, ctx) do
    Encounter.chain(super(target, ctx), ctx, fn ctx -> Encounter.chain(Cycle.schedule(ctx, :first), ctx, fn _ -> [{:auto_attack, :self, false}] end) end)
  end

  @impl true
  def on_damaged(attacker, amount, ctx), do: Encounter.chain(super(attacker, amount, ctx), ctx, &Cycle.schedule(&1, :phase))

  @impl true
  def on_timer(:cycle_begin, _data, ctx) do
    s = state(ctx)
    stage = stage(ctx, s.retry || s.phase)

    if s.retry == nil and stage["spot"] != s.spot do
      {[{:cancel_timer, :flame}, {:despawn, {:spawned, "totems"}}] ++ teleport(ctx, stage["spot"]) ++ [{:timer, :stage_go, @after_teleport_ms}],
       %{s | spot: stage["spot"], pending: true, spins: %{}}}
    else
      stage_go(ctx)
    end
  end

  def on_timer(:stage_go, _data, ctx), do: stage_go(ctx)
  def on_timer(:cycle_end, _data, ctx), do: Cycle.finish(ctx)

  # The totems' held flame: cast again, and each turned a step, every half second.
  def on_timer(:flame, _data, ctx) do
    s = state(ctx)
    totems = for guid <- Context.spawned(ctx, "totems"), match?(%{alive?: true}, Context.creature(ctx, guid)), do: guid

    if s.phase == nil or totems == [] do
      :ok
    else
      spins = Map.new(totems, &{&1, Map.get_lazy(s.spins, &1, fn -> direction(ctx, &1) end)})
      step = if stage(ctx, s.phase)["spin"], do: step(ctx), else: 0.0
      turns = if step == 0.0, do: [], else: for(guid <- totems, do: {:turn, guid, spins[guid] * step, @tick_ms})

      {[{:cast, {:spawned, "totems"}, @flamethrower, nil}] ++ turns ++ [{:timer, :flame, @tick_ms}], %{s | spins: spins}}
    end
  end

  # A pair of Flame Waves while the cast runs.
  def on_timer(:waves, _data, ctx) do
    s = state(ctx)

    case {s.cycle, stage(ctx, s.phase)["waves"]} do
      {%{}, %{"every_ms" => every}} -> wave_spawn(ctx) ++ [{:timer, :waves, every}]
      _ -> :ok
    end
  end

  def on_timer(name, data, ctx), do: super(name, data, ctx)

  @impl true
  def on_interrupted(spell4_ids, ctx) do
    case Cycle.interrupted(ctx, spell4_ids) do
      {actions, s} -> {actions ++ clear() ++ [{:auto_attack, :self, args(ctx).auto_attack}], %{s | spins: %{}}}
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
    {actions ++ [{:cancel_timer, :flame}, {:cancel_timer, :waves}] ++ home, Map.merge(s, %{spot: "top", spins: %{}})}
  end

  # What a cast brought into the room goes.
  defp clear, do: [{:cancel_timer, :flame}, {:cancel_timer, :waves}, {:despawn, {:spawned, "totems"}}, {:despawn, {:spawned, "waves"}}]

  # The stage's totems and waves, and a Shield and Destroy.
  defp stage_go(ctx) do
    s = state(ctx)
    stage = stage(ctx, s.retry || s.phase)

    {totems, s} =
      if s.retry == nil and totems?(stage["totems"]) do
        {[{:cancel_timer, :flame}, {:despawn, {:spawned, "totems"}}] ++ totem_spawn(ctx, stage["totems"]) ++ [{:timer, :flame, @first_flame_ms}], %{s | spins: %{}}}
      else
        {[], s}
      end

    waves =
      case stage["waves"] do
        %{"first_ms" => first} when s.retry == nil -> [{:cancel_timer, :waves}, {:timer, :waves, first}]
        _ -> []
      end

    Encounter.chain({totems ++ waves, s}, ctx, &Cycle.begin/1)
  end

  defp wave_spawn(ctx) do
    wave = args(ctx).extra["wave"] || %{}
    opts = [tag: "waves"] ++ if(wave["faction"], do: [faction: wave["faction"]], else: []) ++ if(wave["level"], do: [level: wave["level"]], else: [])

    for [x, y, z] <- wave["at"] || [], is_integer(wave["creature"]), do: {:spawn, wave["creature"], {x / 1, y / 1, z / 1}, opts}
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
