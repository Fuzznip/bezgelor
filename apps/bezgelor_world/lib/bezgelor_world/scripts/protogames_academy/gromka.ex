defmodule BezgelorWorld.Scripts.ProtogamesAcademy.Gromka do
  @moduledoc """
  Gromka the Flamewitch (objective 4496; Creature2 67594 / 71319): the encounter block in
  `protogames-academy.json` plus her three stages and the Shield and Destroy cycle
  (`Scripts.ProtogamesAcademy.Cycle`: 35 s, interrupt armor 3, a 5 s Moment of Opportunity).
  Research: `docs/dungeons/protogames-academy.md`, `docs/research/2026-10-12-protogames-academy.md`.

    * **stage 1** (100%): three Fire Totems (67609) around her, each aimed at a random player
      every 6 s (the retail cone spins; ours is a burst of Flamethrowers 0.8 s apart);
    * **stage 2** (66%): she dashes to the opposite end of her room (the anchors of Teleport
      76206 / 76207), the totems go, red Flame Waves cross the room from both sides
      (`Scripts.ProtogamesAcademy.FlameWave`, the ability's spawns);
    * **stage 3** (33%): back to the first end, totems and waves together; the totems no longer
      rotate (patch 2015-09-29): they are aimed every 14 s instead of 6 s, and the waves come
      less often.

  Each stage starts a Shield and Destroy; she never chases (a caster).
  Signals to the map script: `boss_engaged` / `boss_reset` / `boss_down`, `shield_failed`.
  """
  use BezgelorWorld.Script.Encounter

  alias BezgelorWorld.Script.{Context, Encounter}
  alias BezgelorWorld.Scripts.ProtogamesAcademy.Cycle

  @flamethrower 76_209
  @burst 4
  @burst_ms 800
  @dash_wait_ms 1_500

  @impl true
  def on_load(ctx), do: Encounter.chain(super(ctx), ctx, fn ctx -> {[], Map.merge(state(ctx), Map.merge(Cycle.fresh(), %{spot: "top"}))} end)

  @impl true
  def on_enter_combat(target, ctx), do: Encounter.chain(super(target, ctx), ctx, &Cycle.schedule(&1, :first))

  @impl true
  def on_damaged(attacker, amount, ctx), do: Encounter.chain(super(attacker, amount, ctx), ctx, &Cycle.schedule(&1, :phase))

  @impl true
  def on_timer(:cycle_begin, _data, ctx) do
    s = state(ctx)
    stage = stage(ctx, s.retry || s.phase)

    if s.retry == nil and stage["spot"] != s.spot do
      speed = args(ctx).extra["dash_speed"] || 120.0

      {[{:despawn, {:spawned, "totems"}}, {:move_to, :self, spot(ctx, stage["spot"]), speed}, {:timer, :stage_go, @dash_wait_ms}],
       %{s | spot: stage["spot"], pending: true}}
    else
      stage_go(ctx)
    end
  end

  def on_timer(:stage_go, _data, ctx), do: stage_go(ctx)
  def on_timer(:cycle_end, _data, ctx), do: Cycle.finish(ctx)

  # The totems turn towards a player: a short burst of Flamethrowers.
  def on_timer(:aim, _data, ctx) do
    s = state(ctx)
    stage = stage(ctx, s.phase)

    case {s.phase, Context.random_player(ctx, 150.0)} do
      {nil, _} ->
        :ok

      {_, nil} ->
        [{:timer, :aim, stage["aim_ms"] || 6000}]

      {_, player} ->
        [{:cast, {:spawned, "totems"}, @flamethrower, player.guid}] ++
          for(n <- 1..(@burst - 1), do: {:timer, {:flame, player.guid, n}, n * @burst_ms}) ++ [{:timer, :aim, stage["aim_ms"] || 6000}]
    end
  end

  def on_timer({:flame, guid, _n}, _data, ctx) do
    if state(ctx).phase && Context.player(ctx, guid), do: [{:cast, {:spawned, "totems"}, @flamethrower, guid}], else: :ok
  end

  def on_timer(name, data, ctx), do: super(name, data, ctx)

  @impl true
  def on_interrupted(spell4_ids, ctx), do: Cycle.interrupted(ctx, spell4_ids)

  @impl true
  def on_evade(ctx), do: Encounter.chain(super(ctx), ctx, &reset(&1, true))

  @impl true
  def on_death(killer, ctx), do: Encounter.chain(super(killer, ctx), ctx, &reset(&1, false))

  # (a wipe sends her back to where she stands at the pull)
  defp reset(ctx, home?) do
    {actions, s} = Cycle.reset(ctx)
    home = if home? and state(ctx).spot != "top", do: [{:move_to, :self, spot(ctx, "top"), 120.0}], else: []
    {actions ++ home, %{s | spot: "top"}}
  end

  # The stage's totems and a Shield and Destroy.
  defp stage_go(ctx) do
    s = state(ctx)
    stage = stage(ctx, s.retry || s.phase)

    totems =
      if s.retry == nil and (stage["totems"] || 0) > 0 do
        [{:despawn, {:spawned, "totems"}}] ++ totem_spawn(ctx, stage["totems"]) ++ [{:timer, :aim, 2500}]
      else
        []
      end

    Encounter.chain({totems, s}, ctx, &Cycle.begin/1)
  end

  defp totem_spawn(ctx, count) do
    id = if Encounter.difficulty(ctx) == "veteran", do: 71_320, else: 67_609
    level = (Context.owner(ctx) || %{})[:level]
    opts = [tag: "totems", count: count, faction: 1322] ++ if(level, do: [level: level], else: [])
    [{:spawn, id, {:around, :self, 10.0}, opts}]
  end

  defp stage(ctx, phase), do: get_in(args(ctx).extra, ["stages", to_string(phase || 1)]) || %{}

  defp spot(ctx, name) do
    [x, y, z] = get_in(args(ctx).extra, ["spots", name])
    {x / 1, y / 1, z / 1}
  end
end
