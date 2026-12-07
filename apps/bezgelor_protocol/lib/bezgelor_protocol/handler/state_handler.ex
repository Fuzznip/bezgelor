defmodule BezgelorProtocol.Handler.StateHandler do
  @moduledoc """
  Handles message 0x0000 (NexusForever's `State`) found inside a wrapper.

  A bare 0x0000 is the network layer's ping, which `BezgelorProtocol.Connection`
  answers with a bare pong before any handler runs. The client's ping sender
  writes it bare, so this handler sees a 0x0000 only from inside ClientEncrypted
  or ClientPacked, where the client does not send one. It is ignored.
  """

  @behaviour BezgelorProtocol.Handler

  require Logger

  @impl true
  def handle(_payload, state) do
    Logger.debug("StateHandler: received ClientState (ignored)")
    {:ok, state}
  end
end
