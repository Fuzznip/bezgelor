defmodule BezgelorWorld.Script.Encounter do
  @moduledoc """
  A data-driven boss: a creature script that runs an encounter spec
  (`BezgelorWorld.Script.EncounterSpec`) - phases at health thresholds, timed
  abilities, enrage, wipe and reset - so that encounters are written mostly as
  data. Bound by `BezgelorWorld.Script.Registry` to the spec's creature id
  (the spec is the script's `args`).

  ## How a boss takes over its creature

  `BezgelorWorld.Zone.CreatureCombat` stays the creature's AI: threat, target
  selection (top of the threat list, as NF `CombatAI.SelectTarget`), chase,
  leash and evade. The encounter adds to it:

    * on spawn it sets the creature's leash range, interrupt armor and flags
      (`stationary` bosses never chase, `aggressive` ones open fire on players
      their own faction is at peace with), replaces or disables its
      auto-attacks (`auto_attack`) and casts its `passives` on itself; it
      casts them again when it is back home after a reset (an evade strips
      its auras);
    * on aggro it enters phase 1 and starts a zone timer per ability; each
      timer casts the ability's spell through the normal spell pipeline
      (`{:cast, :self, spell4_id, target}`: ServerSpellStart with the spell's
      telegraphs placed at the start of the cast, the effects at execution) and
      starts again. While a cast is in progress the creature stands and faces
      its target instead of swinging or moving (`casting_until`), and while
      crowd control stops it acting (a stun, a Moment of Opportunity) its
      timers wait;
    * damage that takes it to a phase's `health_below` enters that phase once:
      the old phase's abilities stop, the new phase's start, its `on_enter`
      actions run (`[:bezgelor, :script, :encounter, :phase]`);
    * `enrage.after_ms` after the pull its enrage actions run;
    * when it evades (everyone dead or out of its leash: a wipe) every timer
      stops and `on_reset` runs; with `despawn_on_reset` it despawns (world
      bosses come back through their map script) instead of walking home;
    * on death its timers stop and `on_death` runs. Kill credit (quests,
      experience, achievements) is the zone's usual kill path; every player on
      its threat list shares it.

  Timers are named `{:ability, index}` and `:enrage`; an ability whose timer
  fires while the boss is casting tries again after `@busy_retry_ms`.

  An ability with a `hazard` (see `EncounterSpec`) is cast by a creature
  spawned on the chosen player's position (timer `{:hazard, tag}` despawns it),
  because a spell's telegraph is placed where its caster stands; with
  `cast_at: "player"` the creature casts at that player instead.

  ## Game events (F12)

  `encounter.phase`, `encounter.enrage`, `encounter.reset` and
  `encounter.defeated` go through `Bezgelor.Events.emit/2`, each with the
  boss (`name`, `creature_id`), where (`world_id`, `instance_id`) and, for the
  fight, `phase`, `health_pct`, `fight_ms` and `players` (those in the zone).
  """

  use BezgelorWorld.Script

  alias BezgelorWorld.Script.{Context, EncounterSpec}

  require Logger

  @busy_retry_ms 500

  @impl true
  def on_load(ctx) do
    spec = args(ctx)
    {tuning(spec, ctx), %{phase: nil, engaged_at: nil, entered: MapSet.new()}} |> with_setup(spec)
  end

  @doc """
  The instance's difficulty for this encounter: `"normal"` or `"veteran"`
  (an open-world encounter is normal).
  """
  def difficulty(ctx) do
    case Context.instance(ctx) do
      %{difficulty: d} -> d |> BezgelorWorld.Instances.Rules.difficulty_name() |> Atom.to_string()
      _ -> "normal"
    end
  end

  # The spec's `tuning` at the instance's difficulty: maximum health and damage scale.
  defp tuning(spec, ctx) do
    case Map.get(spec, :tuning, %{})[difficulty(ctx)] do
      %{} = t ->
        if(is_integer(t.health) and t.health > 0, do: [{:set_max_health, :self, t.health}], else: []) ++
          if(is_number(t.damage_scale) and t.damage_scale != 1, do: [{:set_damage_scale, :self, t.damage_scale}], else: [])

      _ ->
        []
    end
  end

  @doc """
  For an encounter module with bespoke mechanics (bound by `script.module` in
  the instance JSON): `use BezgelorWorld.Script.Encounter` makes every hook of
  the generic runner the module's own (overridable; call `super` for the
  runner's part and `chain/3` to add to it).
  """
  defmacro __using__(_opts) do
    quote do
      use BezgelorWorld.Script

      alias BezgelorWorld.Script.Encounter

      @impl true
      def on_load(ctx), do: Encounter.on_load(ctx)
      @impl true
      def on_enter_combat(target, ctx), do: Encounter.on_enter_combat(target, ctx)
      @impl true
      def on_damaged(attacker, amount, ctx), do: Encounter.on_damaged(attacker, amount, ctx)
      @impl true
      def on_timer(name, data, ctx), do: Encounter.on_timer(name, data, ctx)
      @impl true
      def on_evade(ctx), do: Encounter.on_evade(ctx)
      @impl true
      def on_death(killer, ctx), do: Encounter.on_death(killer, ctx)
      @impl true
      def on_signal(name, data, ctx), do: Encounter.on_signal(name, data, ctx)
      @impl true
      def on_reset(ctx), do: Encounter.on_reset(ctx)

      defoverridable on_load: 1,
                     on_enter_combat: 2,
                     on_damaged: 3,
                     on_timer: 3,
                     on_evade: 1,
                     on_death: 2,
                     on_signal: 3,
                     on_reset: 1
    end
  end

  @doc """
  Run `fun` after a hook's `result`, with the state it left: the two results
  combined (`{actions, state}`). For encounter modules adding to the runner.
  """
  def chain(result, ctx, fun) do
    {actions, state} = normalize(result, ctx.state)
    {more, state} = normalize(fun.(%{ctx | state: state}), state)
    {actions ++ more, state}
  end

  defp normalize(nil, state), do: {[], state}
  defp normalize(:ok, state), do: {[], state}
  defp normalize(actions, state) when is_list(actions), do: {actions, state}
  defp normalize({actions, state}, _old) when is_list(actions), do: {actions, state}

  defp with_setup({actions, state}, spec) do
    {actions ++ setup_actions(spec, setup_flags(spec)) ++ passive_casts(spec) ++ spec.on_spawn, state}
  end

  defp setup_actions(spec), do: setup_actions(spec, setup_flags(spec))

  defp setup_flags(spec) do
    # (`difficulty`: 0 normal, 1 veteran, for the Difficulty prerequisite of its own spells' rows: Spell.Prerequisite)
    %{stationary: spec.stationary, difficulty: if(Map.get(spec, :difficulty) == "veteran", do: 1, else: 0)}
    |> then(&if(spec.aggro_range, do: Map.put(&1, :aggro_range, spec.aggro_range), else: &1))
    |> then(&if(Map.get(spec, :aggressive), do: Map.put(&1, :aggressive, true), else: &1))
    |> then(&if(Map.get(spec, :fixed_facing), do: Map.put(&1, :fixed_facing, true), else: &1))
    |> then(&if(Map.get(spec, :interrupt_armor_recharge) == false, do: Map.put(&1, :armor_recharge, false), else: &1))
    |> then(&if((range = EncounterSpec.cast_range(spec)) > 0, do: Map.put(&1, :cast_range, range), else: &1))
    |> then(&if(range = EncounterSpec.engage_range(spec), do: Map.put(&1, :engage_range, range), else: &1))
  end

  # Its passives: spells it casts on itself (an immunity it is meant to carry).
  defp passive_casts(spec), do: for(id <- Map.get(spec, :passives, []), do: {:cast, :self, id, :self})

  defp setup_actions(spec, flags) do
    [
      {:set_flags, :self, flags},
      {:set_leash, :self, spec.leash_range},
      {:auto_attack, :self, spec.auto_attack}
    ] ++
      if(Map.get(spec, :run_speed), do: [{:set_run_speed, :self, spec.run_speed}], else: []) ++
      if(spec.interrupt_armor, do: [{:set_interrupt_armor, :self, spec.interrupt_armor}], else: []) ++
      if(spec.moo_spell, do: [{:set_flags, :self, %{moo_spell: spec.moo_spell}}], else: [])
  end

  @impl true
  def on_enter_combat(_target, ctx) do
    spec = args(ctx)
    state = %{state(ctx) | engaged_at: now(ctx), entered: MapSet.new()}
    first = hd(spec.phases)

    {phase_actions, state} = enter_phase(first, spec, state, ctx)
    Logger.info("[Script] #{spec.name} engaged", zone_id: ctx.world_id)
    emit(:encounter_engaged, %{ctx | state: state}, %{difficulty: difficulty(ctx)})

    enrage =
      case spec.enrage do
        %{after_ms: ms} when is_integer(ms) -> [{:timer, :enrage, ms}]
        _ -> []
      end

    {spec.on_aggro ++ phase_actions ++ enrage, state}
  end

  @impl true
  def on_damaged(_attacker, _amount, ctx) do
    spec = args(ctx)
    state = state(ctx)

    case {state.phase, owner(ctx)} do
      {nil, _} ->
        :ok

      {_, %{health_pct: pct, alive?: true}} ->
        # The deepest phase whose threshold the health has reached, if new.
        next =
          spec.phases
          |> Enum.filter(&(pct <= &1.health_below and not MapSet.member?(state.entered, &1.id)))
          |> List.last()

        if next, do: enter_phase(next, spec, state, ctx), else: :ok

      _ ->
        :ok
    end
  end

  @impl true
  def on_timer({:ability, index}, _data, ctx) do
    spec = args(ctx)
    state = state(ctx)
    ability = Enum.at(spec.abilities, index)

    cond do
      state.phase == nil or ability == nil or not active_in?(ability, state.phase) ->
        :ok

      busy?(ctx) and not Map.get(ability, :while_casting, false) ->
        [{:timer, {:ability, index}, @busy_retry_ms}]

      true ->
        again = if ability.every_ms, do: [{:timer, {:ability, index}, delay(ability.every_ms, ability.jitter_ms)}], else: []
        burst = burst_timers(ability)
        cast_actions(ability, ctx) ++ again ++ burst
    end
  end

  # The rest of a burst (a spell cast again `count - 1` times, `every_ms` apart).
  def on_timer({:burst, index, _n}, _data, ctx) do
    spec = args(ctx)
    state = state(ctx)
    ability = Enum.at(spec.abilities, index)

    if state.phase != nil and ability != nil and active_in?(ability, state.phase),
      do: cast_actions(ability, ctx),
      else: :ok
  end

  def on_timer(:enrage, _data, ctx) do
    if state(ctx).phase do
      Logger.info("[Script] #{args(ctx).name} enrages", zone_id: ctx.world_id)
      emit(:encounter_enrage, ctx)
      resolve_actions(args(ctx).enrage.actions, :target, ctx)
    end
  end

  # A timed phase (`set_phase_after` in a phase's actions: an interlude that ends by itself).
  def on_timer({:enter_phase, id}, _data, ctx) do
    spec = args(ctx)
    state = state(ctx)

    with phase when phase != nil <- Enum.find(spec.phases, &(&1.id == id)),
         true <- state.phase != nil and not MapSet.member?(state.entered, id) do
      enter_phase(phase, spec, state, ctx)
    else
      _ -> :ok
    end
  end

  # The hazard creature has had its cast: it goes.
  def on_timer({:hazard, tag}, _data, _ctx), do: [{:despawn, {:spawned, tag}}]

  def on_timer(_name, _data, _ctx), do: :ok

  @impl true
  def on_evade(ctx) do
    spec = args(ctx)

    if state(ctx).phase do
      Logger.info("[Script] #{spec.name} reset (wipe or leash)", zone_id: ctx.world_id)
      emit(:encounter_reset, ctx)

      despawn = if spec.despawn_on_reset, do: [{:despawn, :self}], else: []
      # Back to how it spawned: a phase may have made it invulnerable, passive
      # or silent (an encounter module's shield phase).
      restore = [{:set_flags, :self, %{invulnerable: false, passive: false}}, {:hold, :self, 0} | setup_actions(spec)]
      {[{:cancel_timers}] ++ hazards_gone(spec) ++ restore ++ spec.on_reset ++ despawn, reset_state(state(ctx))}
    end
  end

  @doc """
  Back home after a reset, at full health: the evade took its auras, so it
  casts its `passives` again.
  """
  @impl true
  def on_reset(ctx) do
    held = held_spells(ctx)

    case Enum.reject(passive_casts(args(ctx)), fn {:cast, _who, id, _target} -> id in held end) do
      [] -> :ok
      casts -> casts
    end
  end

  # The Spell4 ids of the auras the owner holds now (a stationary creature that gave up
  # a far target left combat without evading, so it still has its passives).
  defp held_spells(ctx) do
    case ctx.owner && ctx.z.zone_creatures.creatures[ctx.owner] do
      %{auras: auras} -> for {_id, %{spell4_id: id}} <- auras, do: id
      _ -> []
    end
  end

  @impl true
  def on_death(_killer, ctx) do
    spec = args(ctx)
    Logger.info("[Script] #{spec.name} defeated", zone_id: ctx.world_id)
    emit(:encounter_defeated, ctx)
    {[{:cancel_timers}] ++ hazards_gone(spec) ++ spec.on_death, reset_state(state(ctx))}
  end

  @impl true
  def on_signal(:phase, id, ctx) do
    spec = args(ctx)

    case Enum.find(spec.phases, &(&1.id == id)) do
      nil -> :ok
      phase -> enter_phase(phase, spec, state(ctx), ctx)
    end
  end

  def on_signal(_name, _data, _ctx), do: :ok

  defp reset_state(state), do: %{state | phase: nil, engaged_at: nil, entered: MapSet.new()}

  # Leave the current phase (its abilities' timers stop) and enter `phase`.
  defp enter_phase(phase, spec, state, ctx) do
    stop =
      for a <- spec.abilities, state.phase != nil, active_in?(a, state.phase), not active_in?(a, phase.id),
          do: {:cancel_timer, {:ability, a.index}}

    start =
      for a <- spec.abilities,
          active_in?(a, phase.id),
          state.phase == nil or not active_in?(a, state.phase),
          do: {:timer, {:ability, a.index}, delay(a.first_ms, a.jitter_ms)}

    if state.phase != nil do
      Logger.info("[Script] #{spec.name} enters phase #{phase.id} (from #{state.phase})")
      emit(:encounter_phase, ctx, %{phase: phase.id, from_phase: state.phase})
    end

    {stop ++ start ++ resolve_actions(phase.on_enter, :target, ctx),
     %{state | phase: phase.id, entered: MapSet.put(state.entered, phase.id)}}
  end

  defp active_in?(%{phases: nil}, _phase), do: true
  defp active_in?(%{phases: phases}, phase), do: phase in phases

  defp burst_timers(%{burst: %{count: count, every_ms: every}, index: index}) when count > 1,
    do: for(n <- 1..(count - 1), do: {:timer, {:burst, index, n}, n * every})

  defp burst_timers(_ability), do: []

  # What an ability does when its timer fires: the cast, then its own actions (adds that
  # come with it, a fixate on the player it was aimed at).
  # (an ability with no spell only does its actions: cages that come back, a wave of adds)
  defp cast_actions(%{hazard: nil, spell4_id: nil} = ability, ctx),
    do: extra(ability, resolve_target(ability.target, ctx, pick_range(ability)), ctx)

  defp cast_actions(%{hazard: nil} = ability, ctx) do
    target = resolve_target(ability.target, ctx, pick_range(ability))
    # A spell with a veteran row of its own (Thunder Cross 38786 / 63231).
    spell = if ability[:veteran_spell4_id] && difficulty(ctx) == "veteran", do: ability.veteran_spell4_id, else: ability.spell4_id
    at = if is_list(target), do: :target, else: target
    # (an ability that follows its target through the cast, `tracks_target`; one that hurts round the boss, `around_m`;
    # one whose telegraphs the client is not to draw, `draw_telegraphs: false`)
    opts =
      if(Map.get(ability, :tracks_target, false), do: [track: true], else: []) ++
        if(is_number(r = Map.get(ability, :around_m)), do: [around: r / 1], else: []) ++
        if(Map.get(ability, :draw_telegraphs, true), do: [], else: [draw_telegraphs: false])

    cast = if opts == [], do: {:cast, :self, spell, at}, else: {:cast, :self, spell, at, opts}

    [cast] ++ extra(ability, target, ctx)
  end

  defp cast_actions(%{hazard: hazard} = ability, ctx) do
    targets = ability.target |> resolve_target(ctx, pick_range(ability)) |> List.wrap()

    aimed =
      for guid <- targets, is_integer(guid), %{position: position} <- [Context.player(ctx, guid)], do: {guid, position}

    # (a hazard that casts at its player: one, the first picked)
    aimed = if Map.get(hazard, :cast_at) == :player, do: Enum.take(aimed, 1), else: aimed
    positions = for {_guid, position} <- aimed, do: position

    if positions == [] do
      # Nobody to aim at: nothing explodes.
      []
    else
      tag = hazard_tag(ability)

      opts =
        [tag: tag, count: 1] ++
          if(hazard.level, do: [level: hazard.level], else: []) ++
          if(hazard.faction, do: [faction: hazard.faction], else: [])

      spawns = for position <- positions, do: {:spawn, hazard.creature, position, opts}
      # (on itself, or at its player: a telegraph the client places on the cast's primary target goes with them)
      at = if Map.get(hazard, :cast_at) == :player, do: elem(hd(aimed), 0), else: {:spawned, tag}

      spawns ++
        [
          # A portal explodes; it does not fight (no aggro, no swings, nothing to kill).
          {:set_flags, {:spawned, tag}, %{passive: true, stationary: true, invulnerable: true}},
          {:auto_attack, {:spawned, tag}, false}
        ] ++
          hazard_scale(hazard, tag) ++
          [
            {:cast, {:spawned, tag}, ability.spell4_id, at},
            {:timer, {:hazard, tag}, hazard.linger_ms}
          ] ++ extra(ability, List.first(targets), ctx)
    end
  end

  # A hazard's own damage scale (opt-in: `hazard.damage_scale`), so a boss's attack from a unit on the player is
  # tuned like the boss's own.
  defp hazard_scale(%{damage_scale: x}, tag) when is_number(x) and x != 1, do: [{:set_damage_scale, {:spawned, tag}, x}]
  defp hazard_scale(_hazard, _tag), do: []

  # An ability's own actions; `:ability_target` / `:random_player` in a fixate are the player it was aimed at / any.
  defp extra(%{actions: actions}, target, ctx), do: resolve_actions(actions, target, ctx)

  @picked [:random_player, :random_other, :nearest, :farthest, :all_players]

  # The targets the spec names by kind (a phase's `on_enter`, an ability's or the enrage's actions): a cast or a
  # fixate at `:random_player` and the like gets its player when the action runs, as an ability's own cast does
  # (the zone resolves units, not kinds: unresolved, Drokk's Reorient cast and his chasers' fixate failed).
  defp resolve_actions(actions, ability_target, ctx) do
    Enum.map(actions, fn
      {:fixate, who, :ability_target, ms} -> {:fixate, who, aimed(ability_target, ctx), ms}
      {:fixate, who, kind, ms} when kind in @picked -> {:fixate, who, aimed(resolve_target(kind, ctx), ctx), ms}
      {:cast, who, spell, kind} when kind in @picked -> {:cast, who, spell, cast_target(resolve_target(kind, ctx))}
      other -> other
    end)
  end

  defp cast_target(target) when is_list(target), do: :target
  defp cast_target(target), do: target

  defp aimed(guid, _ctx) when is_integer(guid), do: guid
  defp aimed([guid | _], _ctx) when is_integer(guid), do: guid
  defp aimed(_other, _ctx), do: :target

  defp hazard_tag(ability), do: :"hazard_#{ability.index}"

  defp hazards_gone(spec) do
    for a <- spec.abilities, a.hazard != nil, do: {:despawn, {:spawned, hazard_tag(a)}}
  end

  # F12: the fight's events. The fields are the same for every type.
  defp emit(type, ctx, extra \\ %{}) do
    spec = args(ctx)
    state = state(ctx)
    {_, instance_id} = Context.zone(ctx)
    owner = Context.owner(ctx)

    attrs =
      %{
        character_id: nil,
        name: spec.name,
        creature_id: spec.creature_id,
        world_id: ctx.world_id,
        instance_id: instance_id,
        phase: state.phase,
        health_pct: owner && owner.health_pct,
        fight_ms: state.engaged_at && max(now(ctx) - state.engaged_at, 0),
        players: length(Context.players(ctx))
      }
      |> Map.merge(extra)

    if spec.events, do: Bezgelor.Events.emit(type, attrs)
  end

  # Casting, or under crowd control that stops it acting.
  defp busy?(ctx) do
    case ctx.owner && ctx.z.zone_creatures.creatures[ctx.owner] do
      %{} = c ->
        casting? =
          case Map.get(c, :casting_until) do
            until when is_integer(until) -> until > now(ctx)
            _ -> false
          end

        casting? or BezgelorWorld.Zone.CreatureCombat.incapacitated?(c, now(ctx))

      _ ->
        false
    end
  end

  # How far from the boss a player may stand to be the ability's random (or nearest, farthest) pick: the default, or
  # with `target_range: :spell` its Spell4's own maxRange (Seek-N-Slaughter's Homing Missile, 60 m), or a number.
  defp pick_range(%{target_range: :spell, spell4_id: id}) when is_integer(id) do
    case BezgelorData.Store.get(:spells, id) do
      {:ok, %{max_range: r}} when is_number(r) and r > 0 -> r / 1
      _ -> EncounterSpec.random_player_range()
    end
  end

  defp pick_range(%{target_range: r}) when is_number(r), do: r / 1
  defp pick_range(_ability), do: EncounterSpec.random_player_range()

  defp delay(ms, 0), do: max(ms, 0)
  defp delay(ms, jitter) when is_integer(jitter) and jitter > 0, do: max(ms - jitter + :rand.uniform(2 * jitter + 1) - 1, 0)
  defp delay(ms, _), do: max(ms, 0)

  def resolve_target(kind, ctx), do: resolve_target(kind, ctx, EncounterSpec.random_player_range())

  def resolve_target(:self, _ctx, _range), do: :self
  def resolve_target(:target, _ctx, _range), do: :target

  # (`range`: how far from the owner a player may stand to be picked)
  def resolve_target(:all_players, ctx, range) do
    case owner(ctx) do
      %{position: position} ->
        for p <- Context.players_in_range(ctx, position, range), do: p.guid

      nil ->
        []
    end
  end

  def resolve_target(kind, ctx, range) when kind in [:random_player, :random_other, :nearest, :farthest] do
    case owner(ctx) do
      %{position: position} = me ->
        players = Context.players_in_range(ctx, position, range)

        pick =
          case {kind, players} do
            {_, []} -> nil
            {:random_player, ps} -> Enum.random(ps)
            # Anyone but its current target (the tank), when there is someone else.
            {:random_other, ps} -> Enum.random(Enum.reject(ps, &(&1.guid == me.target)) |> then(&if(&1 == [], do: ps, else: &1)))
            {:nearest, ps} -> Enum.min_by(ps, &Context.distance(&1.position, position))
            {:farthest, ps} -> Enum.max_by(ps, &Context.distance(&1.position, position))
          end

        if pick, do: pick.guid, else: :target

      nil ->
        :target
    end
  end
end
