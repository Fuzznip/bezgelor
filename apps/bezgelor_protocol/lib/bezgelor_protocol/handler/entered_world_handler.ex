defmodule BezgelorProtocol.Handler.EnteredWorldHandler do
  @moduledoc """
  ClientEnteredWorld: starts the zone the player goes to, waits until it has loaded, and then
  enters the player (`BezgelorProtocol.Handler.WorldEntryHandler`).

  A zone answers nothing until it has loaded, and a large world takes several seconds. Just after a
  server start the listener is open before the zones have loaded, and the first player into a world
  started on demand arrives before it has too. The entry gives the zone 10 s to answer
  (`BezgelorWorld.Zone.Instance.enter/7`), and the connection ended when loading took longer.

  A zone that answers within a second (every loaded one) is entered at once. Otherwise the
  connection waits without blocking, the player on the loading screen: it answers pings, sees the
  client close and can be kicked, and holds the client's messages (`hold/3`) until the zone reports.
  Then `BezgelorProtocol.Connection` handles ClientEnteredWorld again, and the held messages after it,
  in order (`resume/2`). The same happens when an instance's zone is stopped during the wait (a reset,
  a live event that closes): the player is sent back to where they came from, or enters it anew when
  the server still has the instance. When the zone crashes, takes longer than a minute, or is an
  open world's that ends, the connection is closed. Nothing of the entry has happened by then. A logout that comes due ends the
  wait (`cancel/1`).
  """

  @behaviour BezgelorProtocol.Handler
  @compile {:no_warn_undefined,
            [
              BezgelorWorld.Instances,
              BezgelorWorld.Zone.Instance,
              BezgelorWorld.Zone.InstanceSupervisor
            ]}

  alias BezgelorProtocol.{Connection, ConnectionLimits, Opcode}
  alias BezgelorProtocol.Handler.WorldEntryHandler
  alias BezgelorWorld.Zone.Instance, as: ZoneInstance

  require Logger

  # docs/design/designed-values.md, "Instanced maps (F4) and world entry (F7)".
  @prompt_ms 1_000
  @load_timeout_ms 60_000
  # What a held message takes beside its payload, so that empty ones count too.
  @held_overhead_bytes 64

  @impl true
  def handle(payload, state) do
    with false <- answered_at_once?(state),
         zone_key = zone_key(state.session_data),
         {:ok, zone} <- start_zone(zone_key),
         {:wait, ref} <- loaded(zone) do
      wait = %{
        ref: ref,
        timer: :erlang.start_timer(@load_timeout_ms, self(), :entry_wait),
        zone_key: zone_key,
        since_ms: System.monotonic_time(:millisecond),
        payload: payload,
        held: [],
        held_bytes: 0
      }

      {:ok, put_in(state.session_data[:entry_wait], wait)}
    else
      # Loaded; or not started, which the entry reports.
      _ -> WorldEntryHandler.handle(payload, state)
    end
  end

  # Without a character, or for a map already entered, the entry needs no zone.
  defp answered_at_once?(%{session_data: session} = state) do
    ref = session[:map_entry_ref]

    is_nil(session[:character]) or Connection.ability_entry_expired?(state) or
      (is_reference(ref) and ref == session[:entered_map_entry_ref])
  end

  # As in the entry: where the map entry put the player, or the stored location.
  defp zone_key(session) do
    place = session[:spawn_location] || session[:character]
    {place.world_id, session[:instance_id] || 1}
  end

  defp start_zone({world_id, 1}),
    do: BezgelorWorld.Zone.InstanceSupervisor.get_or_start_instance(world_id, 1)

  defp start_zone(zone_key), do: BezgelorWorld.Instances.ensure_running(zone_key)

  # A zone that ends meanwhile leaves its `:DOWN` for the connection.
  defp loaded(zone) do
    ref = ZoneInstance.notify_loaded(zone)

    receive do
      {:zone_loaded, ^ref} ->
        Process.demonitor(ref, [:flush])
        :ok
    after
      @prompt_ms -> {:wait, ref}
    end
  end

  @doc """
  Keep a message the client sent during the wait. What is kept may take as much room as the
  connection's own buffer.
  """
  @spec hold(map(), non_neg_integer(), binary()) :: {:ok, map()} | {:error, :entry_wait_full}
  def hold(%{session_data: %{entry_wait: wait}} = state, opcode, payload) do
    bytes = wait.held_bytes + byte_size(payload) + @held_overhead_bytes

    if bytes > ConnectionLimits.get(:game, :max_buffer_bytes) do
      {:error, :entry_wait_full}
    else
      wait = %{wait | held: [{opcode, payload} | wait.held], held_bytes: bytes}
      {:ok, put_in(state.session_data[:entry_wait], wait)}
    end
  end

  @doc """
  The zone has loaded, or its instance was stopped: ClientEnteredWorld to handle now, the held messages after
  it, and the state without the wait.
  """
  @spec resume(map(), :loaded | :stopped) :: {message, [message], map()} when message: {non_neg_integer(), binary()}
  def resume(%{session_data: %{entry_wait: wait}} = state, outcome) do
    name = state.session_data.character.name

    case outcome do
      :loaded ->
        Logger.info("'#{name}' waited #{waited_ms(wait)} ms for zone instance #{inspect(wait.zone_key)} to load")

      :stopped ->
        Logger.warning(
          "Zone instance #{inspect(wait.zone_key)} stopped while '#{name}' waited for it to load " <>
            "(#{waited_ms(wait)} ms)"
        )
    end

    {{Opcode.to_integer(:client_entered_world), wait.payload}, Enum.reverse(wait.held), cancel(state)}
  end

  @doc "End the wait, if there is one, and forget the messages held for it."
  @spec cancel(map()) :: map()
  def cancel(%{session_data: %{entry_wait: wait}} = state) do
    Process.demonitor(wait.ref, [:flush])
    :erlang.cancel_timer(wait.timer)
    update_in(state.session_data, &Map.delete(&1, :entry_wait))
  end

  def cancel(state), do: state

  @doc "The zone did not load (it ended, or took too long): say so in the log."
  @spec log_failure(map(), term()) :: :ok
  def log_failure(%{session_data: %{entry_wait: wait} = session}, reason) do
    Logger.error(
      "Closing the connection of '#{session.character.name}': zone instance #{inspect(wait.zone_key)} " <>
        "did not load in #{waited_ms(wait)} ms: #{inspect(reason)}"
    )
  end

  defp waited_ms(wait), do: System.monotonic_time(:millisecond) - wait.since_ms
end
