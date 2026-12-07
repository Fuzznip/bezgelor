defmodule BezgelorWorld.Scripts.ProtogamesAcademy.Iruki do
  @moduledoc """
  Iruki Boldbeard (objective 4495; Creature2 67663 / 71538): the encounter block in
  `protogames-academy.json` (Meteor Fire on every player, health, phases) plus Shield and Destroy
  and Annihilate. Research: `docs/dungeons/protogames-academy.md`,
  `docs/research/2026-10-12-protogames-academy.md`.

    * every phase (100, 75, 50, 25%) starts a **Shield and Destroy** (15 s, interrupt armor 2;
      `Scripts.ProtogamesAcademy.Cycle`); the interrupt that gets through gives the 5 s Moment of
      Opportunity, and 4 s later
    * **Annihilate**: he shields himself (untouchable) and a Donut Anchor (67690) 38 m away casts the
      ring telegraph (the donut cast of the phase: 19, 16, 13, 10 s) around a 10 m safe bubble. Whoever
      is outside the bubble when the cast ends loses all health ("wiping everyone outside the bubble"). The
      objective says "interrupting him and running to the safe zone".
    * Meteor Fire (data) is held back while the donut is cast.

  Signals to the map script: `boss_engaged` / `boss_reset` / `boss_down`, `shield_failed`, and
  `annihilate_hit` per player outside the bubble.
  """
  use BezgelorWorld.Script.Encounter

  alias BezgelorWorld.Script.{Context, Encounter}
  alias BezgelorWorld.Scripts.ProtogamesAcademy.Cycle

  @hazard_faction 691
  @slack_ms 300
  @after_moo_ms 4_000

  @impl true
  def on_load(ctx), do: Encounter.chain(super(ctx), ctx, fn ctx -> {[], Map.merge(state(ctx), Map.merge(Cycle.fresh(), %{donut: nil}))} end)

  @impl true
  def on_enter_combat(target, ctx), do: Encounter.chain(super(target, ctx), ctx, &Cycle.schedule(&1, :first))

  @impl true
  def on_damaged(attacker, amount, ctx), do: Encounter.chain(super(attacker, amount, ctx), ctx, &Cycle.schedule(&1, :phase))

  @impl true
  def on_timer({:ability, index} = name, data, ctx) do
    ability = Enum.at(args(ctx).abilities, index)

    if ability && ability.name == "Meteor Fire" && state(ctx).donut != nil do
      # (not while the donut is cast)
      [{:timer, name, 2_000}]
    else
      super(name, data, ctx)
    end
  end

  def on_timer(:cycle_begin, _data, ctx), do: Cycle.begin(ctx)
  def on_timer(:cycle_end, _data, ctx), do: Cycle.finish(ctx)
  def on_timer(:annihilate, _data, ctx), do: annihilate(ctx)
  def on_timer(:annihilate_end, _data, ctx), do: annihilate_end(ctx)
  def on_timer(name, data, ctx), do: super(name, data, ctx)

  @impl true
  def on_interrupted(spell4_ids, ctx) do
    before = state(ctx).cycle
    result = Cycle.interrupted(ctx, spell4_ids)

    if before != nil do
      Encounter.chain(result, ctx, fn ctx2 ->
        if state(ctx2).cycle == nil, do: [{:timer, :annihilate, @after_moo_ms}], else: :ok
      end)
    else
      result
    end
  end

  @impl true
  def on_evade(ctx), do: Encounter.chain(super(ctx), ctx, &reset/1)

  @impl true
  def on_death(killer, ctx), do: Encounter.chain(super(killer, ctx), ctx, &reset/1)

  defp reset(ctx) do
    {actions, s} = Cycle.reset(ctx)
    {actions ++ [{:despawn, {:spawned, :donut}}, {:cancel_timer, :annihilate}, {:cancel_timer, :annihilate_end}], %{s | donut: nil}}
  end

  # The donut of the phase: an anchor 38 m away (a different direction each time) casts the ring.
  defp annihilate(ctx) do
    s = state(ctx)
    cfg = args(ctx).extra["annihilate"]
    n = max(s.phase || 1, 1)
    donut = cfg["donuts"][to_string(n)] || cfg["donuts"]["4"]

    case Context.owner(ctx) do
      %{position: {x, y, z}, level: level} ->
        angle = Enum.at(cfg["angles"], rem(n - 1, length(cfg["angles"])), 0) * :math.pi() / 180
        position = {x + cfg["distance"] * :math.cos(angle), y, z + cfg["distance"] * :math.sin(angle)}
        opts = [tag: :donut, count: 1, faction: @hazard_faction] ++ if(level, do: [level: level], else: [])
        mechanic(ctx, "annihilate", "cast")

        {[
           {:spawn, cfg["anchor"], position, opts},
           {:set_flags, {:spawned, :donut}, %{passive: true, stationary: true, invulnerable: true}},
           {:auto_attack, {:spawned, :donut}, false},
           {:cast, {:spawned, :donut}, donut["spell"], {:spawned, :donut}},
           {:set_flags, :self, %{invulnerable: true}},
           {:timer, :annihilate_end, donut["cast_ms"] + @slack_ms}
         ], %{s | donut: %{position: position, radius: cfg["radius"]}}}

      _ ->
        :ok
    end
  end

  defp annihilate_end(ctx) do
    s = state(ctx)

    case s.donut do
      %{position: position, radius: radius} ->
        outside = for p <- Context.players(ctx), p.alive?, p.max_health, Context.distance(p.position, position) > radius, do: p
        mechanic(ctx, "annihilate", if(outside == [], do: "everyone_safe", else: "wiped_#{length(outside)}"))

        {for(p <- outside, do: {:hurt, p.guid, max(p.health || p.max_health, 1), nil}) ++
           [{:set_flags, :self, %{invulnerable: false}}, {:despawn, {:spawned, :donut}}, {:signal, :map, "annihilate_done", %{"outside" => length(outside)}}],
         %{s | donut: nil}}

      _ ->
        :ok
    end
  end

  defp mechanic(ctx, mechanic, outcome),
    do: Bezgelor.Events.emit(:encounter_mechanic, %{character_id: nil, name: Context.args(ctx).name, mechanic: mechanic, outcome: outcome})
end
