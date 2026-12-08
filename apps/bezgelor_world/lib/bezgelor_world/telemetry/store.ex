defmodule BezgelorWorld.Telemetry.Store do
  @moduledoc """
  In-memory metrics the portal reads without LiveDashboard (foundation F9).

  Three ETS tables, all owned by this process and written by the telemetry
  handlers it attaches (in the emitting process: an `:ets.update_counter/4`
  or an insert, nothing that waits):

  - **counters**: monotonic totals of the gameplay events (`counter_names/0`).
  - **zones**: the latest stop event of each zone's tick (players, creatures,
    message queue length, last tick duration) and a ring of the last 256 tick
    durations per zone, from which p50/p95/max are computed; beside it a ring
    of the last 256 tick latenesses (how long after its due time a tick
    started), from which the lateness p95/max are computed. A tick whose
    lateness is unknown adds no lateness sample.
  - **history**: a ring buffer of samples, one every `:metrics_sample_ms`
    (default 5 s, `config :bezgelor_world, :metrics_sample_ms`), 360 of them
    (30 minutes). A sample holds the cumulative counters, the per-zone tick
    statistics, the online count, connection queues, packet totals and VM
    numbers. The metrics page polls `history/1`; rates are differences of
    cumulative counters.

  Readers never call the GenServer: they read the tables directly, so a
  busy sampler cannot slow the portal and the portal cannot slow the zones.
  """

  use GenServer

  require Logger

  alias BezgelorProtocol.PacketStats
  alias BezgelorWorld.WorldManager

  @zones :bezgelor_metrics_zones
  @counters :bezgelor_metrics_counters
  @ring :bezgelor_metrics_ring
  @history :bezgelor_metrics_history

  @ring_size 256
  @history_size 360
  @default_sample_ms 5_000
  @stale_ms 30_000
  # Past this many sessions the connection-queue scan samples the first ones only.
  @max_connection_scan 5_000

  # event -> {counter, measurement key or nil (count events)}. The gameplay events
  # are the event stream's (Bezgelor.Events.Taxonomy): emit/2 fires them.
  @counter_events %{
    [:bezgelor, :session, :world_entered] => {:logins, nil},
    [:bezgelor, :chat, :message] => {:chat_lines, nil},
    [:bezgelor, :combat, :cast] => {:casts, nil},
    [:bezgelor, :spell, :effect, :unhandled] => {:unhandled_effects, nil},
    [:bezgelor, :combat, :damage_dealt] => {:damage, :amount},
    [:bezgelor, :combat, :damage_taken] => {:damage_taken, :amount},
    [:bezgelor, :quest, :completed] => {:quests_completed, nil},
    [:bezgelor, :combat, :kill] => {:kills, nil},
    [:bezgelor, :combat, :death] => {:deaths, nil},
    [:bezgelor, :loot, :drop] => {:loot_drops, :count},
    [:bezgelor, :mail, :sent] => {:mail_sent, nil},
    [:bezgelor, :mail, :admin_sent] => {:mail_sent, :count},
    [:bezgelor, :duel, :started] => {:duels, nil},
    [:bezgelor, :script, :error] => {:script_errors, nil}
  }

  @attached Map.keys(@counter_events) ++
              [
                [:bezgelor, :zone, :tick, :stop],
                [:bezgelor, :zone, :tick, :exception]
              ]

  @counter_names (Map.values(@counter_events) |> Enum.map(&elem(&1, 0)) |> Enum.uniq()) ++
                   [:damage_hits, :zone_ticks, :tick_errors]

  @handler_id "bezgelor-metrics-store"

  # -- API --------------------------------------------------------------------------

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "The counter names, all present in `counters/0` (zero until the first event)."
  @spec counter_names() :: [atom()]
  def counter_names, do: Enum.uniq(@counter_names)

  @doc "Cumulative totals since the store started, as `%{name => integer}`."
  @spec counters() :: %{atom() => non_neg_integer()}
  def counters do
    base = Map.new(counter_names(), &{&1, 0})

    @counters
    |> :ets.tab2list()
    |> Enum.reduce(base, fn {name, n}, acc -> Map.put(acc, name, n) end)
  rescue
    ArgumentError -> Map.new(counter_names(), &{&1, 0})
  end

  @doc """
  Per-zone tick statistics from the ring, as a list of maps with `zone_id`,
  `instance_id`, `players`, `creatures`, `queue_len`, `ticks` (total),
  `samples` (in the ring), `last_ms`, `p50_ms`, `p95_ms`, `max_ms`,
  `age_ms` (since the last tick; a healthy zone is under 250), and the tick
  lateness: `lateness_samples`, `lateness_p95_ms`, `lateness_max_ms` (0.0
  with no samples).
  """
  @spec zone_stats() :: [map()]
  def zone_stats do
    now = System.monotonic_time(:millisecond)

    @zones
    |> :ets.tab2list()
    |> Enum.map(fn {{zone_id, instance_id} = key, z} ->
      durations = ring_durations(key, z.ticks)
      {p50, p95, max} = percentiles(durations)
      late = ring_values(key, late_count(key), &{:late, &1})
      {_, late_p95, late_max} = percentiles(late)

      %{
        zone_id: zone_id,
        instance_id: instance_id,
        players: z.players,
        creatures: z.creatures,
        queue_len: z.queue_len,
        ticks: z.ticks,
        samples: length(durations),
        last_ms: z.last_us / 1000,
        p50_ms: p50 / 1000,
        p95_ms: p95 / 1000,
        max_ms: max / 1000,
        age_ms: now - z.updated_ms,
        lateness_samples: length(late),
        lateness_p95_ms: late_p95 / 1000,
        lateness_max_ms: late_max / 1000
      }
    end)
    |> Enum.sort_by(&{&1.zone_id, &1.instance_id})
  rescue
    ArgumentError -> []
  end

  @doc """
  Whether the zone instance process of a `zone_stats/0` entry is alive (a zone
  that was closed leaves its statistics behind for a while).
  """
  @spec zone_running?(map()) :: boolean()
  def zone_running?(%{zone_id: zone_id, instance_id: instance_id}) do
    Registry.lookup(BezgelorWorld.ZoneRegistry, {zone_id, instance_id}) != []
  rescue
    ArgumentError -> false
  end

  @doc "Take a sample now (the sampler does this on its timer; tests and the first page load use it)."
  @spec sample_now() :: map()
  def sample_now, do: GenServer.call(__MODULE__, :sample_now)

  @doc "The last `n` samples, oldest first."
  @spec history(pos_integer()) :: [map()]
  def history(n \\ @history_size) do
    @history
    |> :ets.tab2list()
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
    |> Enum.take(-n)
  rescue
    ArgumentError -> []
  end

  @doc "The newest sample, or `nil` before the first."
  @spec latest() :: map() | nil
  def latest, do: List.last(history(1))

  @doc "Forget every counter, zone and sample (tests)."
  @spec reset() :: :ok
  def reset, do: GenServer.call(__MODULE__, :reset)

  @doc """
  Per-minute rate of a counter over the last `seconds` of history (default
  60), or `nil` with fewer than two samples in the window.
  """
  @spec rate_per_minute([map()], atom(), pos_integer()) :: float() | nil
  def rate_per_minute(history, counter, seconds \\ 60) do
    case List.last(history) do
      nil ->
        nil

      last ->
        window = Enum.filter(history, &(&1.at >= last.at - seconds * 1000))

        case window do
          [first | _] when first.at < last.at ->
            delta = Map.get(last.counters, counter, 0) - Map.get(first.counters, counter, 0)
            delta * 60_000 / (last.at - first.at)

          _ ->
            nil
        end
    end
  end

  # -- telemetry handlers (run in the emitting process) ---------------------------------

  @doc false
  def handle_event([:bezgelor, :zone, :tick, :stop], %{duration: duration}, meta, _config) do
    key = {meta.zone_id, meta.instance_id}
    us = System.convert_time_unit(duration, :native, :microsecond)
    ticks = :ets.update_counter(@ring, {key, :n}, 1, {{key, :n}, 0})
    :ets.insert(@ring, {{key, rem(ticks - 1, @ring_size)}, us})

    case Map.get(meta, :lateness_us) do
      late when is_integer(late) ->
        n = :ets.update_counter(@ring, {key, :late_n}, 1, {{key, :late_n}, 0})
        :ets.insert(@ring, {{key, {:late, rem(n - 1, @ring_size)}}, max(late, 0)})

      _unknown ->
        :ok
    end

    :ets.insert(
      @zones,
      {key,
       %{
         players: Map.get(meta, :players, 0),
         creatures: Map.get(meta, :creatures, 0),
         queue_len: Map.get(meta, :queue_len, 0),
         ticks: ticks,
         last_us: us,
         updated_ms: System.monotonic_time(:millisecond)
       }}
    )

    bump(:zone_ticks, 1)
  rescue
    ArgumentError -> :ok
  end

  def handle_event([:bezgelor, :zone, :tick, :exception], _m, _meta, _config), do: bump(:tick_errors, 1)

  def handle_event([:bezgelor, :combat, :damage_dealt], %{amount: amount}, _meta, _config) do
    bump(:damage_hits, 1)
    bump(:damage, amount)
  end

  def handle_event(event, measurements, _meta, _config) do
    case @counter_events do
      %{^event => {counter, nil}} -> bump(counter, 1)
      %{^event => {counter, key}} -> bump(counter, measurements |> Map.get(key, 1) |> trunc())
      _ -> :ok
    end
  end

  defp bump(name, n) do
    :ets.update_counter(@counters, name, n, {name, 0})
    :ok
  rescue
    ArgumentError -> :ok
  end

  # -- GenServer ------------------------------------------------------------------------

  @impl true
  def init(opts) do
    :ets.new(@zones, [:set, :public, :named_table, read_concurrency: true, write_concurrency: true])
    :ets.new(@counters, [:set, :public, :named_table, read_concurrency: true, write_concurrency: true])
    :ets.new(@ring, [:set, :public, :named_table, write_concurrency: true])
    :ets.new(@history, [:ordered_set, :public, :named_table, read_concurrency: true])

    interval =
      Keyword.get(opts, :sample_ms) ||
        Application.get_env(:bezgelor_world, :metrics_sample_ms, @default_sample_ms)

    :telemetry.attach_many(@handler_id, @attached, &__MODULE__.handle_event/4, nil)
    Process.send_after(self(), :sample, interval)
    Logger.metadata(service: :metrics)
    {:ok, %{interval: interval}}
  end

  @impl true
  def terminate(_reason, _state) do
    :telemetry.detach(@handler_id)
    :ok
  end

  @impl true
  def handle_call(:sample_now, _from, state), do: {:reply, take_sample(), state}

  def handle_call(:reset, _from, state) do
    Enum.each([@zones, @counters, @ring, @history], &:ets.delete_all_objects/1)
    {:reply, :ok, state}
  end

  @impl true
  def handle_info(:sample, state) do
    Process.send_after(self(), :sample, state.interval)
    take_sample()
    {:noreply, state}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  # -- sampling -------------------------------------------------------------------------

  defp take_sample do
    prune_stale_zones()
    at = System.system_time(:millisecond)

    sample = %{
      at: at,
      counters: counters(),
      zones: zone_stats(),
      online: online_players(),
      connections: connection_queues(),
      packets: PacketStats.totals(),
      vm: vm()
    }

    :ets.insert(@history, {at, sample})
    trim_history()
    sample
  end

  defp trim_history do
    excess = :ets.info(@history, :size) - @history_size

    if excess > 0 do
      Enum.reduce(1..excess, :ets.first(@history), fn _, key ->
        next = :ets.next(@history, key)
        :ets.delete(@history, key)
        next
      end)
    end

    :ok
  end

  # A zone instance that stopped ticking (closed, crashed) leaves the table
  # after a while; a live zone ticks every 250 ms.
  defp prune_stale_zones do
    cutoff = System.monotonic_time(:millisecond) - @stale_ms

    for {key, %{updated_ms: updated}} <- :ets.tab2list(@zones), updated < cutoff do
      :ets.delete(@zones, key)
      :ets.match_delete(@ring, {{key, :_}, :_})
      :ets.delete(@ring, {key, :n})
    end

    :ok
  end

  defp ring_durations(key, ticks), do: ring_values(key, ticks, & &1)

  # The ring entries of `key` (slot -> ring key by `slot_key`), at most @ring_size.
  # The lateness entries `{key, {:late, slot}}` and counter `{key, :late_n}` match
  # `{{key, :_}, :_}`, so pruning a zone removes them with its durations.
  defp ring_values(key, count, slot_key) do
    for slot <- 0..(min(count, @ring_size) - 1)//1, [us] <- [safe_lookup_ring(key, slot_key.(slot))], do: us
  end

  defp safe_lookup_ring(key, slot) do
    case :ets.lookup(@ring, {key, slot}) do
      [{_, us}] -> [us]
      [] -> []
    end
  end

  defp late_count(key) do
    case :ets.lookup(@ring, {key, :late_n}) do
      [{_, n}] -> n
      [] -> 0
    end
  end

  @doc false
  def percentiles([]), do: {0, 0, 0}

  def percentiles(durations) do
    sorted = Enum.sort(durations)
    n = length(sorted)
    {nearest(sorted, n, 0.50), nearest(sorted, n, 0.95), List.last(sorted)}
  end

  defp nearest(sorted, n, p), do: Enum.at(sorted, max(ceil(p * n) - 1, 0))

  defp online_players do
    WorldManager.session_count()
  catch
    _, _ -> 0
  end

  # The send queue of a connection is its mailbox: every packet to the client
  # is a message to that process.
  defp connection_queues do
    pids =
      try do
        WorldManager.list_sessions()
        |> Enum.take(@max_connection_scan)
        |> Enum.map(fn {_account, session} -> session.connection_pid end)
      catch
        _, _ -> []
      end

    lens =
      for pid <- pids, is_pid(pid), {:message_queue_len, n} <- [Process.info(pid, :message_queue_len)], do: n

    %{count: length(lens), total: Enum.sum(lens), max: Enum.max(lens, fn -> 0 end)}
  end

  defp vm do
    %{
      memory_mb: :erlang.memory(:total) / 1_048_576,
      processes: :erlang.system_info(:process_count),
      run_queue: :erlang.statistics(:total_run_queue_lengths),
      schedulers: :erlang.system_info(:schedulers_online)
    }
  end
end
