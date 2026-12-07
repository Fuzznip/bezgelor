defmodule BezgelorWorld.Tradeskills.Commands do
  @moduledoc """
  GM chat commands for tradeskills, `/c tradeskill ...`:

    * `/c tradeskill` / `/c tradeskill info` - your tradeskills, tiers, XP, cooldown
    * `/c tradeskill learn <id> [dropId]` - as at a trainer (ids: 1 Weaponsmith,
      12 Armorer, 13 Mining, 14 Outfitter, 15 Survivalist, 16 Technologist,
      17 Architect, 18 Relic Hunter, 21 Tailor)
    * `/c tradeskill xp <id> <xp>` - set a tradeskill's XP (makes it known and active)
    * `/c tradeskill schematic <id>` - teach a schematic
    * `/c tradeskill satchel <itemId> <count>` - put a material in the supply satchel
    * `/c tradeskill points <id> <n>` - set a tradeskill's talent points
    * `/c tradeskill cooldown` - clear the relearn cooldown
    * `/c tradeskill vouchers <n>` - give crafting vouchers (talent resets cost them)
    * `/c tradeskill salvage <itemId>` - salvage one of that item from your bags

  Changes that the client must see (XP, learning) are followed by a fresh
  ServerProfessionsLoad. Run in the player's connection; return `{packets, state}`.
  """

  alias BezgelorData.Tradeskills, as: Data
  alias BezgelorProtocol.PacketWriter
  alias BezgelorProtocol.Packets.World.Chat.ServerChat
  alias BezgelorWorld.{SupplySatchel, Tradeskills}
  alias BezgelorWorld.Tradeskills.Rules

  require Logger

  @usage "Usage: /c tradeskill [info] | learn <id> [dropId] | xp <id> <xp> | schematic <id> | satchel <itemId> <count> | points <id> <n> | cooldown | vouchers <n> | salvage <itemId>"

  @doc "Run `/c tradeskill <args>`."
  @spec run([String.t()], map()) :: {list(), map()}
  def run(args, state) do
    stored = state.session_data[:character]
    character = %{id: stored.id, name: Map.get(stored, :name), level: Map.get(stored, :level, 1)}
    Logger.info("[GM] #{character.name}: /c tradeskill #{Enum.join(args, " ")}", character_id: character.id)
    do_run(args, character, state)
  end

  defp do_run(args, character, state) when args in [[], ["info"]] do
    cid = character.id
    cooldown = Tradeskills.cooldown_remaining(cid)

    lines =
      for t <- Tradeskills.list(cid) do
        "#{Data.name(t.tradeskill_id)} (#{t.tradeskill_id}): tier #{Rules.tier(t.tradeskill_id, t.xp)}, #{t.xp} XP" <>
          if(t.active, do: "", else: " (dropped)")
      end

    reply(state, Enum.join(lines ++ ["Relearn cooldown: #{cooldown}s"], "\n"))
  end

  defp do_run(["learn", id | rest], character, state) do
    drop = rest |> List.first("0") |> int()

    case Tradeskills.learn(character, int(id), drop) do
      {:ok, packets} -> {encode_all(packets) ++ system("Learned #{Data.name(int(id))}."), state}
      {:error, reason} -> reply(state, "Can't learn: #{reason}.")
    end
  end

  defp do_run(["xp", id, xp], character, state) do
    case Tradeskills.admin_set_xp(character.id, int(id), int(xp)) do
      :ok -> {encode_all([Tradeskills.professions_load(character.id)]) ++ system("#{Data.name(int(id))} XP set."), state}
      {:error, reason} -> reply(state, "Can't: #{reason}.")
    end
  end

  defp do_run(["schematic", id], character, state) do
    case Tradeskills.teach_schematic(character.id, int(id), :admin) do
      {:ok, packets} -> {encode_all(packets) ++ system("Schematic #{id} learned."), state}
      {:error, reason} -> reply(state, "Can't: #{reason}.")
    end
  end

  defp do_run(["satchel", item, count], character, state) do
    cid = character.id
    satchel = SupplySatchel.load(cid)

    case SupplySatchel.add(satchel, int(item), int(count)) do
      {_, 0, _} ->
        reply(state, "Item #{item} is no satchel material, or its slot is full.")

      {satchel2, added, _} ->
        packets = SupplySatchel.save(cid, satchel, satchel2)
        BezgelorWorld.EconomyEvents.items(cid, [{int(item), added}], :gm)
        # Collect objectives count the satchel
        BezgelorWorld.Tradeskills.QuestHooks.items_changed(state.session_data)
        {encode_all(packets) ++ system("#{added} x #{item} in the satchel."), state}
    end
  end

  defp do_run(["points", id, n], character, state) do
    BezgelorDb.Tradeskills.put_tradeskill(character.id, int(id), %{talent_points: max(int(n), 0)})
    {encode_all([Tradeskills.professions_load(character.id)]) ++ system("#{Data.name(int(id))} talent points set."), state}
  end

  defp do_run(["cooldown"], character, state) do
    Tradeskills.admin_clear_cooldown(character.id)
    {encode_all([Tradeskills.professions_load(character.id)]) ++ system("Relearn cooldown cleared."), state}
  end

  defp do_run(["vouchers", n], character, state) do
    n = int(n)

    case BezgelorDb.Inventory.modify_currency(character.id, :crafting_vouchers, n) do
      {:ok, currency} ->
        packet = BezgelorProtocol.Packets.World.ServerCombatReward.currency(4, currency.crafting_vouchers)
        BezgelorWorld.EconomyEvents.currency(character.id, 4, n, currency.crafting_vouchers, :gm)
        {encode_all([packet]) ++ system("#{n} crafting vouchers (now #{currency.crafting_vouchers})."), state}

      {:error, reason} ->
        reply(state, "Can't: #{reason}.")
    end
  end

  defp do_run(["salvage", item_id], character, state) do
    item_id = int(item_id)
    model = BezgelorWorld.Inventory.load(character.id)

    case model |> BezgelorWorld.Inventory.items() |> Enum.find(&(&1.item_id == item_id and &1.location == 1)) do
      nil ->
        reply(state, "You have no item #{item_id} in your bags.")

      item ->
        case BezgelorWorld.Crafting.Salvage.salvage(character, item.id) do
          {:ok, packets, yield} ->
            text = Enum.map_join(yield, ", ", fn {id, n} -> "#{n} x #{id}" end)
            {encode_all(packets) ++ system("Salvaged item #{item_id}: #{text}."), state}

          {:error, reason} ->
            reply(state, "Can't salvage: #{reason}.")
        end
    end
  end

  defp do_run(_args, _character, state), do: reply(state, @usage)

  defp int(s) do
    case Integer.parse(to_string(s)) do
      {n, _} -> n
      :error -> 0
    end
  end

  defp reply(state, text), do: {system(text), state}
  defp system(text), do: [{:server_chat, encode(ServerChat.system(text))}]
  defp encode_all(packets), do: Enum.map(packets, &{&1.__struct__.opcode(), encode(&1)})

  defp encode(%module{} = packet) do
    {:ok, writer} = module.write(packet, PacketWriter.new())
    PacketWriter.to_binary(writer)
  end
end
