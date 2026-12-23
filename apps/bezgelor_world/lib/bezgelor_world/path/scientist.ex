defmodule BezgelorWorld.Path.Scientist do
  @moduledoc """
  Scientist missions, the rules (pure): scans with the scanbot (Scan 2,
  ScanChecklist 14, FieldStudy 20, SpecimenSurvey 23), datacube discovery
  (24) and experimentation (22). NexusForever has none of it.

  From the client: the scanbot profiles (PathScientistScanBotProfile: its
  creature, scanTimeMS, maxSeekDistance, cooldowns), the scan data of a mission
  (PathScientistCreatureInfo: checklistCount, the buff spell4IdBuff00 a scan
  gives), the messages (ServerPathScientistScanbotState,
  ...AddCreatureInfoToCreature). Designed (docs/design/designed-values.md,
  "Paths"):

    * **what can be scanned** for a mission: `BezgelorData.Paths.scan_targets/1`
      (derived from the creature data; see the tool's notes);
    * **how a scan happens**: with the scanbot out, the player's current
      target is scanned when it is a scan target within the profile's
      maxSeekDistance (live: target, then the path action); the scan takes the
      profile's scanTimeMS and the scanbot then cools down for
      minCooldownTimeMs. Each unit is scanned once per player;
    * **what a scan is worth**: Scan missions #{20}% (five scans), checklist
      kinds one bit per scanned unit;
    * a datacube discovery counts each distinct datacube creature of the
      zone (Creature2.datacubeId, Datacube type 0) the player activates;
    * an experiment's code is four of its patterns drawn at random (a pattern
      may repeat), new each time the window opens; the client scores the
      attempts and reports only a solved code, which completes the mission.
  """

  import Bitwise

  alias BezgelorData.Paths, as: PathData
  alias BezgelorData.Store

  @scan 2
  @scan_checklist 14
  @field_study 20
  @experimentation 22
  @specimen_survey 23
  @datacube 24

  @scan_percent 20
  @default_profile 1
  # How far from the scanned unit the scanbot hovers (designed: inside every profile's scanAOERange).
  @scan_hover 3.0

  @doc "Mission types a scan advances."
  def scan_types, do: [@scan, @scan_checklist, @field_study, @specimen_survey]

  @doc "Experimentation and datacube mission types."
  def experimentation_type, do: @experimentation
  def datacube_type, do: @datacube

  @doc "Percent one scan adds to a Scan mission."
  def scan_percent, do: @scan_percent

  @doc "A scanbot profile row (default profile #{@default_profile} when unknown)."
  def profile(id) do
    PathData.row(:scanbot_profile, id) || PathData.row(:scanbot_profile, @default_profile) ||
      %{
        id: @default_profile,
        creature2Id: 12_664,
        scanTimeMS: 3_200,
        maxSeekDistance: 30.0,
        minCooldownTimeMs: 5_000
      }
  end

  @doc "Scan duration (ms) of a profile."
  def scan_ms(profile), do: max(Map.get(profile, :scanTimeMS, 3_200), 500)

  @doc "Cooldown (ms) after a scan."
  def cooldown_ms(profile), do: max(Map.get(profile, :minCooldownTimeMs, 5_000), 0)

  @doc """
  The cast that shows a scan (#1297): Spell4 45403 "Scientist Scanbot Scan" (Spell4Base 29445,
  "EverstarGrove - Medical Scanbot Scan - Flavor Fluff"), a visual-only spell. Its visual group
  (9317) plays VisualEffect 13200 on the caster, the scanbot model's own AP_State0_State1,
  AP_State1_Idle and AP_State1_State0 sequences (ModelSequence 1109, 1120, 1112: the scanning
  pose), and VisualEffect 22367 (Decor_FadeIn.m3, a 2 s glow) on the target. The client's tables
  name no scan spell for the player's own scanbot (PathScientistScanBotProfile has no spell
  column), so this flavor spell, made for a scanbot creature, is the chosen look. Designed
  (docs/design/designed-values.md, "Scientist scanbot scan visual").
  """
  def scan_visual_spell, do: 45_403

  @doc "How near the unit the scanbot must be for the scan's beam (scanAOERange, 6 m when unset)."
  def scan_reach(profile) do
    case Map.get(profile, :scanAOERange, 6.0) do
      d when is_number(d) and d > 0 -> d / 1
      _ -> 6.0
    end
  end

  @doc """
  Where the scanbot hovers while it scans: #{@scan_hover} m from the scanned unit at `target`, on
  the side of the player at `player` (so it does not fly through the unit), at the higher of the
  unit's and the player's height: a unit whose origin lies in the ground (a crystal, a plant) would
  otherwise put the bot under the terrain (seen in the client test of #1297).
  """
  def scan_spot({tx, ty, tz}, {px, py, pz}) do
    dx = px - tx
    dz = pz - tz
    len = :math.sqrt(dx * dx + dz * dz)

    y = max(ty, py)

    if len < 0.01,
      do: {tx, y, tz},
      else: {tx + dx / len * @scan_hover, y, tz + dz / len * @scan_hover}
  end

  @doc "The yaw that faces from `from` to `to` (forward is (-sin yaw, -cos yaw), as for pets)."
  def yaw_towards({fx, _, fz}, {tx, _, tz}), do: :math.atan2(-(tx - fx), -(tz - fz))

  @doc "How far from the player the scanbot scans."
  def seek_distance(profile) do
    case Map.get(profile, :maxSeekDistance, 30.0) do
      d when d > 0 -> d / 1
      _ -> 30.0
    end
  end

  @doc """
  The step a scan of creature `creature_id` makes on mission `row`, or nil when
  the creature isn't one of its targets. Checklist kinds take the lowest
  free bit (each unit is scanned once, so each scan is a new bit).
  """
  @spec scan_step(map(), map(), non_neg_integer()) :: tuple() | nil
  def scan_step(%{pathMissionTypeEnum: type} = row, progress, creature_id) do
    if creature_id in targets(row) do
      case type do
        @scan -> {:add, @scan_percent}
        _ -> {:bit, next_bit(progress.objective_flags)}
      end
    end
  end

  @doc "Creature2 ids a scan mission counts (derived targets, plus a field study's own creature)."
  def targets(%{pathMissionTypeEnum: @field_study, objectId: object, id: id}) do
    own =
      case PathData.row(:field_study, object) do
        %{creature2Id: c, targetGroupId: g} -> [c | PathData.target_group_creatures(g)]
        _ -> []
      end

    Enum.reject(Enum.uniq(own ++ PathData.scan_targets(id)), &(&1 == 0))
  end

  def targets(%{id: id}), do: PathData.scan_targets(id)

  @doc "The PathScientistCreatureInfo id a mission's targets carry (Scan / ScanChecklist objectId), or nil."
  def creature_info(%{pathMissionTypeEnum: type, objectId: object})
      when type in [@scan, @scan_checklist],
      do: object

  def creature_info(_row), do: nil

  @doc "The buff a scan for this mission gives (PathScientistCreatureInfo.spell4IdBuff00), or nil."
  def scan_buff(row), do: info_buff(creature_info(row))

  @doc "The buff of a PathScientistCreatureInfo (spell4IdBuff00), or nil."
  def info_buff(id) do
    with id when is_integer(id) <- id,
         %{spell4IdBuff00: spell} when spell > 0 <- PathData.row(:scientist_creature_info, id) do
      spell
    else
      _ -> nil
    end
  end

  @doc """
  The unit a scan's buff spell is aimed at, cast by the scientist: the scanned unit when the spell
  is aimed at its own caster (Spell4TargetMechanics targetType 0), the scientist otherwise.

  Such a spell is the scanned unit's own. Its rows on the target (targetFlags 2) are about that
  unit: "Shield of the Hoogle Guardian" (34686, a 30 s Fluff whose visuals are a 75 m ring pulse
  and a comet at scale 40, for the totem), "Dissect Medusa" (76091, gore on the creature),
  "Soothed" (63671, a FactionSet), "Loftite Fragments" (47044, a DespawnUnit), "Accelerated
  Plague" (31063, Damage). Aimed at the scientist, they landed on the scientist. A spell aimed
  at a target (targetType 1, the Vitalium Glow heal 26247) or round an area stays the scientist's.
  """
  @spec buff_target(non_neg_integer(), non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def buff_target(spell, scientist, scanned) do
    case BezgelorData.get_spell(spell) do
      {:ok, spell4} -> if Store.spell4_target_type(spell4) == 0, do: scanned, else: scientist
      _ -> scientist
    end
  end

  @doc """
  The datacubes a DatacubeDiscovery mission (objectId = PathScientistDatacubeDiscovery)
  counts: Datacube rows of type 0 in its zone that a creature holds.
  """
  @spec zone_datacubes(non_neg_integer()) :: [non_neg_integer()]
  def zone_datacubes(discovery_id) do
    with %{worldZoneId: zone} <- PathData.row(:datacube_discovery, discovery_id) do
      held =
        for {_creature, datacube} <- PathData.datacube_creatures(),
            into: MapSet.new(),
            do: datacube

      for d <- Store.get_zone_datacubes(zone),
          Map.get(d, :datacubeTypeEnum, 0) == 0,
          MapSet.member?(held, d.id),
          do: d.id
    else
      _ -> []
    end
    |> Enum.sort()
  end

  @doc "The step activating a datacube creature makes on a discovery mission, or nil."
  @spec datacube_step(map(), non_neg_integer(), MapSet.t()) :: tuple() | nil
  def datacube_step(%{pathMissionTypeEnum: @datacube, objectId: object}, creature_id, found) do
    with datacube when is_integer(datacube) <- PathData.datacube_for_creature(creature_id),
         true <- datacube in zone_datacubes(object),
         false <- MapSet.member?(found, datacube) do
      {:add, 1}
    else
      _ -> nil
    end
  end

  def datacube_step(_row, _creature, _found), do: nil

  @code_length 4
  @scan_mission_types [@scan, @scan_checklist, @field_study, @specimen_survey]

  @doc """
  The patterns the client offers for experiment `experiment_id`: its
  PathScientistExperimentationPattern ids whose pathMissionId is a scan mission
  (the client's loader 0x1406188b0 keeps a pattern only when that mission's type
  is Scan, ScanChecklist, FieldStudy or SpecimenSurvey).
  """
  @spec experiment_patterns(non_neg_integer()) :: [non_neg_integer()]
  def experiment_patterns(experiment_id) do
    for %{id: id, pathMissionId: mission} <- PathData.experimentation_patterns(experiment_id),
        match?(
          %{pathMissionTypeEnum: t} when t in @scan_mission_types,
          PathData.mission(mission)
        ),
        do: id
  end

  @doc """
  A new code for experiment `experiment_id`: #{@code_length} pattern ids, each
  drawn from `experiment_patterns/1` (a pattern may repeat), or nil when the
  experiment has none. The client keeps it as the answer
  (ServerPathScientistExperimentationInvoke, handler 0x140618ed0) and scores
  each attempt against it itself.
  """
  @spec experiment_code(non_neg_integer(), ([non_neg_integer()] -> non_neg_integer())) ::
          [non_neg_integer()] | nil
  def experiment_code(experiment_id, pick \\ &Enum.random/1) do
    case experiment_patterns(experiment_id) do
      [] -> nil
      patterns -> for _ <- 1..@code_length, do: pick.(patterns)
    end
  end

  @doc "The 16 bytes of a code (#{@code_length} little-endian uint32 pattern ids), as both messages carry it."
  @spec code_bytes([non_neg_integer()]) :: binary()
  def code_bytes(code), do: for(id <- code, into: <<>>, do: <<id::little-32>>)

  defp next_bit(flags), do: Enum.find(0..31, 31, &(band(flags, bsl(1, &1)) == 0))
end
