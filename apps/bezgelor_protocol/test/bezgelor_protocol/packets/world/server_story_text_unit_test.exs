defmodule BezgelorProtocol.Packets.World.ServerStoryTextUnitTest do
  use ExUnit.Case, async: true

  @moduletag :no_client_data

  alias BezgelorProtocol.PacketWriter
  alias BezgelorProtocol.Packets.World.ServerStoryTextUnit

  test "ServerStoryTextUnit: a StoryMessage without actors, the unit, the emote and bubble bits and the bubble's range" do
    packet = %ServerStoryTextUnit{text_id: 635_784, unit_id: 0x11223344, text_bubble_range: 155.0}
    assert ServerStoryTextUnit.opcode() == :server_story_text_unit
    {:ok, writer} = ServerStoryTextUnit.write(packet, PacketWriter.new())
    data = PacketWriter.to_binary(writer)
    # 32 + 32 + 8 + 32 + 1 + 1 + 32 bits = 138 bits
    assert byte_size(data) == 18

    # (the wire is bit-packed, least significant bit first)
    bits = for <<byte <- data>>, i <- 0..7, do: Bitwise.band(Bitwise.bsr(byte, i), 1)

    take = fn bits, n ->
      {field, rest} = Enum.split(bits, n)
      {field |> Enum.with_index() |> Enum.reduce(0, fn {b, i}, acc -> acc + Bitwise.bsl(b, i) end), rest}
    end

    {text, bits} = take.(bits, 32)
    {random, bits} = take.(bits, 32)
    {actors, bits} = take.(bits, 8)
    {unit, bits} = take.(bits, 32)
    {emote, bits} = take.(bits, 1)
    {bubble, bits} = take.(bits, 1)
    {range, _} = take.(bits, 32)
    assert {text, random, actors, unit, emote, bubble} == {635_784, 0, 0, 0x11223344, 0, 1}
    assert <<155.0::little-float-32>> == <<range::little-32>>
  end
end
