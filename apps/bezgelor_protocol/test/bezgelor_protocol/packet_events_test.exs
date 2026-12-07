defmodule BezgelorProtocol.PacketEventsTest do
  use ExUnit.Case, async: false
  @moduletag :no_client_data

  alias BezgelorProtocol.Handler.{PackedHandler, PackedWorldHandler}
  alias BezgelorProtocol.{Opcode, PacketEvents, PacketRegistry, PacketWriter}

  # A server message: no handler is registered for it.
  @unhandled :server_hello

  setup do
    test = self()
    id = "packet-events-test-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      id,
      [:bezgelor, :packet, :unhandled],
      fn _event, _measurements, meta, _ ->
        if self() == test, do: send(test, {:unhandled, meta.opcode})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
  end

  test "ranked rows keep their order and lose the messages that have a handler now" do
    refute PacketRegistry.lookup(@unhandled)
    assert PacketRegistry.lookup(:client_encrypted)

    rows = [
      %{opcode: "client_encrypted", connections: 9},
      %{opcode: "server_hello", connections: 5},
      %{opcode: "no_longer_in_the_table", connections: 1}
    ]

    assert [
             %{opcode: "server_hello", connections: 5, id: 0x0003},
             %{opcode: "no_longer_in_the_table", id: nil}
           ] = PacketEvents.still_unhandled(rows)
  end

  test "a message inside ClientPacked with no handler is recorded" do
    inner = inner_packet(@unhandled)
    payload = <<byte_size(inner) + 4::little-32, inner::binary>>

    assert {:ok, _} = PackedHandler.handle(payload, state())
    assert_received {:unhandled, @unhandled}
  end

  test "a message inside ClientPackedWorld with no handler is recorded" do
    inner = inner_packet(@unhandled)

    payload =
      PacketWriter.new()
      |> PacketWriter.write_bits(11, 5)
      |> PacketWriter.flush_bits()
      |> PacketWriter.write_uint32(byte_size(inner) + 4)
      |> PacketWriter.write_bytes(inner)
      |> PacketWriter.to_binary()

    assert {:ok, _} = PackedWorldHandler.handle(payload, state())
    assert_received {:unhandled, @unhandled}
  end

  defp state, do: %{connection_type: :world, session_data: %{}}

  defp inner_packet(opcode), do: <<Opcode.to_integer(opcode)::little-16, 0, 0>>
end
