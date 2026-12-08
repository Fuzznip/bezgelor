defmodule BezgelorPortalWeb.Admin.MetricsDataTest do
  use ExUnit.Case, async: true
  @moduletag :no_client_data

  alias BezgelorPortalWeb.Admin.MetricsData

  defp sample(at, overrides) do
    Map.merge(
      %{
        at: at,
        online: 0,
        counters: %{kills: 0},
        zones: [],
        connections: %{count: 0, total: 0, max: 0},
        packets: %{packets: 0, bytes: 0},
        vm: %{memory_mb: 100.0, processes: 1, run_queue: 0, schedulers: 4}
      },
      Map.new(overrides)
    )
  end

  defp zone(id, p95, players \\ 1), do: %{zone_id: id, instance_id: 1, p95_ms: p95, players: players, queue_len: 0}

  test "tick_p95 has a series per zone with gaps where the zone was absent" do
    history = [
      sample(0, zones: [zone(1, 10.0)]),
      sample(5_000, zones: [zone(1, 20.0), zone(2, 5.0)]),
      sample(10_000, zones: [zone(2, 7.0)])
    ]

    assert [
             %{label: "Zone 1/1", values: [10.0, 20.0, nil], last: 20.0},
             %{label: "Zone 2/1", values: [nil, 5.0, 7.0], last: 7.0}
           ] = MetricsData.tick_p95(history)
  end

  test "tick_lateness_p95 has a series per zone; a sample without lateness is a gap" do
    history = [
      sample(0, zones: [zone(1, 10.0)]),
      sample(5_000, zones: [Map.put(zone(1, 20.0), :lateness_p95_ms, 140.0)]),
      sample(10_000, zones: [Map.put(zone(1, 20.0), :lateness_p95_ms, 12.5)])
    ]

    assert [%{label: "Zone 1/1", values: [nil, 140.0, 12.5], last: 12.5}] = MetricsData.tick_lateness_p95(history)
  end

  test "rate turns cumulative counters into per-minute deltas" do
    history = [
      sample(0, counters: %{kills: 0}),
      sample(30_000, counters: %{kills: 5}),
      sample(60_000, counters: %{kills: 5})
    ]

    assert %{values: [10.0, +0.0], last: +0.0} = MetricsData.rate(history, :kills, "Kills")
  end

  test "packets per second between samples" do
    history = [sample(0, packets: %{packets: 0, bytes: 0}), sample(2_000, packets: %{packets: 500, bytes: 1})]
    assert %{values: [250.0]} = MetricsData.packets_per_second(history)
  end

  test "polylines split on gaps and stay inside the box" do
    series = %{label: "x", values: [1.0, 2.0, nil, 4.0], last: 4.0}
    assert [first, second] = MetricsData.polylines(series, 4, 4.0)

    assert length(String.split(first, " ")) == 2
    assert length(String.split(second, " ")) == 1

    %{width: w, height: h} = MetricsData.box()

    for pair <- String.split(first <> " " <> second, " ") do
      [x, y] = pair |> String.split(",") |> Enum.map(&String.to_float/1)
      assert x >= 0 and x <= w
      assert y >= 0 and y <= h
    end

    # The top of the scale is higher on the page (smaller y) than the bottom.
    assert MetricsData.y(4.0, 4.0) < MetricsData.y(1.0, 4.0)
  end

  test "a single sample is drawn centred; no samples draw nothing" do
    assert [point] = MetricsData.polylines(%{values: [3.0], last: 3.0}, 1, 3.0)
    assert point =~ "160.0,"
    assert MetricsData.polylines(%{values: [], last: nil}, 0, 1) == []
  end

  test "y_max uses a floor and ignores gaps" do
    assert MetricsData.y_max([%{values: [nil, 3]}], 1) == 3
    assert MetricsData.y_max([%{values: [nil]}], 125) == 125
    assert MetricsData.y_max([], 1) == 1
  end

  test "short numbers" do
    assert MetricsData.short(nil) == "-"
    assert MetricsData.short(42) == "42"
    assert MetricsData.short(3.14159) == "3.1"
    assert MetricsData.short(250.4) == "250"
    assert MetricsData.short(12_345) == "12.3k"
    assert MetricsData.short(2_500_000) == "2.5M"
  end
end
