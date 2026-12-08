defmodule BezgelorPortalWeb.Admin.MetricsData do
  @moduledoc """
  Pure shaping of `BezgelorWorld.Telemetry.Store` samples into chart series
  and SVG points for `/admin/metrics`.

  A *series* is `%{label: String.t(), values: [number | nil], last: number | nil}`;
  `nil` is a gap (the zone was not ticking in that sample).
  """

  @width 320
  @height 96
  @pad_x 6
  @pad_top 14
  @pad_bottom 6

  @doc "SVG viewBox size and padding, for the chart component."
  def box, do: %{width: @width, height: @height}

  @doc "Players online, one series."
  @spec online([map()]) :: [map()]
  def online(history), do: [series("Players online", Enum.map(history, & &1.online))]

  @doc "Tick p95 in ms, one series per zone instance seen in the window."
  @spec tick_p95([map()]) :: [map()]
  def tick_p95(history), do: per_zone(history, & &1.p95_ms)

  @doc """
  Tick lateness p95 in ms (how long after its due time a tick started: its
  wait in the zone's mailbox), one series per zone instance; a sample from
  before lateness was recorded is a gap.
  """
  @spec tick_lateness_p95([map()]) :: [map()]
  def tick_lateness_p95(history), do: per_zone(history, &Map.get(&1, :lateness_p95_ms))

  @doc "Players per zone instance."
  @spec zone_players([map()]) :: [map()]
  def zone_players(history), do: per_zone(history, & &1.players)

  @doc "Zone process message queue length per instance."
  @spec zone_queues([map()]) :: [map()]
  def zone_queues(history), do: per_zone(history, & &1.queue_len)

  defp per_zone(history, fun) do
    history
    |> Enum.flat_map(fn s -> Enum.map(s.zones, &{&1.zone_id, &1.instance_id}) end)
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.map(fn {zone, instance} = key ->
      values =
        Enum.map(history, fn s ->
          case Enum.find(s.zones, &({&1.zone_id, &1.instance_id} == key)) do
            nil -> nil
            z -> fun.(z)
          end
        end)

      series("Zone #{zone}/#{instance}", values)
    end)
  end

  @doc """
  A counter as events per minute between consecutive samples (the first
  sample has no predecessor and is dropped).
  """
  @spec rate([map()], atom(), String.t()) :: map()
  def rate(history, counter, label) do
    values =
      history
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.map(fn [a, b] ->
        dt = b.at - a.at

        if dt > 0,
          do: max(Map.get(b.counters, counter, 0) - Map.get(a.counters, counter, 0), 0) * 60_000 / dt,
          else: nil
      end)

    series(label, values)
  end

  @doc "A value of each sample's VM numbers or connection queues, e.g. `gauge(history, [:vm, :memory_mb], \"Memory MB\")`."
  @spec gauge([map()], [atom()], String.t()) :: map()
  def gauge(history, path, label), do: series(label, Enum.map(history, &get_in(&1, path)))

  @doc "Packets sent per second between consecutive samples."
  @spec packets_per_second([map()]) :: map()
  def packets_per_second(history) do
    values =
      history
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.map(fn [a, b] ->
        dt = b.at - a.at
        if dt > 0, do: max(b.packets.packets - a.packets.packets, 0) * 1000 / dt, else: nil
      end)

    series("Packets/s", values)
  end

  defp series(label, values) do
    %{label: label, values: values, last: values |> Enum.reverse() |> Enum.find(&(not is_nil(&1)))}
  end

  @doc "The largest value over the series (and `floor`), for a shared y scale."
  @spec y_max([map()], number()) :: number()
  def y_max(series, floor \\ 1) do
    series
    |> Enum.flat_map(& &1.values)
    |> Enum.reject(&is_nil/1)
    |> Enum.max(fn -> 0 end)
    |> max(floor)
  end

  @doc """
  SVG polyline `points` strings for a series: one string per run of
  consecutive non-gap values (a gap splits the line).
  """
  @spec polylines(map(), non_neg_integer(), number()) :: [String.t()]
  def polylines(%{values: values}, count, y_max) do
    values
    |> Enum.with_index()
    |> Enum.chunk_by(fn {v, _} -> is_nil(v) end)
    |> Enum.reject(fn [{v, _} | _] -> is_nil(v) end)
    |> Enum.map(fn run ->
      Enum.map_join(run, " ", fn {v, i} -> "#{fmt(x(i, count))},#{fmt(y(v, y_max))}" end)
    end)
  end

  @doc "The y coordinate of a value (also used for threshold lines)."
  @spec y(number(), number()) :: float()
  def y(value, y_max) do
    inner = @height - @pad_top - @pad_bottom
    @pad_top + (1 - min(value / y_max, 1)) * inner
  end

  defp x(_i, count) when count <= 1, do: @width / 2
  defp x(i, count), do: @pad_x + i * (@width - 2 * @pad_x) / (count - 1)

  defp fmt(n), do: :erlang.float_to_binary(n * 1.0, decimals: 1)

  @doc "A short number for chart labels and tables: `1234.5 -> \"1.2k\"`, `3.14159 -> \"3.1\"`."
  @spec short(number() | nil) :: String.t()
  def short(nil), do: "-"
  def short(n) when is_integer(n) and abs(n) < 10_000, do: Integer.to_string(n)
  def short(n) when abs(n) >= 1_000_000, do: "#{Float.round(n / 1_000_000, 1)}M"
  def short(n) when abs(n) >= 10_000, do: "#{Float.round(n / 1_000, 1)}k"
  def short(n) when is_float(n) and abs(n) >= 100, do: Integer.to_string(round(n))
  def short(n) when is_float(n), do: :erlang.float_to_binary(n, decimals: 1)
end
