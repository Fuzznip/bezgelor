defmodule BezgelorPortalWeb.ActivityLive do
  @moduledoc """
  A player's own data from the event stream (F12): their timeline, levelling
  and play time, quests and achievements, where their credits came from and
  went, combat totals from their per-minute rollups and social activity,
  for one character or all of the account's characters; with a CSV and JSON
  export of everything about them.

  Only what `Bezgelor.Events.PlayerView` allows: their own characters'
  events (as actor or participant) and their account's own events, of
  player-visible types, metadata only, other players by character name.
  """
  use BezgelorPortalWeb, :live_view

  alias Bezgelor.Events.PlayerView
  alias BezgelorPortalWeb.StreamCharts

  @windows %{"30" => 30, "90" => 90, "365" => 365}
  @per_page 50

  @impl true
  def mount(_params, _session, socket) do
    account = socket.assigns.current_account
    {:ok, assign(socket, page_title: "My Activity", characters: PlayerView.characters(account.id), rows: [], cursor: nil)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    character =
      case Integer.parse(params["character"] || "") do
        {id, ""} -> if Map.has_key?(socket.assigns.characters, id), do: id
        _ -> nil
      end

    days = Map.get(@windows, params["days"], 30)
    {:noreply, socket |> assign(character_id: character, days: days) |> load()}
  end

  @impl true
  def handle_event("filter", params, socket) do
    query = %{character: params["character"], days: params["days"]} |> Enum.reject(fn {_k, v} -> v in [nil, ""] end) |> Map.new()
    {:noreply, push_patch(socket, to: ~p"/activity?#{query}")}
  end

  def handle_event("older", _params, socket) do
    account = socket.assigns.current_account
    more = PlayerView.page(account.id, character_id: socket.assigns.character_id, limit: @per_page, before: socket.assigns.cursor)
    {:noreply, assign(socket, rows: socket.assigns.rows ++ more, cursor: cursor(more))}
  end

  defp load(socket) do
    account = socket.assigns.current_account
    to = DateTime.utc_now()
    from = DateTime.add(to, -socket.assigns.days * 86_400, :second)
    summary = PlayerView.summary(account.id, from, to, socket.assigns.character_id)
    rows = PlayerView.page(account.id, character_id: socket.assigns.character_id, limit: @per_page)

    assign(socket, summary: summary, rows: rows, cursor: cursor(rows))
  end

  defp cursor(rows) when length(rows) == @per_page, do: rows |> List.last() |> then(&{&1.occurred_at, &1.id})
  defp cursor(_rows), do: nil

  defp count(summary, type), do: Map.get(summary.counts, type, 0)

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div class="flex flex-wrap justify-between items-end gap-3">
        <div>
          <h1 class="text-2xl font-bold">My Activity</h1>
          <p class="text-base-content/70">
            What your characters did in game, from the server's event log. Only your own data; other players show by
            character name on things you did together.
          </p>
        </div>
        <div class="flex gap-2">
          <a id="export-csv" href={~p"/activity/export/csv"} class="btn btn-outline btn-sm">Export CSV</a>
          <a id="export-json" href={~p"/activity/export/json"} class="btn btn-outline btn-sm">Export JSON</a>
        </div>
      </div>

      <form method="post" id="activity-filter" phx-change="filter" class="flex gap-3">
        <select name="character" class="select select-bordered select-sm">
          <option value="">All my characters</option>
          <option :for={{id, name} <- Enum.sort_by(@characters, &elem(&1, 1))} value={id} selected={@character_id == id}>{name}</option>
        </select>
        <select name="days" class="select select-bordered select-sm">
          <option value="30" selected={@days == 30}>Last 30 days</option>
          <option value="90" selected={@days == 90}>Last 90 days</option>
          <option value="365" selected={@days == 365}>Last year</option>
        </select>
      </form>

      <div class="stats stats-vertical lg:stats-horizontal shadow" id="activity-counts">
        <div class="stat"><div class="stat-title">Quests completed</div><div class="stat-value">{count(@summary, "quest.completed")}</div></div>
        <div class="stat"><div class="stat-title">Achievements</div><div class="stat-value">{count(@summary, "achievement.completed")}</div></div>
        <div class="stat"><div class="stat-title">Kills</div><div class="stat-value">{count(@summary, "combat.kill")}</div></div>
        <div class="stat"><div class="stat-title">Deaths</div><div class="stat-value">{count(@summary, "combat.death")}</div></div>
        <div class="stat"><div class="stat-title">Levels gained</div><div class="stat-value">{length(@summary.levels)}</div></div>
      </div>

      <div class="grid grid-cols-1 xl:grid-cols-2 gap-4">
        <StreamCharts.line
          id="playtime"
          title="Play time per day (minutes)"
          points={for p <- @summary.playtime, do: {Calendar.strftime(p.day, "%m-%d"), div(StreamCharts.num(p.seconds), 60)}}
        />
        <StreamCharts.bars
          id="combat"
          title="Combat"
          rows={for c <- @summary.combat, do: {String.replace_prefix(c.type, "combat.", ""), if(c.type == "combat.cast", do: c.count, else: c.sum)}}
        />
        <StreamCharts.bars
          id="credits-in"
          title="Where your money came from"
          rows={for e <- @summary.economy, e.direction == "source", do: {e.reason, e.total}}
        />
        <StreamCharts.bars
          id="credits-out"
          title="Where your money went"
          rows={for e <- @summary.economy, e.direction == "sink", do: {e.reason, e.total}}
        />
        <StreamCharts.bars id="social" title="Social" rows={Enum.map(@summary.social, fn {t, n} -> {t, n} end)} />
        <div class="card bg-base-100 shadow">
          <div class="card-body p-4">
            <h3 class="font-semibold">Levels reached</h3>
            <p :if={@summary.levels == []} class="text-sm text-base-content/50">No level-ups in this range.</p>
            <ul id="levels" class="text-sm">
              <li :for={l <- @summary.levels}>{Calendar.strftime(l.at, "%Y-%m-%d")}: {l.character} reached level {l.level}</li>
            </ul>
          </div>
        </div>
      </div>

      <div class="card bg-base-100 shadow">
        <div class="card-body p-4">
          <h3 class="font-semibold">Timeline</h3>
          <table id="activity-rows" class="table table-sm">
            <thead><tr><th>When (UTC)</th><th>What</th><th>Character</th><th>With</th><th>Detail</th></tr></thead>
            <tbody>
              <tr :if={@rows == []}><td colspan="5" class="text-base-content/50">Nothing yet.</td></tr>
              <tr :for={e <- @rows} id={"activity-#{e.id}"}>
                <td class="font-mono text-xs whitespace-nowrap">{Calendar.strftime(e.occurred_at, "%Y-%m-%d %H:%M")}</td>
                <td><span class="badge badge-sm" title={e.description}>{e.type}</span></td>
                <td>{e.character}</td>
                <td class="text-xs">{Enum.join(e.with, ", ")}</td>
                <td class="text-xs font-mono max-w-md truncate">
                  {if e.subject_id, do: "#{e.subject_type} #{e.subject_id} "}{if e.amount, do: "#{e.amount} "}{Jason.encode!(e.data)}
                </td>
              </tr>
            </tbody>
          </table>
          <button :if={@cursor} id="activity-older" class="btn btn-sm" phx-click="older">Older</button>
        </div>
      </div>
    </div>
    """
  end
end
