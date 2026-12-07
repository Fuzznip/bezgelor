defmodule BezgelorWorld.Zone.Harvest do
  @moduledoc """
  Gathering inside a zone instance: HarvestUnit (entity type 5) nodes are
  spawned with the zone's object spawns (`Zone.Creatures`, from NexusForever's
  world database).

  A **gathering node** is such a unit with a Mining, Survivalist, Relic Hunter
  or Farmer row (Creature2.tradeskillHarvestingInfoId, `gathering_node/1`).
  Breaking one by any damage (abilities, the weapon, a gathering tool's spell)
  gathers it (`destroyed/3`): its materials and tradeskill XP, never monster
  loot or kill experience. No tool is needed (client tips: "Unless you have a
  Laser Pickaxe, you're best off attackin' the nodes for ore").

  Only a player who may gather the node can damage it (`refusal/2` for a spell's
  hit, `gate/3` for the zone's damage): the node's TradeskillHarvestingInfo
  prerequisite [client `Unit:CanBeHarvestedBy`], e.g. 8038 "Mining tier 1",
  35190 "Mining tier 2 and level 15 or more" (PrerequisiteType 19
  TradeSkillProfession and 1 Level, `BezgelorWorld.Spell.Prerequisite`); farming
  plants have none. Anyone else's hit does nothing and a player is told why
  (`refused/4`). A pet or a creature never damages a node.

  Units of the same type without a gathering tradeskill (the Fallen Trees of "A
  Fiery Escape") are quest objects: they are damaged and die as creatures do.

  A player who presses one (ClientActivateUnit, ClientActivateUnitCast or
  ClientEntityInteract; `used/4`) also gathers it, within reach
  (`BezgelorWorld.Interaction.range/0`) and under the same rules.

  Either way the node disappears for everyone (ServerEntityDestroy) and comes
  back after a designed 3 to 5 minutes, its yield (`BezgelorWorld.Harvest.Yields`)
  drops as loot pinatas for the gatherer (`Zone.Loot.harvested/4`, the F5
  framework; materials go to the supply satchel on pickup), and the gatherer's
  tradeskill gets its tier's XP (`BezgelorWorld.Tradeskills.award_xp/4`).

  Nodes of a residence's harvest plugs (`Zone.HousingPlugs`) follow the same
  rules, with two additions: only the owner, roommates and neighbours may gather
  them, and a neighbour's yield is split with the owner by the residence's
  harvest or garden split.

  The zone calls `used/4` from its activation hooks, `gate/3` and `destroyed/3`
  from its creature damage, and `respawn/2` from the
  `{:harvest_respawn, spawn_def}` timer, which dies with the zone.
  """

  alias BezgelorCore.{Entity, EntityId}
  alias BezgelorData.Tradeskills, as: Data
  alias BezgelorProtocol.Connection
  alias BezgelorWorld.{Interaction, Tradeskills}
  alias BezgelorWorld.Harvest.Yields
  alias BezgelorWorld.Spell.Prerequisite
  alias BezgelorWorld.Tradeskills.Rules
  alias BezgelorWorld.Zone.{Creatures, HousingPlugs, Loot}
  alias Bezgelor.Events

  require Logger

  @harvest_unit 5
  @respawn_ms {180_000, 300_000}
  # Mining, Survivalist, Relic Hunter, Farmer: the tradeskills nodes are gathered with.
  @gathering [13, 15, 18, 20]
  # Designed: a refused player is told again for the same node after this long, not at every hit.
  @refusal_repeat_ms 5_000

  @doc "The respawn range of a gathered node, in ms (designed)."
  def respawn_range, do: @respawn_ms

  @doc """
  `guid` used unit `unit_id`. Does nothing unless it is a harvest node.
  `credit` is called with `(state, guid, unit_id)` before the node goes, to
  give the activation credit (quests, paths) the zone's other paths don't.
  """
  @spec used(map(), non_neg_integer(), non_neg_integer(), (map(), non_neg_integer(), non_neg_integer() -> map())) :: map()
  def used(state, guid, unit_id, credit \\ fn s, _, _ -> s end) do
    case Creatures.get(state.zone_creatures, unit_id, now()) do
      %{spawn_def: %{entity_type: @harvest_unit} = spawn_def, entity: %Entity{} = node} ->
        harvest(state, guid, node, spawn_def, credit)

      _ ->
        state
    end
  rescue
    error ->
      Logger.error("[Harvest] #{unit_id} by #{guid} failed: #{Exception.format(:error, error, __STACKTRACE__)}")
      state
  end

  defp harvest(state, guid, node, spawn_def, credit) do
    info = Data.harvest_node(node.creature_id)

    with %{character: %{id: cid} = character, connection: conn} <- state.player_info[guid] || {:error, :not_here},
         %Entity{position: position, health: h} when is_integer(h) and h > 0 <- state.entities[guid] || {:error, :dead},
         true <- (state.player_info[guid][:ghost] == nil) || {:error, :dead},
         true <- Interaction.distance(position, node.position) <= Interaction.range() || {:error, :out_of_range},
         :ok <- may_gather(info, cid, character),
         :ok <- HousingPlugs.permit(state, guid, spawn_def) do
      state = credit.(state, guid, node.guid)
      gather(state, guid, cid, character, conn, node, spawn_def, info)
    else
      {:error, reason} ->
        # (The character is an Ecto struct in the real game: no Access.)
        cid = state.player_info |> Map.get(guid, %{}) |> Map.get(:character) |> then(&(&1 && Map.get(&1, :id)))
        Logger.warning("[Harvest] #{cid || guid} can't gather #{node.creature_id} (#{node.guid}): #{reason}", zone_id: state.zone_id)
        Events.emit(:harvest_refused, %{character_id: cid, creature_id: node.creature_id, reason: reason})
        tell(state, guid, reason, info)
        state

      _ ->
        state
    end
  end

  # The node goes, its yield drops for the gatherer and the tradeskill gets its XP.
  defp gather(state, guid, cid, character, conn, node, spawn_def, info) do
    zone_creatures = Creatures.remove(state.zone_creatures, node.guid)
    state = %{state | zone_creatures: zone_creatures}
    schedule_respawn(spawn_def)

    # A node on a residence's plot: a neighbour's yield is split with the owner.
    drops = state |> HousingPlugs.harvested(guid, spawn_def, Yields.roll(info))
    state = Loot.harvested(state, guid, node, drops)

    {ts, tier} = if info, do: {info.tradeskill_id, info.tier}, else: {nil, nil}
    {xp, packets} = if ts, do: Tradeskills.award_xp(cid, ts, Rules.harvest_xp(ts, tier), :harvest), else: {0, []}
    Enum.each(packets, &send_packet(conn, &1))

    Events.emit(:harvest_gathered, %{
      character_id: cid,
      creature_id: node.creature_id,
      tradeskill_id: ts,
      tier: tier,
      drops: Enum.map(drops, &[&1.item_id, &1.count]),
      xp: xp,
      zone_id: state.zone_id
    })

    :telemetry.execute([:bezgelor, :harvest, :gathered], %{count: 1, xp: xp}, %{tradeskill_id: ts, tier: tier})

    Logger.info(
      "[Harvest] #{Map.get(character, :name) || cid} gathered #{node.name || node.creature_id} (#{node.guid}): " <>
        "#{length(drops)} drops, #{xp} XP",
      character_id: cid,
      zone_id: state.zone_id
    )

    state
  end

  @doc """
  The harvest data (`BezgelorData.Tradeskills.harvest_node/1`) of a gathering
  node's creature, nil for any other creature (a quest object included).
  """
  @spec gathering_node(non_neg_integer() | nil) :: map() | nil
  def gathering_node(creature_id) when is_integer(creature_id) do
    case Data.harvest_node(creature_id) do
      %{tradeskill_id: ts} = info when ts in @gathering -> info
      _ -> nil
    end
  end

  def gathering_node(_creature_id), do: nil

  @doc """
  Why `attacker` may not damage `victim` (`BezgelorWorld.Spell.Unit` snapshots):
  nil when it may, or `victim` is no gathering node. `:not_a_gatherer` (a pet, a
  creature), `:tradeskill` (not learned), `:tradeskill_tier` or `:level`.
  """
  @spec refusal(map(), map()) :: nil | :not_a_gatherer | :tradeskill | :tradeskill_tier | :level
  def refusal(%{entity_type: @harvest_unit, creature_id: creature_id}, attacker) do
    with %{} = info <- gathering_node(creature_id),
         %{type: :player, character_id: cid} <- attacker,
         :ok <- may_gather(info, cid, attacker) do
      nil
    else
      nil -> nil
      {:error, reason} -> reason
      _ -> :not_a_gatherer
    end
  end

  def refusal(_victim, _attacker), do: nil

  @doc """
  May `attacker_guid` damage unit `target_guid` in this zone? `:ok` for anything
  but a gathering node, else `:ok` or `{:error, reason}` (`refusal/2`, or why a
  residence's plot refuses the player).
  """
  @spec gate(map(), non_neg_integer(), non_neg_integer()) :: :ok | {:error, atom()}
  def gate(state, target_guid, attacker_guid) do
    case node_at(state, target_guid) do
      {_node, spawn_def, info} ->
        with true <- EntityId.player?(attacker_guid),
             %{character: %{id: cid} = character} <- state.player_info[attacker_guid],
             :ok <- may_gather(info, cid, %{level: level(state.entities[attacker_guid], character)}) do
          HousingPlugs.permit(state, attacker_guid, spawn_def)
        else
          {:error, reason} -> {:error, reason}
          _ -> {:error, :not_a_gatherer}
        end

      nil ->
        :ok
    end
  end

  @doc "Is unit `guid` of this zone a gathering node (`gathering_node/1`)?"
  @spec node?(map(), non_neg_integer()) :: boolean()
  def node?(state, guid), do: node_at(state, guid) != nil

  defp node_at(state, guid) do
    with %{spawn_def: %{entity_type: @harvest_unit} = spawn_def, entity: %Entity{} = node} <-
           Map.get(state.zone_creatures.creatures, guid),
         %{} = info <- gathering_node(node.creature_id) do
      {node, spawn_def, info}
    else
      _ -> nil
    end
  end

  defp level(%Entity{level: level}, _character) when is_integer(level), do: level
  defp level(_entity, character), do: Map.get(character, :level) || 1

  defp may_gather(info, cid, character) do
    tiers = Tradeskills.tiers(cid)

    cond do
      can_harvest?(info, character, tiers) -> :ok
      not Map.has_key?(tiers, info.tradeskill_id) -> {:error, :tradeskill}
      tiers[info.tradeskill_id] < (info.tier || 1) -> {:error, :tradeskill_tier}
      true -> {:error, :level}
    end
  end

  @doc """
  A player's hit on node `target_guid` was refused for `reason`: tell it why,
  once in a while per node.
  """
  @spec refused(map(), non_neg_integer(), non_neg_integer(), atom()) :: map()
  def refused(state, attacker_guid, target_guid, reason) do
    time = now()

    with %{} = player <- state.player_info[attacker_guid],
         {node, _spawn_def, info} <- node_at(state, target_guid),
         false <- told?(Map.get(player, :harvest_told), target_guid, time) do
      cid = Map.get(player.character, :id)
      Logger.info("[Harvest] #{cid}'s hit on node #{node.creature_id} (#{target_guid}) refused: #{reason}", zone_id: state.zone_id)
      Events.emit(:harvest_refused, %{character_id: cid, creature_id: node.creature_id, reason: reason})
      tell(state, attacker_guid, reason, info)
      put_in(state.player_info[attacker_guid], Map.put(player, :harvest_told, {target_guid, time}))
    else
      _ -> state
    end
  end

  defp told?({guid, at}, guid, time), do: time - at < @refusal_repeat_ms
  defp told?(_told, _guid, _time), do: false

  @doc """
  Unit `target_guid` was killed by `killer_guid`'s damage: a gathering node is
  gathered by the killer (the node goes at once and comes back like a pressed
  one). Anything else is left to its corpse.
  """
  @spec destroyed(map(), non_neg_integer(), non_neg_integer()) :: map()
  def destroyed(state, killer_guid, target_guid) do
    with {node, spawn_def, info} <- node_at(state, target_guid),
         %{character: %{id: cid} = character, connection: conn} <- state.player_info[killer_guid] do
      gather(state, killer_guid, cid, character, conn, node, spawn_def, info)
    else
      _ -> state
    end
  rescue
    error ->
      Logger.error("[Harvest] #{target_guid} broken by #{killer_guid} failed: #{Exception.format(:error, error, __STACKTRACE__)}")
      state
  end

  # Tell the player why a node refused them when the reason is theirs to fix.
  defp tell(state, guid, reason, %{} = info) when reason in [:tradeskill, :tradeskill_tier, :level] do
    skill = tradeskill_name(info.tradeskill_id)

    text =
      case reason do
        :tradeskill -> "You need the #{skill} tradeskill to gather this."
        :tradeskill_tier -> "You need #{skill} tier #{info.tier} to gather this."
        :level -> "Your level is too low to gather this."
      end

    with %{connection: conn} <- state.player_info[guid] do
      send_packet(conn, BezgelorProtocol.Packets.World.Chat.ServerChat.system(text))
    end
  end

  defp tell(_state, _guid, _reason, _info), do: :ok

  defp tradeskill_name(13), do: "Mining"
  defp tradeskill_name(15), do: "Survivalist"
  defp tradeskill_name(18), do: "Relic Hunter"
  defp tradeskill_name(20), do: "Farming"

  @doc """
  Can a character (`%{level}`) with these tradeskill tiers gather a node
  (`BezgelorData.Tradeskills.harvest_node/1`, nil for a node without harvesting
  info)? Pure.
  """
  @spec can_harvest?(map() | nil, map(), %{non_neg_integer() => non_neg_integer()}) :: boolean()
  def can_harvest?(nil, _character, _tiers), do: true
  def can_harvest?(%{prerequisite_id: 0}, _character, _tiers), do: true

  def can_harvest?(%{prerequisite_id: id}, character, tiers),
    do: Prerequisite.met?(id, %{level: Map.get(character, :level, 1), tradeskills: tiers})

  @doc "A gathered node comes back (the `{:harvest_respawn, spawn_def}` timer)."
  @spec respawn(map(), map()) :: map()
  def respawn(state, %{housing: _} = spawn_def), do: HousingPlugs.respawn(state, spawn_def)

  def respawn(state, spawn_def) do
    {_, zone_creatures} = Creatures.spawn_dynamic(state.zone_creatures, spawn_def)
    %{state | zone_creatures: zone_creatures}
  end

  defp schedule_respawn(spawn_def) do
    {low, high} = @respawn_ms
    Process.send_after(self(), {:harvest_respawn, spawn_def}, Enum.random(low..high))
  end

  defp send_packet(conn, %module{} = packet) do
    {:ok, writer} = module.write(packet, BezgelorProtocol.PacketWriter.new())
    Connection.send_packet(conn, module.opcode(), BezgelorProtocol.PacketWriter.to_binary(writer))
  end

  defp now, do: System.monotonic_time(:millisecond)
end
