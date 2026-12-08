defmodule BezgelorWorld.Telemetry.Poller do
  @moduledoc """
  Periodic measurements (`:telemetry_poller`, every 10 s) that turn the
  metrics store's state into events LiveDashboard and any `Telemetry.Metrics`
  reporter can chart. They read the store's ETS tables and process info; they
  never call into a zone.

  Events:

  - `[:bezgelor, :zone, :population]` per zone instance: `players`,
    `creatures`, `queue_len`, `tick_p50_ms`, `tick_p95_ms`, `tick_max_ms`,
    `lateness_p95_ms`, `lateness_max_ms` (how late the ticks started: the
    tick message's wait in the zone's mailbox); metadata `zone_id`,
    `instance_id`.
  - `[:bezgelor, :world, :online]`: `players` (sessions), `zones`.
  - `[:bezgelor, :connection, :queues]`: `count`, `total`, `max` (mailbox
    lengths of the world connections, their send queues).
  - `[:bezgelor, :packet, :totals]`: `packets`, `bytes` sent since start.
  - `[:bezgelor, :vm, :system]`: `process_count`, `port_count`,
    `schedulers_online`, `ets_tables`, `atom_count`, `memory_mb`, `run_queue`.

  Each is emitted through the event stream (`Bezgelor.Events.emit/2`, tier 2:
  `zone.population`, `world.online`, `connection.queues`, `packet.totals`,
  `vm.system`), which fires the same telemetry event and keeps per-minute
  count, mean, min and max in `event_rollups` forever (F12 decision 2). The
  raw samples stay in `Telemetry.Store` for the live charts.
  """

  alias Bezgelor.Events

  alias BezgelorProtocol.PacketStats
  alias BezgelorWorld.Telemetry.Store
  alias BezgelorWorld.WorldManager

  @doc false
  def zones do
    stats = Store.zone_stats()

    for z <- stats do
      Events.emit(:zone_population, %{
        world_id: z.zone_id,
        instance_id: z.instance_id,
        players: z.players,
        creatures: z.creatures,
        queue_len: z.queue_len,
        tick_p50_ms: z.p50_ms,
        tick_p95_ms: z.p95_ms,
        tick_max_ms: z.max_ms,
        lateness_p95_ms: z.lateness_p95_ms,
        lateness_max_ms: z.lateness_max_ms
      })
    end

    Events.emit(:world_online, %{players: online(), zones: length(stats)})
  end

  @doc false
  def connections do
    case Store.latest() do
      %{connections: conn} -> Events.emit(:connection_queues, conn)
      _ -> :ok
    end
  end

  @doc false
  def packets do
    Events.emit(:packet_totals, PacketStats.totals())
  end

  @doc false
  def vm do
    Events.emit(:vm_system, %{
      process_count: :erlang.system_info(:process_count),
      port_count: :erlang.system_info(:port_count),
      schedulers_online: :erlang.system_info(:schedulers_online),
      ets_tables: :erlang.system_info(:ets_count),
      atom_count: :erlang.system_info(:atom_count),
      memory_mb: :erlang.memory(:total) / 1_048_576,
      run_queue: :erlang.statistics(:total_run_queue_lengths)
    })
  end

  defp online do
    WorldManager.session_count()
  catch
    _, _ -> 0
  end
end
