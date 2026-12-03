defmodule BezgelorWorld.Zone.SpecHooks do
  @moduledoc """
  A player's action sets, ability tiers, AMPs and stance inside the zone
  instance that owns the player. The pure rules are
  `BezgelorWorld.Ability.Loadout`; this module is the glue: it builds the rule
  context from the zone's state, applies a result (the player's state, the
  packets, the auras, the save), and logs (`[Ability]`) and emits telemetry
  (`[:bezgelor, :ability, ...]`).

  The zone calls one function per event: `load/1` and `entered/2` when a player
  enters, `request/3` for the client's messages, `leveled_up/3`, `grant/3` for
  spell effects, `admin/3` for the portal, and `with_tier/2` when it casts.
  The player's state is `info.spec` (a `BezgelorDb.ActionSets` state); the
  zone's spell checks read `info.spells.action_set` and `info.spells.amps`,
  which `put_spec/4` keeps in step.

  ## Auras

  What a character's sets give it while it plays is a set of spells that must
  be on it: the augment spell of each AMP of the active set
  (`EldanAugmentation.spell4IdAugment`) and the passive of the chosen stance
  (`Class.spell4IdInnateAbilityPassive0N`), and for a Warrior the class's "On
  Start" passive 46707 (`class_start_passive?/1`). A change is reconciled by removing
  the spells that left the set and casting the ones that joined it (as the
  player, not user initiated) through a `{:spec_auras, ...}` message to the
  zone, which runs them with its own aura and caster code.
  """

  alias BezgelorCore.Entity
  alias BezgelorData.{Abilities, Amps, Store}
  alias BezgelorProtocol.{AbilityPackets, Connection}

  alias BezgelorProtocol.Packets.World.{
    ClientCommitAmpSpec,
    ClientNonSpellActionSetChanges,
    ClientRequestActionSetChanges,
    ClientRespecAmps,
    ServerAmpPowerUpdate,
    ServerAmpRespecResult,
    ServerGenericError,
    ServerSpecChanged,
    ServerSpellUpdate,
    ServerStanceChanged,
    ServerUnlockedAmps
  }

  alias BezgelorWorld.Ability.{Loadout, Persistence, Result, Wallet}
  alias BezgelorWorld.Zone.PlayerResources

  require Logger

  @respec_types %{0 => :full, 1 => :section, 2 => :single}

  # -- entering ---------------------------------------------------------------------------------

  @doc "The state a player enters with (saved sets, defaults filled in)."
  @spec load(map()) :: BezgelorDb.ActionSets.state()
  def load(character), do: Persistence.load(character)

  @doc """
  A player's state on entering the zone and the spell-check data derived from
  it: `{spec, %{action_set: [spell4_base_id], amps: [spell4_id], amp_ids: [amp_id]}}`.
  """
  @spec enter(map()) :: {BezgelorDb.ActionSets.state(), map()}
  def enter(character) do
    spec = load(character)
    {spec, %{action_set: Loadout.action_set(spec), amps: amp_spells(Loadout.amps(spec)), amp_ids: Loadout.amps(spec)}}
  end

  @doc """
  The spell4 ids that should be lasting on a player of this state: the class's
  "On Start" passive (the Warrior's only, `class_start_passive?/1`), the active
  set's AMP augment spells and the chosen stance's passive.
  """
  @spec aura_spells(map(), BezgelorDb.ActionSets.state(), pos_integer()) :: [non_neg_integer()]
  def aura_spells(character, spec, level) do
    # An AMP that grants an ability (the AMP-gated SpellLevel rows) names that ability's own
    # Spell4 as its augment spell in 5 of the 18 cases: the ability is cast by the player, it
    # is not a lasting spell the AMP puts on them. Below level 16 no such row is granted, so
    # nothing is left out there.
    granted = granted_by_amp(Map.get(character, :class), level)
    amps = amp_spells(Loadout.amps(spec)) -- granted
    Enum.uniq(class_start(Map.get(character, :class)) ++ amps ++ stance_passives(character, spec, level))
  end

  # A class's "On Start" spell (Spell4 "<Class> - On Start", Spell4Base spellClass 40), a lasting
  # passive the character carries from its entry into the world: it holds the class's procs. The
  # Warrior's 46707 gives Breaching Strikes' Fluff 54378 on a critical hit (trigger 145), which
  # the ability's cast prerequisite (22726) asks for. Only the Warrior's is cast: the other five
  # (Engineer 58450, Esper 75261, Medic 52081, Stalker 70634, Spellslinger 69704) carry rows on
  # triggers the server fires (12, 51, 145) whose spell-group filter (dataBits07/08) is not read,
  # so they would hand out tier and AMP effects (Gamma Rays' tier-8 actuator, Mortar Strike's
  # modifier) to every character. Designed values: "Class On Start passives".
  @class_start %{1 => 46_707}

  defp class_start(class) do
    case Map.get(@class_start, class) do
      nil -> []
      spell -> [spell]
    end
  end

  @doc """
  Is `spell4_id` a class "On Start" passive this server casts? Its procs are not used up
  (`Spell.Procs`): the passive lasts for good, though its Proc rows have a dataBits05 (60 on
  the Warrior's crit row) that is read as charges elsewhere.
  """
  @spec class_start_passive?(non_neg_integer()) :: boolean()
  def class_start_passive?(spell4_id), do: spell4_id in Map.values(@class_start)

  defp granted_by_amp(class, level) when is_integer(class) do
    for entry <- Store.get_class_spell_levels(class),
        entry.prerequisiteId != 0,
        entry.characterLevel <= level,
        {:ok, %{prerequisiteTypeId0: 227}} <- [Store.get_prerequisite(entry.prerequisiteId)],
        do: entry.spell4Id
  end

  defp granted_by_amp(_class, _level), do: []

  @doc "The augment spells of a list of AMPs (spell4 ids; AMPs with none are skipped)."
  @spec amp_spells([non_neg_integer()]) :: [non_neg_integer()]
  def amp_spells(amps) do
    for id <- amps, {:ok, amp} <- [Amps.get(id)], amp.spell4IdAugment > 0, do: amp.spell4IdAugment
  end

  defp stance_passives(character, spec, level) do
    class = Map.get(character, :class)
    index = effective_stance(class, spec.innate, level)

    with {:ok, row} <- Store.get_class(class),
         passive when is_integer(passive) and passive > 0 <- Map.get(row, :"spell4IdInnateAbilityPassive0#{index}", 0) do
      [passive]
    else
      _ -> []
    end
  end

  # The stance in use: the chosen one if the character can use it, else the first.
  defp effective_stance(class, index, level) do
    if index in Loadout.stances(class, level), do: index, else: 0
  end

  @doc "A player just entered: its lasting spells go on."
  @spec entered(map(), non_neg_integer()) :: map()
  def entered(state, guid) do
    with %{spec: spec, character: character} <- state.player_info[guid],
         %Entity{} = entity <- state.entities[guid] do
      spells = aura_spells(character, spec, entity.level || 1)
      if spells != [], do: send(self(), {:spec_auras, guid, [], spells})
      state
    else
      _ -> state
    end
  end

  # -- casting ----------------------------------------------------------------------------------

  @doc "The request with the tier its caster holds the ability at (the active set's)."
  @spec with_tier(map(), map()) :: map()
  def with_tier(%{spell4_base_id: base} = request, %{spec: spec}) do
    if Map.get(request, :tier, 1) == 1, do: Map.put(request, :tier, Loadout.tier(spec, base)), else: request
  end

  def with_tier(request, _info), do: request

  # -- the client's messages ----------------------------------------------------------------------

  @doc """
  A Limited Action Set message from `guid`'s client:

    * `{:changes, %ClientRequestActionSetChanges{}}`
    * `{:set_spec, index}`
    * `{:set_stance, index}`
    * `{:respec, %ClientRespecAmps{}}`
    * `{:commit_amps, %ClientCommitAmpSpec{}}`
    * `{:shortcut, %ClientNonSpellActionSetChanges{}}`
  """
  @spec request(map(), non_neg_integer(), term()) :: map()
  def request(state, guid, request) do
    with %{spec: spec} = info <- state.player_info[guid],
         %Entity{} = entity <- state.entities[guid] do
      ctx = ctx(state, guid, info, entity)
      Logger.metadata(character_id: info.character.id, zone_id: state.zone_id)
      handle(state, guid, info, spec, ctx, request)
    else
      _ -> state
    end
  end

  defp ctx(state, guid, info, entity) do
    %{
      level: entity.level || 1,
      class: Map.get(info.character, :class),
      known: info.spells.abilities,
      alive?: info.ghost == nil and (entity.health || 0) > 0,
      in_combat?: MapSet.member?(state.players_in_combat, guid),
      now: DateTime.utc_now()
    }
  end

  # ClientRequestActionSetChanges
  defp handle(state, guid, info, spec, ctx, {:changes, %ClientRequestActionSetChanges{} = packet}) do
    request = %{
      spec: packet.action_set_index,
      actions: packet.actions,
      tiers: packet.action_tiers,
      amps: packet.amps
    }

    case Loadout.apply_request(spec, ctx, request) do
      {:ok, new, changes} ->
        index = request.spec
        state = put_spec(state, guid, info, new)

        packets =
          [AbilityPackets.action_set_packet(new, index, ctx.level)] ++
            for({base, _old, tier} <- changes.tiers, do: spell_update(base, tier, index)) ++
            [AbilityPackets.ability_points_packet(new, ctx.level)] ++
            if(changes.amps_added == [], do: [], else: [AbilityPackets.amp_list_packet(new, index)])

        send_all(info, packets)
        send_charges(state, guid)

        Logger.info(
          "[Ability] #{name(info)} saved action set #{index}: #{map_size(Loadout.set(new, index).slots)} abilities, " <>
            "#{length(changes.tiers)} tier change(s), #{length(changes.amps_added)} AMP(s) added",
          character_id: info.character.id
        )

        telemetry(:changes, %{tiers: length(changes.tiers), amps: length(changes.amps_added)}, state)
        reconcile(state, guid, info, spec, new, ctx)

      {:error, reason} ->
        refuse(state, info, :changes, reason)

        send_all(info, [
          AbilityPackets.action_set_packet(spec, request.spec, ctx.level, Result.limited_action_set(reason)),
          AbilityPackets.amp_list_packet(spec, request.spec),
          AbilityPackets.ability_points_packet(spec, ctx.level)
        ])

        state
    end
  end

  # ClientSetSpec
  defp handle(state, guid, info, spec, ctx, {:set_spec, index}) do
    case Loadout.switch_spec(spec, ctx, index) do
      {:ok, new, %{from: from, to: to}} ->
        state = put_spec(state, guid, info, new)

        send_all(info, [
          %ServerSpecChanged{action_set_index: to, spec_error: Result.spec_error(:ok)},
          AbilityPackets.ability_points_packet(new, ctx.level)
        ])

        send_charges(state, guid)

        Logger.info("[Ability] #{name(info)} switched action set #{from} -> #{to}", character_id: info.character.id)
        stream(:ability_spec_switch, info, state, %{spec: to, from: from})
        reconcile(state, guid, info, spec, new, ctx)

      {:error, error, reason} ->
        refuse(state, info, :set_spec, reason)
        send_all(info, [%ServerSpecChanged{action_set_index: spec.active, spec_error: Result.spec_error(error)}])
        state
    end
  end

  # ClientSetStance
  defp handle(state, guid, info, spec, ctx, {:set_stance, index}) do
    case Loadout.set_stance(spec, ctx, index) do
      {:ok, new, %{from: from, to: to}} ->
        state = put_spec(state, guid, info, new)
        send_all(info, [%ServerStanceChanged{innate_index: to}])
        Logger.info("[Ability] #{name(info)} changed stance #{from} -> #{to}", character_id: info.character.id)
        telemetry(:stance, %{}, state)
        reconcile(state, guid, info, spec, new, ctx)

      {:error, reason} ->
        # NexusForever answers whatever was asked; the client only moves when told a valid index.
        if reason != :no_change, do: refuse(state, info, :set_stance, reason)
        send_all(info, [%ServerStanceChanged{innate_index: spec.innate}])
        state
    end
  end

  # ClientRespecAmps
  defp handle(state, guid, info, spec, ctx, {:respec, %ClientRespecAmps{} = packet}) do
    type =
      case {Map.get(@respec_types, packet.respec_type), packet.value} do
        {:full, _} -> :full
        {:section, category} -> {:section, category}
        {:single, id} -> {:single, id}
        {nil, _} -> :invalid
      end

    with true <- type != :invalid or {:error, :invalid_respec_type},
         {:ok, new, changes} <- Loadout.respec_amps(spec, ctx, packet.spec_index, type),
         {:ok, wallet_packets} <- charge(info, changes.price) do
      state = put_spec(state, guid, info, new)
      send_money(info, wallet_packets)

      send_all(info, [
        %ServerAmpRespecResult{results: [{packet.spec_index, Result.limited_action_set(:ok)}]},
        AbilityPackets.amp_list_packet(new, packet.spec_index)
      ])

      Logger.info(
        "[Ability] #{name(info)} respecced #{inspect(type)} in action set #{packet.spec_index}: " <>
          "#{length(changes.removed)} AMP(s) out for #{changes.price} credits",
        character_id: info.character.id
      )

      telemetry(:respec, %{removed: length(changes.removed), price: changes.price}, state)

      stream(:ability_committed, info, state, %{
        kind: :respec,
        spec: packet.spec_index,
        removed: length(changes.removed),
        price: changes.price
      })
      reconcile(state, guid, info, spec, new, ctx)
    else
      {:error, :insufficient} ->
        refuse(state, info, :respec, :insufficient_credits)
        send_all(info, [%ServerGenericError{error: ServerGenericError.vendor_not_enough_cash()}, AbilityPackets.amp_list_packet(spec, packet.spec_index)])
        state

      {:error, reason} ->
        refuse(state, info, :respec, reason)
        send_all(info, [AbilityPackets.amp_list_packet(spec, packet.spec_index)])
        state
    end
  end

  # ClientCommitAmpSpec
  defp handle(state, guid, info, spec, ctx, {:commit_amps, %ClientCommitAmpSpec{amps: amps}}) do
    with {:ok, new, changes} <- Loadout.commit_amps(spec, ctx, amps),
         {:ok, wallet_packets} <- charge(info, changes.price) do
      state = put_spec(state, guid, info, new)
      send_money(info, wallet_packets)
      send_all(info, [AbilityPackets.amp_list_packet(new, new.active)])
      # An ability the AMPs just granted may be one with charges.
      send_charges(state, guid)

      Logger.info(
        "[Ability] #{name(info)} committed AMPs: +#{length(changes.added)} -#{length(changes.removed)} for #{changes.price} credits",
        character_id: info.character.id
      )

      telemetry(:commit, %{added: length(changes.added), removed: length(changes.removed), price: changes.price}, state)

      stream(:ability_committed, info, state, %{
        kind: :amps,
        spec: new.active,
        added: length(changes.added),
        removed: length(changes.removed),
        price: changes.price
      })
      reconcile(state, guid, info, spec, new, ctx)
    else
      {:error, :insufficient} ->
        refuse(state, info, :commit_amps, :insufficient_credits)
        send_all(info, [%ServerGenericError{error: ServerGenericError.vendor_not_enough_cash()}, AbilityPackets.amp_list_packet(spec, spec.active)])
        state

      {:error, reason} ->
        refuse(state, info, :commit_amps, reason)
        send_all(info, [AbilityPackets.amp_list_packet(spec, spec.active)])
        state
    end
  end

  # ClientNonSpellActionSetChanges
  defp handle(state, guid, info, spec, _ctx, {:shortcut, %ClientNonSpellActionSetChanges{} = packet}) do
    case Loadout.set_shortcut(spec, packet.spec_index, packet.action_bar_index, packet.shortcut_type, packet.object_id) do
      {:ok, new, _changes} ->
        Logger.debug(
          "[Ability] #{name(info)} action bar slot #{packet.action_bar_index} of set #{packet.spec_index}: " <>
            "type #{packet.shortcut_type} object #{packet.object_id}",
          character_id: info.character.id
        )

        put_spec(state, guid, info, new)

      {:error, reason} ->
        refuse(state, info, :shortcut, reason)
        send_all(info, [AbilityPackets.action_set_packet(spec, min(packet.spec_index, 3), info_level(state, guid))])
        state
    end
  end

  defp handle(state, _guid, _info, _spec, _ctx, other) do
    Logger.warning("[Ability] unknown request #{inspect(other)}")
    state
  end

  # -- levels, grants, the portal ---------------------------------------------------------------------

  @doc """
  A player reached a new level: its tier points (the total grows from level
  10), AMP power (the client recomputes it on ServerAmpPowerUpdate) and the
  action set that opens at this level are told to the client.
  """
  @spec leveled_up(map(), non_neg_integer(), pos_integer()) :: map()
  def leveled_up(state, guid, old_level) do
    with %{spec: spec} = info <- state.player_info[guid],
         %Entity{level: level} <- state.entities[guid],
         true <- is_integer(level) and level > old_level do
      opened =
        for index <- 1..(Abilities.max_specs() - 1),
            Abilities.spec_unlocked?(index, level, spec.unlocked_specs),
            not Abilities.spec_unlocked?(index, old_level, spec.unlocked_specs),
            do: AbilityPackets.action_set_packet(spec, index, level)

      send_all(
        info,
        [AbilityPackets.ability_points_packet(spec, level), %ServerAmpPowerUpdate{bonus_power: spec.bonus_power}] ++ opened
      )

      # A level can open a stance or change nothing; the stance passive follows the level.
      reconcile(state, guid, info, spec, spec, %{level: old_level}, level)
    else
      _ -> state
    end
  end

  @doc """
  A spell effect gave the player something: `{:unlock_spec, index}` (an
  UnlockActionBar effect), `{:unlock_amp, id}` (UnlockInlaidAugment),
  `{:tier_points, n}` (GiveAbilityPointsToPlayer) or `{:amp_power, n}`
  (GiveAugmentPowerToPlayer).
  """
  @spec grant(map(), non_neg_integer(), term()) :: map()
  def grant(state, guid, grant) do
    with %{spec: spec} = info <- state.player_info[guid],
         %Entity{} = entity <- state.entities[guid] do
      level = entity.level || 1
      do_grant(state, guid, info, spec, level, grant)
    else
      _ -> state
    end
  end

  defp do_grant(state, guid, info, spec, level, {:unlock_spec, index}) do
    case Loadout.unlock_spec(spec, index) do
      {:ok, new} ->
        state = put_spec(state, guid, info, new)
        send_all(info, [AbilityPackets.action_set_packet(new, index, level)])
        Logger.info("[Ability] #{name(info)} unlocked action set #{index}", character_id: info.character.id)
        telemetry(:unlock_spec, %{}, state)
        state

      :unchanged ->
        state
    end
  end

  defp do_grant(state, guid, info, spec, _level, {:unlock_amp, id}) do
    case Loadout.unlock_amp(spec, id) do
      {:ok, new} ->
        state = put_spec(state, guid, info, new)
        send_all(info, [%ServerUnlockedAmps{amps: Enum.take(new.unlocked_amps, 54)}])
        Logger.info("[Ability] #{name(info)} unlocked AMP #{id}", character_id: info.character.id)
        telemetry(:unlock_amp, %{}, state)
        state

      :unchanged ->
        state
    end
  end

  defp do_grant(state, guid, info, spec, level, {:tier_points, points}) when points > 0 do
    new = Loadout.grant_tier_points(spec, points)
    state = put_spec(state, guid, info, new)
    send_all(info, [AbilityPackets.ability_points_packet(new, level)])
    Logger.info("[Ability] #{name(info)} gained #{points} ability tier point(s)", character_id: info.character.id)
    telemetry(:tier_points, %{points: points}, state)
    state
  end

  # The client adds the bonus to its total AMP power itself (ServerAmpPowerUpdate).
  defp do_grant(state, guid, info, spec, _level, {:amp_power, power}) when power > 0 do
    new = Loadout.grant_amp_power(spec, power)
    state = put_spec(state, guid, info, new)
    send_all(info, [%ServerAmpPowerUpdate{bonus_power: new.bonus_power}])
    Logger.info("[Ability] #{name(info)} gained #{power} AMP power", character_id: info.character.id)
    telemetry(:amp_power, %{power: power}, state)
    state
  end

  defp do_grant(state, _guid, _info, _spec, _level, other) do
    Logger.warning("[Ability] unknown grant #{inspect(other)}")
    state
  end

  @doc """
  An administrator's change (the portal), applied to the online player and
  re-sent whole: `{:reset, :amps | :tiers | :sets}`, `{:unlock_spec, index}`,
  `{:lock_spec, index}`, `{:bonus, power, tier_points}`, `{:bonus_power, n}`,
  `{:bonus_tier_points, n}`, `{:unlock_amp, id}`.
  """
  @spec admin(map(), non_neg_integer(), term()) :: map()
  def admin(state, guid, action) do
    with %{spec: spec} = info <- state.player_info[guid],
         %Entity{} = entity <- state.entities[guid] do
      level = entity.level || 1
      new = admin_change(spec, action)
      state = put_spec(state, guid, info, new)
      info = state.player_info[guid]
      send_all(info, refresh_packets(info.character, new, level))
      send_charges(state, guid)
      Logger.info("[Ability] admin change #{inspect(action)} on #{name(info)}", character_id: info.character.id)
      telemetry(:admin, %{}, state)
      reconcile(state, guid, info, spec, new, %{level: level}, level)
    else
      _ -> state
    end
  end

  @doc "The state after an administrator's change (offline characters use this directly)."
  @spec admin_change(BezgelorDb.ActionSets.state(), term()) :: BezgelorDb.ActionSets.state()
  def admin_change(spec, {:reset, what}), do: Loadout.reset(spec, what)

  def admin_change(spec, {:unlock_spec, index}) do
    case Loadout.unlock_spec(spec, index) do
      {:ok, new} -> new
      :unchanged -> spec
    end
  end

  def admin_change(spec, {:lock_spec, index}) when index in 1..3,
    do: %{spec | unlocked_specs: List.delete(spec.unlocked_specs, index), active: if(spec.active == index, do: 0, else: spec.active)}

  def admin_change(spec, {:bonus, power, points}) when is_integer(power) and power >= 0 and is_integer(points) and points >= 0,
    do: %{spec | bonus_power: power, bonus_tier_points: points}

  def admin_change(spec, {:bonus_power, n}) when is_integer(n) and n >= 0, do: %{spec | bonus_power: n}
  def admin_change(spec, {:bonus_tier_points, n}) when is_integer(n) and n >= 0, do: %{spec | bonus_tier_points: n}

  def admin_change(spec, {:unlock_amp, id}) do
    case Loadout.unlock_amp(spec, id) do
      {:ok, new} -> new
      :unchanged -> spec
    end
  end

  def admin_change(spec, _other), do: spec

  # Everything the client shows of a state, re-sent (an administrator's change).
  defp refresh_packets(character, spec, level) do
    known = AbilityPackets.abilities(character, Loadout.amps(spec))

    for(index <- 0..(Abilities.max_specs() - 1), do: AbilityPackets.action_set_packet(spec, index, level)) ++
      for(index <- 0..(Abilities.max_specs() - 1), do: AbilityPackets.amp_list_packet(spec, index)) ++
      [
        AbilityPackets.ability_book(known, spec),
        AbilityPackets.ability_points_packet(spec, level),
        %ServerAmpPowerUpdate{bonus_power: spec.bonus_power},
        %ServerUnlockedAmps{amps: Enum.take(spec.unlocked_amps, 54)},
        %ServerSpecChanged{action_set_index: spec.active, spec_error: Result.spec_error(:ok)},
        %ServerStanceChanged{innate_index: spec.innate}
      ]
  end

  # -- plumbing ---------------------------------------------------------------------------------------

  # The new state becomes the player's: the zone's spell checks follow it, it is saved.
  # When the active AMPs change (a commit, a respec, a switch of the active set), the abilities
  # they gate are taken away or added in play (sync_amp_abilities/4). A set's own AMPs decide
  # what stays on that set's bar: an ability leaves a set when that set's AMPs stop granting it
  # (drop_lost/3), as the login does (with_defaults), before the state is saved; a switch of the
  # active set changes no set's AMPs, so every set keeps its abilities and their tiers.
  defp put_spec(state, guid, info, new) do
    old_amps = Loadout.amps(info.spec)
    new_amps = Loadout.amps(new)
    amps_changed? = old_amps != new_amps
    character = character_at(state, guid, info)

    gone =
      if amps_changed?,
        do: gated_gone(character, info.spells.abilities, old_amps, new_amps),
        else: []

    new = drop_lost(character, info.spec, new)
    :ok = Persistence.save(info.character.id, new)

    info =
      info
      |> Map.put(:spec, new)
      |> Map.update!(:spells, fn spells ->
        spells
        |> Map.put(:action_set, Loadout.action_set(new))
        |> Map.put(:amps, amp_spells(new_amps))
        |> Map.put(:amp_ids, new_amps)
      end)

    info = if amps_changed?, do: sync_amp_abilities(guid, info, character, gone), else: info

    put_in(state.player_info[guid], info)
  end

  defp character_at(state, guid, info) do
    level =
      case state.entities[guid] do
        %Entity{level: level} when is_integer(level) -> level
        _ -> Map.get(info.character, :level) || 1
      end

    Map.put(info.character, :level, level)
  end

  # The abilities the old active AMPs granted that the new ones do not, among those the zone's
  # list holds.
  defp gated_gone(character, known, old_amps, new_amps) do
    gone =
      AbilityPackets.abilities(character, old_amps) --
        AbilityPackets.abilities(character, new_amps)

    Enum.filter(gone, &(&1 in known))
  end

  # The gated abilities a set's AMPs granted before and grant no more: out of that set's slots
  # and tiers. Other sets keep theirs (the ability is still theirs when they are active again).
  defp drop_lost(character, old, new) do
    sets =
      Map.new(new.sets, fn {index, set} ->
        old_amps = Loadout.set(old, index).amps

        lost =
          if old_amps == set.amps,
            do: [],
            else: AbilityPackets.amp_granted(character, old_amps) -- AbilityPackets.amp_granted(character, set.amps)

        {index,
         %{
           set
           | slots: Map.reject(set.slots, fn {_slot, base} -> base in lost end),
             tiers: Map.drop(set.tiers, lost)
         }}
      end)

    %{new | sets: sets}
  end

  # The zone's list of abilities (`info.spells.abilities`, removed slots as nil) follows the
  # active AMPs: the gated abilities that left are emptied out of it and out of the client's
  # Ability slots (ServerAbilityRemove), the ones that joined are added at the next slots
  # (ServerItemAdd, ServerSpellUpdate), and the ability book and action sets are re-sent. The
  # connection's copy of the list follows (`{:abilities_removed, ...}`, `{:abilities_added, ...}`).
  defp sync_amp_abilities(guid, info, character, gone) do
    known = info.spells.abilities
    spec = info.spec
    level = character.level

    positions = for {base, index} <- Enum.with_index(known), base in gone, do: {index, base}
    kept = AbilityPackets.drop_abilities(known, gone)
    added = AbilityPackets.abilities(character, info.spells.amp_ids) -- kept

    for {opcode, data} <-
          AbilityPackets.removal_packets(character, positions) ++
            AbilityPackets.added_packets(character, length(kept), added),
        do: Connection.send_packet(info.connection, opcode, data)

    if gone != [] or added != [] do
      book = AbilityPackets.book_packet(character, AbilityPackets.present(kept ++ added), spec)
      send_all(info, [book])
    end

    if gone != [] do
      send_all(
        info,
        for(
          index <- 0..(Abilities.max_specs() - 1),
          do: AbilityPackets.action_set_packet(spec, index, level)
        )
      )

      if is_pid(info.connection), do: send(info.connection, {:abilities_removed, gone})
      send(self(), {:spec_auras, guid, gated_spell4s(character, gone), []})
    end

    if is_pid(info.connection) and added != [],
      do: send(info.connection, {:abilities_added, added})

    if gone != [] or added != [] do
      Logger.info(
        "[Ability] #{name(info)} AMPs changed: #{length(added)} ability(ies) added #{inspect(added)}, " <>
          "#{length(gone)} removed #{inspect(gone)}",
        character_id: info.character.id
      )
    end

    put_in(info.spells.abilities, kept ++ added)
  end

  # The Spell4 ids of the gated SpellLevel rows of these abilities (their own lasting spells, if any, go).
  defp gated_spell4s(character, bases) do
    class = Map.get(character, :class)

    if is_integer(class),
      do:
        for(
          entry <- Store.get_class_spell_levels(class),
          entry.prerequisiteId != 0,
          AbilityPackets.spell4_base(entry.spell4Id) in bases,
          do: entry.spell4Id
        ),
      else: []
  end

  # Lasting spells follow the active set and the stance.
  defp reconcile(state, guid, info, old, new, ctx), do: reconcile(state, guid, info, old, new, ctx, nil)

  defp reconcile(state, guid, info, old, new, ctx, new_level) do
    level = new_level || Map.get(ctx, :level, 1)
    old_level = Map.get(ctx, :level, level)
    before = aura_spells(info.character, old, old_level)
    after_ = aura_spells(info.character, new, level)
    remove = before -- after_
    cast = after_ -- before
    if remove != [] or cast != [], do: send(self(), {:spec_auras, guid, remove, cast})
    state
  end

  defp charge(_info, 0), do: {:ok, []}

  defp charge(info, price) do
    case Wallet.charge(info.character.id, price) do
      {:ok, structs} -> {:ok, structs}
      {:error, :insufficient} -> {:error, :insufficient}
    end
  end

  defp send_money(info, structs), do: send_all(info, structs)

  defp spell_update(base, tier, spec),
    do: %ServerSpellUpdate{spell4_base_id: base, tier_index: tier, spec_index: spec, activated: true}

  defp send_all(info, packets) do
    Enum.each(packets, fn packet ->
      {opcode, data} = AbilityPackets.encode(packet)
      Connection.send_packet(info.connection, opcode, data)
    end)
  end

  # The charges of the abilities that have them at the tier now held (PlayerResources.charge_packets/1):
  # after a tier change or a switch of action set the client shows none until it is told.
  defp send_charges(state, guid) do
    with %{connection: connection} = info <- state.player_info[guid] do
      for {:to_player, opcode, data} <- PlayerResources.charge_packets(info),
          do: Connection.send_packet(connection, opcode, data)
    end

    :ok
  end

  defp refuse(state, info, what, reason) do
    Logger.warning("[Ability] #{name(info)}: #{what} refused: #{inspect(reason)}", character_id: info.character.id)
    :telemetry.execute([:bezgelor, :ability, :refused], %{count: 1}, %{what: what, reason: reason, zone_id: state.zone_id})
  end

  # A stream event (Bezgelor.Events) for the character; it fires the telemetry too.
  defp stream(name, info, state, attrs) do
    Bezgelor.Events.emit(name, Map.merge(attrs, %{character_id: info.character.id, world_id: state.zone_id}))
  end

  defp telemetry(what, measurements, state) do
    :telemetry.execute([:bezgelor, :ability, what], Map.put(measurements, :count, 1), %{zone_id: state.zone_id})
  end

  defp info_level(state, guid), do: (state.entities[guid] && state.entities[guid].level) || 1

  defp name(info), do: Map.get(info.character, :name, "?")
end
