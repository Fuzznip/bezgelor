defmodule BezgelorWorld.Spell.Procs do
  @moduledoc """
  Proc auras (Spell4Effects type 14, `BezgelorWorld.Spell.AuraEffects`): when
  their trigger happens to the unit holding them, the aura's caster casts the
  proc's spell. Pure; the zone reports the triggers and runs the casts.

  A Proc row: dataBits00 the trigger, 01 the Spell4 cast, 02 the chance (a
  float, 1.0 = always), 03 the target, 04 the internal cooldown (ms), 05 the
  charges (0 = unlimited).

  No client or NexusForever source names the triggers (the client never sees
  them; NexusForever has no proc code), so the ones the level 1-15 kits use
  are read from how the tables use them (2,637 + 851 rows):

  | Trigger | Meaning | Evidence |
  |---|---|---|
  | 0 | the holder died | Analyze Weakness' debuff resets its cooldown "if the target dies" (60738 -> 60139) |
  | 12 | the holder dealt damage | Psychic Frenzy's "Focus Add" (36163 -> +1 Psi per hit), Eradication ExoSuit's damage proc |
  | 16 | the holder took damage | "On Get Damaged Any ..." rows; Stealth On cancels stealth (38784 -> 72838); Healing Salve heals |
  | 44 | the holder left combat | "On Exit Combat: Stealth - Cooldown" (63366) |
  | 51 | the holder avoided (deflected) an attack | Nano Skin: Evasive's "Deflect Addition" (87860) |
  | 87 | one of the holder's class resources changed | Augmented Blade's and Power Link's "ON" spells cast their "Spell Remove" below 250 Kinetic Energy (79753 / 79790 -> 57357 / 79789, prerequisite 37374); Kinetic Fury's buffs last while Kinetic Energy is at least 500 and 750 (59045 -> 60819, 60823) |
  | 145 | the holder landed a critical hit or heal | the item specials that act "on critical" (Probing Strike, Pyropulse, Staggering, Vampirism; their tooltips count critical heals); the Warrior's "On Start" 46707 gives Breaching Strikes' Fluff 54378, which its cast needs. Direct hits and heals only: periodic ticks do not fire it |
  | 217 / 218 | the holder entered / left stealth | Nano Skin stances' "Stealth Buff" / "Remove Stealth Buff" |

  dataBits06 is a prerequisite the holder must meet for the proc to fire. It
  is read for trigger 87 only (`fire/6` with `met?:`), where 5 of the 31 rows
  carry one; the other triggers fire as before. A trigger 87 proc keeps its
  charges: its rows are lasting passives (AMPs, item sets, the toggles' "ON"
  spells) with dataBits05 1 or 5, which cannot be a number of uses.

  Target (dataBits03, designed): 4 is the other unit of the event (the enemy
  damaged: Psychic Frenzy's spell is "Single Target Enemy", Eradication's
  damage proc hits it); anything else is the holder (Healing Salve's heal on
  the damaged ally, Stealth's cancel on the Stalker).
  """

  alias BezgelorWorld.Spell.Auras

  @death 0
  @dealt_damage 12
  @took_damage 16
  @left_combat 44
  @avoided 51
  @dealt_crit 145
  @vital_changed 87
  @entered_stealth 217
  @left_stealth 218

  @target_other 4

  @doc "Trigger ids by name."
  def triggers,
    do: %{
      death: @death,
      dealt_damage: @dealt_damage,
      took_damage: @took_damage,
      left_combat: @left_combat,
      avoided: @avoided,
      dealt_crit: @dealt_crit,
      vital_changed: @vital_changed,
      entered_stealth: @entered_stealth,
      left_stealth: @left_stealth
    }

  @doc """
  `trigger` (an atom of `triggers/0`) happened to the unit `holder` (guid)
  holding `auras`; `other` is the event's other unit (the unit damaged or the
  attacker), or nil. Returns `{auras, events, casts}`, `casts` being
  `{caster_guid, request}` for the zone to run (`Spell.Caster.cast/4`, not
  user-initiated).

  `opts[:met?]` (`fn prerequisite_id -> boolean`) tests a proc's own
  prerequisite against the holder; without it every proc passes.
  """
  @spec fire(Auras.t(), atom(), non_neg_integer(), non_neg_integer() | nil, integer(), keyword()) ::
          {Auras.t(), [Auras.event()], [{non_neg_integer(), map()}]}
  def fire(auras, trigger, holder, other, now, opts \\ []) do
    random = Keyword.get(opts, :random, &:rand.uniform/0)
    met? = Keyword.get(opts, :met?, fn _prerequisite -> true end)
    id = Map.fetch!(triggers(), trigger)

    auras
    |> Auras.procs(id)
    |> Enum.filter(&Auras.proc_ready?(&1, now))
    |> Enum.filter(&met?.(Map.get(&1.proc, :prerequisite, 0)))
    |> Enum.reduce({auras, [], []}, fn aura, {auras, events, casts} ->
      %{proc: proc} = aura

      if proc.spell4_id > 0 and random.() <= proc.chance do
        {auras, fired_events} = fired(auras, unconsumed(aura), id, now)
        target = proc_target(aura, holder, other)

        request =
          %{spell4_id: proc.spell4_id, user_initiated: false}
          |> Map.merge(if target && target != aura.caster_guid, do: %{target_id: target}, else: %{})

        {auras, events ++ fired_events, casts ++ [{aura.caster_guid, request}]}
      else
        {auras, events, casts}
      end
    end)
  end

  # A class "On Start" passive (`Zone.SpecHooks.class_start_passive?/1`) lasts for good: its
  # procs are not used up (charges 0, unlimited), whatever their dataBits05.
  defp unconsumed(%{spell4_id: spell4_id, proc: proc} = aura) do
    if BezgelorWorld.Zone.SpecHooks.class_start_passive?(spell4_id),
      do: %{aura | proc: %{proc | charges: 0}},
      else: aura
  end

  defp unconsumed(aura), do: aura

  # A resource-changed proc starts its internal cooldown and keeps its charges (the moduledoc).
  defp fired(auras, %{effect_unique_id: id, proc: proc} = aura, @vital_changed, now) do
    {auras, events} = Auras.proc_fired(auras, %{aura | proc: %{proc | charges: 0}}, now)
    {Map.update!(auras, id, &%{&1 | proc: %{&1.proc | charges: proc.charges}}), events}
  end

  defp fired(auras, aura, _trigger, now), do: Auras.proc_fired(auras, aura, now)

  defp proc_target(%{proc: %{target: @target_other}}, _holder, other) when is_integer(other), do: other
  defp proc_target(_aura, holder, _other), do: holder
end
