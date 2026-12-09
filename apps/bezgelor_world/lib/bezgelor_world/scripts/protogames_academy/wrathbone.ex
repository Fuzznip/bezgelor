defmodule BezgelorWorld.Scripts.ProtogamesAcademy.Wrathbone do
  @moduledoc """
  Wrathbone (objective 4346; Creature2 67944 / 71226): the encounter block in `protogames-academy.json`
  (health, phases, the abilities on timers) plus what data cannot say. Research:
  `docs/dungeons/protogames-academy.md`, `docs/research/2026-10-12-protogames-academy.md`.

    * **Ground and Pound** (a 30 s channel; veteran 15 s): the module opens its interrupt armor (2, veteran 5; Spell4
      81837) for the channel only; an interrupt that gets through stops it. Each slam hurts the whole party.
    * **Flame Breath** is cast at the tank and follows them (the ability's `tracks_target`: he keeps turning to them
      and the cones are placed where they stand when it goes off).
    * **Magma Rock** (`magma_rock`): a unit (68086) on a random player casts the circle (76999) at them, and the client
      draws it on the player and moves it with them (TelegraphDamage 14202, `targetTypeFlags` 2, as Iruki's Meteor
      Fire). When the circle ends (`follow_ms`, its `telegraphTimeEndMs`) it stops where the player is: the unit goes,
      a rock unit there casts the landing (77000: its own short circle, then 77003 `land_ms` on, which hurts within
      5 m), and eight Magma Shards (68095, `Scripts.ProtogamesAcademy.Shrapnel`) fly straight out from the spot, 45
      degrees apart. Challenge 4487 (Shard Shirker) is lost by a hit of 77003 or 77006 (the map script).
    * **Transitions** (`transitions`; 66%: Meteor Storm, 33%: Elemental Swarm). Each: his channel stops, he is
      shielded (invulnerable), he leaps back to his spawn point (Leap 76806, 1 s, a pose along an arc) and turns to
      the middle of the room (`room.center`), then casts the transition holding that facing.
      Meteor Storm (76975, 30 s): every player is disarmed (Subdue 76112, the weapon `disarm.away_m` away, inside the
      room) as it begins, and the meteors of the ability Meteor Strike fall on players while it lasts (phase S1).
      Elemental Swarm (76982, 33 s): Flamelings appear around him (`swarm`); when the last is killed the cast ends
      early; any alive when it completes detonate (`Scripts.ProtogamesAcademy.Flameling`).
      When the cast ends the shield goes and the next phase begins. A transition owed while another runs (a hit that
      passes both steps) begins when it ends.
    * **Inevitable Destruction** (`destruction`): one 18 s cast at `health_below` (our value), after both transitions.
      Rings of Summoned Bombs (68079) appear from the room's edge inward, one ring every `ring_ms`; nothing hurts
      until the cast completes, and then every living player dies. A hard enrage: the group must kill him first.

  On a wipe (his evade) every unit the module made goes and the Subdues end.

  Signals to the map script: `boss_engaged` / `boss_reset` / `boss_down` (the JSON's).
  """
  use BezgelorWorld.Script.Encounter

  alias BezgelorWorld.Script.{Context, Encounter}

  @gp [76_742, 82_381]
  @shield 76_815
  @flamelings [67_977, 71_229]
  @hazard_faction 691
  @slack_ms 100

  @impl true
  def on_load(ctx), do: Encounter.chain(super(ctx), ctx, fn ctx -> {[], Map.merge(state(ctx), fresh())} end)

  # (`step`: the transition or the enrage under way; `done`: the transitions over; `rocks`: the Magma Rocks thrown in
  # this fight, each with its own units and timers)
  defp fresh, do: %{gp: false, step: nil, done: 0, doom: false, rocks: 0}

  @impl true
  def on_damaged(attacker, amount, ctx), do: Encounter.chain(super(attacker, amount, ctx), ctx, &next_step/1)

  @impl true
  def on_timer({:ability, index} = name, data, ctx) do
    ability = Enum.at(args(ctx).abilities, index)
    result = super(name, data, ctx)

    case ability && ability.name do
      "Ground and Pound" -> ground_and_pound(ctx, result)
      "Magma Rock" -> magma_rock(ctx, result)
      _ -> result
    end
  end

  def on_timer(:gp_end, _data, ctx), do: {[{:set_interrupt_armor, :self, -1}], %{state(ctx) | gp: false}}
  def on_timer({:transition, kind}, _data, ctx), do: transition_cast(ctx, kind)
  def on_timer({:transition_end, kind}, _data, ctx), do: transition_end(ctx, kind)
  def on_timer({:rock_cast, n}, player, ctx), do: rock_cast(ctx, n, player)
  def on_timer({:rock_lock, n}, player, ctx), do: rock_lock(ctx, n, player)
  def on_timer({:rock_land, n}, at, ctx), do: rock_land(ctx, n, at)
  def on_timer({:rock_gone, n}, _data, _ctx), do: [{:despawn, {:spawned, {:rock_spot, n}}}]
  def on_timer({:ring, k}, _data, ctx), do: ring(ctx, k)
  def on_timer(:doom, _data, ctx), do: doom(ctx)
  def on_timer(:fireballs_gone, _data, _ctx), do: [{:despawn, {:spawned, "fireballs"}}]
  def on_timer(name, data, ctx), do: super(name, data, ctx)

  @impl true
  def on_signal(:phase, id, ctx), do: super(:phase, id, ctx)
  def on_signal(name, data, ctx) when is_binary(name), do: on_signal(String.to_atom(name), data, ctx)

  # A Flameling died: with the last one the swarm, its cast and his shield are over.
  def on_signal(:flameling_down, %{guid: guid}, ctx) do
    if state(ctx).step == :swarm and live_flamelings(ctx, guid) == [] do
      mechanic(ctx, "elemental_swarm", "cleared")
      Encounter.chain([{:cancel_timer, {:transition_end, :swarm}}, {:stop_casting, :self}], ctx, &transition_end(&1, :swarm))
    else
      :ok
    end
  end

  def on_signal(name, data, ctx), do: super(name, data, ctx)

  @impl true
  def on_interrupted(spell4_ids, ctx) do
    if state(ctx).gp and Enum.any?(spell4_ids, &(&1 in @gp)) do
      mechanic(ctx, "ground_and_pound", "interrupted")
      {[{:cancel_timer, :gp_end}, {:set_interrupt_armor, :self, -1}], %{state(ctx) | gp: false}}
    else
      :ok
    end
  end

  @impl true
  def on_evade(ctx), do: Encounter.chain(super(ctx), ctx, &reset/1)

  @impl true
  def on_death(killer, ctx), do: Encounter.chain(super(killer, ctx), ctx, &reset/1)

  # Everything the module made goes (the JSON's `on_reset` / `on_death` take the tags it shares), and nobody stays
  # disarmed.
  defp reset(ctx) do
    s = state(ctx)
    disarm = cfg(ctx, "disarm")["aura"]

    {Enum.flat_map(1..max(s.rocks, 1)//1, &rock_gone/1) ++
       [{:despawn, {:spawned, "fireballs"}}, {:despawn, {:spawned, "shards"}}, {:despawn, {:spawned, "flamelings"}}] ++
       for(p <- Context.players(ctx), do: {:remove_aura, p.guid, disarm}), Map.merge(s, fresh())}
  end

  # -- Ground and Pound ---------------------------------------------------------------------------

  defp ground_and_pound(ctx, result) do
    if Enum.any?(actions_of(result), &(match?({:cast, :self, id, _} when id in @gp, &1) or match?({:cast, :self, id, _, _} when id in @gp, &1))) do
      gp = cfg(ctx, "ground_and_pound")
      Encounter.chain(result, ctx, fn ctx -> {[{:set_interrupt_armor, :self, gp["armor"]}, {:timer, :gp_end, gp["channel_ms"] + 300}], %{state(ctx) | gp: true}} end)
    else
      result
    end
  end

  # (his channel stops: a transition or the enrage begins)
  defp gp_off(ctx) do
    s = state(ctx)
    actions = [{:stop_casting, :self}] ++ if(s.gp, do: [{:cancel_timer, :gp_end}, {:set_interrupt_armor, :self, -1}], else: [])
    {actions, %{s | gp: false}}
  end

  # -- the steps of his health --------------------------------------------------------------------

  # What his health owes, one at a time: Meteor Storm, then Elemental Swarm, then Inevitable Destruction.
  defp next_step(ctx) do
    s = state(ctx)
    t = cfg(ctx, "transitions")

    case {s.phase, s.step, Context.owner(ctx)} do
      {phase, nil, %{health_pct: pct, alive?: true}} when phase != nil ->
        cond do
          s.done == 0 and pct <= t["storm"]["health_below"] -> transition(ctx, :storm)
          s.done == 1 and pct <= t["swarm"]["health_below"] -> transition(ctx, :swarm)
          s.done == 2 and not s.doom and pct <= cfg(ctx, "destruction")["health_below"] -> destruction(ctx)
          true -> :ok
        end

      _ ->
        :ok
    end
  end

  defp kind_cfg(ctx, kind), do: cfg(ctx, "transitions")[Atom.to_string(kind)]

  # The transition begins: his phase (its abilities: Meteor Strike for the storm), the shield, and the leap home.
  defp transition(ctx, kind) do
    t = cfg(ctx, "transitions")
    mechanic(ctx, kind_name(kind), "begin")

    Encounter.chain(Encounter.on_signal(:phase, kind_cfg(ctx, kind)["phase"], ctx), ctx, fn ctx ->
      Encounter.chain(gp_off(ctx), ctx, fn ctx ->
        leap = leap(ctx, t)

        {[{:set_flags, :self, %{invulnerable: true}}] ++ leap ++ [{:timer, {:transition, kind}, t["leap_ms"] + @slack_ms}],
         %{state(ctx) | step: kind}}
      end)
    end)
  end

  # He leaps back to his spawn point and ends it facing the room's middle: Leap 76806 (a 1 s cast; cast on himself, its
  # ForcedMove, kind 9 "to the primary target", takes him nowhere) while the script carries him along an arc
  # `leap_height` high (our reading of the ForcedMove's dataBits06).
  defp leap(ctx, t) do
    case Context.owner(ctx) do
      %{position: {_, _, _} = from, spawn_position: {_, _, _} = home} ->
        middle = center(ctx)
        ms = t["leap_ms"]
        height = t["leap_height"] / 1
        steps = 10
        {fx, _, fz} = from
        {hx, _, hz} = home
        {dx, dz} = {hx - fx, hz - fz}
        far = max(:math.sqrt(dx * dx + dz * dz), 0.001)

        samples =
          for i <- 0..steps do
            f = i / steps
            {x, y, z} = lerp(from, home, f)
            at = {x, y + 4 * height * f * (1 - f), z}
            look = if i == steps, do: flat_at(middle, at), else: {x + dx / far, elem(at, 1), z + dz / far}
            {round(ms * f), at, look}
          end

        [{:cast, :self, t["leap_spell"], :self}, {:hold, :self, ms + 2 * @slack_ms}, {:pose, :self, samples}]

      _ ->
        []
    end
  end

  # On his spot, turned to the middle: the transition's cast, held facing the middle.
  defp transition_cast(ctx, kind) do
    if state(ctx).step == kind do
      k = kind_cfg(ctx, kind)
      middle = center(ctx)
      spared = Enum.map(Context.players(ctx), & &1.guid)

      [{:face, :self, middle}, {:cast, :self, k["spell"], :self, spared: spared, hold_facing: middle}, {:timer, {:transition_end, kind}, k["cast_ms"] + @slack_ms}] ++
        if(kind == :storm, do: disarm(ctx, k["spell"]), else: swarm(ctx))
    else
      :ok
    end
  end

  # Meteor Storm: every living player is disarmed as it begins, the weapon `away_m` away in any direction, inside the room.
  defp disarm(ctx, spell) do
    d = cfg(ctx, "disarm")
    away = d["away_m"] / 1

    for %{alive?: true, guid: guid, position: {x, y, z}} <- Context.players(ctx) do
      angle = :rand.uniform() * 2 * :math.pi()
      at = inside_room(ctx, {x + :math.cos(angle) * away, y, z + :math.sin(angle) * away})
      {:apply_aura, guid, d["aura"], :self, parent: spell, subdue_at: at}
    end
  end

  # Elemental Swarm: the Flamelings, around him.
  defp swarm(ctx) do
    sw = cfg(ctx, "swarm")

    [{:spawn, sw["creature"], {:around, :self, sw["radius"] / 1}, [tag: "flamelings", count: sw["count"], faction: sw["faction"], aggro: true] ++ level(ctx, sw["level"])}]
  end

  defp transition_end(ctx, kind) do
    if state(ctx).step == kind do
      detonate = if kind == :swarm and live_flamelings(ctx) != [], do: for(id <- @flamelings, do: {:signal, {:creature_id, id}, :detonate, %{}}), else: []
      mechanic(ctx, kind_name(kind), "end")

      actions = detonate ++ [{:remove_aura, :self, @shield}, {:set_flags, :self, %{invulnerable: false}}]

      Encounter.chain(actions, ctx, fn ctx ->
        Encounter.chain(Encounter.on_signal(:phase, kind_cfg(ctx, kind)["after"], ctx), ctx, fn ctx ->
          Encounter.chain({[], %{state(ctx) | step: nil, done: state(ctx).done + 1}}, ctx, &next_step/1)
        end)
      end)
    else
      :ok
    end
  end

  defp live_flamelings(ctx, except \\ nil),
    do: for(id <- @flamelings, c <- Context.creatures(ctx, id), c.alive?, c.guid != except, do: c.guid)

  defp kind_name(:storm), do: "meteor_storm"
  defp kind_name(:swarm), do: "elemental_swarm"

  # -- Inevitable Destruction ---------------------------------------------------------------------

  # One cast; rings of fireballs from the room's edge inward while it runs; when it completes everyone dies.
  defp destruction(ctx) do
    d = cfg(ctx, "destruction")
    mechanic(ctx, "inevitable_destruction", "begin")
    spared = Enum.map(Context.players(ctx), & &1.guid)

    Encounter.chain(Encounter.on_signal(:phase, d["phase"], ctx), ctx, fn ctx ->
      Encounter.chain(gp_off(ctx), ctx, fn ctx ->
        rings = for k <- 0..(d["rings"] - 1), do: {:timer, {:ring, k}, max(k * d["ring_ms"], 1)}

        {[{:cast, :self, d["spell"], :self, spared: spared}] ++ rings ++ [{:timer, :doom, d["cast_ms"] + @slack_ms}],
         %{state(ctx) | step: :doom, doom: true}}
      end)
    end)
  end

  # Ring k of `rings`: from the room's edge (k = 0) inward, a fireball every `spacing_m` of its round.
  defp ring(ctx, k) do
    if state(ctx).step == :doom do
      d = cfg(ctx, "destruction")
      {cx, cy, cz} = center(ctx)
      r = radius(ctx) * (d["rings"] - k) / d["rings"]
      n = max(round(2 * :math.pi() * r / d["spacing_m"]), 3)
      offset = if rem(k, 2) == 1, do: :math.pi() / n, else: 0.0
      opts = [tag: "fireballs", count: 1, faction: @hazard_faction] ++ level(ctx)

      for(i <- 0..(n - 1), a = 2 * :math.pi() * i / n + offset, do: {:spawn, d["creature"], {cx + r * :math.cos(a), cy, cz + r * :math.sin(a)}, opts}) ++
        [{:set_flags, {:spawned, "fireballs"}, %{passive: true, stationary: true, invulnerable: true, untargetable: true}}, {:auto_attack, {:spawned, "fireballs"}, false}]
    else
      :ok
    end
  end

  defp doom(ctx) do
    if state(ctx).step == :doom do
      killed = for %{alive?: true} = p <- Context.players(ctx), do: {:hurt, p.guid, max(p.health || p.max_health || 1, 1), nil}
      mechanic(ctx, "inevitable_destruction", "completed_#{length(killed)}")
      {killed ++ [{:timer, :fireballs_gone, 1_500}], %{state(ctx) | step: nil}}
    else
      :ok
    end
  end

  # -- Magma Rock ---------------------------------------------------------------------------------

  # The ability's cast at a player becomes the rock's: a unit on them casts the circle.
  defp magma_rock(ctx, result) do
    {actions, s} = Encounter.chain(result, ctx, fn _ctx -> :ok end)
    spell = cfg(ctx, "magma_rock")["spell"]

    case Enum.split_with(actions, &match?({:cast, :self, ^spell, _}, &1)) do
      {[{:cast, :self, _, player} | _], rest} when is_integer(player) ->
        case Context.player(ctx, player) do
          %{alive?: true, position: at} ->
            m = cfg(ctx, "magma_rock")
            n = s.rocks + 1
            mechanic(ctx, "magma_rock", "cast")

            {rest ++ hazard_unit(ctx, {:rock, n}, at) ++ [{:timer, {:rock_cast, n}, m["cast_after_ms"], player}, {:timer, {:rock_lock, n}, m["cast_after_ms"] + m["follow_ms"], player}],
             %{s | rocks: n}}

          _ ->
            {rest, s}
        end

      {_, rest} ->
        {rest, s}
    end
  end

  defp rock_cast(ctx, n, player) do
    m = cfg(ctx, "magma_rock")
    # (no hit reaction on the player; the client draws the circle on them and moves it with them)
    if Context.player(ctx, player), do: [{:cast, {:spawned, {:rock, n}}, m["spell"], player, target_visuals: false}], else: :ok
  end

  # The circle stops where the player is: its unit goes (its cast ends there), and a rock unit on the spot casts the landing.
  defp rock_lock(ctx, n, player) do
    m = cfg(ctx, "magma_rock")

    at =
      case Context.player(ctx, player) do
        %{alive?: true, position: position} -> position
        _ -> nil
      end

    gone = [{:despawn, {:spawned, {:rock, n}}}]

    if at do
      gone ++
        hazard_unit(ctx, {:rock_spot, n}, at) ++
        [{:cast, {:spawned, {:rock_spot, n}}, m["landing_spell"], {:spawned, {:rock_spot, n}}, spared: [ctx.owner]}, {:timer, {:rock_land, n}, m["land_ms"], at}]
    else
      gone
    end
  end

  # The rock lands: eight shards fly straight out, evenly spaced; the rock unit goes soon after.
  defp rock_land(_ctx, _n, nil), do: :ok

  defp rock_land(ctx, n, {_, _, _} = at) do
    sh = cfg(ctx, "shards")
    opts = [tag: "shards", count: 1, faction: @hazard_faction] ++ level(ctx)

    for(i <- 0..(sh["count"] - 1), do: {:spawn, sh["creature"], at, opts ++ [yaw: 2 * :math.pi() * i / sh["count"]]}) ++
      [{:timer, {:rock_gone, n}, cfg(ctx, "magma_rock")["linger_ms"]}]
  end

  defp rock_gone(n), do: [{:cancel_timer, {:rock_cast, n}}, {:cancel_timer, {:rock_lock, n}}, {:cancel_timer, {:rock_land, n}}, {:despawn, {:spawned, {:rock, n}}}, {:despawn, {:spawned, {:rock_spot, n}}}]

  # A unit that only casts (no aggro, no swings, nothing to kill).
  defp hazard_unit(ctx, tag, at) do
    m = cfg(ctx, "magma_rock")
    scale = m["damage_scale"]

    [
      {:spawn, m["creature"], at, [tag: tag, count: 1, faction: @hazard_faction] ++ level(ctx, m["level"])},
      {:set_flags, {:spawned, tag}, %{passive: true, stationary: true, invulnerable: true, untargetable: true}},
      {:auto_attack, {:spawned, tag}, false}
    ] ++ if(is_number(scale) and scale != 1, do: [{:set_damage_scale, {:spawned, tag}, scale}], else: [])
  end

  # -- the room -----------------------------------------------------------------------------------

  defp center(ctx) do
    [x, y, z] = cfg(ctx, "room")["center"]
    {x / 1, y / 1, z / 1}
  end

  defp radius(ctx), do: cfg(ctx, "room")["radius"] / 1

  # A point kept `margin_m` inside the room's edge.
  defp inside_room(ctx, {x, y, z}) do
    {cx, _, cz} = center(ctx)
    limit = radius(ctx) - (cfg(ctx, "room")["margin_m"] || 2.0)
    {dx, dz} = {x - cx, z - cz}
    far = :math.sqrt(dx * dx + dz * dz)
    if far <= limit, do: {x, y, z}, else: {cx + dx / far * limit, y, cz + dz / far * limit}
  end

  # -- helpers --------------------------------------------------------------------------------------

  defp cfg(ctx, key), do: args(ctx).extra[key]

  defp lerp({ax, ay, az}, {bx, by, bz}, f), do: {ax + (bx - ax) * f, ay + (by - ay) * f, az + (bz - az) * f}

  # (a point to look at, at the height of `at`: he turns, he does not tilt)
  defp flat_at({x, _, z}, {_, y, _}), do: {x, y, z}

  defp level(ctx, fixed \\ nil) do
    case fixed || (Context.owner(ctx) || %{})[:level] do
      level when is_integer(level) -> [level: level]
      _ -> []
    end
  end

  defp actions_of({actions, _state}) when is_list(actions), do: actions
  defp actions_of(actions) when is_list(actions), do: actions
  defp actions_of(_), do: []

  defp mechanic(ctx, mechanic, outcome),
    do: Bezgelor.Events.emit(:encounter_mechanic, %{character_id: nil, name: args(ctx).name, mechanic: mechanic, outcome: outcome})
end
