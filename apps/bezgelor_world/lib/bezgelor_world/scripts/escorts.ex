defmodule BezgelorWorld.Scripts.Escorts do
  @moduledoc """
  Walks the escort and watch objectives' units (bez-yvb, `BezgelorWorld.Escorts`). Bound by
  `BezgelorWorld.Script.Registry` to every world that has one, beside the world's own scripts.

  A player whose escort objective can be done now (`Escorts.ready?/2`: its quest accepted, the objective
  open, the required objectives before it done) and who stands within `Escorts.start_range/0` of the
  route's start (a watch: within `Escorts.watch_range/0` of its end) gets their own copy of the unit there,
  facing along the route. It walks the route point by point (`{:move_to, ...}`, the creature mover) at the
  route's speed:

    * at a point that has a node event it uses the nearest unit of the event's creature for the player
      (`{:use_unit, ...}`: Calidor's Strange Panels, 6878);
    * an escort's unit waits at a point while its player is farther than `Escorts.wait_range/0` from it,
      and goes on when they come back;
    * where the route rises higher than a player can jump (`route.jumps`), a follower within
      `Escorts.jump_range/0` of the foot, once the unit has left it, casts the jump spells on themselves,
      again every `Escorts.jump_again_ms/0` while they stay (4526's two rises);
    * at the last point the objective is done (`{:advance_objective, ...}`); the unit stays
      `Escorts.park_ms/0`, then goes.

  The escort fails, and its unit goes, when the player leaves the zone or logs out, dies, abandons the
  quest, falls farther than `Escorts.fail_range/0` behind (a watch: leaves `Escorts.watch_range/0` of its
  end), or the unit dies (it is passive, and can be attacked as its faction allows). The objective stays
  open: the player starts it again by coming back. The world's own units of that creature (Calidor where he
  gives his quests) are out of the escorting player's view while their copy walks (`{:hide_from, ...}`),
  and back after it.

  One copy per player: two players escort two units, each credited for their own. Designed
  (docs/design/designed-values.md, "Escorts and tours").
  """
  use BezgelorWorld.Script

  alias BezgelorWorld.Escorts
  alias BezgelorWorld.Script.Context

  @tick_ms 1_000
  # An escort checks back this often while it waits for its player.
  @wait_ms 1_000

  @impl true
  def on_load(ctx) do
    world_id = args(ctx)[:world_id] || elem(Context.zone(ctx), 0)
    {[{:timer, :tick, @tick_ms}], %{routes: Escorts.for_world(world_id), runs: %{}, n: 0}}
  end

  # -- starting ---------------------------------------------------------------------------------

  @impl true
  def on_quest_state_change(%{guid: guid} = player, quest_id, new, _old, ctx) do
    s = state(ctx)

    # Abandoned, or done some other way: its escorts end (one that arrived parks first).
    {fail, s} =
      if new != 1,
        do:
          stop_runs(s, ctx, fn {g, _}, run ->
            g == guid and run.route.quest_id == quest_id and not run.done
          end),
        else: {[], s}

    {start, s} = start_ready(s, ctx, [player])
    {fail ++ start, s}
  end

  @impl true
  def on_objective_update(player, _quest_id, _index, _progress, ctx),
    do: start_ready(state(ctx), ctx, [player])

  @impl true
  def on_timer(:tick, _data, ctx) do
    s = state(ctx)
    {fail, s} = stop_runs(s, ctx, &failed?(&1, &2, ctx))
    {start, s} = start_ready(s, ctx, Context.players(ctx))
    {jump, s} = jumps(s, ctx)
    {fail ++ start ++ jump ++ [{:timer, :tick, @tick_ms}], s}
  end

  def on_timer({:leg, key, leg}, _data, ctx), do: leg_end(state(ctx), key, leg, ctx)

  def on_timer({:park, key}, _data, ctx) do
    s = state(ctx)

    case s.runs[key] do
      %{done: true} = run -> {finish(run), %{s | runs: Map.delete(s.runs, key)}}
      _ -> :ok
    end
  end

  def on_timer(_name, _data, _ctx), do: :ok

  # -- failing ----------------------------------------------------------------------------------

  @impl true
  def on_remove_from_map(%{type: :player, guid: guid}, ctx),
    do: stop_runs(state(ctx), ctx, fn {g, _}, _run -> g == guid end)

  def on_remove_from_map(_entity, _ctx), do: :ok

  @impl true
  def on_unit_death(%{type: :player, guid: guid}, _killer, ctx),
    do: stop_runs(state(ctx), ctx, fn {g, _}, run -> g == guid and not run.done end)

  def on_unit_death(%{guid: unit}, _killer, ctx),
    do: stop_runs(state(ctx), ctx, fn _key, run -> not run.done and unit in units(run, ctx) end)

  # -- runs -------------------------------------------------------------------------------------

  defp start_ready(s, ctx, players) do
    Enum.reduce(players, {[], s}, fn player, acc ->
      Enum.reduce(s.routes, acc, fn route, {actions, s} ->
        key = {player.guid, route.objective_id}

        if not Map.has_key?(s.runs, key) and player.alive? and near_start?(player, route) and
             Escorts.ready?(Context.quest_log(ctx, player.guid), route) do
          {more, s} = start(s, key, route, ctx)
          {actions ++ more, s}
        else
          {actions, s}
        end
      end)
    end)
  end

  defp near_start?(player, %{kind: :watch, points: points}),
    do: flat(player.position, List.last(points)) <= Escorts.watch_range()

  defp near_start?(player, %{points: [start | _]}),
    do: flat(player.position, start) <= Escorts.start_range()

  defp start(s, {guid, _} = key, route, ctx) do
    n = s.n + 1
    tag = {:escort, guid, route.objective_id, n}
    [start, next | _] = route.points

    # The unit: the route's creature, or the copy of it the player's quest state shows (Escorts.walker/2).
    # The world's own units of it and its copies: out of this player's view while theirs walks.
    walker = Escorts.walker(route, Context.quest_log(ctx, guid))
    spawned = s.runs |> Map.values() |> Enum.flat_map(&Context.spawned(ctx, &1.tag))

    home =
      for id <- Escorts.creatures(route),
          c <- Context.creatures(ctx, id),
          c.guid not in spawned,
          do: c.guid

    run = %{
      key: key,
      guid: guid,
      route: route,
      tag: tag,
      leg: 1,
      done: false,
      hidden: home,
      waiting: false,
      # Jump node => when its spells were last cast on the follower.
      jumped: %{}
    }

    actions =
      Enum.map(home, &{:hide_from, guid, &1}) ++
        [
          {:spawn, walker, start, %{tag: tag, yaw: yaw(start, next)}},
          {:set_flags, {:spawned, tag}, %{passive: true}}
        ] ++ walk(run, start)

    {actions, %{s | n: n, runs: Map.put(s.runs, key, run)}}
  end

  # Walk to the run's next point; check back when it should be there.
  defp walk(%{route: route, leg: leg, key: key, tag: tag}, from) do
    to = Enum.at(route.points, leg)
    speed = Escorts.speed(route)
    ms = max(round(flat(from, to) / speed * 1000), 50)
    [{:move_to, {:spawned, tag}, to, speed}, {:timer, {:leg, key, leg}, ms}]
  end

  defp leg_end(s, key, leg, ctx) do
    case s.runs[key] do
      %{leg: ^leg, done: false} = run ->
        unit = unit_view(run, ctx)
        player = Context.player(ctx, run.guid)
        at = Enum.at(run.route.points, leg)
        last? = leg == length(run.route.points) - 1

        cond do
          unit == nil or player == nil ->
            :ok

          # Still at the point it reached: wait for the player (an escort only).
          run.route.kind == :escort and not last? and
              flat(player.position, unit.position) > Escorts.wait_range() ->
            {[{:timer, {:leg, key, leg}, @wait_ms}], put_run(s, %{run | waiting: true})}

          last? ->
            done = %{run | done: true, waiting: false}

            actions =
              event(run, leg, ctx) ++ [{:advance_objective, run.guid, run.route.objective_id, 1}]

            {actions ++ [{:timer, {:park, key}, Escorts.park_ms()}], put_run(s, done)}

          true ->
            next = %{run | leg: leg + 1, waiting: false}
            {event(run, leg, ctx) ++ walk(next, at), put_run(s, next)}
        end

      _ ->
        :ok
    end
  end

  # -- jumps ------------------------------------------------------------------------------------

  defp jumps(s, ctx) do
    now = System.monotonic_time(:millisecond)

    Enum.reduce(s.runs, {[], s}, fn {_key, run}, {actions, s} ->
      case jump_due(run, ctx, now) do
        [] ->
          {actions, s}

        nodes ->
          casts = for spell <- run.route.jumps.spells, do: {:apply_aura, run.guid, spell}
          jumped = Map.merge(run.jumped, Map.new(nodes, &{&1, now}))
          {actions ++ casts, put_run(s, %{run | jumped: jumped})}
      end
    end)
  end

  # The rises the follower stands at the foot of, that the unit has gone up, not cast for lately.
  defp jump_due(%{route: %{jumps: %{nodes: nodes}}} = run, ctx, now) do
    case Context.player(ctx, run.guid) do
      %{position: position, alive?: true} ->
        Enum.filter(nodes, fn node ->
          left?(run, node) and
            flat(position, Enum.at(run.route.points, node)) <= Escorts.jump_range() and
            now - Map.get(run.jumped, node, now - Escorts.jump_again_ms()) >=
              Escorts.jump_again_ms()
        end)

      _ ->
        []
    end
  end

  defp jump_due(_run, _ctx, _now), do: []

  # Has the unit reached point `node`: gone past it, or waiting there for its player.
  defp left?(run, node), do: run.done or run.leg > node or (run.waiting and run.leg == node)

  # A node event at point `leg`: the player uses the nearest unit of its creature where the data saw it.
  defp event(run, leg, ctx) do
    with %{creature_id: creature_id, at: [x, y, z]} <- run.route.events[leg],
         %{guid: unit} <-
           ctx
           |> Context.creatures(creature_id)
           |> Enum.filter(&(flat(&1.position, {x, y, z}) <= Escorts.event_range()))
           |> Enum.min_by(&flat(&1.position, {x, y, z}), fn -> nil end) do
      [{:use_unit, run.guid, unit}]
    else
      _ -> []
    end
  end

  defp failed?(_key, %{done: true}, _ctx), do: false

  defp failed?(_key, run, ctx) do
    player = Context.player(ctx, run.guid)
    unit = unit_view(run, ctx)

    cond do
      player == nil or not player.alive? ->
        true

      Context.quest_state(ctx, run.guid, run.route.quest_id) != 1 ->
        true

      unit == nil or not unit.alive? ->
        true

      run.route.kind == :watch ->
        flat(player.position, List.last(run.route.points)) > Escorts.watch_range()

      true ->
        flat(player.position, unit.position) > Escorts.fail_range()
    end
  end

  # End the runs `match?` picks: their units go and the world's are shown again.
  defp stop_runs(s, _ctx, match?) do
    {stopped, kept} = Enum.split_with(s.runs, fn {key, run} -> match?.(key, run) end)
    {Enum.flat_map(stopped, fn {_key, run} -> finish(run) end), %{s | runs: Map.new(kept)}}
  end

  defp finish(run),
    do: [{:despawn, {:spawned, run.tag}} | Enum.map(run.hidden, &{:show_to, run.guid, &1})]

  defp put_run(s, run), do: %{s | runs: Map.put(s.runs, run.key, run)}

  defp units(run, ctx), do: Context.spawned(ctx, run.tag)

  defp unit_view(run, ctx) do
    case units(run, ctx) do
      [unit | _] -> Context.creature(ctx, unit)
      [] -> nil
    end
  end

  defp flat({x1, _, z1}, {x2, _, z2}),
    do: :math.sqrt((x1 - x2) * (x1 - x2) + (z1 - z2) * (z1 - z2))

  # The facing from `a` to `b` (the client's yaw: atan2(-dx, -dz)).
  defp yaw({ax, _, az}, {bx, _, bz}), do: :math.atan2(-(bx - ax), -(bz - az))
end
