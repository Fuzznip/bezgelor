defmodule BezgelorProtocol.Packets.World.ServerStoryTextUnit do
  @moduledoc """
  ServerStoryTextUnit (0x0753): a unit speaks a LocalizedText line. The client
  looks the line up itself, so the line has its voice-over and the effect a
  `$(self.visual=...)` token names, which words sent as a string (`ServerChat`)
  cannot have. The communicator's sibling (`ServerStoryTextCommunicator`), for a
  speaker who stands in the world.

  Layout (`docs/community/protocol/families/quests-story.md`):

    * a StoryMessage: `text_id` uint32 (a LocalizedText id),
      `random_text_line_id` uint32, the actor count (8 bits) and the actors.
      This module writes lines without tokens to fill: no actors.
    * `unit_id` uint32 (the speaker), `emote` 1 bit, `text_bubble` 1 bit,
      `text_bubble_range` float32 (how far the bubble is seen).
  """
  @behaviour BezgelorProtocol.Packet.Writable

  alias BezgelorProtocol.PacketWriter

  @type t :: %__MODULE__{}

  defstruct text_id: 0, random_text_line_id: 0, unit_id: 0, emote: false, text_bubble: true, text_bubble_range: 155.0

  @impl true
  def opcode, do: :server_story_text_unit

  @impl true
  def write(%__MODULE__{} = p, writer) do
    {:ok,
     writer
     |> PacketWriter.write_bits(p.text_id, 32)
     |> PacketWriter.write_bits(p.random_text_line_id, 32)
     |> PacketWriter.write_bits(0, 8)
     |> PacketWriter.write_bits(p.unit_id, 32)
     |> PacketWriter.write_bits(if(p.emote, do: 1, else: 0), 1)
     |> PacketWriter.write_bits(if(p.text_bubble, do: 1, else: 0), 1)
     |> PacketWriter.write_float32_bits(p.text_bubble_range / 1)}
  end
end
