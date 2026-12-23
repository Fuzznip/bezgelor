defmodule BezgelorWorld.Spell.DesignedLinks do
  @moduledoc """
  Spells an ability casts that no client table links to, restored from the
  ability's own tooltip. Carbine's server cast these from data the client
  never had; each entry names its evidence.

    * Pulse Blast (Spell4Base 26468, Engineer, level 1): its tooltip says it
      generates `$(eff=95337.data02rawint)` Volatility, an effect of
      "[Hidden] Engineer - Add 15 Volatility" (Spell4 42148: VitalModifier +15
      to Resource1, only in combat), which nothing references. Without it an
      Engineer's level 1 builder builds nothing and Electrocute (8 Volatility a
      pulse) can't be cast. Cast on the caster when the last of the blast's
      three hits executes (its damage spell, Spell4Base 22522, which only
      Pulse Blast casts): an Engineer is in combat from the blast's hit on
      (`Spell.Caster`), so the first blast at a creature builds too. Cast when
      Pulse Blast's own last phase executed, before its damage spell had hit
      anything, it built nothing until the zone had put the Engineer in combat.

    * Volatile Injection (Spell4Base 25951, Engineer, level 5): its tooltip
      says "Generate `$(eff=95324.data01rawint)` Volatility every
      `$(eff=204468.tickTimeMS)`s for `$(eff=204468.durationMS)`s"; 204468 is
      the periodic Proxy of "Volatile Injection - Volatility Gain" (Spell4
      78061: +5 Volatility, Spell4 42145, every 1 s for 10 s), which nothing
      references. Cast on the caster when Volatile Injection executes.

  Found by checking every level 1-6 ability's tooltip references against the
  spells its effects and thresholds reach (2026-10-10).

    * Ricochet (Spell4Base 25626) and Bio Shell (Spell4Base 25538), Engineer
      (player reports 1076, 1854, 1855): their tooltips (texts 361760, 360858)
      generate `$(eff=72569.data02rawint)` and `$(eff=73590.data02rawint)`
      Volatility, effects of "[Hidden] Add 20 Volatility" (Spell4 35741) and
      "Add 30 Volatility" (35967), both only in combat, which no row of either
      ability casts. Cast on the caster when the ability executes.

    * Pounce with no foe in reach (Spell4Base 26865, Stalker; player reports
      596, 599, 1143, 1428): its only Proxy row casts "Pounce - Blink to
      Target" (Spell4Base 26866, ForcedMove kind 9) on the nearest foe within
      25 m (Spell4AoeTarget 42676: constraints 404). The client also has
      "Pounce - Blink no Target" (Spell4Base 26867, Spell4 42678 and tiers 2-9
      60535-60542: ForcedMove kind 3, 25 m forward in 250 ms, then the Pounce AE
      42683), which no row casts. When the cast took no foe (none of its proxies
      fired), the same tier of Blink no Target is cast on the caster
      (`unaimed/2`). Which press retail cast it on is not in the data (archive:
      the 2014-07-31 notes count Pounce among the "forward movement spells", the
      2015-05-05 notes speak of a Pounce where "no enemies are hit"), so this is
      designed. Issue 1001 expects the leap with no enemy target.

    * Engineer bot commands (GitHub #2765): while a bot is out its summon button becomes the
      bot's ability (Spell4.spell4IdPetSwitch, `Zone.Pets`): Artillerybot's "Barrage - Base"
      (Spell4Base 34051, Spell4 51365 and tiers 56267-56274), Bruiserbot's "Blitz - Base" (21192)
      and Diminisherbot's "Strobe - Base" (47569). Their only row is a Fluff. The spell that
      commands the bot is a second Spell4Base of the same name and icon ("Player Cast - Barrage",
      20884; "Player Cast - Blitz", 34410; "Strobe - Targeting", 58362): its PetCastSpell row
      has that tier's bot cast its attack (35123: summon 42814, target finder 49502), and no
      row casts it. Cast on the caster, at the same tier, when the button's spell executes
      (`bot_command/1`). The Repair Bot's Shield Boost (35657) commands its bot itself.

  Crafted food casts the buff its tooltip promises after eating when the meal's
  channel ends (`BezgelorWorld.Spell.FoodBuffs`, links derived by
  `tools/food_buffs.py`).
  """

  alias BezgelorData.Store
  alias BezgelorWorld.Spell.FoodBuffs

  @links %{
    22522 => [42148],
    25951 => [78061]
  }

  # Ricochet and Bio Shell's Volatility, by Spell4Base.
  @volatility_links %{
    25626 => [35741],
    25538 => [35967]
  }

  @assassinate_tier_8 49_058
  @assassinate_refill 54_652

  # By one rank (Spell4), cast with the caster as its target: their rows aim at the primary target.
  #   * Triage at its eighth tier (Spell4 60002, the Medic; GitHub #2588): its tier text is "Gain an
  #     Efficiency for $(eff=204080.durationMS)s. $(spell=70662.cTooltip)", and 204080 is the one row of
  #     "Triage - T8 Efficiency" (70662: UnitPropertyModifier 135, 4 s, aimed at the primary target).
  #     60002's own rows (a heal and a 118) cast nothing; the only row that proxies 70662 belongs to
  #     "[DEP] Medic - Triage - T4" (76734), which nothing casts.
  @self_links %{
    60_002 => [70_662]
  }

  @doc "Spell4 ids to cast on the caster when a Spell4Base's cast finishes executing."
  @spec on_finish(map()) :: [non_neg_integer()]
  def on_finish(spell4) when is_map(spell4) do
    base = Map.get(spell4, :base_spell_id)
    Map.get(@links, base, []) ++ volatility(base) ++ food(spell4) ++ bot_command(spell4)
  end

  def on_finish(_spell4), do: []

  @doc """
  Spell4 ids to cast at the caster itself (as the cast's target) when a rank's cast finishes
  executing (`@self_links`).
  """
  @spec on_finish_self(map()) :: [non_neg_integer()]
  def on_finish_self(%{id: id}), do: Map.get(@self_links, id, [])
  def on_finish_self(_spell4), do: []

  # -- the Spellslinger's tier passives ------------------------------------------------------

  # Spell4Base of an ability's first press (normal and surged) => `{tier index, holder}`: the
  # holder spell goes on with a cast of that tier index or a higher one (5 is the displayed
  # Tier 4, 9 is Tier 8).
  @tier_passives %{
    # Arcane Missiles: 77184 (a hit casts 77180, +5 Spell Power), 77186 (a hit casts 77181, an Empower).
    27_736 => [{5, 77_184}, {9, 77_186}],
    27_784 => [{5, 77_184}, {9, 77_186}],
    # Rapid Fire: 77240 (a critical casts 70316, an Empower).
    21_056 => [{5, 77_240}],
    53_001 => [{5, 77_240}],
    # True Shot: 77226 (a hit casts 77172: True Power 77171, then 77173, +15 Spell Power).
    21_650 => [{5, 77_226}],
    21_677 => [{5, 77_226}]
  }

  @doc """
  Spell4 ids to cast on the caster with its own press of an ability, as the cast starts (a
  Multiphase ability, Arcane Missiles: as its first phase runs): the passives of the
  Spellslinger's Arcane Missiles, Rapid Fire and True Shot at Tier 4 and Tier 8. Each is a spell
  with a Proc row for the ability's own damage, and no client row casts it. `root` is the spell of
  the ability's first press, which carries the tier: a later tap (Rapid Fire, True Shot) is a
  spell of its own whose tier index is not the ability's.

  The holders last 1 to 8 s, as long as the ability's cast and tap window (True Shot: 8000 ms, its
  2000 ms cast and the 6000 ms window of Tier 8), so they go on with each press and not once with the
  action set. Designed (docs/design/designed-values.md).
  """
  @spec on_start(map() | nil) :: [non_neg_integer()]
  def on_start(%{base_spell_id: base} = root),
    do: tier_passives(base, Map.get(root, :tier_index) || 1)

  def on_start(_root), do: []

  @doc """
  The passives a Spell4Base gives at a tier index (`on_start/1`). A loadout change takes off the
  ones the new loadout does not give (`BezgelorWorld.Zone.SpecHooks`).
  """
  @spec tier_passives(non_neg_integer() | nil, pos_integer()) :: [non_neg_integer()]
  def tier_passives(base, tier),
    do: for({from, holder} <- Map.get(@tier_passives, base, []), tier >= from, do: holder)

  # -- False Retreat's marker ---------------------------------------------------------------

  # The second press of False Retreat, "Return" (Spell4Base 23592), and the marker the first
  # press summons (SummonPet 85571 and its tiers: Creature2 35444 "Stalker - Fluff", 5 s).
  @marker_returns [23_592]
  @markers [35_444]
  @effect_summon_pet 0x62

  @doc """
  False Retreat (player reports 672, 1715). Client data: tooltip 317268, "1st Press: Drop a
  marker at your position for 5s and leap backwards 15m. 2nd Press: Leap back to your marker,
  dealing ... physical damage and Knocking Down 5 foes within 8m"; the archive's 2015-09-29 notes,
  "The jump will no longer fail if the Stalker is too far away from the initial position". The
  Return's only Proxy row (targetFlags 4, one cast) casts "Return Proxy" (39254: ForcedMove kind
  9, to its target) and that one "Damage Proxy" (39255: Spell4AoeTargetConstraints 299, 5 foes
  within 8 m). Not in the data, so **designed**:

    * the marker stays where it was dropped, at the Stalker's feet, and attacks nothing
      (`marker?/1`, `Zone.Pets`): it was summoned as a class pet behind its owner and followed;
    * the Return's target is the caster's own marker, the unit of the creature its first press
      summoned (`marker_creature/2`): the Return has no telegraph and no AoE prerequisite, so it
      took nothing and never left;
    * the Return Proxy carries the marker's position as its point, so the Damage Proxy (no
      telegraph) takes its foes round the marker by its constraints (`Spell.AoeTargets`).

  `marker?/1` is true for Creature2 `creature_id` of a marker that stays where it was summoned.
  """
  @spec marker?(non_neg_integer()) :: boolean()
  def marker?(creature_id), do: creature_id in @markers

  @doc """
  The Creature2 of the marker an execution of `spell4` returns to: for a Return, the marker
  its root spell (`root_spell4_id`, the first press of that tier) summons; nil otherwise.
  """
  @spec marker_creature(map(), non_neg_integer()) :: non_neg_integer() | nil
  def marker_creature(%{base_spell_id: base}, root_spell4_id) when base in @marker_returns do
    root_spell4_id
    |> Store.get_spell4_effects()
    |> Enum.find_value(fn row ->
      id = Map.get(row, :dataBits00, 0)
      if Map.get(row, :effectType) == @effect_summon_pet and id in @markers, do: id
    end)
  end

  def marker_creature(_spell4, _root_spell4_id), do: nil

  # Spell4Base whose cast, when it fired none of its proxies, casts this Spell4Base's spell of
  # the same tier on the caster: Pounce -> Pounce - Blink no Target.
  @unaimed %{26_865 => 26_867}

  @doc """
  Spell4 ids to cast on the caster when an execution of `spell4` fired none of its
  `proxies` (Pounce with no foe in reach: Blink no Target of the same tier).
  """
  @spec unaimed(map(), list()) :: [non_neg_integer()]
  def unaimed(%{base_spell_id: base} = spell4, []) when is_map_key(@unaimed, base) do
    case Store.get_spell4_for_tier(@unaimed[base], Map.get(spell4, :tier_index) || 1) do
      {:ok, %{id: id}} -> [id]
      _ -> []
    end
  end

  def unaimed(_spell4, _proxies), do: []

  # An Engineer bot's ability button (Spell4Base) -> the Spell4Base that commands the bot.
  @bot_commands %{
    34_051 => 20_884,
    21_192 => 34_410,
    47_569 => 58_362
  }

  defp bot_command(%{base_spell_id: base} = spell4) when is_map_key(@bot_commands, base) do
    case Store.get_spell4_for_tier(@bot_commands[base], Map.get(spell4, :tier_index) || 1) do
      {:ok, %{id: id}} -> [id]
      _ -> []
    end
  end

  defp bot_command(_spell4), do: []

  defp volatility(base), do: Map.get(@volatility_links, base, [])

  # The displayed Tier 8 tooltip (text 506153) promises a full refill on a
  # killing blow. Rank index 9 is the root and these are its normal and surged
  # damage children, not its visual or any other spell triggered by the cast.
  # The unlinked child 54652 already grants three charges to base 23274.
  @doc "The Spell4 supplying charge effects earned when this source kills its target."
  @spec on_killing_blow(map() | nil) :: non_neg_integer() | nil
  def on_killing_blow(%{root_spell4_id: @assassinate_tier_8, spell4_id: hit})
      when hit in [49_067, 49_076, 76_937, 76_946],
      do: @assassinate_refill

  def on_killing_blow(_source), do: nil

  @doc "All designed destinations for a spell, including conditional casts."
  @spec reachable(map()) :: [non_neg_integer()]
  def reachable(%{id: @assassinate_tier_8} = spell4),
    do: [@assassinate_refill | on_finish(spell4)]

  def reachable(spell4), do: on_finish(spell4) ++ on_start(spell4)

  defp food(%{id: id}) when is_integer(id), do: List.wrap(FoodBuffs.buff(id))
  defp food(_spell4), do: []

  # -- the buffs of the proximity AMPs -------------------------------------------------------

  # A pulse's spell (the cooldown it puts on a foe) => the buff its AMP's tooltip gives the holder.
  @pulse_links %{
    # Medic, Danger Zone (58912, text 533200): "While within 8m of a foe gain an Empower ...
    # Can only be triggered by the same foe every 15s"; the Empower is 60918 (effect 147846).
    60_920 => [60_918],
    # Warrior, Fortitude (59166, text 530965): a Beacon, 60930 (effect 147880).
    80_009 => [60_930],
    # Warrior, No Escape (59121, text 532182): a Swiftness, 61013 (effect 148165).
    61_012 => [61_013],
    # Warrior, Recklessness (59122, text 532169): an Empower, 61016 (effect 148173).
    61_015 => [61_016]
  }

  @doc """
  Spell4 ids to cast on the caster when a pulse (`Spell.Caster.pulse_targets/4`) casts
  `spell4_id` at a foe. The proximity AMPs (Danger Zone, Fortitude, No Escape, Recklessness)
  each have a periodic Proxy that puts a cooldown spell on every foe near the holder that does
  not carry it yet (its target prerequisite, Prerequisite type 50 NotEqual), and a buff spell
  ("<AMP> - Buff") that their tooltips name and that no client row casts. Each cooldown put on a
  foe gives the holder the buff, so a foe gives it once per cooldown, as the tooltips say ("Can
  only be triggered by the same foe every 15s"). Designed (docs/design/designed-values.md).
  """
  @spec pulse_links(non_neg_integer()) :: [non_neg_integer()]
  def pulse_links(spell4_id), do: Map.get(@pulse_links, spell4_id, [])
end
