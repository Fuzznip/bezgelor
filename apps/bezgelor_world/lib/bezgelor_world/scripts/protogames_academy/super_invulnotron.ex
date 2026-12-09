defmodule BezgelorWorld.Scripts.ProtogamesAcademy.SuperInvulnotron do
  @moduledoc """
  Super-Invulnotron (objective 4499; Creature2 68096 / 71209): the encounter block in `protogames-academy.json` (his
  frontal cones Smash 77033 and Swipe 77034 as his swings; health, phases) plus his two shields. He appears in combat
  when his ready circle fills (the map script). Research: `docs/dungeons/protogames-academy.md`.

  From a tester's review of reference videos (2026-12-08):

    * no shield from the pull. When his health reaches 66% (phase 2), and again at 33% (phase 3), he takes his Super
      ProtoShield (77001: no damage) and one Energized Generator (68062), a pillar, appears at a random spot of the
      room (`extra.room`) at least `extra.pillar.min_m` from him and `extra.pillar.edge_m` from the walls, and three
      Botherbots (`extra.bots`) with it, which stay (they add up: six after the second shield);
    * the tank brings him to the pillar. Its Electrical Field (78985, an 8 m circle, held on by
      `Scripts.ProtogamesAcademy.Generator`) sets off Electro Pulse (76981, Pillar Explosion) on him alone (its Proxy
      row's target prerequisite 36882: the target is Super-Invulnotron), which takes his shield aura and the pillar
      away; the shield is broken and he has his Moment of Opportunity (77002, 10 s). The client's chain names Explosion
      77139 as the spell that proxies 77002 onto its caster; the script casts 77002 itself. Players do not destroy
      the pillar: it takes no damage and no spell takes it as a target;
    * after a shield is broken he stays unshielded until the next health step.

  The Botherbots attack nobody (`Scripts.ProtogamesAcademy.Botherbot`): each holds Smashy on, a 6 m circle that hurts
  whoever is in it, and runs straight about the room, bouncing off its walls (`BezgelorCore.Arena`), steered from
  here: a run to the wall, then the next, mirrored, from where it stands.

  If one blow takes him past both steps, the second shield comes as the first is broken. A wipe or his death takes
  the pillar and the Botherbots away (the JSON's `on_reset` / `on_death`).

  Signals to the map script: `boss_engaged` / `boss_reset` / `boss_down` (the JSON's) and `shield_broken`.

  The safety net (designed, `docs/design/designed-values.md`): only the pillar's explosion on him lifts the shield, so a
  pillar that leaves any other way (a DespawnUnit, a spawn that never came) would leave him shielded until a wipe.
  While shielded he looks every `shield_watch_ms` (2 s) whether his pillar still stands; once none does and the
  shield has been up `shield_safety_ms` (10 s), it breaks as if the pillar had gone off. While a pillar stands the
  shield holds, so waiting never ends it.
  """
  use BezgelorWorld.Script.Encounter

  require Logger

  alias BezgelorCore.Arena
  alias BezgelorWorld.Script.{Context, Encounter}

  @shield 77_001
  @moo 77_002
  @generators [68_062]
  @watch_ms 2_000
  @safety_ms 10_000
  # (the Botherbot's Smashy has a 2 s cast: it runs once its circle is up)
  @smashy_ms 2_000
  @min_leg_ms 100

  @impl true
  def on_load(ctx), do: Encounter.chain(super(ctx), ctx, fn ctx -> {[], Map.merge(state(ctx), fresh())} end)

  defp fresh, do: %{shield: false, shields: 0, bots: %{}}

  @impl true
  def on_damaged(attacker, amount, ctx), do: Encounter.chain(super(attacker, amount, ctx), ctx, &next_shield/1)

  # The pillar went off on him (`Scripts.ProtogamesAcademy.Generator`): the shield is broken.
  @impl true
  def on_signal(:generator_down, _data, ctx) do
    s = state(ctx)

    if s.shield and s.phase != nil, do: break_shield(s, ctx, "generator down"), else: :ok
  end

  def on_signal(name, data, ctx), do: super(name, data, ctx)

  @impl true
  # The new Botherbots run once their circle is up.
  def on_timer(:bots_go, _data, ctx) do
    s = state(ctx)
    new = for guid <- Context.spawned(ctx, "bots"), not Map.has_key?(s.bots, guid), do: guid
    Enum.reduce(new, {[], s}, fn guid, {actions, s} -> run(ctx, guid, Arena.random_direction(), actions, s) end)
  end

  # A Botherbot has reached the wall: the next run, mirrored, from where it stands.
  def on_timer({:bot, guid}, _data, ctx) do
    s = state(ctx)

    case s.bots do
      %{^guid => dir} when s.phase != nil -> run(ctx, guid, dir, [], s)
      _ -> :ok
    end
  end

  # The safety net: shielded, and no pillar of his has stood for `shield_safety_ms`: the shield breaks.
  def on_timer(:shield_watch, _data, ctx) do
    s = state(ctx)
    up_ms = Context.now(ctx) - Map.get(s, :shielded_at, Context.now(ctx))

    cond do
      s.phase == nil or not s.shield ->
        :ok

      generator_standing?(ctx) or up_ms < (args(ctx).extra["shield_safety_ms"] || @safety_ms) ->
        [{:timer, :shield_watch, watch_ms(ctx)}]

      true ->
        Logger.warning("[Script] #{args(ctx).name}: no generator stands (shield #{s.shields}, shielded #{up_ms} ms): the safety net breaks the shield", zone_id: ctx.world_id)
        break_shield(s, ctx, "no generator")
    end
  end

  def on_timer(name, data, ctx), do: super(name, data, ctx)

  @impl true
  def on_evade(ctx), do: Encounter.chain(super(ctx), ctx, &reset/1)

  @impl true
  def on_death(killer, ctx), do: Encounter.chain(super(killer, ctx), ctx, &reset/1)

  defp reset(ctx) do
    s = state(ctx)
    timers = for guid <- Map.keys(s.bots), do: {:cancel_timer, {:bot, guid}}

    {timers ++
       [{:cancel_timer, :bots_go}, {:cancel_timer, :shield_watch}, {:set_flags, :self, %{invulnerable: false}}, {:remove_aura, :self, @shield}, {:despawn, {:spawned, "generators"}}, {:despawn, {:spawned, "bots"}}],
     Map.merge(s, fresh())}
  end

  defp break_shield(s, ctx, cause) do
    Logger.info("[Script] #{args(ctx).name}: the shield breaks (#{cause}, shield #{s.shields})", zone_id: ctx.world_id)
    mechanic(ctx, "shield", "broken")

    Encounter.chain(
      {[
         {:cancel_timer, :shield_watch},
         {:set_flags, :self, %{invulnerable: false}},
         {:remove_aura, :self, @shield},
         {:despawn, {:spawned, "generators"}},
         {:cast, :self, @moo, :self},
         {:signal, :map, "shield_broken", %{"boss" => "super_invulnotron"}}
       ], %{s | shield: false}},
      ctx,
      &next_shield/1
    )
  end

  # A living pillar of his (`spawned` keeps a unit's id until it despawns; a dead one does not count).
  defp generator_standing?(ctx) do
    Enum.any?(Context.spawned(ctx, "generators"), fn guid ->
      match?(%{alive?: true, creature_id: id} when id in @generators, Context.creature(ctx, guid))
    end)
  end

  defp watch_ms(ctx), do: args(ctx).extra["shield_watch_ms"] || @watch_ms

  # A shield is owed for each of 66% and 33% his health has reached (the phases 2 and 3), one at a time.
  defp next_shield(ctx) do
    s = state(ctx)
    owed = if is_integer(s.phase), do: max(s.phase - 1, 0), else: 0

    if not s.shield and s.shields < owed, do: shield(ctx, s), else: :ok
  end

  defp shield(ctx, s) do
    extra = args(ctx).extra
    room = room(ctx)
    y = room_y(ctx)
    pillar = extra["pillar"] || %{}
    bots = extra["bots"] || %{}
    mechanic(ctx, "shield", "raised")

    {bx, _, bz} = (Context.owner(ctx) || %{position: {0.0, 0.0, 0.0}}).position
    {px, pz} = Arena.random_point(room, num(pillar["edge_m"], 0.0), [{{bx, bz}, num(pillar["min_m"], 0.0)}])
    generator = {:spawn, extra["generator"], {px, y, pz}, [tag: "generators", count: 1, faction: extra["generator_faction"] || 1230] ++ level(ctx)}

    bot_spawns =
      for _ <- 1..max(bots["count"] || 3, 1)//1 do
        {x, z} = Arena.random_point(room, num(bots["edge_m"], 0.0))
        {:spawn, bot(ctx), {x, y, z}, [tag: "bots", count: 1, faction: bots["faction"] || 1322] ++ level(ctx)}
      end

    {[{:set_flags, :self, %{invulnerable: true}}, {:cast, :self, extra["shield_spell"] || @shield, :self}, generator] ++
       bot_spawns ++ [{:cancel_timer, :bots_go}, {:timer, :bots_go, @smashy_ms}, {:cancel_timer, :shield_watch}, {:timer, :shield_watch, watch_ms(ctx)}],
     s |> Map.merge(%{shield: true, shields: s.shields + 1}) |> Map.put(:shielded_at, Context.now(ctx))}
  end

  # A run of a Botherbot to the wall, and the timer for the next.
  defp run(ctx, guid, dir, actions, s) do
    case Context.creature(ctx, guid) do
      %{alive?: true, position: {x, _, z}} ->
        bots = args(ctx).extra["bots"] || %{}
        speed = num(bots["speed"], 5.0)
        {{tx, tz}, length, next} = Arena.leg(room(ctx), {x, z}, dir, num(bots["edge_m"], 0.0))
        ms = max(round(length / speed * 1000), @min_leg_ms)
        {actions ++ [{:move_to, guid, {tx, room_y(ctx), tz}, speed}, {:timer, {:bot, guid}, ms}], %{s | bots: Map.put(s.bots, guid, next)}}

      _ ->
        {actions, %{s | bots: Map.delete(s.bots, guid)}}
    end
  end

  # The room (`extra.room`): a circle (`center` [x, z], `radius_m`) or the corners of its walls (`points`).
  defp room(ctx) do
    case args(ctx).extra["room"] do
      %{"points" => [_, _, _ | _] = points} -> %{points: for([x, z] <- points, do: {x / 1, z / 1})}
      %{"center" => [x, z], "radius_m" => r} -> %{center: {x / 1, z / 1}, radius: r / 1}
      _ -> owner_room(ctx)
    end
  end

  # (no room in the data: a circle of 30 m about him)
  defp owner_room(ctx) do
    {x, _, z} = (Context.owner(ctx) || %{position: {0.0, 0.0, 0.0}}).position
    %{center: {x, z}, radius: 30.0}
  end

  # The height of the room's floor (`extra.room.y`), else his.
  defp room_y(ctx) do
    case args(ctx).extra["room"] do
      %{"y" => y} when is_number(y) -> y / 1
      _ -> elem((Context.owner(ctx) || %{position: {0.0, 0.0, 0.0}}).position, 1)
    end
  end

  defp bot(ctx) do
    case (args(ctx).extra["bots"] || %{})["creature"] do
      %{"normal" => n, "veteran" => v} -> if(Encounter.difficulty(ctx) == "veteran", do: v, else: n)
      id when is_integer(id) -> id
      _ -> if(Encounter.difficulty(ctx) == "veteran", do: 71_213, else: 68_101)
    end
  end

  defp level(ctx) do
    case (Context.owner(ctx) || %{})[:level] do
      level when is_integer(level) -> [level: level]
      _ -> []
    end
  end

  defp num(n, _default) when is_number(n), do: n / 1
  defp num(_, default), do: default

  defp mechanic(ctx, mechanic, outcome),
    do: Bezgelor.Events.emit(:encounter_mechanic, %{character_id: nil, name: args(ctx).name, mechanic: mechanic, outcome: outcome})
end

defmodule BezgelorWorld.Scripts.ProtogamesAcademy.Generator do
  @moduledoc """
  An Energized Generator (68062), Super-Invulnotron's pillar (`Scripts.ProtogamesAcademy.SuperInvulnotron`). Players
  do not destroy it (a tester's review of reference videos, 2026-12-08): it takes no damage, no spell takes it as a
  target and it never fights.

  It holds its Electrical Field (78985, an endless 8 m circle) on from the moment it appears, executed every
  `@field_ms` (`repeat_ms`). The field's Proxy row sets off Pillar Explosion (76981) only on Super-Invulnotron (target
  prerequisite 36882, `Spell.Prerequisite`): it removes his Super ProtoShield aura and despawns the pillar. The shield
  here is also a script flag, so the explosion tells him: the shield is broken.
  """
  use BezgelorWorld.Script, creature: 68_062

  @boss [68_096, 71_209]
  @field 78_985
  @pillar_explosion 76_981
  # (how often the held field looks who stands in it: designed, `docs/design/designed-values.md`)
  @field_ms 500

  @impl true
  def on_load(_ctx) do
    [
      {:set_flags, :self, %{invulnerable: true, untargetable: true, passive: true, stationary: true}},
      {:auto_attack, :self, false},
      {:cast, :self, @field, :self, repeat_ms: @field_ms}
    ]
  end

  @impl true
  def on_spell_hit(@pillar_explosion, _hit, _ctx), do: for(id <- @boss, do: {:signal, {:creature_id, id}, :generator_down, nil})
  def on_spell_hit(_spell4_id, _hit, _ctx), do: :ok
end

defmodule BezgelorWorld.Scripts.ProtogamesAcademy.Botherbot do
  @moduledoc """
  A Botherbot (68101; veteran 71213), brought by Super-Invulnotron's shields. It attacks nobody: it holds Smashy
  (77081) on and runs about the room, steered by his script (`Scripts.ProtogamesAcademy.SuperInvulnotron`), a hazard to
  step around (a tester's review of reference videos, 2026-12-08).

  Smashy, from its client rows: a 2 s cast whose 6 m circle (TelegraphDamage 14244) fills over the cast (ramp-in
  2 s), then an endless spell (duration 0xFFFFFFFF) whose 6 m circle (14243, no end time) stays about the bot (it is
  placed on the caster, targetTypeFlags 1, so the client keeps it on the bot as it moves) and whose Damage row
  (tech 0.15) ticks every 250 ms on whoever is in it. Its "[DNT] Forced Move" (77084) has one row only, a Proxy of
  Smashy onto the bot itself: the bot's run is not in the spells. The veteran row (prerequisite 14893) adds
  Bothersome Blade (81965, physical 1.5) every 2 s. Here the bot casts Smashy once as it appears and holds it on,
  its damage every 250 ms where the bot then is (`repeat_ms`).

  On normal it takes no damage and no spell takes it as a target, so it never stops to fight (guess: that normal's
  Botherbots cannot be destroyed; veteran's challenge 4935 wants five destroyed, so veteran's can be).
  """
  use BezgelorWorld.Script, creature: [68_101, 71_213]

  alias BezgelorWorld.Script.Context

  @smashy 77_081
  @tick_ms 250

  @impl true
  def on_load(ctx) do
    normal? = ((Context.instance(ctx) || %{})[:difficulty] || 0) == 0
    flags = if normal?, do: %{passive: true, invulnerable: true, untargetable: true}, else: %{passive: true}
    [{:set_flags, :self, flags}, {:auto_attack, :self, false}, {:cast, :self, @smashy, :self, repeat_ms: @tick_ms}]
  end
end
