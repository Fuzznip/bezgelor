defmodule BezgelorWorld.Scripts.GeneticArchives.PhagebornConvergence do
  @moduledoc """
  The Phageborn Convergence (Genetic Archives, objective 416): four of five
  bosses fought together, run by the "God Unit - Strain Council" (Creature2
  53608, the encounter's unit: invisible, it can't be fought; derived).
  Research: `docs/raids/genetic-archives.md` ("5. Phageborn Convergence").

    * **Roster** (reference, the wiki: "4 of 5 bosses each week"): Golgox
      (52970, Tank), Fleshmonger Vratorg (52964, DPS), Terax Blightweaver
      (52968, Healer), Noxmind the Insidious (52971, Leader), Ersoth Curseform
      (52963, Controller); the one left out is chosen by the ISO week
      (designed), spawned on an 18 m ring around the anchor (guess). Their kits
      are the instance's `units` (`ConvergenceMember`).
    * **Midphases** (reference, RaidCore `PhageCouncil.lua`): the first at 87 s,
      then every 60 s; one boss in turn teleports to the centre (58399, 8 s)
      and casts its MegaCast (20 s) while the others channel, invulnerable
      ("Channeling Energy"). The midphase ends after 29.5 s. Solved (the
      MegaCast interrupted through its interrupt armor: Golgox 20, Ersoth 10;
      Terax's Corrupted Genetics Pods 53324 and Noxmind's Noxswarm Incubators
      53307 destroyed; Vratorg hurt by 5 % of his health during it, designed
      for the 1.35M absorb shield): a Moment of Opportunity on every boss
      (59741). Not solved: the MegaCast lands (30 % of everyone's health,
      designed) and "Preemptive Strike" (2501) fails.
    * **Equalize** (57232, Noxmind; RaidCore: 31.5 s, then every 37 s): every
      live boss's health becomes the mean.
    * **The end phase** after two deaths (reference): Impending Demise, twelve
      rings closing in 10 m at a time (58476 ring 110-125 first ... 58494 the
      whole room, derived; one step every 15 s, guess: the rings are 180 s
      channels, 12 x 15 s) and Proximity Mines (53617 exploding, 58479 r12,
      every 8 s on a random player, guess). Outside the safe radius a player
      loses 20 % of their health every 2 s (designed: the rings' channels
      don't pulse damage through the creature spell pipeline).
    * All four dead: the god unit dies (the encounter's kill, lockout).

  Script state: `roster` (`%{role => guid}`), `engaged`, `midphase`
  (`%{role, solved, started}`), `dead`, `end_step`.
  """
  use BezgelorWorld.Script.Encounter

  require Logger

  alias BezgelorWorld.Script.{Context, Encounter}

  @members %{tank: 52_970, dps: 52_964, healer: 52_968, leader: 52_971, controller: 52_963}
  @order [:tank, :dps, :healer, :leader, :controller]
  @ring 18.0

  @midphase_first 87_000
  @midphase_every 60_000
  @midphase_ms 29_500
  @equalize_first 31_500
  @equalize_every 37_000
  @equalize 57_232
  @moo 59_741
  @megacast_pct 0.30
  @end_step_ms 15_000
  @rings [58_476, 58_484, 58_485, 58_486, 58_487, 58_488, 58_489, 58_490, 58_491, 58_492, 58_493, 58_494]
  @ring_damage_pct 0.20
  @mine 53_617
  @mine_explosion 58_479
  @mine_every 8_000

  def members, do: @members
  def role_of(creature_id), do: Enum.find_value(@members, fn {r, id} -> if id == creature_id, do: r end)

  @doc "The four roles of the week of `date` (designed: the ISO week picks the one left out)."
  def roster(date \\ Date.utc_today()) do
    {year, week} = :calendar.iso_week_number(Date.to_erl(date))
    out = Enum.at(@order, rem(:erlang.phash2({year, week}), 5))
    @order -- [out]
  end

  @doc "The safe radius of end-phase step `n` (0 before the first ring): 110 m, then 10 m less each step."
  def safe_radius(0), do: 125.0
  def safe_radius(n), do: max(110.0 - (n - 1) * 10.0, 0.0)

  @impl true
  def on_load(ctx) do
    Encounter.chain(super(ctx), ctx, fn ctx ->
      anchor = anchor(ctx)

      {[{:set_flags, :self, %{invulnerable: true, passive: true, stationary: true}}, {:auto_attack, :self, false}] ++ spawn_roster(anchor),
       Map.merge(state(ctx), fresh(anchor))}
    end)
  end

  defp fresh(anchor), do: %{anchor: anchor, engaged: false, midphase: nil, dead: [], end_step: 0, next_mid: 0, roster: roster()}

  defp spawn_roster(anchor) do
    {ax, ay, az} = anchor

    # (the council are the encounter's real kills, not adds: they keep their loot)
    for {role, k} <- Enum.with_index(roster()) do
      a = k * :math.pi() / 2 + :math.pi() / 4
      {:spawn, @members[role], {ax + @ring * :math.cos(a), ay, az + @ring * :math.sin(a)}, %{tag: role, faction: 1209, loot: true}}
    end
  end

  defp anchor(ctx) do
    case Context.owner(ctx) do
      %{spawn_position: {_, _, _} = p} -> p
      %{position: p} -> p
      _ -> {0.0, 0.0, 0.0}
    end
  end

  defp member(role), do: {:spawned, role}

  defp live(_ctx, s), do: for(r <- s.roster, r not in s.dead, do: r)

  # -- signals from the members -------------------------------------------------------------

  @impl true
  def on_signal(:member_engaged, _role, ctx) do
    s = state(ctx)

    if s.engaged do
      :ok
    else
      Logger.info("[Script] Phageborn Convergence engaged (#{Enum.join(s.roster, ", ")})", zone_id: ctx.world_id)
      {actions, s2} = Encounter.on_enter_combat(0, %{ctx | state: %{s | engaged: true}}) |> normalize(%{s | engaged: true})
      # Everyone joins the fight.
      pull = for r <- s.roster, guid = Encounter.resolve_target(:random_player, ctx), is_integer(guid), do: {:fixate, member(r), guid, 3_000}

      equalize = if :leader in s.roster, do: [{:timer, :equalize, @equalize_first}], else: []
      {actions ++ pull ++ equalize ++ [{:timer, :midphase, @midphase_first}], s2}
    end
  end

  def on_signal(:megacast_solved, role, ctx) do
    s = state(ctx)

    case s.midphase do
      %{role: ^role, solved: false} = m ->
        Logger.info("[Script] Phageborn Convergence: #{role}'s MegaCast stopped", zone_id: ctx.world_id)
        mechanic(ctx, "midphase", "solved_#{role}")
        {[], %{s | midphase: %{m | solved: true}}}

      _ ->
        :ok
    end
  end

  def on_signal(:member_down, role, ctx) do
    s = state(ctx)

    if role in s.dead do
      :ok
    else
      dead = [role | s.dead]
      Logger.info("[Script] Phageborn Convergence: #{role} defeated (#{length(dead)}/#{length(s.roster)})", zone_id: ctx.world_id)
      mechanic(ctx, "boss_defeated", Atom.to_string(role))
      s = %{s | dead: dead}

      cond do
        length(dead) >= length(s.roster) ->
          {[{:set_flags, :self, %{invulnerable: false}}, {:kill, :self}], s}

        length(dead) == 2 and s.end_step == 0 ->
          Logger.info("[Script] Phageborn Convergence: Impending Demise (the end phase)", zone_id: ctx.world_id)
          mechanic(ctx, "end_phase", "started")
          {[{:timer, :end_step, 100}, {:timer, :mine, @mine_every}, {:timer, :ring_damage, 2_000}], s}

        true ->
          {[], s}
      end
    end
  end

  def on_signal(:member_reset, _role, ctx) do
    s = state(ctx)

    if s.engaged do
      Logger.info("[Script] Phageborn Convergence reset (wipe)", zone_id: ctx.world_id)
      {actions, s2} = Encounter.on_evade(ctx) |> normalize(s)
      gone = for r <- @order, do: {:despawn, member(r)}

      {actions ++ gone ++ [{:despawn, {:spawned, :mines}}, {:set_flags, :self, %{invulnerable: true, passive: true, stationary: true}}] ++ spawn_roster(s.anchor),
       Map.merge(s2, fresh(s.anchor))}
    else
      :ok
    end
  end

  def on_signal(name, data, ctx), do: super(name, data, ctx)

  defp normalize(nil, s), do: {[], s}
  defp normalize(list, s) when is_list(list), do: {list, s}
  defp normalize({list, s}, _) when is_list(list), do: {list, s}

  # -- the controller's timers ---------------------------------------------------------------

  @impl true
  def on_timer(:midphase, _data, ctx) do
    s = state(ctx)
    alive = live(ctx, s)

    if s.engaged and alive != [] do
      # The next boss in the rotation that still lives.
      ordered = for r <- @order, r in alive, do: r
      role = Enum.at(ordered, rem(s.next_mid, length(ordered)))
      Logger.info("[Script] Phageborn Convergence begins gathering its power (#{role})", zone_id: ctx.world_id)
      mechanic(ctx, "midphase", "started_#{role}")

      others = for r <- alive, r != role, do: {:signal, {:creature_id, @members[r]}, :channel, @midphase_ms}

      {[{:say, :self, "The Phageborn Convergence begins gathering its power!"}, {:signal, {:creature_id, @members[role]}, :midphase, s.anchor}] ++
         others ++ [{:timer, :midphase_end, @midphase_ms}, {:timer, :midphase, @midphase_every}],
       %{s | midphase: %{role: role, solved: false, started: now(ctx)}, next_mid: s.next_mid + 1}}
    else
      :ok
    end
  end

  def on_timer(:midphase_end, _data, ctx) do
    s = state(ctx)

    case s.midphase do
      nil ->
        :ok

      %{role: role, solved: solved} ->
        alive = live(ctx, s)
        release = for r <- alive, do: {:signal, {:creature_id, @members[r]}, :midphase_over, solved}

        result =
          if solved or role in s.dead do
            mechanic(ctx, "midphase", "moment_of_opportunity")
            for r <- alive, do: {:cast, member(r), @moo, member(r)}
          else
            Logger.info("[Script] Phageborn Convergence: #{role}'s MegaCast completed", zone_id: ctx.world_id)
            mechanic(ctx, "midphase", "megacast_completed_#{role}")

            [{:signal, :map, :challenge_failed, %{objective: 2501, why: "Preemptive Strike: #{role} finished gathering energy"}}] ++
              for p <- Context.players(ctx), p.alive?, do: {:hurt, p.guid, round((p.max_health || 1) * @megacast_pct), nil}
          end

        {release ++ result ++ [{:despawn, {:spawned, :pods}}], %{s | midphase: nil}}
    end
  end

  def on_timer(:equalize, _data, ctx) do
    s = state(ctx)
    alive = live(ctx, s)

    if s.engaged and :leader in alive do
      healths =
        for r <- alive, guid <- Context.spawned(ctx, r), %{alive?: true, health_pct: p} <- [Context.creature(ctx, guid)], do: p

      mean = if healths == [], do: 100.0, else: Enum.sum(healths) / length(healths)
      Logger.info("[Script] Phageborn Convergence: Equalize (#{Float.round(mean, 1)} %)", zone_id: ctx.world_id)

      [{:cast, member(:leader), @equalize, member(:leader)}] ++
        for(r <- alive, do: {:set_health, member(r), {:pct, max(mean, 0.5)}}) ++ [{:timer, :equalize, @equalize_every}]
    else
      :ok
    end
  end

  def on_timer(:end_step, _data, ctx) do
    s = state(ctx)
    n = s.end_step + 1

    if s.engaged and n <= length(@rings) do
      {[{:cast, :self, Enum.at(@rings, n - 1), :self}, {:timer, :end_step, @end_step_ms}], %{s | end_step: n}}
    else
      :ok
    end
  end

  def on_timer(:ring_damage, _data, ctx) do
    s = state(ctx)

    if s.engaged and s.end_step > 0 do
      r = safe_radius(s.end_step)

      for(p <- Context.players_in_range(ctx, s.anchor, 140.0), Context.distance(p.position, s.anchor) > r,
          do: {:hurt, p.guid, round((p.max_health || 1) * @ring_damage_pct), nil}) ++ [{:timer, :ring_damage, 2_000}]
    else
      :ok
    end
  end

  def on_timer(:mine, _data, ctx) do
    s = state(ctx)

    if s.engaged do
      case Context.random_player(ctx, 150.0, s.anchor) do
        %{position: p} -> [{:spawn, @mine, p, %{tag: :mines}}, {:timer, :mine_arm, 200}, {:timer, :mine, @mine_every}]
        nil -> [{:timer, :mine, @mine_every}]
      end
    else
      :ok
    end
  end

  def on_timer(:mine_arm, _data, ctx) do
    for m <- Context.spawned(ctx, :mines), %{alive?: true, in_combat?: false} <- [Context.creature(ctx, m)], reduce: [] do
      acc -> acc ++ [{:set_flags, m, %{passive: true, stationary: true, invulnerable: true}}, {:auto_attack, m, false}, {:cast, m, @mine_explosion, m}]
    end ++ [{:timer, :mines_gone, 2_000}]
  end

  def on_timer(:mines_gone, _data, _ctx), do: [{:despawn, {:spawned, :mines}}]

  def on_timer(name, data, ctx), do: super(name, data, ctx)

  @doc false
  def mechanic(ctx, mechanic, outcome) do
    {_, instance_id} = Context.zone(ctx)
    Bezgelor.Events.emit(:encounter_mechanic, %{character_id: nil, name: "Phageborn Convergence", mechanic: mechanic, outcome: outcome, world_id: ctx.world_id, instance_id: instance_id})
  end
end

defmodule BezgelorWorld.Scripts.GeneticArchives.ConvergenceMember do
  @moduledoc """
  A boss of the Phageborn Convergence (`units` of `genetic-archives.json`):
  its role kit from the JSON, and its part in the god unit's midphases
  (`GeneticArchives.PhagebornConvergence`):

    * `:midphase` - it teleports to the centre (58399, 8 s) and casts its
      MegaCast with its interrupt armor (Golgox 60367 / 20, Ersoth 60349 / 10,
      reference); Terax (60377) brings four Corrupted Genetics Pods (53324),
      Noxmind (57284) four Noxswarm Incubators (53307), Vratorg (57838) must be
      hurt by 5 % of his health (designed);
    * `:channel` - the others are invulnerable for the midphase;
    * `:midphase_over` - back to the fight.
  """
  use BezgelorWorld.Script.Encounter

  require Logger

  alias BezgelorWorld.Script.{Context, Encounter}
  alias BezgelorWorld.Scripts.GeneticArchives.PhagebornConvergence, as: Council

  @god 53_608
  @teleport 58_399
  @megacast %{tank: 60_367, controller: 60_349, healer: 60_377, leader: 57_284, dps: 57_838}
  @armor %{tank: 20, controller: 10}
  @pod 53_324
  @incubator 53_307
  @teleport_ms 8_000
  @dps_check_pct 5.0

  defp role(ctx), do: Council.role_of(Context.owner(ctx).creature_id)

  @impl true
  def on_enter_combat(target, ctx) do
    Encounter.chain(super(target, ctx), ctx, fn ctx -> [{:signal, {:creature_id, @god}, :member_engaged, role(ctx)}] end)
  end

  @impl true
  def on_signal(:midphase, center, ctx) do
    {[
       {:set_flags, :self, %{stationary: true}},
       {:cast, :self, @teleport, :self},
       {:timer, {:megacast, center}, @teleport_ms}
     ], Map.merge(state(ctx), %{mid: true, mid_health: (Context.owner(ctx) || %{})[:health_pct]})}
  end

  def on_signal(:channel, ms, _ctx), do: [{:set_flags, :self, %{invulnerable: true}}, {:hold, :self, ms}]

  def on_signal(:midphase_over, _solved, ctx) do
    {[{:set_flags, :self, %{invulnerable: false, stationary: false}}, {:hold, :self, 0}, {:set_interrupt_armor, :self, -1}, {:despawn, {:spawned, :mega_adds}}],
     Map.put(state(ctx), :mid, false)}
  end

  def on_signal(name, data, ctx), do: super(name, data, ctx)

  @impl true
  def on_timer({:megacast, center}, _data, ctx) do
    if Map.get(state(ctx), :mid) do
      r = role(ctx)
      {x, y, z} = center
      armor = if a = @armor[r], do: [{:set_interrupt_armor, :self, a}], else: [{:set_interrupt_armor, :self, -1}]

      adds =
        case r do
          :healer -> for k <- 0..3, do: {:spawn, @pod, {x + 12.0 * :math.cos(k * 1.57), y, z + 12.0 * :math.sin(k * 1.57)}, %{tag: :mega_adds, faction: 1209}}
          :leader -> for k <- 0..3, do: {:spawn, @incubator, {x + 25.0 * :math.cos(k * 1.57 + 0.78), y, z + 25.0 * :math.sin(k * 1.57 + 0.78)}, %{tag: :mega_adds, faction: 1209}}
          _ -> []
        end

      checks = if r in [:healer, :leader, :dps], do: [{:timer, :mega_check, 1_000}], else: []
      [{:move_to, :self, center, 60.0}] ++ armor ++ [{:cast, :self, @megacast[r], :self}] ++ adds ++ checks
    else
      :ok
    end
  end

  # Pods, incubators or Vratorg's damage check.
  def on_timer(:mega_check, _data, ctx) do
    s = state(ctx)
    r = role(ctx)

    solved =
      case r do
        :dps ->
          ((s[:mid_health] || 100.0) - (Context.owner(ctx).health_pct || 100.0)) >= @dps_check_pct

        _ ->
          spawned = Context.spawned(ctx, :mega_adds)
          spawned != [] and Enum.all?(spawned, &(not match?(%{alive?: true}, Context.creature(ctx, &1))))
      end

    cond do
      Map.get(s, :mid) != true -> :ok
      solved -> [{:signal, {:creature_id, @god}, :megacast_solved, r}]
      true -> [{:timer, :mega_check, 1_000}]
    end
  end

  def on_timer(name, data, ctx), do: super(name, data, ctx)

  @impl true
  def on_interrupted(spell4_ids, ctx) do
    r = role(ctx)

    if Map.get(state(ctx), :mid) == true and @megacast[r] in spell4_ids,
      do: [{:set_interrupt_armor, :self, -1}, {:signal, {:creature_id, @god}, :megacast_solved, r}],
      else: :ok
  end

  @impl true
  def on_death(killer, ctx) do
    Encounter.chain(super(killer, ctx), ctx, fn ctx -> [{:despawn, {:spawned, :mega_adds}}, {:signal, {:creature_id, @god}, :member_down, role(ctx)}] end)
  end

  @impl true
  def on_evade(ctx) do
    Encounter.chain(super(ctx), ctx, fn ctx -> [{:signal, {:creature_id, @god}, :member_reset, role(ctx)}] end)
  end
end
