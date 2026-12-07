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
    * experimentation completes on the first attempt at the experiment unit
      (the pattern rules aren't known).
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
  The datacubes a DatacubeDiscovery mission (objectId = PathScientistDatacubeDiscovery)
  counts: Datacube rows of type 0 in its zone that a creature holds.
  """
  @spec zone_datacubes(non_neg_integer()) :: [non_neg_integer()]
  def zone_datacubes(discovery_id) do
    with %{worldZoneId: zone} <- PathData.row(:datacube_discovery, discovery_id) do
      held = datacube_holders() |> Map.keys() |> MapSet.new()

      for d <- Store.list(:datacubes),
          d.worldZoneId == zone,
          Map.get(d, :datacubeTypeEnum, 0) == 0,
          MapSet.member?(held, d.id),
          do: d.id
    else
      _ -> []
    end
    |> Enum.sort()
  end

  # Datacube id -> creature ids holding it (Creature2.datacubeId).
  defp datacube_holders do
    for {creature, datacube} <- PathData.datacube_creatures(), reduce: %{} do
      acc -> Map.update(acc, datacube, [creature], &[creature | &1])
    end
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

  defp next_bit(flags), do: Enum.find(0..31, 31, &(band(flags, bsl(1, &1)) == 0))
end
