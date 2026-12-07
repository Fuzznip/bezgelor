defmodule BezgelorProtocol.Packets.World.ServerUnitSetChair do
  @moduledoc """
  ServerUnitSetChair (0x08CF): unit `unit_id` sits on the chair unit `chair_unit_id`, or stands up
  (`chair_unit_id` 0). The client seats a unit it knows on a chair it knows (0x1403dc1e0).

  Layout (NexusForever `ServerUnitSetChair`): `unit_id` uint32, `chair_unit_id` uint32,
  `wait_for_unit` 1 bit.
  """
  @behaviour BezgelorProtocol.Packet.Writable

  alias BezgelorProtocol.PacketWriter

  defstruct unit_id: 0, chair_unit_id: 0, wait_for_unit: false

  @impl true
  def opcode, do: :server_unit_set_chair

  @impl true
  def write(%__MODULE__{} = p, writer) do
    {:ok,
     writer
     |> PacketWriter.write_bits(p.unit_id, 32)
     |> PacketWriter.write_bits(p.chair_unit_id, 32)
     |> PacketWriter.write_bits(if(p.wait_for_unit, do: 1, else: 0), 1)}
  end
end
