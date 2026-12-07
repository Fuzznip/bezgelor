defmodule BezgelorProtocol.Packets.World.ClientEntityInteractChair do
  @moduledoc """
  ClientEntityInteractChair (0x014E): the player clicked a chair to sit on it (Creature2 activationFlags
  0x200000).

  Layout (NexusForever `ClientEntityInteractChair`): `chair_unit_id` uint32, `remove` 1 bit. The client
  sends it with `remove` 0 (0x1403a0f80); `remove` 1 is read as standing up.
  """
  @behaviour BezgelorProtocol.Packet.Readable

  alias BezgelorProtocol.PacketReader

  @type t :: %__MODULE__{chair_unit_id: non_neg_integer(), remove: boolean()}

  defstruct chair_unit_id: 0, remove: false

  @impl true
  def opcode, do: :client_entity_interact_chair

  @impl true
  def read(reader) do
    with {:ok, chair_unit_id, reader} <- PacketReader.read_bits(reader, 32),
         {:ok, remove, reader} <- PacketReader.read_bit(reader) do
      {:ok, %__MODULE__{chair_unit_id: chair_unit_id, remove: remove == 1}, reader}
    end
  end
end
