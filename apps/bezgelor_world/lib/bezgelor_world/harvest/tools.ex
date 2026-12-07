defmodule BezgelorWorld.Harvest.Tools do
  @moduledoc """
  Gathering tools and their tiers. NexusForever has none. The client's data
  (reference):

    * The tools are items of Item2Types 201 (Mining: Laser Pickaxes), 272
      (Survivalist: Laser Chainsaws) and 273 (Relic Hunter: Relic Blasters),
      five of each from Novice to Expert (power levels 10, 20, 30, 40, 50) and
      one Harvesting Multi-Tool (538, power level 50) for all three. They go in
      the **Tool slot** (ItemSlot 7 WeaponTool, EquippedItem 6; the Character
      window's "Tool" slot).
    * Each tool carries a Prerequisite on the tradeskill tiers (type 19 rows
      with Equal comparisons and a chain over the tiers). Their meaning is not
      settled (they read as "tier not reached" rather than "tier reached"), so
      they are **not enforced** when equipping.
    * Each tool's **activate spell** is the gathering spell ("Novice's Laser
      Pickaxe - Harvesting - Mining - Tier 1"): a channel that damages the node
      each pulse, 15% a pulse for the Novice pickaxe against 25% for the Expert
      one (channel time 10 s against 6.5 s). Without a tool there is no
      gathering spell to cast.

  A tool is not needed to gather: any damage breaks a node
  (`BezgelorWorld.Zone.Harvest`), and the tool's gathering spell is one way of
  doing it. Its damage is the client's: each pulse of the 500 ms / 1 s channel
  takes a share of the node's health that rises with the tool's tier (15, 18,
  20, 22, 25%). Such a pulse (`node_pulse?/3`) lands exactly that share: the
  node's armor and the damage rolls do not apply, so a node breaks in 7, 6, 5,
  5 or 4 pulses by tier. `damage_multiplier/3` scales it by
  `config :bezgelor_world, gathering_tool_damage_multiplier: x` (1.0: as the
  client has it).
  """

  alias BezgelorData.Store

  @tool_slot 6
  @multi_tool 538
  @types %{13 => 201, 15 => 272, 18 => 273}

  @doc "The EquippedItem slot of the tool (6)."
  def slot, do: @tool_slot

  @doc "Does a gathering tradeskill (Mining 13, Survivalist 15, Relic Hunter 18) have a tool of its own?"
  @spec needs_tool?(non_neg_integer() | nil) :: boolean()
  def needs_tool?(tradeskill_id), do: Map.has_key?(@types, tradeskill_id)

  @doc "The configured multiplier on a gathering tool's damage to its nodes (1.0 when unset)."
  @spec configured_multiplier() :: float()
  def configured_multiplier do
    case Application.get_env(:bezgelor_world, :gathering_tool_damage_multiplier, 1.0) do
      x when is_number(x) and x >= 0 -> x / 1
      _ -> 1.0
    end
  end

  @doc """
  Is a hit of `spell4_id` by `attacker` on `victim` (`BezgelorWorld.Spell.Unit`
  snapshots) a pulse of the tool the player wears on a node of that tool's
  tradeskill? Ordinary attacks, another tool's node and creatures are not.
  """
  @spec node_pulse?(map(), map(), non_neg_integer()) :: boolean()
  def node_pulse?(%{entity_type: 5, creature_id: creature_id}, %{type: :player, character_id: cid}, spell4_id) do
    with %{tradeskill_id: tradeskill} <- BezgelorWorld.Zone.Harvest.gathering_node(creature_id),
         tool when is_integer(tool) <- equipped_tool(BezgelorDb.Inventory.get_items(cid, :equipped)),
         true <- matches?(tool, tradeskill) do
      match?(%{spell4IdOnActivate: ^spell4_id}, Store.get_item_special(tool))
    else
      _ -> false
    end
  end

  def node_pulse?(_victim, _attacker, _spell4_id), do: false

  @doc "The configured multiplier on such a pulse (`node_pulse?/3`), 1.0 for any other hit."
  @spec damage_multiplier(map(), map(), non_neg_integer()) :: float()
  def damage_multiplier(victim, attacker, spell4_id) do
    if node_pulse?(victim, attacker, spell4_id), do: configured_multiplier(), else: 1.0
  end

  @doc "Is this an Item2Type of a gathering tool?"
  @spec tool_type?(non_neg_integer()) :: boolean()
  def tool_type?(type_id), do: type_id in Map.values(@types) or type_id == @multi_tool

  @doc "The tier (1-5) of a tool item: its power level / 10 (0 for a test tool)."
  @spec tier(non_neg_integer()) :: 0..5
  def tier(item_id) do
    case Store.get(:items, item_id) do
      {:ok, %{power_level: pl}} when is_integer(pl) -> pl |> div(10) |> min(5)
      _ -> 0
    end
  end

  @doc "Does the tool item work for the tradeskill?"
  @spec matches?(non_neg_integer(), non_neg_integer()) :: boolean()
  def matches?(item_id, tradeskill_id) do
    case Store.get(:items, item_id) do
      {:ok, %{type_id: type}} -> type == @multi_tool or Map.get(@types, tradeskill_id) == type
      _ -> false
    end
  end

  @doc """
  The item id of the character's equipped tool, from its equipped items
  (`BezgelorDb.Schema.InventoryItem` rows or maps with `:slot, :item_id`).
  """
  @spec equipped_tool([map()]) :: non_neg_integer() | nil
  def equipped_tool(equipped), do: Enum.find_value(equipped, fn i -> if i.slot == @tool_slot, do: i.item_id end)
end
