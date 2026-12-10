defmodule BezgelorWorld.Scripts.ProtogamesAcademy.Invulnotron do
  @moduledoc """
  Invulnotron (objective 4342; Creature2 67475 / 71082): the encounter block in
  `protogames-academy.json` (health, phases, veteran extras) plus the Shield and Destroy cycle
  (`Scripts.ProtogamesAcademy.Cycle`). Research: `docs/dungeons/protogames-academy.md`,
  `docs/research/2026-10-12-protogames-academy.md`.

    * he casts Shield and Destroy (30 s; veteran 25 s) at once: he shields himself (untouchable) with 3
      points of interrupt armor, so the fourth interrupt gets through (4 interrupts since the 2016-03-30
      patch). The first cast of a fight does nothing else;
    * an interrupt that gets through cancels the cast, drops the shield and gives the 10 s Moment of
      Opportunity (76107). The next cast begins when it ends, whatever his health;
    * every later cast throws the group back; nobody is knocked down, and a player moves again as soon
      as they land. The throw ends every cooldown of each player it hits, so their interrupts are ready
      (a tester's account of the live fight, 2026-12-10). Above a third of his health each player
      is also tethered to a Tether Anchor (76110) and has to destroy it; below, each is disarmed (Subdue
      76112) and has to walk to their weapon. Neither ends by itself (`Cycle`'s moduledoc);
    * a cast that completes kills everyone.

  The order and what ends a hold are a tester's review of reference videos (a guess with that basis); the
  units are the client's (GameFormula 646 and 608).

  Signals to the map script: `boss_engaged` / `boss_reset` / `boss_down` (the JSON's) and
  `shield_failed` (challenge 4437).
  """
  use BezgelorWorld.Script.Encounter

  alias BezgelorWorld.Script.Encounter
  alias BezgelorWorld.Scripts.ProtogamesAcademy.Cycle

  @impl true
  def on_load(ctx), do: Encounter.chain(super(ctx), ctx, fn ctx -> {[], Map.merge(state(ctx), Cycle.fresh())} end)

  @impl true
  def on_enter_combat(target, ctx), do: Encounter.chain(super(target, ctx), ctx, &Cycle.schedule(&1, :first))

  @impl true
  def on_timer(:cycle_begin, _data, ctx), do: Cycle.begin(ctx)
  def on_timer(:cycle_end, _data, ctx), do: Cycle.finish(ctx)
  def on_timer(:cycle_hold, landings, ctx), do: Cycle.land(ctx, landings)
  def on_timer(:cycle_watch, _data, ctx), do: Cycle.watch(ctx)
  def on_timer(name, data, ctx), do: super(name, data, ctx)

  @impl true
  def on_interrupted(spell4_ids, ctx), do: Cycle.interrupted(ctx, spell4_ids)

  @impl true
  def on_evade(ctx), do: Encounter.chain(super(ctx), ctx, &Cycle.reset/1)

  @impl true
  def on_death(killer, ctx), do: Encounter.chain(super(killer, ctx), ctx, &Cycle.reset/1)
end
