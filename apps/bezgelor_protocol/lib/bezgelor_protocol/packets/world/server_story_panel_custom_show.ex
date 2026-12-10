defmodule BezgelorProtocol.Packets.World.ServerStoryPanelCustomShow do
  @moduledoc """
  ServerStoryPanelCustomShow (0x075B): a story panel (the StoryPanel add-on, `StoryPanelDialog_Show`) with a
  LocalizedText line of the server's choosing, for text that has no StoryPanel row (NexusForever
  `StoryBuilder.SendStoryPanelCustom`). The Urgent window is the centre-screen warning of a dungeon boss
  (StoryPanel 2073 "King Honeygrave summons swarms from the nearby hives ...": Urgent, 5 s).

  Layout (`docs/community/protocol/families/quests-story.md`, NexusForever's model):

    * a StoryMessage: `text_id` uint32 (a LocalizedText id), `random_text_line_id` uint32, the actor
      count (8 bits) and the actors. This module writes lines without actors; a `$(creature=id)`
      token names its creature itself.
    * `sound_context_event_id` uint32, `panel_type` uint32 (StoryPanelType, as StoryPanel's
      `windowTypeId`: 1 Default, 2 Low, 3 Center, 4 FullScreen, 5 Whiteout, 6 Urgent,
      7 FullScreenBlackNoFlash, 8 Informational), `duration_ms` uint32, `style` uint32
      (StoryPanelStyle: 0 Default, 1 Paper, 2 Electronic, 3 Eldan, 4 Arcane, 5 Natural, 6 Exile, 7 Dominion).

  `panel_type` may be the number or its name (`:urgent`, `:center`, ...).
  """
  @behaviour BezgelorProtocol.Packet.Writable

  alias BezgelorProtocol.PacketWriter

  @types %{
    default: 1,
    low: 2,
    center: 3,
    full_screen: 4,
    whiteout: 5,
    urgent: 6,
    full_screen_black_no_flash: 7,
    informational: 8
  }

  @type t :: %__MODULE__{}

  defstruct text_id: 0,
            random_text_line_id: 0,
            sound_context_event_id: 0,
            panel_type: 6,
            duration_ms: 5_000,
            style: 0

  @doc "A panel of `type` (a name or a number) showing LocalizedText `text_id`; options `:duration_ms`, `:style`."
  @spec new(atom() | non_neg_integer(), non_neg_integer(), keyword()) :: t()
  def new(type, text_id, opts \\ []) do
    %__MODULE__{
      text_id: text_id,
      panel_type: panel_type(type),
      duration_ms: Keyword.get(opts, :duration_ms, 5_000),
      style: Keyword.get(opts, :style, 0)
    }
  end

  @doc "A StoryPanelType by name (`:urgent`, `:center`, ...), or a number as it is."
  @spec panel_type(atom() | non_neg_integer()) :: non_neg_integer()
  def panel_type(type) when is_integer(type), do: type
  def panel_type(type) when is_map_key(@types, type), do: Map.fetch!(@types, type)

  def panel_type(type),
    do:
      raise(
        ArgumentError,
        "unknown story panel type #{inspect(type)}, expected one of #{inspect(Map.keys(@types))}"
      )

  @doc "The StoryPanelType names and their numbers."
  @spec types() :: %{atom() => non_neg_integer()}
  def types, do: @types

  @impl true
  def opcode, do: :server_story_panel_custom_show

  @impl true
  def write(%__MODULE__{} = p, writer) do
    {:ok,
     writer
     |> PacketWriter.write_bits(p.text_id, 32)
     |> PacketWriter.write_bits(p.random_text_line_id, 32)
     |> PacketWriter.write_bits(0, 8)
     |> PacketWriter.write_bits(p.sound_context_event_id, 32)
     |> PacketWriter.write_bits(panel_type(p.panel_type), 32)
     |> PacketWriter.write_bits(p.duration_ms, 32)
     |> PacketWriter.write_bits(p.style, 32)}
  end
end
