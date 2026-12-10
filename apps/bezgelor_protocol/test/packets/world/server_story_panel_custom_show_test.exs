defmodule BezgelorProtocol.Packets.World.ServerStoryPanelCustomShowTest do
  use ExUnit.Case, async: true

  @moduletag :no_client_data

  alias BezgelorProtocol.PacketWriter
  alias BezgelorProtocol.Packets.World.ServerStoryPanelCustomShow

  defp bits(packet) do
    {:ok, writer} = ServerStoryPanelCustomShow.write(packet, PacketWriter.new())
    PacketWriter.to_binary(writer)
  end

  test "the text, no random line, no actors, then the sound, type, duration and style (NexusForever's layout)" do
    packet = ServerStoryPanelCustomShow.new(:urgent, 635_000, duration_ms: 4_000)
    assert ServerStoryPanelCustomShow.opcode() == :server_story_panel_custom_show
    assert %ServerStoryPanelCustomShow{panel_type: 6, style: 0} = packet

    # 32 + 32 + 8 + 32 + 32 + 32 + 32 bits = 25 bytes
    <<text::little-32, random::little-32, actors::8, sound::little-32, type::little-32,
      duration::little-32, style::little-32>> = bits(packet)

    assert {text, random, actors, sound, type, duration, style} == {635_000, 0, 0, 0, 6, 4_000, 0}
  end

  test "a struct with the panel type by name writes its number" do
    packet = %ServerStoryPanelCustomShow{text_id: 634_999, panel_type: :urgent}
    <<_::binary-size(13), type::little-32, duration::little-32, _::binary>> = bits(packet)
    assert {type, duration} == {6, 5_000}
  end

  test "the types by name, or a number as it is" do
    assert ServerStoryPanelCustomShow.new(:center, 1).panel_type == 3
    assert ServerStoryPanelCustomShow.new(:informational, 1).panel_type == 8
    assert ServerStoryPanelCustomShow.panel_type(4) == 4

    assert_raise ArgumentError, ~r/unknown story panel type :loud/, fn ->
      ServerStoryPanelCustomShow.new(:loud, 1)
    end
  end
end
