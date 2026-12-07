defmodule BezgelorProtocol.Packets.World.ChairPacketsTest do
  @moduledoc "The chair messages in NexusForever's layout (bit-packed, no alignment between fields)."
  use ExUnit.Case, async: true
  @moduletag :no_client_data

  alias BezgelorProtocol.{PacketReader, PacketWriter}

  alias BezgelorProtocol.Packets.World.{
    ClientEntityInteractChair,
    ServerUnitInUse,
    ServerUnitSetChair
  }

  defp bits(fields) do
    fields
    |> Enum.reduce(PacketWriter.new(), fn {value, n}, w ->
      PacketWriter.write_bits(w, value, n)
    end)
    |> PacketWriter.to_binary()
  end

  defp written(packet) do
    {:ok, writer} = packet.__struct__.write(packet, PacketWriter.new())
    PacketWriter.to_binary(writer)
  end

  test "ClientEntityInteractChair: ChairUnitId 32, Remove 1" do
    {:ok, packet, _} =
      ClientEntityInteractChair.read(PacketReader.new(bits([{0x1234_5678, 32}, {0, 1}])))

    assert packet == %ClientEntityInteractChair{chair_unit_id: 0x1234_5678, remove: false}

    {:ok, packet, _} = ClientEntityInteractChair.read(PacketReader.new(bits([{77, 32}, {1, 1}])))
    assert packet.remove
  end

  test "ServerUnitSetChair: UnitId 32, UnitIdChair 32, WaitForUnit 1" do
    assert written(%ServerUnitSetChair{unit_id: 0x2000_0001, chair_unit_id: 4242}) ==
             bits([{0x2000_0001, 32}, {4242, 32}, {0, 1}])
  end

  test "ServerUnitInUse: UnitId 32, InUse 1" do
    assert written(%ServerUnitInUse{unit_id: 4242, in_use: true}) == bits([{4242, 32}, {1, 1}])
  end
end
