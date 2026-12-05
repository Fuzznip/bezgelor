defmodule BezgelorWorld.Zone.InstanceHooks do
  @moduledoc """
  What a zone instance does as an instance of an instanced map (F4,
  `BezgelorWorld.Instances`), called from one-line hooks in
  `BezgelorWorld.Zone.Instance`. The zone knows it is one from its
  `zone_data.instance` (`kind`, `owner`, `difficulty`, `prime_level`,
  `defeated` encounters, `lockout`), given by `Instances.Manager` when it
  starts the zone.

  - **Spawns** (`load_spawns/1`): an instance spawns its own creatures: the
    instance data's `spawns` at its difficulty (veteran Creature2 rows where the
    research has them), or the world's capture when the data says
    `spawn_source: world_spawns` (Evil from the Ether) or has no instance doc;
    encounters already defeated in a saved instance are left out. Open worlds
    spawn as before.
  - **Encounters** (`killed/2`): a boss of the instance data's encounters dying
    tells the Manager (saved progress, lockouts).
  """

  alias BezgelorData.Instances, as: Data
  alias BezgelorWorld.Instances.{Manager, Rules}
  alias BezgelorWorld.Zone.Creatures

  require Logger

  @doc "The zone's instance metadata, or nil for an open-world zone."
  @spec instance(map()) :: map() | nil
  def instance(state), do: get_in(state, [:zone_data, :instance])

  @doc """
  The zone's instance metadata and its players (`%{character_id => connection}`)
  for `Zone.Instance.info/1`: the Manager adopts running instances after a restart.
  """
  @spec info(map()) :: map()
  def info(state) do
    %{
      instance: instance(state),
      occupants: Map.new(for({_guid, %{character: %{id: cid}, connection: pid}} <- state.player_info, do: {cid, pid}))
    }
  end

  # WORKAROUND (docs/design/designed-values.md, "NPE Exile Sim-Turrets sent as entity type 0"):
  # the New Player Experience instance (world 3460) sends the Exile lane's Sim-Turret (Creature2
  # 73494, the two captured spawns 196 and 197, EntityType 13 in creature_spawns.json) as entity
  # type 0, as the instance data already spawns the Dominion lane's twin (74862). As entity type 13
  # the client draws its telegraph along its own turret aim, which it never pointed at the player
  # (0x14046cdc0's aim gates); as type 0 it draws along the body, which a held cast turns to the
  # target. Keyed by world id and Creature2 id: no other world, and no other creature, changes.
  @entity_type_workarounds %{3460 => %{73_494 => 0}}

  @doc "Load the zone's creatures: the open world's, or the instance's."
  @spec load_spawns(map()) :: {non_neg_integer(), Creatures.t()}
  def load_spawns(state) do
    case instance(state) do
      nil ->
        Creatures.load_spawns(state.zone_creatures, entity_types: Map.get(@entity_type_workarounds, state.zone_id, %{}))

      instance ->
        doc = Data.for_world(state.zone_id)
        exclude = defeated_creatures(doc, instance)

        opts =
          if doc != nil and not Data.world_spawns?(doc) and Data.spawns(doc, :normal) != [] do
            [spawns: spawn_defs(doc, Rules.difficulty_name(instance[:difficulty] || 0)), exclude: exclude]
          else
            [exclude: exclude]
          end

        opts = Keyword.put(opts, :entity_types, Map.get(@entity_type_workarounds, state.zone_id, %{}))

        {count, creatures} = Creatures.load_spawns(state.zone_creatures, opts)

        Logger.info(
          "[Instance] #{state.zone_id}/#{state.instance_id} (#{instance[:kind]}) spawned #{count} creatures" <>
            if(MapSet.size(exclude) > 0, do: ", #{MapSet.size(exclude)} defeated bosses left out", else: "")
        )

        {count, creatures}
    end
  end

  # The bosses of encounters already defeated in a saved instance.
  defp defeated_creatures(doc, instance) do
    defeated = MapSet.new(instance[:defeated] || [])

    for {creature_id, encounter} <- Data.encounter_creatures(doc),
        MapSet.member?(defeated, encounter),
        into: MapSet.new(),
        do: creature_id
  end

  @doc """
  The instance data's spawns as creature spawn definitions (the shape of
  `creature_spawns.json` entries): position, facing, and the level the research
  gives the instance's creatures at that difficulty.
  """
  @spec spawn_defs(map(), :normal | :veteran) :: [map()]
  def spawn_defs(doc, difficulty) do
    level = creature_level(doc, difficulty)

    # (Phased spawns, an expedition's later rooms, come with their event's phase.)
    for s <- Data.spawns(doc, difficulty), s.phase == 0 do
      spawn_def(s, level)
    end
  end

  @doc "One instance spawn as a creature spawn definition (`Zone.Creatures.load_spawns/2`)."
  @spec spawn_def(map(), non_neg_integer() | nil) :: map()
  def spawn_def(s, level) do
    {x, y, z} = s.position

    %{
      creature_id: s.creature_id,
      position: [x, y, z],
      rotation: [s.yaw, 0.0, 0.0],
      entity_type: s.entity_type || 0,
      display_info: s.display_info || 0,
      outfit_info: s.outfit_info || 0,
      instance_spawn: s.id,
      # Instanced content doesn't come back once cleared (designed: retail
      # dungeon trash stayed dead for the run; docs/design/designed-values.md).
      respawn_time_ms: 0,
      stat_overrides:
        if(lvl = Map.get(s, :level) || level, do: [%{stat_id: 10, value: lvl}], else: []) ++
          if(stand = Map.get(s, :stand_state), do: [%{stat_id: 12, value: stand}], else: [])
    }
    # A door bound to the map's own door prop (its ActivePropId): the client keeps that prop shut
    # until a unit of the door says open (`Zone.Creatures`), so a door the instance never closes
    # is spawned open (Fragment Zero's iris doors).
    |> then(fn d ->
      case s[:active_prop_id] do
        id when is_integer(id) and id > 0 -> Map.put(d, :active_prop_id, id)
        _ -> d
      end
    end)
    |> then(&if(s[:open] == true, do: Map.put(&1, :door_open, true), else: &1))
    |> then(fn d ->
      # The research spawns carry no capture: the creature's own Creature2
      # factionId (586 for the Pell of Stormtalon's Lair: hostile), unless given.
      case s.faction1 || (s.entity_type in [nil, 0] && BezgelorWorld.CreatureProperties.faction(s.creature_id)) do
        f when is_integer(f) -> Map.merge(d, %{faction1: f, faction2: s.faction2 || f})
        _ -> d
      end
    end)
  end

  defp creature_level(doc, :veteran), do: get_in(doc, ["level", "veteran_creature_level"]) || creature_level(doc, :normal)
  defp creature_level(doc, _), do: get_in(doc, ["level", "normal_creature_level"])

  @doc """
  A creature died in the zone: if it is an encounter boss of an instance, the
  Manager saves the progress (and lockouts, for worlds with a lockout).
  """
  @spec killed(map(), map()) :: :ok
  def killed(state, %{creature_id: creature_id}) when is_integer(creature_id) do
    with %{} <- instance(state),
         encounter when is_binary(encounter) <-
           Data.encounter_creatures(Data.for_world(state.zone_id))[creature_id] do
      Logger.info("[Instance] #{state.zone_id}/#{state.instance_id}: encounter #{encounter} defeated (creature #{creature_id})")
      Manager.cast({:encounter_defeated, {state.zone_id, state.instance_id}, encounter})
    end

    :ok
  end

  def killed(_state, _creature), do: :ok
end
