defmodule BezgelorPortalWeb.Admin.CharacterTimelineComponent do
  @moduledoc """
  The timeline tab of the admin character page (F12, `stream.view`): every
  stream event the character was the actor of or took part in, newest first,
  by category, with "older" paging; and its debug recording toggle
  (`stream.debug`, audited as `events.debug_on` / `events.debug_off`).
  """
  use BezgelorPortalWeb, :live_component

  alias Bezgelor.Events.{Debug, Query, Taxonomy}

  @per_page 50

  @impl true
  def update(assigns, socket) do
    socket =
      socket
      |> assign(assigns)
      |> assign_new(:category, fn -> nil end)
      |> assign_new(:cursor, fn -> nil end)
      |> assign_new(:notice, fn -> nil end)

    {:ok, load(socket, nil)}
  end

  defp load(socket, before) do
    cid = socket.assigns.character.id
    rows = Query.list(%{involving: cid, category: socket.assigns.category}, limit: @per_page, before: before)
    last = List.last(rows)
    debug = Debug.list().characters |> Enum.find_value(fn {id, exp} -> if id == cid, do: exp end)

    assign(socket,
      rows: if(before, do: socket.assigns.rows ++ rows, else: rows),
      cursor: if(length(rows) == @per_page and last, do: {last.occurred_at, last.id}),
      debug: debug,
      can_view: "stream.view" in socket.assigns.permissions,
      can_debug: "stream.debug" in socket.assigns.permissions
    )
  end

  @impl true
  def handle_event("category", %{"category" => c}, socket),
    do: {:noreply, socket |> assign(category: if(c == "", do: nil, else: c)) |> load(nil)}

  def handle_event("older", _params, socket), do: {:noreply, load(socket, socket.assigns.cursor)}

  def handle_event("debug", %{"on" => on} = params, socket) do
    if socket.assigns.can_debug do
      target = {:character, socket.assigns.character.id}
      admin = socket.assigns.admin
      {type, id} = {"character", socket.assigns.character.id}

      notice =
        if on == "true" do
          hours = hours(params["hours"])
          {:ok, _} = Debug.enable(target, hours: hours, by: admin.id, reason: "portal")
          BezgelorDb.Authorization.log_action(admin, "events.debug_on", type, id, %{hours: hours})
          "Debug recording on for #{hours} h."
        else
          Debug.disable(target)
          BezgelorDb.Authorization.log_action(admin, "events.debug_off", type, id, %{})
          "Debug recording off."
        end

      {:noreply, socket |> assign(notice: notice) |> load(nil)}
    else
      {:noreply, assign(socket, notice: "You don't have the stream.debug permission.")}
    end
  end

  defp hours(h) do
    case Float.parse(to_string(h || "")) do
      {n, _} when n > 0 -> n
      _ -> Debug.default_hours()
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="character-timeline" class="space-y-4">
      <div :if={!@can_view} class="alert alert-info">The timeline needs the stream.view permission.</div>
      <div :if={@notice} id="timeline-notice" class="alert alert-info py-2">{@notice}</div>

      <div :if={@can_view} class="flex flex-wrap items-center gap-3">
        <form method="post" id="timeline-category" phx-change="category" phx-target={@myself}>
          <select name="category" class="select select-bordered select-sm">
            <option value="">All categories</option>
            <option :for={c <- Taxonomy.categories()} value={c} selected={@category == to_string(c)}>{c}</option>
          </select>
        </form>

        <span class={["badge", if(@debug, do: "badge-warning", else: "badge-ghost")]} id="timeline-debug-state">
          debug recording {if @debug, do: "on", else: "off"}
        </span>
        <form method="post" :if={@can_debug and !@debug} id="timeline-debug-on" phx-submit="debug" phx-target={@myself} class="flex items-center gap-1">
          <input type="hidden" name="on" value="true" />
          <input name="hours" value="24" class="input input-bordered input-xs w-14" /> h
          <button class="btn btn-xs">Record debug</button>
        </form>
        <button :if={@can_debug and @debug} id="timeline-debug-off" class="btn btn-xs" phx-click="debug" phx-value-on="false" phx-target={@myself}>
          Stop debug
        </button>
        <.link navigate={~p"/admin/event-stream/debug?#{%{character: @character.id}}"} class="link text-sm">debug rows</.link>
        <.link navigate={~p"/admin/event-stream?#{%{character: @character.id}}"} class="link text-sm">in the explorer</.link>
      </div>

      <table :if={@can_view} id="timeline-rows" class="table table-sm">
        <thead><tr><th>Time (UTC)</th><th>Event</th><th>With</th><th>Where</th><th>Detail</th></tr></thead>
        <tbody>
          <tr :if={@rows == []}><td colspan="5" class="text-base-content/50">No events yet.</td></tr>
          <tr :for={row <- @rows} id={"timeline-#{row.id}"}>
            <td class="font-mono text-xs whitespace-nowrap">{Calendar.strftime(row.occurred_at, "%Y-%m-%d %H:%M:%S")}</td>
            <td>
              <span class="badge badge-sm">{row.type}</span>
              <span :if={row.character_id != @character.id} class="text-xs opacity-60">(participant)</span>
            </td>
            <td class="text-xs">{Enum.join(row.participant_character_ids || [], ", ")}</td>
            <td class="text-xs">{row.world_id}</td>
            <td class="text-xs font-mono max-w-md truncate">
              {if row.subject_id, do: "#{row.subject_type} #{row.subject_id} "}{if row.amount, do: "x#{row.amount} "}{Jason.encode!(row.data)}
            </td>
          </tr>
        </tbody>
      </table>
      <button :if={@can_view and @cursor} id="timeline-older" class="btn btn-sm" phx-click="older" phx-target={@myself}>Older</button>
    </div>
    """
  end
end
