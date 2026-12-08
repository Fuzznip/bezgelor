defmodule BezgelorApi.Health do
  @moduledoc """
  The server's health report for `GET /health` (foundation F9).

  Checks:

  - **listeners**: the auth (`:sts_listener`), realm (`:realm_listener`) and
    world (`:world_listener`) Ranch listeners. A server that is switched
    off (`start_server: false`) is `"disabled"`, not down.
  - **database**: `SELECT 1` through `BezgelorDb.Repo`, 1.5 s timeout, with
    the round-trip time.
  - **zones**: running zone instances, players in them, the slowest tick p95
    and the worst tick lag (how long past its 250 ms schedule a zone is; a zone
    that stopped ticking shows as a large lag and is listed under `stalled`).
  - **write_behind**: saving player progress (`BezgelorDb.WriteBehind.Stats`):
    jobs queued now, the age of the oldest, the worst and p95 lag of the last
    5 minutes, retries and dropped writes since start. A lag over the
    threshold or a recent dropped write is an alert (`:write_behind_lag`,
    `:write_behind_dropped`), so the report is `"degraded"`.
  - **alerts**: the active alert rules (`BezgelorWorld.Telemetry.Alerts`).
  - **realm**: which server instance answers (`BezgelorCore.Realm`): id, name and instance label.
  - **build**: the build the server runs from (`BezgelorCore.Build.id/0`): the short git commit, or
    `"unknown"`, or the value of `BEZGELOR_BUILD`; a hot deploy sets it to the commit it loaded.

  Status: `"down"` when the database or an enabled listener is down (HTTP 503),
  `"degraded"` when an alert is active or a zone is stalled (HTTP 200), else
  `"ok"` (HTTP 200).
  """

  alias BezgelorWorld.Telemetry.{Alerts, Store}

  @listeners [
    auth: {:bezgelor_auth, :sts_listener},
    realm: {:bezgelor_realm, :realm_listener},
    world: {:bezgelor_world, :world_listener}
  ]

  @tick_ms 250
  @db_timeout 1_500

  @type report :: %{status: String.t(), http_status: 200 | 503}

  defp realm do
    %{
      id: BezgelorCore.Realm.id(),
      name: BezgelorCore.Realm.display_name(),
      instance: BezgelorCore.Realm.label()
    }
  end

  @doc "Run the checks; the map is what `/health` returns as JSON (`http_status` is not part of the body)."
  @spec report() :: map()
  def report do
    listeners = listeners()
    database = database()
    zones = zones()
    write_behind = write_behind()
    alerts = alerts()

    status = status(listeners, database, zones, alerts)

    %{
      status: status,
      realm: realm(),
      build: BezgelorCore.Build.id(),
      uptime_seconds: div(elem(:erlang.statistics(:wall_clock), 0), 1000),
      listeners: listeners,
      database: database,
      zones: zones,
      write_behind: write_behind,
      alerts: alerts
    }
  end

  @doc "HTTP status for a report."
  @spec http_status(map()) :: 200 | 503
  def http_status(%{status: "down"}), do: 503
  def http_status(_report), do: 200

  @doc false
  def status(listeners, database, zones, alerts) do
    cond do
      database.status != "up" -> "down"
      Enum.any?(listeners, fn {_name, l} -> l.status == "down" end) -> "down"
      alerts != [] or zones.stalled != [] -> "degraded"
      true -> "ok"
    end
  end

  @doc "The listeners: `%{auth: %{status: \"up\" | \"down\" | \"disabled\", port: integer | nil}, ...}`."
  @spec listeners() :: map()
  def listeners do
    Map.new(@listeners, fn {name, {app, ref}} ->
      {name, listener(app, ref)}
    end)
  end

  defp listener(app, ref) do
    if Application.get_env(app, :start_server, true) do
      try do
        case :ranch.get_status(ref) do
          :running -> %{status: "up", port: :ranch.get_port(ref)}
          other -> %{status: "down", port: nil, detail: inspect(other)}
        end
      catch
        _, _ -> %{status: "down", port: nil}
      end
    else
      %{status: "disabled", port: nil}
    end
  end

  @doc "Database reachability and round-trip time."
  @spec database() :: map()
  def database do
    started = System.monotonic_time(:millisecond)

    task = Task.async(db_query())

    case Task.yield(task, @db_timeout + 200) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, _}} ->
        %{status: "up", latency_ms: System.monotonic_time(:millisecond) - started}

      {:ok, {:error, error}} ->
        %{status: "down", error: error |> Exception.message() |> String.slice(0, 200)}

      {:exit, reason} ->
        %{status: "down", error: inspect(reason) |> String.slice(0, 200)}

      nil ->
        %{status: "down", error: "timeout"}
    end
  catch
    kind, reason -> %{status: "down", error: Exception.format_banner(kind, reason) |> String.slice(0, 200)}
  end

  # `config :bezgelor_api, :db_check, fun/0` replaces the query (tests simulate an outage).
  defp db_query do
    Application.get_env(:bezgelor_api, :db_check) ||
      fn -> BezgelorDb.Repo.query("SELECT 1", [], timeout: @db_timeout) end
  end

  @doc "Zone instances: count, players, slowest tick p95, worst tick lag and lateness p95, stalled instances."
  @spec zones() :: map()
  def zones do
    stats = Enum.filter(Store.zone_stats(), &Store.zone_running?/1)
    stalled_after = Keyword.fetch!(Alerts.settings(), :zone_stalled_ms)

    %{
      count: running_count(),
      players: stats |> Enum.map(& &1.players) |> Enum.sum(),
      tick_p95_ms: stats |> Enum.map(& &1.p95_ms) |> Enum.max(fn -> 0.0 end) |> Float.round(2),
      tick_lag_ms:
        stats
        |> Enum.map(&max(&1.age_ms - @tick_ms, 0))
        |> Enum.max(fn -> 0 end),
      lateness_p95_ms: stats |> Enum.map(& &1.lateness_p95_ms) |> Enum.max(fn -> 0.0 end) |> Float.round(2),
      stalled:
        for(z <- stats, z.age_ms > stalled_after, do: "#{z.zone_id}/#{z.instance_id}")
    }
  end

  @doc "Saving player progress: the queue, the lag of the last 5 minutes, retries and dropped writes."
  @spec write_behind() :: map()
  def write_behind do
    s = BezgelorDb.WriteBehind.Stats.snapshot()

    %{
      queued: s.queued,
      oldest_ms: s.oldest_ms,
      lag_p95_ms: s.lag.p95_ms,
      lag_max_ms: s.lag.max_ms,
      retried: s.retried,
      dropped: s.dropped
    }
  catch
    _, _ -> %{}
  end

  defp running_count do
    BezgelorWorld.Zone.InstanceSupervisor.instance_count()
  catch
    _, _ -> 0
  end

  defp alerts do
    for a <- Alerts.active(), do: %{rule: a.rule, severity: a.severity, message: a.message}
  catch
    _, _ -> []
  end
end
