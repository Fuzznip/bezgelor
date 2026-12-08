defmodule BezgelorWorld.Scripts.ProtogamesAcademy.SuperInvulnotron do
  @moduledoc """
  Super-Invulnotron (objective 4499; Creature2 68096 / 71209): the encounter block in
  `protogames-academy.json` (Smash and Pound, Blast, Kinetic Lance on veteran) plus the Super ProtoShield.
  Research: `docs/dungeons/protogames-academy.md`, `docs/research/2026-10-12-protogames-academy.md`.

  No walkthrough covers him; the client's spells name a shield (77001 Super ProtoShield, immune), three waves of
  "3 Bots" (79077 / 77136 / 77137), a tower signal (78985) and a pillar explosion (77139) that gives him a Moment
  of Opportunity (77002). How they fit together is ours (guess):

    * he is shielded (untouchable) from the pull; with the shield comes a wave of three Botherbots
      (68101) and an Energized Generator (68062) in the arena;
    * destroying the generator shatters the shield: the pillar's explosion gives him the Moment of
      Opportunity (10 s Vulnerability); 14 s later the shield and the next wave return.

  `Scripts.ProtogamesAcademy.Generator` tells him when the generator dies. Signals to the map script:
  `boss_engaged` / `boss_reset` / `boss_down` (the JSON's) and `shield_broken`.
  """
  use BezgelorWorld.Script.Encounter

  alias BezgelorWorld.Script.{Context, Encounter}

  @moo 77_002
  @generators [68_062]

  @impl true
  def on_load(ctx), do: Encounter.chain(super(ctx), ctx, fn ctx -> {[], Map.merge(state(ctx), %{shield: false, wave: 0})} end)

  @impl true
  def on_enter_combat(target, ctx) do
    Encounter.chain(super(target, ctx), ctx, fn ctx ->
      {[{:timer, :wave, args(ctx).extra["first_ms"] || 3_000}], state(ctx)}
    end)
  end

  @impl true
  def on_timer(:wave, _data, ctx) do
    s = state(ctx)
    extra = args(ctx).extra

    cond do
      s.phase == nil or s.shield ->
        :ok

      true ->
        level = (Context.owner(ctx) || %{})[:level]
        opts = fn base -> base ++ if(level, do: [level: level], else: []) end

        {[
           {:set_flags, :self, %{invulnerable: true}},
           {:spawn, hd(@generators), {:around, :self, extra["generator_radius"] || 14.0}, opts.(tag: "generators", count: 1, faction: 1230)},
           {:spawn, bot(ctx), {:around, :self, 14.0}, opts.(tag: "bots", count: 3, faction: 1322, aggro: true)}
         ], %{s | shield: true, wave: s.wave + 1}}
    end
  end

  def on_timer(name, data, ctx), do: super(name, data, ctx)

  # The generator was destroyed: the shield shatters.
  @impl true
  def on_signal(:generator_down, _data, ctx) do
    s = state(ctx)

    if s.shield and s.phase != nil do
      Bezgelor.Events.emit(:encounter_mechanic, %{character_id: nil, name: args(ctx).name, mechanic: "shield", outcome: "broken"})

      {[
         {:set_flags, :self, %{invulnerable: false}},
         {:cast, :self, @moo, :self},
         {:signal, :map, "shield_broken", %{"boss" => "super_invulnotron"}},
         {:timer, :wave, args(ctx).extra["cycle_ms"] || 14_000}
       ], %{s | shield: false}}
    else
      :ok
    end
  end

  def on_signal(name, data, ctx), do: super(name, data, ctx)

  @impl true
  def on_evade(ctx), do: Encounter.chain(super(ctx), ctx, fn ctx -> {[{:despawn, {:spawned, "generators"}}, {:despawn, {:spawned, "bots"}}], %{state(ctx) | shield: false, wave: 0}} end)

  @impl true
  def on_death(killer, ctx), do: Encounter.chain(super(killer, ctx), ctx, fn ctx -> {[], %{state(ctx) | shield: false}} end)

  defp bot(ctx), do: if(Encounter.difficulty(ctx) == "veteran", do: 71_213, else: 68_101)
end

defmodule BezgelorWorld.Scripts.ProtogamesAcademy.Generator do
  @moduledoc """
  An Energized Generator (68062), Super-Invulnotron's pillar: its destruction shatters his shield
  (`Scripts.ProtogamesAcademy.SuperInvulnotron`).

  So does its Pillar Explosion (76981): the Electrical Field (78985) proxies it only onto Super-Invulnotron
  (target prerequisite 36882, `Spell.Prerequisite`), and it removes his Super ProtoShield aura and despawns the
  pillar. The shield here is a script flag, so the explosion tells him too; without it the pillar would go and
  the shield stay until a wipe.
  """
  use BezgelorWorld.Script, creature: 68_062

  @boss [68_096, 71_209]
  @pillar_explosion 76_981

  @impl true
  def on_death(_killer, _ctx), do: generator_down()

  @impl true
  def on_spell_hit(@pillar_explosion, _hit, _ctx), do: generator_down()
  def on_spell_hit(_spell4_id, _hit, _ctx), do: :ok

  defp generator_down, do: for(id <- @boss, do: {:signal, {:creature_id, id}, :generator_down, nil})
end
