defmodule BezgelorWorld.Spell.AuraEffects do
  @moduledoc """
  Lasting effects and the effects that act on auras, run by
  `BezgelorWorld.Spell.Caster` on each selected target (as
  `BezgelorWorld.Spell.SupportEffects`). NexusForever has none of these
  beyond packet models; each is designed from the client tables (see
  docs/research/2026-10-10-spell-effects.md for the evidence per type).

  **Lasting** (an aura on the target, `{:apply_aura, guid, aura}`, listed in
  ServerSpellGo with its TimeRemaining so the client shows the buff):
  durationTime ms, or until removed when durationTime is 0 and the effect's
  flags have 0x2 (8,694 UnitPropertyModifier, 3,390 Fluff and 2,637 Proc rows
  are like that: stance passives, toggles such as Spell Surge's buff).

    * CCStateSet (4), UnitPropertyModifier (11), Fluff (17), as before; CC
      is blocked by interrupt armor (`BezgelorWorld.Spell.InterruptArmor`).
      (Creature2.ccStateImmunitiesFlags isn't extracted yet: no immunities.)
    * Heal (10) and Proxy (26) with a tickTime: a HoT (Mending Probes) and a
      periodic proxy (Volatile Injection's Volatility gain, the Juggernaut
      stance): `periodic` with kind `:heal` / `:proxy`, run by
      `BezgelorWorld.Spell.Caster.periodic_tick/3`. A periodic Proxy casts
      dataBits01 each tick (dataBits00, when set, is cast once as usual).
    * Proc (14): `proc` (dataBits00 the trigger, 01 the spell cast, 02 the
      chance as a float, 04 the internal cooldown in ms, 05 the charges, 0 =
      unlimited); see `BezgelorWorld.Spell.Procs`.
    * ModifyInterruptArmor (52): `interrupt_armor` dataBits00 points.
    * SpellEffectImmunity (79): `effect_immunity` dataBits00, the SpellEffectType the
      holder is immune to (229 rows: 8 Damage in "Boss Immunity - Immune to Damage" and the
      tutorial's "Turret Immune" 85474, 4 CCStateSet in "Immune to CCStates", 3 ForcedMove
      in "Immune to Force Move", 2 SpellCounter in "Immune to Spell Counter (Interrupt)").
      `Spell.Caster` leaves an immune unit out of such rows from other casters.
    * Stealth (83): `stealth: true`.
    * AggroImmune (77): `aggro_immune: true` while it has an end (`aggro_immune_row?/1`):
      creatures don't start a fight with a player who holds it
      (`BezgelorWorld.Zone.CreatureCombat.aggro_target/3`).
    * Visual lasting effects listed for the client: DisguiseOutfit (112),
      Scale (18), FacilityModification (71), ChangePlane (133), Disguise (31) and
      FullScreenEffect (95) (client looks: the server keeps no display change).

  **Acting on auras** (`{:remove_auras, guid, selector, reason, opts}`):

    * SpellForceRemove (80): dataBits00 1 = a spell group
      (Spell4GroupList), 2 = a Spell4, 3 = a Spell4Base; dataBits01 the id
      (Spell Surge's toggle-off removes group 615, its buff).
    * SpellDispel (53): up to dataBits01 applications of Spell4Base.spellClass
      dataBits03 (36 BuffDispellable, 38 DebuffDispellable).
    * CCStateBreak (27): the CC states in the dataBits00 mask.
    * RemoveStealth (84): stealth auras.

  **Other**: ThreatModification (46, dataBits00 2 drops the caster from the
  target's threat list: `{:threat, guid, caster, :drop}`), SummonPet (98,
  `{:summon_pet, caster, effect}`).
  """

  alias BezgelorWorld.Faction
  alias BezgelorWorld.Spell.{InterruptArmor, Prerequisite, PropertyModifiers, SupportEffects, Tether}

  @effect_vital_modifier 0x01
  @effect_heal_shields 0x76
  @effect_cc_state_set 0x04
  @effect_heal 0x0A
  @effect_unit_property_modifier 0x0B
  @effect_proc 0x0E
  @effect_fluff 0x11
  @effect_scale 0x12
  @effect_proxy 0x1A
  @effect_cc_state_break 0x1B
  @effect_threat_modification 0x2E
  @effect_modify_interrupt_armor 0x34
  @effect_spell_effect_immunity 0x4F
  @effect_spell_dispel 0x35
  @effect_facility_modification 0x47
  @effect_spell_force_remove 0x50
  @effect_stealth 0x53
  @effect_aggro_immune 0x4D
  @effect_disguise 0x1F
  @effect_full_screen_effect 0x5F
  @effect_remove_stealth 0x54
  @effect_summon_pet 0x62
  @effect_disguise_outfit 0x70
  @effect_change_plane 0x85

  @flag_until_removed 0x2
  # Spell4.spellDuration 0xFFFFFFFF: no end (31165, a settler aura).
  @endless_duration 0xFFFF_FFFF

  @lasting [
    @effect_cc_state_set,
    @effect_unit_property_modifier,
    @effect_fluff,
    @effect_proc,
    @effect_modify_interrupt_armor,
    @effect_spell_effect_immunity,
    @effect_stealth,
    @effect_aggro_immune,
    @effect_scale,
    @effect_facility_modification,
    @effect_disguise_outfit,
    @effect_change_plane
  ]

  @instant [
    @effect_spell_force_remove,
    @effect_spell_dispel,
    @effect_cc_state_break,
    @effect_remove_stealth,
    @effect_threat_modification,
    @effect_summon_pet
  ]

  @doc "Effect types whose visuals are all the server sends (listed in ServerSpellGo)."
  def visual_types,
    do: [
      @effect_scale,
      @effect_facility_modification,
      @effect_disguise_outfit,
      @effect_change_plane,
      @effect_disguise,
      @effect_full_screen_effect
    ]

  @doc """
  Does this module handle `effect`? Lasting types when they last (a duration,
  or flag 0x2), periodic Heal and Proxy rows, and the instant types.
  """
  @spec handles?(map()) :: boolean()
  def handles?(effect) do
    type = Map.get(effect, :effectType, 0)

    cond do
      type in [@effect_heal, @effect_proxy, @effect_vital_modifier, @effect_heal_shields] -> periodic?(effect)
      type == @effect_cc_state_set -> true
      type in [@effect_disguise, @effect_full_screen_effect] -> true
      type in @lasting -> lasting?(effect)
      type in @instant -> true
      true -> false
    end
  end

  @doc "Does the effect last (a duration, or until removed)?"
  def lasting?(effect),
    do: (Map.get(effect, :durationTime) || 0) > 0 or Bitwise.band(Map.get(effect, :flags) || 0, @flag_until_removed) != 0

  @doc """
  Does an AggroImmune (77) row, once bounded by its spell's duration, keep creatures off its
  holder? Only with an end: 51 of the 67 rows last 1 to 60 s (and 62737 has its spell's
  10 s). The other 16 last until removed, and their removers are other spells (the
  SpellForceRemove of 31284 and 75769, a quest's own end) or a vehicle the server has no
  model of (Hycrest's "Piloting Security Bot" 49814, which the adventure's script applies
  and nothing takes off): live, they would leave a player ignored by every creature until a
  zone change. Designed (docs/design/designed-values.md, "AggroImmune").
  """
  @spec aggro_immune_row?(map()) :: boolean()
  def aggro_immune_row?(effect) do
    duration = Map.get(effect, :durationTime) || 0
    duration > 0 and duration < @endless_duration
  end

  @doc "A periodic row: a tickTime and a duration (or until removed)."
  def periodic?(effect), do: (Map.get(effect, :tickTime) || 0) > 0 and lasting?(effect)

  @doc """
  Run `effect` on target `t` (at `index` in `targets`). `acc` is `{targets,
  actions, proxies}` as in `Caster`; returns the updated accumulator.
  """
  def apply(effect, effect_id, t, index, spell4, caster_unit, acc) do
    type = Map.get(effect, :effectType, 0)
    effect = bounded(effect, spell4)

    # Nothing from other players lands on a duellist (Zone.Duels.interferes?/2).
    # The caster's persistence prerequisite is a gate on lasting effects only
    # (Power Charge's 903, in combat): an instant row that carries one still
    # runs, because nothing of it lasts to persist.
    if Prerequisite.met?(Map.get(effect, :prerequisiteIdTargetApply, 0), t.unit, caster_unit) and
         caster_persistence_holds?(effect, caster_unit) and
         not BezgelorWorld.Zone.Duels.interferes?(t.unit, caster_unit),
       do: run(type, effect, effect_id, t, index, spell4, caster_unit, acc),
       else: acc
  end

  # An until-removed effect (flag 0x2, no durationTime) of a spell with a
  # duration of its own (Spell4.spellDuration: the Aura cast method's fields,
  # Nullifier's 6 s field) lasts that long; only spells without one (stance
  # passives, toggles) last until removed.
  defp bounded(effect, spell4) do
    spell_duration = Map.get(spell4, :duration) || 0

    if (Map.get(effect, :durationTime) || 0) == 0 and spell_duration > 0 and
         Bitwise.band(Map.get(effect, :flags) || 0, @flag_until_removed) != 0,
       do: Map.put(effect, :durationTime, spell_duration),
       else: effect
  end

  # -- lasting --------------------------------------------------------------------

  defp run(@effect_cc_state_set, effect, effect_id, t, index, spell4, caster, acc) do
    cc = Map.get(effect, :dataBits00, 0)

    cond do
      # A creature's crowd control on itself (its Moment of Opportunity,
      # Vulnerability, Zone.CombatHooks) lands; otherwise CC needs a hostile target.
      not hostile?(t.unit, caster) and not self_cc?(t.unit, caster) ->
        acc

      InterruptArmor.interrupt?(cc) and InterruptArmor.blocks?(t.unit) ->
        # Blocked: a point of interrupt armor goes instead (the target's
        # SpellGo entry is left out, so the client shows no CC).
        {targets, actions, proxies} = acc
        {targets, actions ++ [{:interrupt_armor_hit, t.unit.guid, caster.guid, spell4.id, cc}], proxies}

      lasting?(effect) ->
        # A Tether holds the unit to its anchor (Spell.Tether).
        extra =
          if cc == Tether.cc_state(),
            do: %{cc_state: cc, tether: Tether.for_effect(effect, caster)},
            else: %{cc_state: cc}

        aura = aura(effect, effect_id, spell4, caster, extra)
        acc |> listed(t, index, effect, effect_id) |> add_action({:apply_aura, t.unit.guid, aura})

      # An instant CC (no duration: Interrupt 22, the Pull 18 of a grab): it
      # interrupts the target's cast when it is an interrupting state.
      InterruptArmor.interrupt?(cc) ->
        acc |> listed(t, index, effect, effect_id) |> add_action({:interrupt_cast, t.unit.guid})

      true ->
        listed(acc, t, index, effect, effect_id)
    end
  end

  defp run(@effect_unit_property_modifier, effect, effect_id, t, index, spell4, caster, acc),
    do: lasting(effect, effect_id, t, index, spell4, caster, acc, %{modifier: PropertyModifiers.from_effect(effect)})

  # A VitalModifier with a tickTime (the Medic's Energize: +1 Actuator every
  # 2 s for 8 s): each tick changes the holder's vital. Not listed (instant
  # VitalModifiers aren't either).
  defp run(@effect_vital_modifier, effect, effect_id, t, _index, spell4, caster, acc) do
    {targets, actions, proxies} = acc
    aura = aura(effect, effect_id, spell4, caster, %{periodic: periodic(:vital, effect, spell4, caster)})
    {targets, actions ++ [{:apply_aura, t.unit.guid, aura}], proxies}
  end

  # HealShields with a tickTime (the Juggernaut stance's shield regeneration).
  defp run(@effect_heal_shields, effect, effect_id, t, index, spell4, caster, acc) do
    if SupportEffects.healable?(t.unit, caster),
      do:
        lasting(effect, effect_id, t, index, spell4, caster, acc, %{
          periodic: periodic(:heal_shield, effect, spell4, caster)
        }),
      else: acc
  end

  defp run(@effect_heal, effect, effect_id, t, index, spell4, caster, acc) do
    if SupportEffects.healable?(t.unit, caster),
      do: lasting(effect, effect_id, t, index, spell4, caster, acc, %{periodic: periodic(:heal, effect, spell4, caster)}),
      else: acc
  end

  defp run(@effect_proxy, effect, effect_id, t, _index, spell4, caster, acc) do
    spell = Map.get(effect, :dataBits01, 0)
    {targets, actions, proxies} = acc

    # dataBits00, when set, is cast once now as any proxy.
    proxies =
      case Map.get(effect, :dataBits00, 0) do
        0 ->
          proxies

        now_spell ->
          target = if t.unit.guid == caster.guid, do: %{}, else: %{target_id: t.unit.guid}
          proxies ++ [Map.merge(%{spell4_id: now_spell, proxy_effect_id: effect_id}, target)]
      end

    if spell > 0 do
      periodic = periodic(:proxy, effect, spell4, caster) |> Map.put(:spell4_id, spell)
      # Not listed in ServerSpellGo (proxies aren't, NexusForever SendSpellGo).
      aura = aura(effect, effect_id, spell4, caster, %{periodic: periodic})
      {targets, actions ++ [{:apply_aura, t.unit.guid, aura}], proxies}
    else
      {targets, actions, proxies}
    end
  end

  defp run(@effect_proc, effect, effect_id, t, index, spell4, caster, acc) do
    proc = %{
      trigger: Map.get(effect, :dataBits00, 0),
      spell4_id: Map.get(effect, :dataBits01, 0),
      chance: float(Map.get(effect, :dataBits02, 0), 1.0),
      target: Map.get(effect, :dataBits03, 0),
      cooldown_ms: Map.get(effect, :dataBits04, 0),
      charges: Map.get(effect, :dataBits05, 0),
      prerequisite: Map.get(effect, :dataBits06, 0),
      ready_at: nil
    }

    lasting(effect, effect_id, t, index, spell4, caster, acc, %{proc: proc})
  end

  defp run(@effect_modify_interrupt_armor, effect, effect_id, t, index, spell4, caster, acc),
    do:
      lasting(effect, effect_id, t, index, spell4, caster, acc, %{
        interrupt_armor: max(Map.get(effect, :dataBits00, 0), 0)
      })

  defp run(@effect_spell_effect_immunity, effect, effect_id, t, index, spell4, caster, acc),
    do: lasting(effect, effect_id, t, index, spell4, caster, acc, %{effect_immunity: Map.get(effect, :dataBits00, 0)})

  # AggroImmune (77): while it lasts, creatures do not start a fight with its holder (the
  # holoring speed boosts and course teleports, cinematic and quest "No Aggro" auras). Only a
  # row with an end counts (`aggro_immune_row?/1`); an endless one is still listed for the client.
  defp run(@effect_aggro_immune, effect, effect_id, t, index, spell4, caster, acc),
    do: lasting(effect, effect_id, t, index, spell4, caster, acc, %{aggro_immune: aggro_immune_row?(effect)})

  defp run(@effect_stealth, effect, effect_id, t, index, spell4, caster, acc),
    do: lasting(effect, effect_id, t, index, spell4, caster, acc, %{stealth: true})

  defp run(type, effect, effect_id, t, index, spell4, caster, acc)
       when type in [@effect_fluff, @effect_scale, @effect_facility_modification, @effect_disguise_outfit,
                     @effect_change_plane],
       do: lasting(effect, effect_id, t, index, spell4, caster, acc, %{})

  # Disguise (31) and FullScreenEffect (95): NexusForever's Disguise sets the target's display
  # to Creature2 dataBits02's, FullScreenEffect is an empty handler (the client draws the
  # screen effect for durationTime; dataBits00 is its FullScreenEffect row). Both are
  # client-side looks: listed in ServerSpellGo so the client plays them, and an aura while
  # the row lasts (the 544 Disguise and 136 FullScreenEffect rows nearly all have a duration or
  # flag 0x2). The server does not change the unit's display.
  defp run(type, effect, effect_id, t, index, spell4, caster, acc)
       when type in [@effect_disguise, @effect_full_screen_effect] do
    if lasting?(effect),
      do: lasting(effect, effect_id, t, index, spell4, caster, acc, %{}),
      else: listed(acc, t, index, effect, effect_id)
  end

  # -- acting on auras --------------------------------------------------------------

  @force_remove_selectors %{1 => :spell_group, 2 => :spell4, 3 => :spell4_base}

  # dataBits04 is how many stacks go (dataBits03 the same number in 2,255 of the 2,294 rows):
  # 1 for "Remove Stack" rows (Augmented Blade's 82839 takes one Kinetic Rage 79757, cap 100,
  # every 0.5 s; "Bail Out! - Remove one stack of tag"), the stack cap or more for the rows
  # that clear a counter (Atomic Spear 5 of 5, Power Link 50 of 50). An aura that does not
  # stack holds one, so any count removes it. docs/design/designed-values.md.
  defp run(@effect_spell_force_remove, effect, effect_id, t, index, _spell4, _caster, acc) do
    case Map.fetch(@force_remove_selectors, Map.get(effect, :dataBits00, 0)) do
      {:ok, kind} ->
        opts =
          case Map.get(effect, :dataBits04, 0) do
            n when is_integer(n) and n > 0 -> [stacks: n]
            _ -> []
          end

        acc
        |> listed(t, index, effect, effect_id)
        |> add_action({:remove_auras, t.unit.guid, {kind, Map.get(effect, :dataBits01, 0)}, :removed, opts})

      :error ->
        acc
    end
  end

  defp run(@effect_spell_dispel, effect, effect_id, t, index, _spell4, _caster, acc) do
    class = Map.get(effect, :dataBits03, 0)
    limit = max(Map.get(effect, :dataBits01, 1), 1)

    acc
    |> listed(t, index, effect, effect_id)
    |> add_action({:remove_auras, t.unit.guid, {:spell_class, class}, :dispelled, [limit: limit]})
  end

  defp run(@effect_cc_state_break, effect, effect_id, t, index, _spell4, _caster, acc) do
    acc
    |> listed(t, index, effect, effect_id)
    |> add_action({:remove_auras, t.unit.guid, {:cc_mask, Map.get(effect, :dataBits00, 0)}, :removed, []})
  end

  defp run(@effect_remove_stealth, effect, effect_id, t, index, _spell4, _caster, acc) do
    acc
    |> listed(t, index, effect, effect_id)
    |> add_action({:remove_auras, t.unit.guid, :stealth, :removed, []})
  end

  # dataBits00 2: drop all threat on the target toward the caster (Stalker
  # "Drop Threat for Tactical Retreat"). Other modes aren't in the starting kits.
  defp run(@effect_threat_modification, effect, effect_id, t, index, _spell4, caster, acc) do
    if Map.get(t.unit, :type) == :creature and Map.get(effect, :dataBits00, 0) == 2 do
      acc |> listed(t, index, effect, effect_id) |> add_action({:threat, t.unit.guid, caster.guid, :drop})
    else
      acc
    end
  end

  # SummonPet on the caster: dataBits00 the pet's Creature2, the rest of the
  # row is kept for the zone (`BezgelorWorld.Zone.Pets`).
  defp run(@effect_summon_pet, effect, effect_id, t, index, spell4, caster, acc) do
    if t.unit.guid == caster.guid and Map.get(effect, :dataBits00, 0) > 0 do
      acc
      |> listed(t, index, effect, effect_id)
      |> add_action({:summon_pet, caster.guid, %{effect: effect, spell4_id: spell4.id}})
    else
      acc
    end
  end

  defp run(_type, _effect, _effect_id, _t, _index, _spell4, _caster, acc), do: acc

  # -- helpers ------------------------------------------------------------------

  defp lasting(effect, effect_id, t, index, spell4, caster, acc, extra) do
    aura = aura(effect, effect_id, spell4, caster, extra)
    acc |> listed(t, index, effect, effect_id) |> add_action({:apply_aura, t.unit.guid, aura})
  end

  @doc """
  The aura for `effect` landing from `caster` (the cast id is filled in by
  `Caster.execute/5`).
  """
  def aura(effect, effect_id, spell4, caster, extra) do
    Map.merge(
      %{
        effect_unique_id: effect_id,
        effect_id: effect.id,
        spell4_id: spell4.id,
        type: Map.get(effect, :effectType, 0),
        cc_state: nil,
        caster_guid: caster.guid,
        duration: Map.get(effect, :durationTime) || 0,
        persistence: persistence(effect, spell4)
      },
      extra
    )
  end

  # A lasting effect whose caster-persistence prerequisite the caster doesn't
  # meet doesn't land (Power Charge's 903: a Medic's builder builds only "if
  # used while in combat"). The caster is its own other unit, as in
  # `Zone.PlayerAuras.check_persistence/3`.
  defp caster_persistence_holds?(effect, caster_unit) do
    if lasting?(effect),
      do:
        Prerequisite.met?(
          Map.get(effect, :prerequisiteIdCasterPersistence, 0),
          caster_unit,
          caster_unit
        ),
      else: true
  end

  # The prerequisites a lasting effect must keep meeting, checked by the zone
  # every tick (`Zone.PlayerAuras.check_persistence/3`): Spell4Effects
  # prerequisiteIdTargetPersistence and prerequisiteIdCasterPersistence, and
  # the Spell4 slot's own target and caster persistence rows. An aura on the
  # caster itself tests both against that unit, so Power Charge's combat gate
  # (903, prerequisite type 28) removes its stacks when the player leaves
  # combat, as Spell Surge's buff goes below 25 Spell Power (36425).
  defp persistence(effect, spell4) do
    row = BezgelorData.Store.get_spell4_aura(spell4.id)

    [
      Map.get(effect, :prerequisiteIdTargetPersistence, 0),
      Map.get(effect, :prerequisiteIdCasterPersistence, 0),
      Map.get(row, :prerequisiteIdTargetPersistence, 0),
      Map.get(row, :prerequisiteIdCasterPersistence, 0)
    ]
    |> Enum.filter(&(is_integer(&1) and &1 > 0))
    |> Enum.uniq()
  end

  defp periodic(kind, effect, spell4, caster),
    do: %{kind: kind, effect: effect, spell4: spell4, caster: attacker(caster), tick_ms: effect.tickTime}

  defp attacker(unit) do
    Map.merge(%{level: 1, health: 0, max_health: 0, shield: 0, max_shield: 0, properties: %{}}, unit)
  end

  # The target's ServerSpellGo entry: TimeRemaining is the duration, or -1
  # for an aura that lasts until removed.
  defp listed({targets, actions, proxies}, t, index, effect, effect_id) do
    t = Enum.at(targets, index, t)
    duration = Map.get(effect, :durationTime) || 0
    info = %{entry: effect, effect_unique_id: effect_id, time_remaining: if(duration > 0, do: duration, else: -1)}
    {List.replace_at(targets, index, %{t | effects: t.effects ++ [info]}), actions, proxies}
  end

  defp add_action({targets, actions, proxies}, action), do: {targets, actions ++ [action], proxies}

  defp self_cc?(target, caster), do: target.guid == caster.guid and Map.get(caster, :type) == :creature

  # As Caster's damage check (NexusForever target.CanAttack(caster)).
  defp hostile?(target, caster) do
    BezgelorWorld.Spell.Unit.attackable?(target) and Map.get(target, :alive?, true) and
      (Map.get(target, :health, 1) || 0) > 0 and target.guid != caster.guid and
      (BezgelorWorld.Zone.Duels.hostile?(target, caster) or
         BezgelorWorld.Pvp.Combat.hostile?(target, caster) or
         (not (Map.get(target, :type) == :player and Map.get(caster, :type) == :player) and
            Faction.units_hostile?(caster, target)))
  end

  defp float(bits, default) when is_integer(bits) and bits > 0 do
    case <<bits::unsigned-32>> do
      <<f::float-32>> -> f
      _ -> default
    end
  end

  defp float(_bits, default), do: default
end
