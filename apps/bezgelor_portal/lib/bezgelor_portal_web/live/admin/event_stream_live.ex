defmodule BezgelorPortalWeb.Admin.EventStreamLive do
  @moduledoc """
  The event explorer (F12, `stream.view`): every tier-1 event of the game
  event stream, filtered by type, category, character (actor or
  participant), account, IP hash and time, newest first, in keyset pages.
  `stream.export` adds the CSV export of the same filter
  (`BezgelorPortalWeb.EventStreamExportController`, audited as
  `stream.export`).
  """
  use BezgelorPortalWeb, :live_view

  alias BezgelorDb.Authorization
  alias Bezgelor.Events.{Query, Taxonomy}

  @per_page 50
  @filter_keys ~w(type category character account ip_hash from to)

  @impl true
  def mount(_params, _session, socket) do
    account = socket.assigns.current_account

    {:ok,
     assign(socket,
       page_title: "Event Stream",
       can_export: Authorization.has_permission?(account, "stream.export"),
       types: Taxonomy.all() |> Enum.filter(&(&1.tier == :event)) |> Enum.map(& &1.type),
       categories: Taxonomy.categories(),
       params: %{},
       rows: [],
       cursor: nil,
       cursors: [],
       counts: [],
       notice: nil,
       expanded: nil
     ), layout: {BezgelorPortalWeb.Layouts, :admin}}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    params = Map.take(params, @filter_keys)
    {:noreply, socket |> assign(params: params, cursors: [], expanded: nil) |> load(nil)}
  end

  @impl true
  def handle_event("filter", form, socket) do
    params = form |> Map.take(@filter_keys) |> Enum.reject(fn {_k, v} -> v in [nil, ""] end) |> Map.new()
    {:noreply, push_patch(socket, to: ~p"/admin/event-stream?#{params}")}
  end

  def handle_event("older", _params, socket) do
    {:noreply, socket |> assign(cursors: [socket.assigns.cursor | socket.assigns.cursors]) |> load(socket.assigns.cursor)}
  end

  def handle_event("newest", _params, socket), do: {:noreply, socket |> assign(cursors: []) |> load(nil)}

  def handle_event("expand", %{"id" => id}, socket) do
    id = String.to_integer(id)
    {:noreply, assign(socket, expanded: if(socket.assigns.expanded == id, do: nil, else: id))}
  end

  defp load(socket, before) do
    case filters(socket.assigns.params) do
      {:ok, filters} ->
        rows = Query.list(filters, limit: @per_page, before: before)
        last = List.last(rows)

        assign(socket,
          rows: rows,
          notice: nil,
          cursor: if(length(rows) == @per_page and last, do: {last.occurred_at, last.id}),
          counts: if(before == nil, do: Query.type_counts(Map.put(filters, :from, filters[:from] || day_ago())), else: socket.assigns.counts)
        )

      {:error, message} ->
        assign(socket, rows: [], cursor: nil, counts: [], notice: message)
    end
  end

  defp day_ago, do: DateTime.add(DateTime.utc_now(), -86_400, :second)

  @doc false
  # The query filters of the URL params (shared with the export controller).
  def filters(params) do
    with {:ok, character} <- character(params["character"]),
         {:ok, account} <- int(params["account"]),
         {:ok, from} <- time(params["from"]),
         {:ok, to} <- time(params["to"]) do
      {:ok,
       %{
         type: blank(params["type"]),
         category: blank(params["category"]),
         involving: character,
         account_id: account,
         ip_hash: blank(params["ip_hash"]),
         from: from,
         to: to
       }}
    end
  end

  defp blank(v) when v in [nil, ""], do: nil
  defp blank(v), do: v

  defp int(v) when v in [nil, ""], do: {:ok, nil}

  defp int(v) do
    case Integer.parse(v) do
      {n, ""} -> {:ok, n}
      _ -> {:error, "Not a number: #{v}"}
    end
  end

  # A character id, or a name.
  defp character(v) when v in [nil, ""], do: {:ok, nil}

  defp character(v) do
    case Integer.parse(v) do
      {n, ""} ->
        {:ok, n}

      _ ->
        case BezgelorDb.Characters.get_character_by_name(v) do
          %{id: id} -> {:ok, id}
          nil -> {:error, "No character named #{v}"}
        end
    end
  end

  defp time(v) when v in [nil, ""], do: {:ok, nil}

  defp time(v) do
    cond do
      match?({:ok, _, _}, DateTime.from_iso8601(v)) ->
        {:ok, elem(DateTime.from_iso8601(v), 1)}

      match?({:ok, _}, NaiveDateTime.from_iso8601(v <> if(String.length(v) == 16, do: ":00", else: ""))) ->
        {:ok, naive} = NaiveDateTime.from_iso8601(v <> if(String.length(v) == 16, do: ":00", else: ""))
        {:ok, DateTime.from_naive!(naive, "Etc/UTC")}

      match?({:ok, _}, Date.from_iso8601(v)) ->
        {:ok, DateTime.new!(Date.from_iso8601!(v), ~T[00:00:00])}

      true ->
        {:error, "Not a date: #{v}"}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div class="flex items-center justify-between">
        <div>
          <h1 class="text-2xl font-bold">Event Stream</h1>
          <p class="text-base-content/70">
            Every player and game-system event, metadata only (UTC). Dashboards: <.link navigate={~p"/admin/insights"} class="link">Insights</.link>,
            <.link navigate={~p"/admin/abuse"} class="link">Abuse</.link>, <.link navigate={~p"/admin/event-stream/debug"} class="link">Debug recording</.link>.
          </p>
        </div>
        <a
          :if={@can_export}
          id="export-csv"
          href={~p"/admin/event-stream/export?#{@params}"}
          class="btn btn-outline btn-sm"
        >
          <.icon name="hero-document-arrow-down" class="size-4" /> Export CSV
        </a>
      </div>

      <form method="post" id="stream-filter" phx-submit="filter" class="card bg-base-100 shadow">
        <div class="card-body flex flex-row flex-wrap gap-3 items-end">
          <label class="form-control">
            <span class="label-text">Type</span>
            <select name="type" class="select select-bordered select-sm">
              <option value="">All</option>
              <option :for={t <- @types} value={t} selected={@params["type"] == t}>{t}</option>
            </select>
          </label>
          <label class="form-control">
            <span class="label-text">Category</span>
            <select name="category" class="select select-bordered select-sm">
              <option value="">All</option>
              <option :for={c <- @categories} value={c} selected={@params["category"] == to_string(c)}>{c}</option>
            </select>
          </label>
          <label class="form-control">
            <span class="label-text">Character (id or name)</span>
            <input name="character" value={@params["character"]} class="input input-bordered input-sm w-40" />
          </label>
          <label class="form-control">
            <span class="label-text">Account id</span>
            <input name="account" value={@params["account"]} class="input input-bordered input-sm w-28" />
          </label>
          <label class="form-control">
            <span class="label-text">IP hash</span>
            <input name="ip_hash" value={@params["ip_hash"]} class="input input-bordered input-sm w-40" />
          </label>
          <label class="form-control">
            <span class="label-text">From</span>
            <input type="datetime-local" name="from" value={@params["from"]} class="input input-bordered input-sm" />
          </label>
          <label class="form-control">
            <span class="label-text">To</span>
            <input type="datetime-local" name="to" value={@params["to"]} class="input input-bordered input-sm" />
          </label>
          <button class="btn btn-primary btn-sm">Filter</button>
          <.link patch={~p"/admin/event-stream"} class="btn btn-ghost btn-sm">Clear</.link>
        </div>
      </form>

      <div :if={@notice} id="stream-notice" class="alert alert-warning">{@notice}</div>

      <div :if={@counts != []} id="type-counts" class="flex flex-wrap gap-2 text-xs">
        <span class="opacity-70">Last 24 h (or the filter's range):</span>
        <span :for={{type, n} <- Enum.take(@counts, 16)} class="badge badge-ghost">{type} {n}</span>
      </div>

      <div class="card bg-base-100 shadow overflow-x-auto">
        <table id="stream-rows" class="table table-sm">
          <thead>
            <tr>
              <th>Time</th>
              <th>Type</th>
              <th>Actor</th>
              <th>With</th>
              <th>Where</th>
              <th>Subject</th>
              <th>Amount</th>
              <th>Data</th>
            </tr>
          </thead>
          <tbody>
            <tr :if={@rows == []}>
              <td colspan="8" class="text-center text-base-content/50">No events</td>
            </tr>
            <%= for row <- @rows do %>
              <tr id={"event-#{row.id}"} class="hover cursor-pointer" phx-click="expand" phx-value-id={row.id}>
                <td class="whitespace-nowrap font-mono text-xs">{Calendar.strftime(row.occurred_at, "%Y-%m-%d %H:%M:%S")}</td>
                <td><span class="badge badge-sm">{row.type}</span></td>
                <td class="text-xs">
                  <.link :if={row.character_id} navigate={~p"/admin/characters/#{row.character_id}"} class="link">c{row.character_id}</.link>
                  <span :if={row.account_id} class="opacity-60">a{row.account_id}</span>
                </td>
                <td class="text-xs">{Enum.join(row.participant_character_ids || [], ", ")}</td>
                <td class="text-xs">{location(row)}</td>
                <td class="text-xs">{if row.subject_id, do: "#{row.subject_type} #{row.subject_id}"}</td>
                <td class="text-xs">{row.amount}</td>
                <td class="text-xs font-mono max-w-xs truncate">{Jason.encode!(row.data)}</td>
              </tr>
              <tr :if={@expanded == row.id} id={"event-detail-#{row.id}"}>
                <td colspan="8" class="bg-base-200 text-xs font-mono whitespace-pre-wrap">{detail(row)}</td>
              </tr>
            <% end %>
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

  defp location(%{world_id: nil}), do: ""
  defp location(row), do: "#{row.world_id}#{if row.world_zone_id, do: " / #{row.world_zone_id}"}#{if row.instance_id, do: " ##{row.instance_id}"}"

  defp detail(row) do
    row
    |> Map.take([:id, :occurred_at, :type, :category, :v, :node, :account_id, :character_id, :conn_id, :ip_hash, :participant_character_ids, :data])
    |> Map.put(:ip, if(row.ip, do: "(kept, #{Bezgelor.Events.Retention.raw_ip_days()} days)", else: nil))
    |> inspect(pretty: true, limit: :infinity)
  end
end
