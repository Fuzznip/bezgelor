defmodule BezgelorWorld.Zone.SceneProps do
  @moduledoc """
  Scene props: creatures a quest scene shows as part of the scenery - the
  Stormwing Striker projected by Skywatch's Holographic Data Transmitter, the
  dead and the prisoners of a scene - that are units in the data but not
  combatants.

  What marks them (client tables; derived):

    * Creature2 `prerequisiteIdVisibility`: shown only for a quest state, a
      scene (`Zone.CreatureCombat.scene_creature?/1`);
    * Creature2 `uiFlags` with all of 0xAF, the display flags of the object
      archetype (6,934 of the 7,599 creatures with 0xAF are archetype 29
      "object"; 0x20 is "no nameplate", `Unit:ShouldShowNamePlate`); the
      Holographic Data Transmitter has 0xAF, a fighting Stormwing Striker
      (Creature2 23953) has 0;
    * an archetype other than 29 (objects are props already);
    * nothing to use: no activate spell or activate text, no activation flags,
      no interaction context, no quest given or received, no trainer, station,
      taxi, archive unlock, path mission link (`pathMissionIdSoldier`,
      datacube, experiment), and not a path mission unit at all
      (`BezgelorData.Paths.path_unit?/1`: beacons, holdout units, scan
      targets, resource nodes). A unit the player uses or scans is left as it
      is (2026-10-14: the first rule also caught prisoners and corpses that
      quests activate, and a scan target).

  9 creatures with 24 captured spawns match: the Striker, Deceased Deadstars,
  Cartel outlaws, Megadroids, a Dak-Buun Relic, a Mysterious Apparition.

  What the server does with one (designed; docs/design/designed-values.md,
  Combat: creatures): it is not attackable (`BezgelorWorld.Spell.Unit.attackable?/1`
  is false, so it never aggroes, fights back or takes damage) and it is sent at
  its captured height (`spawn_def.keep_height`: ServerEntityCreate's explicit
  state, without the Walk state bit 0x100 that makes the client lower a unit
  onto the terrain - the Striker was captured 1.6 m above the transmitter's
  base, on the projector, and was drawn sunk into the device). Its faction is
  the captured one: retail sent it (NexusForever capture: Faction1/2 278).
  """

  alias BezgelorData.Store

  @object_archetype 29
  @object_ui_flags 0xAF

  @interaction_fields [
                        :spell4IdActivate00,
                        :spell4IdActivate01,
                        :spell4IdActivate02,
                        :spell4IdActivate03,
                        :localizedTextIdActivateSpellText,
                        :activationFlags,
                        :genericStringGroupsIdInteractContext,
                        :pathMissionIdSoldier,
                        :datacubeId,
                        :pathScientistExperimentationId,
                        :tradeSkillIdStation,
                        :trainerClassIdMask,
                        :taxiNodeId,
                        :archiveArticleIdInteractUnlock
                      ] ++
                        for(
                          i <- 0..24,
                          do: String.to_atom("questIdGiven" <> String.pad_leading("#{i}", 2, "0"))
                        ) ++
                        for(
                          i <- 0..24,
                          do:
                            String.to_atom("questIdReceive" <> String.pad_leading("#{i}", 2, "0"))
                        )

  @doc "Is Creature2 `creature_id` a scene prop (see the moduledoc)?"
  @spec scene_prop?(non_neg_integer() | nil) :: boolean()
  def scene_prop?(creature_id) when is_integer(creature_id) do
    case Store.get_creature_full(creature_id) do
      {:ok, row} -> row_scene_prop?(row) and not BezgelorData.Paths.path_unit?(creature_id)
      _ -> false
    end
  rescue
    ArgumentError -> false
  end

  def scene_prop?(_creature_id), do: false

  @doc "The rule on a Creature2 row (atom keys, as the data store holds it), without the path unit check."
  @spec row_scene_prop?(map()) :: boolean()
  def row_scene_prop?(row) do
    visibility = Map.get(row, :prerequisiteIdVisibility, 0) || 0
    ui_flags = Map.get(row, :uiFlags, 0) || 0
    archetype = Map.get(row, :creature2ArcheTypeId, 0) || 0

    visibility != 0 and Bitwise.band(ui_flags, @object_ui_flags) == @object_ui_flags and
      archetype != @object_archetype and not interactive?(row)
  end

  @doc "Does the Creature2 row give the unit something to use (see the moduledoc)?"
  @spec interactive?(map()) :: boolean()
  def interactive?(row),
    do: Enum.any?(@interaction_fields, &((Map.get(row, &1) || 0) not in [0, 0.0]))

  # The units of an Explorer path event (designed, 2026-12-02): the Northern Wilds and Whitevale
  # avalanches ("Avalanche - Northern Wilds - Explorer Event", 12 spawns; "... - Whitevale -
  # Tract 4 - Explorer Event", 8) are shown only while their event runs, and this server runs
  # no Explorer events: spawned, they sat as never-ending avalanches whose sound drowned the
  # Landing Site's music and ambience (player report). No server code uses them.
  @unrun_event ~r/\bexplorer event\b/i

  @doc "Is Creature2 `creature_id` a unit of an event the server doesn't run (not spawned)?"
  @spec unrun_event?(non_neg_integer() | nil) :: boolean()
  def unrun_event?(creature_id) when is_integer(creature_id) do
    case Store.get_creature_full(creature_id) do
      {:ok, row} -> Regex.match?(@unrun_event, Map.get(row, :description) || "")
      _ -> false
    end
  rescue
    ArgumentError -> false
  end

  def unrun_event?(_creature_id), do: false

  # Corpses (designed, 2026-12-02): a "Fallen Soldier - Northern Wilds - Flavor NPC" lying dead
  # aggroed and attacked a player. The client tables carry no "drawn dead" field the server can
  # read (not the flags, the display or the visual type); the designers' own Creature2
  # descriptions mark them: a corpse word in the name part ("[CORPSE] Rusthorn Runner", "Dead
  # Falkrin", "Fallen Trooper Corpse") and a flavor, corpse, prop or quest object label ("Flavor
  # NPC", "Flavor Corpse", "spawns ... as prop", "Quest Object"). 130 spawned creatures match
  # (1,011 spawns), 72 of them not objects (736 spawns): they could aggro.
  #
  # A plain corpse word (corpse, dead, deceased, remains, carcass, cadaver, body, slain) in that
  # name part or in the name players see is enough (2026-12-02): "Dead Crash Survivor - Northern
  # Wilds - Human" (the Landing Site's Dead Crash Victims) has no label and fought back when hit,
  # and "Murgh Smasher Corpse" and "Slain Herdsman" say so only in their shown names. 69 more
  # spawned creatures (409 spawns), every one a corpse or an object. "Fallen" still needs the
  # label: it names live units too ("Fallen Sigil of Pain - Invisible Unit").
  @corpse_word ~r/\b(corpses?|dead|bod(y|ies)|slain|deceased|remains|carcass|cadavers?)\b/i
  @fallen ~r/\bfallen\b/i
  @corpse_label ~r/flavor|corpse|\bprop\b|quest object/i

  @doc "Does the Creature2 row describe a corpse (see the comment above)?"
  @spec row_corpse?(map()) :: boolean()
  def row_corpse?(row) do
    description = Map.get(row, :description) || ""
    head = description |> String.split(" - ", parts: 2) |> hd()
    shown = BezgelorData.Names.text(Map.get(row, :localizedTextIdName)) || ""

    Regex.match?(@corpse_word, head) or Regex.match?(@corpse_word, shown) or
      (Regex.match?(@fallen, head) and Regex.match?(@corpse_label, description))
  end

  # The designed passive list (docs/design/designed-values.md, Combat: creatures): units that
  # are drawn as something that does not fight, found by reading the captured spawns whose
  # appearance resolves to an attacking model (and the reports about them). They never aggro,
  # chase or swing, scripted spawns excepted (`Zone.CreatureCombat.combatant?/1`); they can
  # still be hit, used and killed. The client tables mark none of this.
  @passive MapSet.new(
             # Lying dead or fallen. Everstar Grove: the Firestorm Scouts of Bloodbloom Vale
             # (flavor and bee-stung), a dawngrazer, the alchemists a quest searches.
             [29_903, 46_163, 30_172, 28_959, 50_876] ++
               # Corpses and "dead" flavor units elsewhere.
               [17_250, 19_654, 19_721, 19_760, 23_498, 25_805, 26_656, 26_657, 26_658, 26_910] ++
               [27_059, 27_061, 33_600, 33_601, 33_603, 33_604, 39_905, 46_898, 46_899, 47_085] ++
               [48_406, 50_513, 50_564, 50_951, 52_229, 52_230, 64_827] ++
               [59_948, 59_949, 59_951, 59_952, 59_980, 59_981, 59_982, 59_983, 59_984] ++
               # Eggs.
               [17_696, 18_750, 28_317, 31_434, 47_656, 48_614] ++
               # Target dummies and holographic targets.
               [21_995, 30_006, 34_600, 40_528, 65_803, 65_805, 65_806, 75_108] ++
               # Holograms and projections.
               [28_198, 29_017, 29_056, 29_057, 29_822, 34_039, 34_040, 34_041, 34_042, 34_043] ++
               [34_044, 47_672, 52_363, 52_369, 52_370, 56_967] ++
               # Things: parked bikes and a speeder, a war drum, a bloom and a gland to destroy,
               # an ore deposit, inactive power map visuals, a spark effect, a lava field, a caged captive.
               [30_872, 32_881, 37_926, 48_894, 49_984, 51_190, 52_037, 52_988] ++
               [60_004, 60_005, 60_026, 60_027, 60_207, 60_217]
           )

  @doc "Is Creature2 `creature_id` on the designed passive list?"
  @spec passive?(non_neg_integer() | nil) :: boolean()
  def passive?(creature_id), do: MapSet.member?(@passive, creature_id)

  @doc "The designed passive list."
  @spec passive_ids() :: [non_neg_integer()]
  def passive_ids, do: MapSet.to_list(@passive)

  @doc """
  A spawn definition marked by its creature: a scene prop (`scene_prop`, `keep_height`: never
  attackable, never aggroes), a corpse with nothing to use likewise but lowered onto the ground
  as before (`scene_prop` only), and a corpse a quest uses (`corpse`: it never starts a fight,
  `Zone.CreatureCombat.aggro_target/3`, and stays usable).
  """
  @spec mark(map(), non_neg_integer() | nil) :: map()
  def mark(spawn_def, creature_id) do
    case classify(creature_id) do
      :scene_prop -> spawn_def |> Map.put(:scene_prop, true) |> Map.put(:keep_height, true)
      # Not `keep_height` (2026-12-03): a corpse's captured height is not where the client drew
      # it. Sent at that height, a Dead Crash Victim floated about 1 m above the ground (tester
      # report); the Walk state lowers it onto the ground, as it did when it was a creature.
      :corpse_prop -> Map.put(spawn_def, :scene_prop, true)
      :corpse -> Map.put(spawn_def, :corpse, true)
      nil -> spawn_def
    end
  end

  defp classify(creature_id) when is_integer(creature_id) do
    with {:ok, row} <- Store.get_creature_full(creature_id) do
      path_unit? = BezgelorData.Paths.path_unit?(creature_id)

      # A corpse some quest asks players to kill stays a creature (BezgelorWorld.Faction.kill_target?/1).
      corpse? = row_corpse?(row) and not BezgelorWorld.Faction.kill_target?(creature_id)

      cond do
        row_scene_prop?(row) and not path_unit? -> :scene_prop
        corpse? and (interactive?(row) or path_unit?) -> :corpse
        corpse? -> :corpse_prop
        true -> nil
      end
    else
      _ -> nil
    end
  rescue
    ArgumentError -> nil
  end

  defp classify(_creature_id), do: nil
end
