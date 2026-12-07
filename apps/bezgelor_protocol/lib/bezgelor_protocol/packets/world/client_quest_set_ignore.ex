defmodule BezgelorProtocol.Packets.World.ClientQuestSetIgnore do
  @moduledoc """
  ClientQuestSetIgnore (0x035E): ignore a quest a call offered, or take it back (Lua `Quest:ToggleIgnored`:
  the red X in the Datachron's Recent Calls, Hide and Unignore in the quest log).

  Layout (NexusForever `ClientQuestSetIgnore`): `quest_id` 15 bits, `ignore` 1 bit. The client sends it
  only when the quest's state (Ignored or not) is to change (0x1405fcad0).
  """
  @behaviour BezgelorProtocol.Packet.Readable

  alias BezgelorProtocol.PacketReader

  @type t :: %__MODULE__{quest_id: non_neg_integer(), ignore: boolean()}

  defstruct quest_id: 0, ignore: false

  @impl true
  def opcode, do: :client_quest_set_ignore

  @impl true
  def read(reader) do
    with {:ok, quest_id, reader} <- PacketReader.read_bits(reader, 15),
         {:ok, ignore, reader} <- PacketReader.read_bit(reader) do
      {:ok, %__MODULE__{quest_id: quest_id, ignore: ignore == 1}, reader}
    end
  end
end
