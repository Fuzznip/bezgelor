defmodule BezgelorApi.HealthTest do
  @moduledoc "GET /health: listeners, database, zones, alerts (foundation F9)."
  use BezgelorDb.DataCase
  @moduletag no_client_data: :database

  import Plug.Test

  alias BezgelorApi.{Health, Router}
  alias BezgelorWorld.Telemetry.Store
  alias BezgelorWorld.Zone.InstanceSupervisor

  @opts Router.init([])

  defp get_health do
    conn = :get |> conn("/health") |> Router.call(@opts)
    {conn, Jason.decode!(conn.resp_body)}
  end

  setup do
    Store.reset()
    :ok
  end

  test "reports ok with the database up, servers disabled in test and no zones" do
    {conn, body} = get_health()

    assert conn.status == 200
    assert ["application/json" <> _] = Plug.Conn.get_resp_header(conn, "content-type")
    assert body["status"] == "ok"
    assert is_integer(body["uptime_seconds"])

    assert body["database"]["status"] == "up"
    assert is_integer(body["database"]["latency_ms"])

    for name <- ~w(auth realm world) do
      assert body["listeners"][name]["status"] == "disabled"
    end

    assert body["zones"]["count"] == 0
    assert body["zones"]["stalled"] == []

    # Which server instance answers (docs/design/instances.md).
    assert body["realm"]["id"] == BezgelorCore.Realm.id()
    assert body["realm"]["name"] == BezgelorCore.Realm.display_name()
    assert body["alerts"] == []

    # The build the server runs from (BezgelorCore.Build).
    assert body["build"] == BezgelorCore.Build.id()
    assert is_binary(body["build"]) and body["build"] != ""
  end

  test "the build key shows BEZGELOR_BUILD when it is set" do
    System.put_env("BEZGELOR_BUILD", "health-build-1")
    BezgelorCore.Build.reset()

    on_exit(fn ->
      System.delete_env("BEZGELOR_BUILD")
      BezgelorCore.Build.reset()
    end)

    {_conn, body} = get_health()
    assert body["build"] == "health-build-1"
  end

  test "counts running zones and reports the tick numbers" do
    zone_id = System.unique_integer([:positive])
    {:ok, _} = InstanceSupervisor.start_instance(zone_id, 1, %{id: zone_id, name: "Health Zone"})
    on_exit(fn -> InstanceSupervisor.stop_instance(zone_id, 1) end)

    # Wait for the zone's first tick to be recorded.
    deadline = System.monotonic_time(:millisecond) + 2_000
    wait = fn wait ->
      cond do
        Enum.any?(Store.zone_stats(), &(&1.zone_id == zone_id)) -> :ok
        System.monotonic_time(:millisecond) > deadline -> flunk("the zone never ticked")
        true -> Process.sleep(20) && wait.(wait)
      end
    end

    wait.(wait)

    {conn, body} = get_health()
    assert conn.status == 200
    assert body["zones"]["count"] >= 1
    assert is_number(body["zones"]["tick_p95_ms"])
    assert is_number(body["zones"]["tick_lag_ms"])
    assert is_number(body["zones"]["lateness_p95_ms"])
    assert body["zones"]["stalled"] == []
  end

  test "a stalled zone makes the report degraded (still 200)" do
    zone_id = System.unique_integer([:positive])
    {:ok, _} = InstanceSupervisor.start_instance(zone_id, 1, %{id: zone_id, name: "Stalled Zone"})
    on_exit(fn -> InstanceSupervisor.stop_instance(zone_id, 1) end)

    # A tick record that is 60 s old while its process is alive.
    :telemetry.execute([:bezgelor, :zone, :tick, :stop], %{duration: 1}, %{zone_id: zone_id, instance_id: 1})
    [{key, z}] = :ets.lookup(:bezgelor_metrics_zones, {zone_id, 1}) |> Enum.map(&{elem(&1, 0), elem(&1, 1)})
    :ets.insert(:bezgelor_metrics_zones, {key, %{z | updated_ms: z.updated_ms - 60_000}})

    {conn, body} = get_health()
    assert conn.status == 200
    assert body["status"] == "degraded"
    assert "#{zone_id}/1" in body["zones"]["stalled"]
  end

  describe "status/4" do
    @up %{status: "up"}
    @ok_listeners %{world: %{status: "up"}, auth: %{status: "disabled"}}
    @quiet %{stalled: []}

    test "down when the database or an enabled listener is down" do
      assert Health.status(@ok_listeners, %{status: "down"}, @quiet, []) == "down"
      assert Health.status(%{world: %{status: "down"}}, @up, @quiet, []) == "down"
      assert Health.http_status(%{status: "down"}) == 503
    end

    test "degraded with an alert or a stalled zone; ok otherwise" do
      assert Health.status(@ok_listeners, @up, @quiet, [%{rule: :script_errors}]) == "degraded"
      assert Health.status(@ok_listeners, @up, %{stalled: ["1/1"]}, []) == "degraded"
      assert Health.status(@ok_listeners, @up, @quiet, []) == "ok"
      assert Health.http_status(%{status: "degraded"}) == 200
    end
  end

  test "saving player progress: the queue and dropped writes; a dropped write degrades the report" do
    BezgelorDb.WriteBehind.Stats.reset()

    on_exit(fn ->
      BezgelorDb.WriteBehind.Stats.reset()
      BezgelorWorld.Telemetry.Alerts.check_now()
    end)

    BezgelorWorld.Telemetry.Alerts.check_now()
    {_conn, body} = get_health()

    assert %{"queued" => 0, "oldest_ms" => 0, "dropped" => 0, "retried" => 0} =
             body["write_behind"]

    assert is_integer(body["write_behind"]["lag_p95_ms"])

    :telemetry.execute([:bezgelor_db, :write_behind, :dropped], %{count: 1}, %{
      character_id: 42,
      what: "inventory (1 changes)",
      tag: :inventory,
      reason: :disk_full
    })

    BezgelorWorld.Telemetry.Alerts.check_now()
    {conn, body} = get_health()

    assert conn.status == 200
    assert body["status"] == "degraded"
    assert body["write_behind"]["dropped"] == 1
    assert [alert] = Enum.filter(body["alerts"], &(&1["rule"] == "write_behind_dropped"))
    assert alert["message"] =~ "inventory (1 changes) for character 42: :disk_full"
  end

  test "an unreachable database gives 503" do
    Application.put_env(:bezgelor_api, :db_check, fn -> {:error, %RuntimeError{message: "connection refused"}} end)
    on_exit(fn -> Application.delete_env(:bezgelor_api, :db_check) end)

    {conn, body} = get_health()

    assert conn.status == 503
    assert body["status"] == "down"
    assert body["database"]["status"] == "down"
    assert body["database"]["error"] =~ "connection refused"
  end

  test "a database that does not answer in time is down" do
    Application.put_env(:bezgelor_api, :db_check, fn -> Process.sleep(:infinity) end)
    on_exit(fn -> Application.delete_env(:bezgelor_api, :db_check) end)

    {conn, body} = get_health()

    assert conn.status == 503
    assert body["database"]["error"] == "timeout"
  end
end
