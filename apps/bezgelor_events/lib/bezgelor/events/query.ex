defmodule Bezgelor.Events.Query do
  @moduledoc """
  Reading the stream back: the portal's event explorer, timelines, CSV
  export, the dashboards and the player's own view. Queries only, through
  the indexes of the migration (BRIN on time; character, account, type, IP
  hash; GIN on participants).

  Filters (`list/2`, `count/1`, `stream_rows/2`), all optional:

  - `:types` (list of type strings) or `:type`; `:category`;
  - `:character_id` (the actor), `:involving` (a character id or a list:
    actor **or** participant), `:account_id`;
  - `:from`, `:to` (`DateTime`); `:subject_type`, `:subject_id`;
  - `:ip_hash`; `:world_id`; `:visibility` (`:player` keeps the
    player-visible types only).

  Pages are keyset pages, newest first: pass the last row's
  `{occurred_at, id}` as `before:`.
  """

  import Ecto.Query

  alias BezgelorDb.Repo
  alias Bezgelor.Events.Schema.{DebugEvent, GameEvent}
  alias Bezgelor.Events.Taxonomy

  @default_limit 50
  @max_export 100_000

  # -- explorer ---------------------------------------------------------------------

  @doc "A page of events, newest first. Options: `:limit` (50), `:before` (`{occurred_at, id}`)."
  @spec list(map() | keyword(), keyword()) :: [GameEvent.t()]
  def list(filters, opts \\ []) do
    limit = min(Keyword.get(opts, :limit, @default_limit), 1000)

    filters
    |> base()
    |> before(Keyword.get(opts, :before))
    |> order_by([e], desc: e.occurred_at, desc: e.id)
    |> limit(^limit)
    |> Repo.all()
  end

  @doc "How many events match (capped at `cap`, default 10 000, to keep it cheap)."
  @spec count(map() | keyword(), pos_integer()) :: non_neg_integer()
  def count(filters, cap \\ 10_000) do
    sub = filters |> base() |> select([e], e.id) |> limit(^cap)
    Repo.aggregate(subquery(sub), :count)
  end

  @doc """
  Every matching row (newest first, at most #{@max_export}), passed to `fun`
  inside one transaction, for a streamed export. Returns `fun`'s result.
  """
  @spec stream_rows(map() | keyword(), (Enumerable.t() -> term())) :: {:ok, term()} | {:error, term()}
  def stream_rows(filters, fun) do
    query = filters |> base() |> order_by([e], desc: e.occurred_at, desc: e.id) |> limit(@max_export)
    Repo.transaction(fn -> query |> Repo.stream(max_rows: 1000) |> fun.() end, timeout: :infinity)
  end

  @csv_columns ~w(occurred_at type category account_id character_id participant_character_ids world_id world_zone_id instance_id subject_type subject_id amount ip_hash data)a

  @doc "The CSV header and a row as iodata (staff export: IP hashes included, raw IPs never)."
  @spec csv_header() :: iodata()
  def csv_header, do: [Enum.map_join(@csv_columns, ",", &Atom.to_string/1), "\r\n"]

  @spec csv_row(GameEvent.t() | map()) :: iodata()
  def csv_row(row) do
    [Enum.map_join(@csv_columns, ",", &csv_field(Map.get(row, &1))), "\r\n"]
  end

  @doc false
  def csv_field(nil), do: ""
  def csv_field(%DateTime{} = d), do: DateTime.to_iso8601(d)
  def csv_field(list) when is_list(list), do: csv_field(Enum.join(list, " "))
  def csv_field(map) when is_map(map), do: map |> Jason.encode!() |> csv_field()

  def csv_field(v) do
    s = to_string(v)
    # Quote, and neutralise a leading formula character for spreadsheets.
    s = if String.starts_with?(s, ["=", "+", "-", "@"]) and not numeric?(s), do: "'" <> s, else: s
    if String.contains?(s, [",", "\"", "\n", "\r"]), do: ["\"", String.replace(s, "\"", "\"\""), "\""], else: s
  end

  defp numeric?(s), do: match?({_, ""}, Float.parse(s))

  defp base(filters) do
    Enum.reduce(Map.new(filters), from(e in GameEvent), &filter/2)
  end

  defp filter({_k, nil}, q), do: q
  defp filter({_k, ""}, q), do: q
  defp filter({_k, []}, q), do: q
  defp filter({:type, t}, q), do: where(q, [e], e.type == ^t)
  defp filter({:types, ts}, q), do: where(q, [e], e.type in ^ts)
  defp filter({:category, c}, q), do: where(q, [e], e.category == ^to_string(c))
  defp filter({:character_id, id}, q), do: where(q, [e], e.character_id == ^id)
  defp filter({:account_id, id}, q), do: where(q, [e], e.account_id == ^id)
  defp filter({:world_id, id}, q), do: where(q, [e], e.world_id == ^id)
  defp filter({:subject_type, s}, q), do: where(q, [e], e.subject_type == ^s)
  defp filter({:subject_id, id}, q), do: where(q, [e], e.subject_id == ^id)
  defp filter({:ip_hash, h}, q), do: where(q, [e], e.ip_hash == ^h)
  defp filter({:from, t}, q), do: where(q, [e], e.occurred_at >= ^t)
  defp filter({:to, t}, q), do: where(q, [e], e.occurred_at < ^t)
  defp filter({:visibility, :player}, q), do: where(q, [e], e.type in ^Taxonomy.player_types())
  defp filter({:involving, id}, q) when is_integer(id), do: filter({:involving, [id]}, q)

  defp filter({:involving, ids}, q) when is_list(ids),
    do: where(q, [e], e.character_id in ^ids or fragment("? && ?", e.participant_character_ids, type(^ids, {:array, :integer})))

  defp filter({:player, %{account_id: account_id, character_ids: ids}}, q) do
    # A player's own data: events of their characters (actor or participant), and their
    # account's own character-less events (logins, account currencies, unlocks).
    where(
      q,
      [e],
      e.type in ^Taxonomy.player_types() and
        (e.character_id in ^ids or fragment("? && ?", e.participant_character_ids, type(^ids, {:array, :integer})) or
           (e.account_id == ^account_id and is_nil(e.character_id)))
    )
  end

  defp filter(_other, q), do: q

  defp before(q, nil), do: q

  defp before(q, {%DateTime{} = at, id}),
    do: where(q, [e], e.occurred_at < ^at or (e.occurred_at == ^at and e.id < ^id))

  # -- debug tier ---------------------------------------------------------------------

  @doc "A character's recent debug rows, newest first."
  @spec debug_rows(integer(), keyword()) :: [DebugEvent.t()]
  def debug_rows(character_id, opts \\ []) do
    limit = Keyword.get(opts, :limit, 100)

    from(d in DebugEvent, where: d.character_id == ^character_id, order_by: [desc: d.occurred_at, desc: d.id], limit: ^limit)
    |> maybe_type(Keyword.get(opts, :type))
    |> Repo.all()
  end

  defp maybe_type(q, nil), do: q
  defp maybe_type(q, t), do: where(q, [d], d.type == ^t)

  # -- dashboards (history; live numbers stay in F9's in-memory ring) ------------------

  @doc """
  Players online over time from the `world.online` rollups: per `bucket`
  (`"hour"` or `"day"`), the mean and the peak. `[%{at, avg, max}]`.
  """
  @spec population(DateTime.t(), DateTime.t(), String.t()) :: [map()]
  def population(from, to, bucket \\ "hour") do
    b = bucket!(bucket)

    sql(
      """
      SELECT date_trunc('#{b}', minute) AS at, sum(sum) / nullif(sum(count), 0) AS avg, max(max) AS max
      FROM event_rollups
      WHERE type = 'world.online' AND field = 'players' AND minute >= $1 AND minute < $2
      GROUP BY 1 ORDER BY 1
      """,
      [from, to]
    )
  end

  # Buckets are interpolated into SQL (date_trunc's unit must be one grouping
  # expression), so only these are accepted.
  defp bucket!(b) when b in ["minute", "hour", "day"], do: b

  defp sql(query, params) do
    %{columns: cols, rows: rows} = Repo.query!(query, params)
    keys = Enum.map(cols, &String.to_atom/1)
    Enum.map(rows, fn row -> keys |> Enum.zip(row) |> Map.new() end)
  end

  @doc "Quest funnel: accepted, completed and abandoned per quest, most accepted first."
  @spec quest_funnel(DateTime.t(), DateTime.t(), pos_integer()) :: [map()]
  def quest_funnel(from, to, limit \\ 25) do
    from(e in GameEvent,
      where: e.type in ["quest.accepted", "quest.completed", "quest.abandoned"],
      where: e.occurred_at >= ^from and e.occurred_at < ^to and not is_nil(e.subject_id),
      group_by: e.subject_id,
      select: %{
        quest_id: e.subject_id,
        accepted: filter(count(e.id), e.type == "quest.accepted"),
        completed: filter(count(e.id), e.type == "quest.completed"),
        abandoned: filter(count(e.id), e.type == "quest.abandoned")
      },
      order_by: [desc: filter(count(e.id), e.type == "quest.accepted")],
      limit: ^limit
    )
    |> Repo.all()
  end

  @doc """
  Currency sources and sinks: per currency and reason, the total gained or
  spent and how many changes. `involving` limits it to some characters.
  """
  @spec economy(DateTime.t(), DateTime.t(), [integer()] | nil) :: [map()]
  def economy(from, to, character_ids \\ nil) do
    q =
      from(e in GameEvent,
        where: e.type == "currency.changed" and e.occurred_at >= ^from and e.occurred_at < ^to,
        group_by: [e.subject_id, fragment("coalesce(?->>'source', ?->>'sink')", e.data, e.data), fragment("sign(?)", e.amount)],
        select: %{
          currency_id: e.subject_id,
          reason: fragment("coalesce(?->>'source', ?->>'sink')", e.data, e.data),
          direction: fragment("CASE WHEN sign(?) > 0 THEN 'source' ELSE 'sink' END", e.amount),
          total: sum(e.amount),
          changes: count(e.id)
        },
        order_by: [desc: fragment("abs(sum(?))", e.amount)]
      )

    q = if character_ids, do: where(q, [e], e.character_id in ^character_ids), else: q
    Repo.all(q)
  end

  @doc """
  Commodity exchange trades (`market.trade`) per `bucket` (`"minute"`, `"hour"`,
  `"day"`): `[%{at, trades, units, volume, avg_price, low, high}]`, oldest
  first. `item_id` limits it to one commodity. The marketplace page's volume
  and price charts.
  """
  @spec market_trades(DateTime.t(), DateTime.t(), String.t(), integer() | nil) :: [map()]
  def market_trades(from, to, bucket \\ "hour", item_id \\ nil) do
    b = bucket!(bucket)

    sql(
      """
      SELECT date_trunc('#{b}', occurred_at) AS at, count(*) AS trades,
             sum((data->>'quantity')::bigint) AS units, sum(amount) AS volume,
             sum(amount)::float8 / nullif(sum((data->>'quantity')::bigint), 0) AS avg_price,
             min((data->>'unit_price')::bigint) AS low, max((data->>'unit_price')::bigint) AS high
      FROM game_events
      WHERE type = 'market.trade' AND occurred_at >= $1 AND occurred_at < $2
        AND ($3::bigint IS NULL OR subject_id = $3)
      GROUP BY 1 ORDER BY 1
      """,
      [from, to, item_id]
    )
  end

  @doc """
  The commodities traded most in a range: `[%{item_id, trades, units, volume}]`,
  by volume (credits), at most `limit`.
  """
  @spec market_top_items(DateTime.t(), DateTime.t(), pos_integer()) :: [map()]
  def market_top_items(from, to, limit \\ 10) do
    sql(
      """
      SELECT subject_id AS item_id, count(*) AS trades, sum((data->>'quantity')::bigint) AS units, sum(amount) AS volume
      FROM game_events
      WHERE type = 'market.trade' AND occurred_at >= $1 AND occurred_at < $2 AND subject_id IS NOT NULL
      GROUP BY 1 ORDER BY sum(amount) DESC NULLS LAST LIMIT $3
      """,
      [from, to, limit]
    )
  end

  @doc """
  Marketplace activity in a range: the count and the credits of each `market.*`
  type that moved credits, and the fees destroyed by `kind`:
  `%{types: [%{type, count, amount}], fees: [%{kind, count, amount}]}`.
  """
  @spec market_activity(DateTime.t(), DateTime.t()) :: map()
  def market_activity(from, to) do
    types =
      sql(
        """
        SELECT type, count(*) AS count, coalesce(sum(amount), 0) AS amount
        FROM game_events
        WHERE type LIKE 'market.%' AND occurred_at >= $1 AND occurred_at < $2
        GROUP BY type ORDER BY type
        """,
        [from, to]
      )

    fees =
      sql(
        """
        SELECT data->>'kind' AS kind, count(*) AS count, coalesce(sum(amount), 0) AS amount
        FROM game_events
        WHERE type = 'market.fee' AND occurred_at >= $1 AND occurred_at < $2
        GROUP BY 1 ORDER BY 3 DESC
        """,
        [from, to]
      )

    %{types: types, fees: fees}
  end

  @doc """
  Client messages that arrived without a handler (`packet.unhandled`), per
  opcode and server: `[%{opcode, server, connections, accounts, last_seen}]`,
  most connections first. The event is written once per opcode per
  connection, so `connections` counts connections, not messages. `accounts`
  counts the signed-in accounts among them.
  """
  @spec unhandled_messages(DateTime.t(), DateTime.t()) :: [map()]
  def unhandled_messages(from, to) do
    from(e in GameEvent,
      where: e.type == "packet.unhandled" and e.occurred_at >= ^from and e.occurred_at < ^to,
      group_by: [fragment("?->>'opcode'", e.data), fragment("?->>'server'", e.data)],
      select: %{
        opcode: fragment("?->>'opcode'", e.data),
        server: fragment("?->>'server'", e.data),
        connections: count(e.id),
        accounts: count(e.account_id, :distinct),
        last_seen: max(e.occurred_at)
      },
      order_by: [
        desc: count(e.id),
        desc: count(e.account_id, :distinct),
        asc: fragment("?->>'opcode'", e.data)
      ]
    )
    |> Repo.all()
  end

  @doc "Zone activity: events and distinct characters per world (activity, not position)."
  @spec zone_activity(DateTime.t(), DateTime.t(), pos_integer()) :: [map()]
  def zone_activity(from, to, limit \\ 25) do
    from(e in GameEvent,
      where: e.occurred_at >= ^from and e.occurred_at < ^to and not is_nil(e.world_id),
      where: e.category in ["progression", "combat", "content", "session", "economy"],
      group_by: e.world_id,
      select: %{
        world_id: e.world_id,
        events: count(e.id),
        characters: count(e.character_id, :distinct),
        kills: filter(count(e.id), e.type == "combat.kill"),
        deaths: filter(count(e.id), e.type == "combat.death"),
        quests: filter(count(e.id), e.type == "quest.completed")
      },
      order_by: [desc: count(e.id)],
      limit: ^limit
    )
    |> Repo.all()
  end

  @doc """
  Per-minute rollups summed per `bucket` (`"minute"`, `"hour"`, `"day"`) for a
  scope: `[%{at, type, field, count, sum, max}]`. `types` e.g. the combat
  rollups; `scope`/`scope_key` e.g. `"global"`/`""` or `"character"`/`"42"`
  (`nil`: every key of the scope).
  """
  @spec rollups([String.t()], String.t(), String.t() | nil, DateTime.t(), DateTime.t(), String.t()) :: [map()]
  def rollups(types, scope, scope_key, from, to, bucket \\ "hour") do
    b = bucket!(bucket)

    sql(
      """
      SELECT date_trunc('#{b}', minute) AS at, type, field, sum(count) AS count, sum(sum) AS sum, max(max) AS max
      FROM event_rollups
      WHERE type = ANY($1) AND scope = $2 AND ($3::text IS NULL OR scope_key = $3) AND minute >= $4 AND minute < $5
      GROUP BY 1, 2, 3 ORDER BY 1, 2
      """,
      [types, scope, scope_key, from, to]
    )
  end

  @doc "Zone tick performance per zone instance and `bucket`: mean and worst of each field."
  @spec performance(DateTime.t(), DateTime.t(), String.t()) :: [map()]
  def performance(from, to, bucket \\ "hour") do
    b = bucket!(bucket)

    sql(
      """
      SELECT date_trunc('#{b}', minute) AS at, scope_key AS zone, field,
             sum(sum) / nullif(sum(count), 0) AS avg, max(max) AS max
      FROM event_rollups
      WHERE type = 'zone.population'
        AND field IN ('tick_p95_ms', 'tick_max_ms', 'lateness_p95_ms', 'lateness_max_ms', 'players')
        AND minute >= $1 AND minute < $2
      GROUP BY 1, 2, 3 ORDER BY 1, 2
      """,
      [from, to]
    )
  end

  @doc "Counts per type for a filter set (the explorer's summary)."
  @spec type_counts(map() | keyword()) :: [{String.t(), non_neg_integer()}]
  def type_counts(filters) do
    filters
    |> base()
    |> group_by([e], e.type)
    |> select([e], {e.type, count(e.id)})
    |> order_by([e], desc: count(e.id))
    |> Repo.all()
  end
end
