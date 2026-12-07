defmodule BezgelorProtocol.Packets.World.ServerUnitInUse do
  @moduledoc """
  ServerUnitInUse (0x0755): unit `unit_id` is in use (a chair someone sits on) or free again.

  Layout (NexusForever `ServerUnitInUse`): `unit_id` uint32, `in_use` 1 bit.
  """
  @behaviour BezgelorProtocol.Packet.Writable

  alias BezgelorProtocol.PacketWriter

  defstruct unit_id: 0, in_use: false

  @impl true
  def opcode, do: :server_unit_in_use

  @impl true
  def write(%__MODULE__{} = p, writer) do
    {:ok,
     writer
     |> PacketWriter.write_bits(p.unit_id, 32)
     |> PacketWriter.write_bits(if(p.in_use, do: 1, else: 0), 1)}
  end
end
