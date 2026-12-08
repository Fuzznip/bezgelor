defmodule BezgelorWorld.Scripts.ProtogamesAcademy.SeekNSlaughter do
  @moduledoc """
  Seek-N-Slaughter (objective 4497; Creature2 67668 / 71203): the encounter block in
  `protogames-academy.json` (Barrage, the Homing Missile circle, the Bomb-O-Tron spawns) plus the
  interrupt armor of Barrage and his opening. One phase; he swings in melee. Research: `docs/dungeons/protogames-academy.md`,
  `docs/research/2026-10-12-protogames-academy.md`.

    * **Barrage** (8 s cast aimed at the tank; veteran 4.5 s channel): the walkthrough gives him interrupt
      armor 2 and says he "is only interruptable during Barrage". The module opens 2 points of armor when
      the cast begins and closes them when it ends or is interrupted (the same shape as Octog's Shred in
      Skullcano); an interrupt that gets through cancels it. Armor taken does not come back (the encounter's
      `interrupt_armor_recharge: false`).
    * **Homing Missile**: a unit casts the 5 m circle (76282, 6 s) at one player (`hazard.cast_at`): TelegraphDamage
      14093 is placed on the cast's primary target, so the client draws it on the player and it goes where they go;
      when it fills, its chain (76287, 76304) hurts whoever stands within 5 m of them. The player carries it out of
      the group.
    * **Bomb-O-Tron** (`protogames-academy.json`, trash kit): appears attacking, so its fuse (the 20 s Explosion cast)
      runs from the moment it appears, whoever is near; it explodes unless it is killed first (a 200 m circle,
      knockdown); challenge 4517 is lost when one does (the map script). A wipe and his death take the bombs and the
      missile's unit away (`on_reset`, `on_death`).

  The first time he appears (the map script's signal `opening`) he does not attack at once: he waits out Phineas's
  line as his assessment opens (CommunicatorMessages 7444, played as his objective opens) for `extra.opening_ms`, then
  attacks the nearest player, unless someone struck him or came within his aggro range before. After a wipe he
  appears in combat.

  Signals to the map script: `boss_engaged` / `boss_reset` / `boss_down` (the JSON's).
  """
  use BezgelorWorld.Script.Encounter

  alias BezgelorWorld.Script.Encounter

  @barrage [76_262, 81_647]

  @impl true
  def on_load(ctx), do: Encounter.chain(super(ctx), ctx, fn ctx -> {[], Map.put(state(ctx), :barrage, false)} end)

  @impl true
  def on_timer({:ability, index} = name, data, ctx) do
    ability = Enum.at(args(ctx).abilities, index)
    result = super(name, data, ctx)

    if ability && ability.name == "Barrage" && Enum.any?(actions_of(result), &match?({:cast, :self, id, _} when id in @barrage, &1)) do
      armor = args(ctx).extra["barrage_armor"] || 2
      ms = args(ctx).extra["barrage_ms"] || 8_200

      Encounter.chain(result, ctx, fn ctx ->
        {[{:set_interrupt_armor, :self, armor}, {:timer, :barrage_end, ms}], %{state(ctx) | barrage: true}}
      end)
    else
      result
    end
  end

  def on_timer(:barrage_end, _data, ctx), do: {[{:set_interrupt_armor, :self, -1}], %{state(ctx) | barrage: false}}

  # Phineas's opening line is over: he attacks the nearest player, if nobody pulled him meanwhile.
  def on_timer(:opening, _data, ctx) do
    if state(ctx).engaged_at == nil, do: [{:settle, :self}], else: :ok
  end

  def on_timer(name, data, ctx), do: super(name, data, ctx)

  @impl true
  # (the map script, as he appears for the first time: he waits for Phineas's line)
  def on_signal(:opening, _data, ctx), do: [{:timer, :opening, args(ctx).extra["opening_ms"] || 0}]
  def on_signal(name, data, ctx), do: super(name, data, ctx)

  @impl true
  def on_interrupted(spell4_ids, ctx) do
    if state(ctx).barrage and Enum.any?(spell4_ids, &(&1 in @barrage)) do
      Bezgelor.Events.emit(:encounter_mechanic, %{character_id: nil, name: args(ctx).name, mechanic: "barrage", outcome: "interrupted"})
      {[{:cancel_timer, :barrage_end}, {:set_interrupt_armor, :self, -1}], %{state(ctx) | barrage: false}}
    else
      :ok
    end
  end

  @impl true
  def on_evade(ctx), do: Encounter.chain(super(ctx), ctx, fn ctx -> {[], %{state(ctx) | barrage: false}} end)

  @impl true
  def on_death(killer, ctx), do: Encounter.chain(super(killer, ctx), ctx, fn ctx -> {[], %{state(ctx) | barrage: false}} end)

  defp actions_of({actions, _state}) when is_list(actions), do: actions
  defp actions_of(actions) when is_list(actions), do: actions
  defp actions_of(_), do: []
end
