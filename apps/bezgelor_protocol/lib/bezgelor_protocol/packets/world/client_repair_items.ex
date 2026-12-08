defmodule BezgelorProtocol.Packets.World.ClientRepairItems do
  @moduledoc """
  ClientRepairItems (0x014C): the player asked a vendor to repair an item or
  everything (Lua `RepairItemVendor(location)` / `RepairAllItemsVendor()`, and
  the guild-funded `Guild:RepairItemVendor` / `Guild:RepairAllItemsVendor`).
  NexusForever has no name for it.

  Three uint64 (the client's pack function, WildStar64 `0x140088e60`), in
  the order captured from the live client (2026-12-06):

    * `item_guid`: the item to repair, 0 to repair everything
      (`RepairItemVendor` on the chest piece sent `41 01 00..` with its
      inventory id 321 here, and zeros after);
    * `guild_id`: 0 for a repair paid by the player, the guild's id for a
      guild repair (`Guild:RepairAllItemsVendor` for guild 8 sent `08 00..`
      here, with the price all ones);
    * `price`: a number the client computes (`RepairAllItemsVendor` sent the
      player's credits, one item sent 0); the server charges its own price
      and only logs this.
  """
  @behaviour BezgelorProtocol.Packet.Readable

  alias BezgelorProtocol.PacketReader

  defstruct guild_id: 0, item_guid: 0, price: 0

  @impl true
  def opcode, do: :client_repair_items

  @impl true
  def read(reader) do
    with {:ok, item_guid, reader} <- PacketReader.read_uint64(reader),
         {:ok, guild_id, reader} <- PacketReader.read_uint64(reader),
         {:ok, price, reader} <- PacketReader.read_uint64(reader) do
      {:ok, %__MODULE__{guild_id: guild_id, item_guid: item_guid, price: price}, reader}
    end
  end
end
