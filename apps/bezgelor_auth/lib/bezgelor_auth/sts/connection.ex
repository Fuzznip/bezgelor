defmodule BezgelorAuth.Sts.Connection do
  @moduledoc """
  STS protocol connection handler.

  Handles the STS/1.0 protocol for WildStar client authentication.
  Uses Ranch for TCP connection management.
  """

  use GenServer
  require Logger

  alias BezgelorAuth.Sts.{Packet, Session, Handler}

  @behaviour :ranch_protocol

  defstruct [
    :socket,
    :transport,
    :buffer,
    :session,
    :client_addr
  ]

  # Ranch protocol callback
  @impl :ranch_protocol
  def start_link(ref, transport, opts) do
    pid = :proc_lib.spawn_link(__MODULE__, :ranch_init, [{ref, transport, opts}])
    {:ok, pid}
  end

  @impl GenServer
  def init(_), do: {:stop, :not_used}

  @doc false
  def ranch_init({ref, transport, _opts}) do
    {:ok, socket} = :ranch.handshake(ref)

    # A client that connects and closes at once (it gave up, or a port probe) leaves nothing to
    # serve: setopts/peername return {:error, :einval}. Exit quietly instead of crashing, as the
    # realm and world listeners do (BezgelorProtocol.Connection.ranch_init/1).
    with :ok <- transport.setopts(socket, [{:active, :once}, {:packet, :raw}, :binary]),
         {:ok, {client_ip, client_port}} <- :inet.peername(socket) do
      start_session(socket, transport, client_ip, client_port)
    else
      {:error, reason} ->
        Logger.debug("[STS] Connection closed before setup: #{inspect(reason)}")
        transport.close(socket)
        :ok
    end
  end

  defp start_session(socket, transport, client_ip, client_port) do
    client_addr = "#{:inet.ntoa(client_ip)}:#{client_port}"

    Logger.info("[STS] New connection from #{client_addr}")
    Bezgelor.Events.emit(:session_connected, %{server: :auth, ip: client_ip})

    state = %__MODULE__{
      socket: socket,
      transport: transport,
      buffer: <<>>,
      session: %{Session.new() | client_ip: client_ip},
      client_addr: client_addr
    }

    :gen_server.enter_loop(__MODULE__, [], state)
  end

  @impl GenServer
  def handle_info({:tcp, socket, data}, %{socket: socket, buffer: buffer} = state) do
    state.transport.setopts(socket, [{:active, :once}])

    # RC4 is a stream cipher: decrypt each chunk once, on arrival, so the
    # buffer always holds plaintext (a request split across reads, or two in
    # one read, then parses correctly).
    {data, session} = Session.decrypt(state.session, data)
    state = %{state | buffer: buffer <> data, session: session}

    case process_buffer(state) do
      {:ok, state} ->
        {:noreply, state}

      {:error, reason} ->
        Logger.warning("[STS] Error processing request: #{inspect(reason)}")
        {:stop, :normal, state}
    end
  end

  def handle_info({:tcp_closed, socket}, %{socket: socket} = state) do
    Logger.debug("[STS] Connection closed by client (#{state.client_addr})")
    {:stop, :normal, state}
  end

  def handle_info({:tcp_error, socket, reason}, %{socket: socket} = state) do
    Logger.warning("[STS] TCP error: #{inspect(reason)} (#{state.client_addr})")
    {:stop, :normal, state}
  end

  # Process buffer for complete packets
  defp process_buffer(state) do
    case Packet.parse_request(state.buffer) do
      {:ok, packet, remaining} ->
        Logger.info("[STS] Recv: #{packet.method} #{packet.uri} (#{byte_size(packet.body)} bytes) from #{state.client_addr}")

        start_time = System.monotonic_time(:microsecond)
        {response, new_session, init_encryption} = Handler.handle(packet, state.session)
        elapsed_ms = (System.monotonic_time(:microsecond) - start_time) / 1000

        Logger.info("[STS] #{packet.uri} processed in #{Float.round(elapsed_ms, 2)}ms (#{state.client_addr})")

        # Encrypt the response whenever a cipher is already running. The one
        # exception is the FIRST KeyData reply (it is what arms the cipher, so
        # nothing is running yet). A restarted login on a connection that already
        # completed one is different: the client still decrypts with the old
        # stream until it has read the new KeyData reply, so that reply must go
        # out under the old cipher too, and only then is the new key armed.
        # Sending it in plaintext made the client drop the connection ("login
        # service not available") and reconnect.
        {response_to_send, new_session} =
          if response && Session.encryption_enabled?(new_session) do
            Session.encrypt(new_session, response)
          else
            {response, new_session}
          end

        # Send response
        send_result =
          if response_to_send do
            Logger.debug("[STS] Sending response for #{packet.uri}")
            state.transport.send(state.socket, response_to_send)
          else
            Logger.debug("[STS] No response for #{packet.uri}")
            :ok
          end

        case send_result do
          :ok ->
            # Initialize encryption AFTER sending the response (for KeyData)
            new_session =
              if init_encryption do
                Logger.debug("[STS] Enabling RC4 encryption")
                Session.init_encryption(new_session)
              else
                new_session
              end

            state = %{state | buffer: remaining, session: new_session}

            # Continue processing if there's more data
            if byte_size(remaining) > 0 do
              process_buffer(state)
            else
              {:ok, state}
            end

          {:error, reason} ->
            {:error, {:send_failed, reason}}
        end

      {:incomplete, _} ->
        {:ok, state}

      {:error, reason} ->
        {:error, reason}
    end
  end
end
