defmodule BezgelorPortalWeb.Admin.TradesLive do
  @moduledoc """
  The player-to-player trade log (`trades.view`): the `trade.*` events of the
  game event stream (`BezgelorWorld.Trade`), newest first, with the items and
  credits of each completed trade, and the trades in progress right now.
  Filter by character (id or name), outcome and trade id. Read only: a trade
  that is stuck closes itself (idle timeout), and every exchange is atomic
  (`BezgelorDb.Trades`), so there is nothing to undo here; the item and
  currency movements are also in the event explorer, as `item.*` and
  `currency.*` events with source or sink `trade`.
  """
  use BezgelorPortalWeb, :live_view

  alias Bezgelor.Events.Query
  alias BezgelorDb.Characters
  alias BezgelorWorld.Portal

  @per_page 50
  @filter_keys ~w(character outcome trade)
  @outcomes ~w(completed cancelled refused declined started)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: :timer.send_interval(5_000, self(), :refresh_active)

    {:ok,
     assign(socket,
       page_title: "Trades",
       outcomes: @outcomes,
       params: %{},
       rows: [],
       names: %{},
       cursor: nil,
       cursors: [],
       notice: nil,
       active: Portal.list_active_trades()
     ), layout: {BezgelorPortalWeb.Layouts, :admin}}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    params = Map.take(params, @filter_keys)
    {:noreply, socket |> assign(params: params, cursors: []) |> load(nil)}
  end

  @impl true
  def handle_event("filter", form, socket) do
    params = form |> Map.take(@filter_keys) |> Enum.reject(fn {_k, v} -> v in [nil, ""] end) |> Map.new()
    {:noreply, push_patch(socket, to: ~p"/admin/trades?#{params}")}
  end

  def handle_event("older", _params, socket) do
    {:noreply, socket |> assign(cursors: [socket.assigns.cursor | socket.assigns.cursors]) |> load(socket.assigns.cursor)}
  end

  def handle_event("newest", _params, socket), do: {:noreply, socket |> assign(cursors: []) |> load(nil)}

  @impl true
  def handle_info(:refresh_active, socket), do: {:noreply, assign(socket, active: Portal.list_active_trades())}

  defp load(socket, before) do
    case filters(socket.assigns.params) do
      {:ok, filters} ->
        rows = Query.list(filters, limit: @per_page, before: before)
        last = List.last(rows)

        assign(socket,
          rows: rows,
          names: names(rows, socket.assigns.active),
          notice: nil,
          cursor: if(length(rows) == @per_page and last, do: {last.occurred_at, last.id})
        )

      {:error, message} ->
        assign(socket, rows: [], cursor: nil, notice: message)
    end
  end

  @doc false
  # The event-stream filters of the URL params.
  def filters(params) do
    with {:ok, character} <- character(params["character"]),
         {:ok, trade} <- int(params["trade"]),
         {:ok, types} <- types(params["outcome"]) do
      {:ok, %{types: types, involving: character, subject_type: if(trade, do: "trade"), subject_id: trade}}
    end
  end

  defp types(v) when v in [nil, ""], do: {:ok, Enum.map(@outcomes, &"trade.#{&1}")}
  defp types(v) when v in @outcomes, do: {:ok, ["trade.#{v}"]}
  defp types(v), do: {:error, "Not an outcome: #{v}"}

  defp int(v) when v in [nil, ""], do: {:ok, nil}

  defp int(v) do
    case Integer.parse(v) do
      {n, ""} -> {:ok, n}
      _ -> {:error, "Not a number: #{v}"}
    end
  end

  defp character(v) when v in [nil, ""], do: {:ok, nil}

  defp character(v) do
    case Integer.parse(v) do
      {n, ""} ->
        {:ok, n}

      _ ->
        case Characters.get_character_by_name(v) do
          %{id: id} -> {:ok, id}
          nil -> {:error, "No character named #{v}"}
        end
    end
  end

  defp names(rows, active) do
    ids =
      Enum.flat_map(rows, &[&1.character_id | &1.participant_character_ids || []]) ++
        Enum.flat_map(active, &[&1.a.character_id, &1.b.character_id])

    ids |> Enum.reject(&is_nil/1) |> Enum.uniq() |> Characters.names_by_id()
  end

  # -- rendering helpers -------------------------------------------------------------

  defp name(names, id), do: Map.get(names, id, "c#{id}")

  defp outcome("trade.completed"), do: {"Completed", "badge-success"}
  defp outcome("trade.cancelled"), do: {"Cancelled", "badge-warning"}
  defp outcome("trade.refused"), do: {"Refused", "badge-error"}
  defp outcome("trade.declined"), do: {"Declined", "badge-ghost"}
  defp outcome("trade.started"), do: {"Opened", "badge-info"}
  defp outcome(type), do: {type, ""}

  defp item_name(id) do
    with {:ok, item} <- BezgelorData.Store.get(:items, id),
         name when is_binary(name) <- BezgelorData.text_or_nil(Map.get(item, :name_text_id, 0)) do
      name
    else
      _ -> "Item #{id}"
    end
  end

  defp items(list) when is_list(list) and list != [] do
    Enum.map_join(list, ", ", fn [id, quantity] -> "#{quantity} x #{item_name(id)}" end)
  end

  defp items(_), do: "nothing"

  defp credits(0), do: nil
  defp credits(n) when is_integer(n), do: "#{n} credits"
  defp credits(_), do: nil

  # What the row says, from the event's data.
  defp summary(%{type: "trade.completed", data: d}, names) do
    out = [items(d["items_out"]), credits(d["credits_out"])] |> Enum.reject(&(&1 in [nil, "nothing"]))
    inn = [items(d["items_in"]), credits(d["credits_in"])] |> Enum.reject(&(&1 in [nil, "nothing"]))

    "gave #{if out == [], do: "nothing", else: Enum.join(out, " and ")}, " <>
      "got #{if inn == [], do: "nothing", else: Enum.join(inn, " and ")} " <>
      "(#{d["duration_s"] || 0} s open)#{target(d, names)}"
  end

  defp summary(%{type: "trade.cancelled", data: d}, names),
    do: "#{d["reason"]} in phase #{d["phase"]}#{by(d, names)}#{target(d, names)}"

  defp summary(%{type: "trade.refused", data: d}, names),
    do: "#{d["reason"]}#{if d["blame_character_id"], do: " (#{name(names, d["blame_character_id"])})"}#{target(d, names)}"

  defp summary(%{type: "trade.declined", data: d}, names),
    do: "#{d["reason"]}#{target(d, names)}"

  defp summary(%{data: d}, names), do: String.trim(target(d, names))

  defp by(%{"by_character_id" => id}, names) when is_integer(id), do: ", by #{name(names, id)}"
  defp by(_, _), do: ""

  defp target(%{"target_character_id" => id}, names) when is_integer(id), do: " with #{name(names, id)}"
  defp target(_, _), do: ""

  defp offer(%{items: items, credits: credits}) do
    parts = Enum.map(items, &"#{&1.quantity} x #{item_name(&1.item_id)}") ++ if(credits > 0, do: ["#{credits} credits"], else: [])
    if parts == [], do: "nothing yet", else: Enum.join(parts, ", ")
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div>
        <h1 class="text-2xl font-bold">Trades</h1>
        <p class="text-base-content/70">
          Player-to-player trades from the event stream (UTC). Each exchange is one database
          transaction, so a trade either happened in full or not at all. Item and credit
          movements: <.link navigate={~p"/admin/event-stream?type=item.acquired"} class="link">item.acquired</.link>
          and <.link navigate={~p"/admin/event-stream?type=currency.changed"} class="link">currency.changed</.link>
          with source or sink <code>trade</code>.
        </p>
      </div>

      <div class="card bg-base-100 shadow">
        <div class="card-body">
          <h2 class="card-title">In progress</h2>
          <p :if={@active == []} id="no-active" class="text-base-content/50">No trades in progress</p>
          <table :if={@active != []} id="active-trades" class="table table-sm">
            <thead>
              <tr><th>Trade</th><th>Phase</th><th>Initiator offers</th><th>Target offers</th></tr>
            </thead>
            <tbody>
              <tr :for={t <- @active} id={"active-#{t.trade_id}"}>
                <td class="font-mono text-xs">{t.trade_id}</td>
                <td><span class="badge badge-sm">{t.phase}</span></td>
                <td>
                  <.link navigate={~p"/admin/characters/#{t.a.character_id}"} class="link">{t.a.name}</.link>:
                  {offer(t.a)}{if t.a.committed?, do: " (locked)"}
                </td>
                <td>
                  <.link navigate={~p"/admin/characters/#{t.b.character_id}"} class="link">{t.b.name}</.link>:
                  {offer(t.b)}{if t.b.committed?, do: " (locked)"}
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>

      <form method="post" id="trade-filter" phx-submit="filter" class="card bg-base-100 shadow">
        <div class="card-body flex flex-row flex-wrap gap-3 items-end">
          <label class="form-control">
            <span class="label-text">Character (id or name)</span>
            <input name="character" value={@params["character"]} class="input input-bordered input-sm w-40" />
          </label>
          <label class="form-control">
            <span class="label-text">Outcome</span>
            <select name="outcome" class="select select-bordered select-sm">
              <option value="">All</option>
              <option :for={o <- @outcomes} value={o} selected={@params["outcome"] == o}>{o}</option>
            </select>
          </label>
          <label class="form-control">
            <span class="label-text">Trade id</span>
            <input name="trade" value={@params["trade"]} class="input input-bordered input-sm w-44" />
          </label>
          <button class="btn btn-primary btn-sm">Filter</button>
          <.link patch={~p"/admin/trades"} class="btn btn-ghost btn-sm">Clear</.link>
        </div>
      </form>

      <div :if={@notice} id="trade-notice" class="alert alert-warning">{@notice}</div>

      <div class="card bg-base-100 shadow overflow-x-auto">
        <table id="trade-rows" class="table table-sm">
          <thead>
            <tr><th>Time</th><th>Outcome</th><th>Initiator</th><th>Target</th><th>What happened</th><th>Trade</th></tr>
          </thead>
          <tbody>
            <tr :if={@rows == []}>
              <td colspan="6" class="text-center text-base-content/50">No trades</td>
            </tr>
            <tr :for={row <- @rows} id={"trade-event-#{row.id}"}>
              <td class="whitespace-nowrap font-mono text-xs">{Calendar.strftime(row.occurred_at, "%Y-%m-%d %H:%M:%S")}</td>
              <td>
                <% {label, style} = outcome(row.type) %>
                <span class={"badge badge-sm #{style}"}>{label}</span>
              </td>
              <td class="text-xs">
                <.link :if={row.character_id} navigate={~p"/admin/characters/#{row.character_id}"} class="link">
                  {name(@names, row.character_id)}
                </.link>
              </td>
              <td class="text-xs">
                <span :for={id <- row.participant_character_ids || []}>
                  <.link navigate={~p"/admin/characters/#{id}"} class="link">{name(@names, id)}</.link>
                </span>
              </td>
              <td class="text-xs">{summary(row, @names)}</td>
              <td class="font-mono text-xs">
                <.link :if={row.subject_id} patch={~p"/admin/trades?#{%{trade: row.subject_id}}"} class="link">{row.subject_id}</.link>
              </td>
            </tr>
          </tbody>
        </table>
      </div>

      <div class="flex gap-2">
        <button :if={@cursors != []} id="newest" class="btn btn-sm" phx-click="newest">Newest</button>
        <button :if={@cursor} id="older" class="btn btn-sm" phx-click="older">Older</button>
      </div>
    </div>
    """
  end
end
