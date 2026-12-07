defmodule BezgelorAuth.Sts.ClosedConnectionTest do
  @moduledoc """
  A client that is already gone when the login server sets its connection up: `:inet.peername/1`
  (and setopts) return `{:error, :einval}`. The connection process used to crash on the match
  (`{:ok, ...} = :inet.peername(socket)`, 447 crash reports in the three days before 1.1.3); it now
  closes quietly.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  # :ranch_tcp, except that the socket is closed as soon as it is handed to the connection, as when
  # the client disconnected between the accept and the connection's setup.
  defmodule ClosingTransport do
    @moduledoc false
    @behaviour :ranch_transport

    for {name, arity} <- :ranch_tcp.module_info(:exports),
        name not in [:module_info, :handshake],
        args = Macro.generate_arguments(arity, __MODULE__) do
      def unquote(name)(unquote_splicing(args)),
        do: :ranch_tcp.unquote(name)(unquote_splicing(args))
    end

    def handshake(socket, timeout), do: handshake(socket, [], timeout)

    def handshake(socket, opts, timeout) do
      {:ok, socket} = :ranch_tcp.handshake(socket, opts, timeout)
      :ok = :ranch_tcp.close(socket)
      {:ok, socket}
    end
  end

  test "a client gone before the connection is set up is closed without a crash" do
    ref = make_ref()

    {:ok, _} =
      :ranch.start_listener(
        ref,
        ClosingTransport,
        %{socket_opts: [port: 0, ip: {127, 0, 0, 1}]},
        BezgelorAuth.Sts.Connection,
        []
      )

    on_exit(fn -> :ranch.stop_listener(ref) end)
    port = :ranch.get_port(ref)

    log =
      capture_log(fn ->
        {:ok, client} =
          :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false, packet: :raw])

        # The server closes its side without serving anything.
        assert {:error, :closed} = :gen_tcp.recv(client, 0, 2_000)
        :gen_tcp.close(client)
        Process.sleep(200)
      end)

    # A crash of the connection process is reported at error level (ranch: "... exit with reason").
    refute log =~ "MatchError"
    refute log =~ "exit with reason"
  end
end
