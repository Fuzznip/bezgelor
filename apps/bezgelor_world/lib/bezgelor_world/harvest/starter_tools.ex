defmodule BezgelorWorld.Harvest.StarterTools do
  @moduledoc """
  The Novice gathering tool of a character who learns Mining, Survivalist or
  Relic Hunter: the tool's gathering spell is retail's way to break a node
  (gathering does not need it, `BezgelorWorld.Zone.Harvest`).

  What retail did (client data; `docs/research/2026-10-12-gathering-tools.md`):
  nothing at the trainer. The tradeskill's first mission, a type 5 quest of the
  trainer in the Tradeskill Hub ("Algoroc Mining Expedition" 9058, "Celestion
  Mining Expedition" 9031, "Mining Expedition" 9060, "Algoroc Survivalist
  Expedition" 9065, the Relic Hunter ones), has the objectives "Talk to
  <hub NPC> to get your Novice's Laser Pickaxe", "Equip the pickaxe" and then
  "Collect 5 iron chunks". The hub NPC hands the Novice tool over; the quest
  text and the completion text ("<NPC> gave you a shiny new Novice's Relic
  Blaster") say so. The tool is a plain item the player equips in the Tool slot.

  Designed here (`docs/design/designed-values.md`, "Tools"): the tool is granted
  when the tradeskill is learned (`grant/2`, from `Tradeskills.learn/3`), and
  once on login for a character who knows a gathering tradeskill but owns no
  tool for it (`backfill/1`, from the map entry), so the gathering does not
  depend on the quest chain of the Tradeskill Hub being playable. A tool of any
  tier for that tradeskill, or the Multi-Tool, anywhere in the character's
  items (equipped, bags, bank) counts as having one. The tool goes into the
  bags (the player equips it, as in retail); a full bag mails it (the quest
  reward overflow rule).
  """

  alias BezgelorDb.Inventory, as: Db
  alias BezgelorWorld.Harvest.Tools

  require Logger

  # Novice's Laser Pickaxe, Laser Chainsaw, Relic Blaster (tier 1 of each, power level 10).
  @novice %{13 => 12_631, 15 => 16_051, 18 => 17_978}

  @doc "The Novice tool item of a gathering tradeskill (nil for any other)."
  @spec novice_tool(non_neg_integer() | nil) :: non_neg_integer() | nil
  def novice_tool(tradeskill_id), do: Map.get(@novice, tradeskill_id)

  @doc "Does the item list (rows with `:item_id`) hold a tool for the tradeskill? Pure."
  @spec has_tool?([map()], non_neg_integer()) :: boolean()
  def has_tool?(items, tradeskill_id), do: Enum.any?(items, &Tools.matches?(&1.item_id, tradeskill_id))

  @doc """
  Give the character the Novice tool of `tradeskill_id` unless it has a tool for
  it. Returns the packets to send an online character (`[]` when nothing was
  granted); the item arrives as a quest item (ServerItemAdd, reason Quest).
  """
  @spec grant(integer(), non_neg_integer()) :: [struct()]
  def grant(character_id, tradeskill_id) do
    with item_id when is_integer(item_id) <- novice_tool(tradeskill_id),
         false <- has_tool?(owned(character_id), tradeskill_id) do
      packets = BezgelorWorld.Quest.ItemRewards.handle(:item, character_id, item_id, 1)

      Logger.info("[Tradeskill] granted the Novice tool #{item_id} for tradeskill #{tradeskill_id}", character_id: character_id)

      :telemetry.execute([:bezgelor, :tradeskill, :tool_granted], %{count: 1}, %{tradeskill_id: tradeskill_id, item_id: item_id})
      Bezgelor.Events.emit(:tradeskill_tool_granted, %{character_id: character_id, tradeskill_id: tradeskill_id, item_id: item_id})
      packets
    else
      _ -> []
    end
  rescue
    error ->
      Logger.warning("[Tradeskill] Novice tool for tradeskill #{tradeskill_id} failed: #{Exception.message(error)}", character_id: character_id)
      []
  end

  @doc """
  At world entry: grant the Novice tool for every gathering tradeskill the
  character knows (active) but has no tool for. Done before the inventory is
  read for ServerPlayerCreate, so the item simply arrives with it. Idempotent.
  """
  @spec backfill(integer()) :: :ok
  def backfill(character_id) do
    for t <- BezgelorWorld.Tradeskills.list(character_id),
        t.active,
        Tools.needs_tool?(t.tradeskill_id),
        do: grant(character_id, t.tradeskill_id)

    :ok
  rescue
    error ->
      Logger.warning("[Tradeskill] tool backfill failed: #{Exception.message(error)}", character_id: character_id)
      :ok
  end

  defp owned(character_id), do: Enum.filter(Db.get_items(character_id), &(&1.container_type in [:equipped, :bag, :bank]))
end
