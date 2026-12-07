defmodule BezgelorProtocol.ConnectionPingTest do
  @moduledoc """
  The client's network-layer ping: a bare frame with message id 0x0000 and a one-byte
  number, sent on the realm and the world connection. The server answers at once with a
  bare 0x0001 frame carrying the same byte, never inside ServerRealmEncrypted. Without
  the answer the client sends no further ping and its latency stays at zero.
  """
  use ExUnit.Case
  @moduletag :no_client_data
  @moduletag :capture_log

  alias BezgelorProtocol.{Connection, Framing, TcpListener}

  # What the client writes: u32 length (the whole frame, 7 bytes), u16 id 0x0000, the number.
  defp ping(sequence), do: <<7, 0, 0, 0, 0x00, 0x00, sequence>>
  # The answer it expects: the same frame with id 0x0001.
  defp pong(sequence), do: <<7, 0, 0, 0, 0x01, 0x00, sequence>>

  for connection_type <- [:world, :auth] do
    describe "#{connection_type} connection" do
      setup do
        name = :"test_ping_listener_#{unquote(connection_type)}"

        {:ok, _} =
          TcpListener.start_link(
            port: 0,
            handler: Connection,
            name: name,
            handler_opts: [connection_type: unquote(connection_type)]
          )

        on_exit(fn -> TcpListener.stop(name) end)

        {:ok, socket} =
          :gen_tcp.connect(~c"localhost", TcpListener.get_port(name), [:binary, active: false])

        # The ServerHello comes first (wrapped on the world connection).
        {[_hello], <<>>} = recv_frames(socket, <<>>)
        %{socket: socket}
      end

      test "a ping is answered with a bare pong carrying its number", %{socket: socket} do
        for sequence <- [0, 1, 2, 19] do
          :ok = :gen_tcp.send(socket, ping(sequence))
          assert {:ok, pong(sequence)} == :gen_tcp.recv(socket, 7, 2_000)
        end
      end

      test "a ping whose body is not one byte gets no answer and the connection stays up",
           %{socket: socket} do
        :ok = :gen_tcp.send(socket, <<8, 0, 0, 0, 0x00, 0x00, 4, 5>>)
        :ok = :gen_tcp.send(socket, ping(6))
        assert {:ok, pong(6)} == :gen_tcp.recv(socket, 7, 2_000)
      end
    end
  end

  defp recv_frames(socket, buffer) do
    {:ok, data} = :gen_tcp.recv(socket, 0, 5_000)

    case Framing.parse_packets(buffer <> data) do
      {:ok, [], rest} -> recv_frames(socket, rest)
      {:ok, frames, rest} -> {frames, rest}
    end
  end
end
