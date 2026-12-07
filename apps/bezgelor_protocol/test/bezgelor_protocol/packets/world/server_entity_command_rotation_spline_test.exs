defmodule BezgelorProtocol.Packets.World.ServerEntityCommandRotationSplineTest do
  @moduledoc """
  SetRotationSpline (entity command 16): the unit takes its facing from a client Spline2 spline's node facings.
  The layout is the client's (the command's pack 0x1400ae910, 118 bits): spline id (32), speed (16, the packed
  float of `PacketWriter.write_packed_float/2`, the helper 0x1400a8a90 that also packs a SetPositionSpline's
  formation vector), the time parameter (float, 32), mode (4), offset (32), blend (1), adjust speed to length (1).
  """
  use ExUnit.Case, async: true

  alias BezgelorProtocol.{PacketReader, PacketWriter}
  alias BezgelorProtocol.Packets.World.ServerEntityCommand

  test "a rotation spline is written field by field as the client reads it" do
    packet = %ServerEntityCommand{
      guid: 7,
      time: 9,
      commands: [
        %{
          type: :set_rotation_spline,
          spline_id: 9_889,
          speed: -1.0,
          position: 0.75,
          mode: 6,
          offset: 0,
          blend: false,
          adjust_speed_to_length: true
        }
      ]
    }

    {:ok, writer} = ServerEntityCommand.write(packet, PacketWriter.new())
    reader = PacketReader.new(PacketWriter.to_binary(writer))

    {:ok, 7, r} = PacketReader.read_uint32(reader)
    {:ok, 9, r} = PacketReader.read_uint32(r)
    {:ok, _time_reset, r} = PacketReader.read_bits(r, 1)
    {:ok, 1, r} = PacketReader.read_bits(r, 1)
    {:ok, 1, r} = PacketReader.read_bits(r, 5)

    assert {:ok, 16, r} = PacketReader.read_bits(r, 5)
    assert {:ok, 9_889, r} = PacketReader.read_bits(r, 32)
    # -1.0 as a half float
    assert {:ok, 0xBC00, r} = PacketReader.read_bits(r, 16)
    {:ok, t, r} = PacketReader.read_bits(r, 32)
    assert <<0.75::little-float-32>> == <<t::little-32>>
    assert {:ok, 6, r} = PacketReader.read_bits(r, 4)
    assert {:ok, 0, r} = PacketReader.read_bits(r, 32)
    assert {:ok, 0, r} = PacketReader.read_bits(r, 1)
    assert {:ok, 1, _r} = PacketReader.read_bits(r, 1)
  end
end
