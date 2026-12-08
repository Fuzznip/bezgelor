defmodule BezgelorWorld.Telemetry.Observe do
  @moduledoc """
  The few instrumentation helpers the hot paths call (foundation F9).

  Everything here is cheap on purpose: a span is two `:telemetry.execute/3`
  calls and one `System.monotonic_time/0`; a gauge read (`Process.info/2`)
  is a few hundred nanoseconds. Nothing allocates per packet.

  ## Events

  | Event | Measurements | Metadata |
  |---|---|---|
  | `[:bezgelor, :zone, :tick, :start / :stop / :exception]` | span: `system_time` / `duration` | start: `zone_id`, `instance_id`; stop: also `players`, `creatures`, `queue_len`, `lateness_us` |
  | `[:bezgelor, :zone, :creature_tick, :start / :stop / :exception]` | span | start: `zone_id`; stop: `casts` |

  The zone tick is the 250 ms `{:creature_tick, n, due_us}` message of
  `BezgelorWorld.Zone.Instance` (creature AI, auras, regeneration, scripts,
  loot): the whole handler is the "zone tick" span, and the creature AI step
  inside it (`Zone.Creatures.tick/4`) is the "creature tick" span.

  The span's duration is the tick's execution time only. `lateness_us` is the
  other half: how long after its due time (the monotonic microsecond carried in
  the message) the tick started, which is the time the tick message waited in
  the zone's mailbox behind other work. `nil` when unknown (the old
  `{:creature_tick, n}` form, which tests still send).
  """

  @doc """
  Run a zone tick (`fun` returns the GenServer reply `{:noreply, state}`) inside
  the `[:bezgelor, :zone, :tick]` span. The stop event carries the zone's
  population, its message queue length and the tick's lateness in microseconds
  (`nil` when unknown), which the metrics store keeps.
  """
  @spec zone_tick(map(), integer() | nil, (-> {:noreply, map()})) :: {:noreply, map()}
  def zone_tick(%{zone_id: zone_id, instance_id: instance_id}, lateness_us, fun) when is_function(fun, 0) do
    :telemetry.span([:bezgelor, :zone, :tick], %{zone_id: zone_id, instance_id: instance_id}, fn ->
      {:noreply, new_state} = reply = fun.()
      {reply, new_state |> stop_metadata(zone_id, instance_id) |> Map.put(:lateness_us, lateness_us)}
    end)
  end

  @doc "`zone_tick/3` with the lateness unknown."
  @spec zone_tick(map(), (-> {:noreply, map()})) :: {:noreply, map()}
  def zone_tick(state, fun) when is_function(fun, 0), do: zone_tick(state, nil, fun)

  @doc """
  Run the creature AI step of a tick (`fun` returns `{zone_creatures, casts}`)
  inside the `[:bezgelor, :zone, :creature_tick]` span.
  """
  @spec creature_tick(non_neg_integer(), (-> {term(), list()})) :: {term(), list()}
  def creature_tick(zone_id, fun) when is_function(fun, 0) do
    :telemetry.span([:bezgelor, :zone, :creature_tick], %{zone_id: zone_id}, fn ->
      {_zone_creatures, casts} = result = fun.()
      {result, %{zone_id: zone_id, casts: length(casts)}}
    end)
  end

  defp stop_metadata(state, zone_id, instance_id) do
    {:message_queue_len, queue_len} = Process.info(self(), :message_queue_len)

    %{
      zone_id: zone_id,
      instance_id: instance_id,
      players: player_count(state),
      creatures: creature_count(state),
      queue_len: queue_len
    }
  end

  defp player_count(%{players: %MapSet{} = players}), do: MapSet.size(players)
  defp player_count(_state), do: 0

  defp creature_count(%{zone_creatures: %{creatures: creatures}}) when is_map(creatures),
    do: map_size(creatures)

  defp creature_count(_state), do: 0
end
