defmodule BezgelorPortalWeb.Admin.EventDebugLive do
  @moduledoc """
  Debug recording (the event stream's tier 3, F12): see what is being
  recorded (`stream.view`), switch it on or off for everyone or a character
  (`stream.debug`, audited as `events.debug_on` / `events.debug_off`), and
  read a character's debug rows (positions every 2 s, casts, hits, client
  messages; kept #{Bezgelor.Events.Retention.debug_days()} days).
  """
  use BezgelorPortalWeb, :live_view

  alias BezgelorDb.Authorization
  alias Bezgelor.Events.{Debug, Query}

  @impl true
  def mount(_params, _session, socket) do
    account = socket.assigns.current_account

    {:ok,
     socket
     |> assign(
       page_title: "Debug Recording",
       can_toggle: Authorization.has_permission?(account, "stream.debug"),
       character_id: nil,
       rows: []
     )
     |> load(), layout: {BezgelorPortalWeb.Layouts, :admin}}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    cid =
      case Integer.parse(params["character"] || "") do
        {n, ""} -> n
        _ -> nil
      end

    {:noreply, socket |> assign(character_id: cid) |> load()}
  end

  @impl true
  def handle_event("global", %{"on" => on} = params, socket) do
    with_permission(socket, fn ->
      toggle(socket, :global, on == "true", params["hours"])
    end)
  end

  def handle_event("character", %{"character" => c} = params, socket) do
    with_permission(socket, fn ->
      case Integer.parse(c) do
        {cid, ""} -> toggle(socket, {:character, cid}, params["on"] != "false", params["hours"])
        _ -> put_flash(socket, :error, "Character id needed")
      end
    end)
  end

  def handle_event("show", %{"character" => c}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/admin/event-stream/debug?#{%{character: c}}")}

  defp with_permission(socket, fun) do
    if socket.assigns.can_toggle,
      do: {:noreply, fun.() |> load()},
      else: {:noreply, put_flash(socket, :error, "You don't have permission to change debug recording (stream.debug).")}
  end

  @doc false
  # Shared with the character page's timeline tab.
  def toggle(socket, target, on?, hours) do
    admin = socket.assigns.current_account
    {type, id} = if target == :global, do: {"server", nil}, else: {"character", elem(target, 1)}

    if on? do
      hours = parse_hours(hours)
      {:ok, _} = Debug.enable(target, hours: hours, by: admin.id, reason: "portal")
      Authorization.log_action(admin, "events.debug_on", type, id, %{hours: hours})
      put_flash(socket, :info, "Debug recording on for #{hours} h.")
    else
      Debug.disable(target)
      Authorization.log_action(admin, "events.debug_off", type, id, %{})
      put_flash(socket, :info, "Debug recording off.")
    end
  end

  defp parse_hours(h) do
    case Float.parse(to_string(h || "")) do
      {n, _} when n > 0 -> n
      _ -> Debug.default_hours()
    end
  end

  defp load(socket) do
    rows = if socket.assigns.character_id, do: Query.debug_rows(socket.assigns.character_id, limit: 200), else: []
    assign(socket, toggles: Debug.list(), rows: rows)
  end

  defp until(:forever), do: "until switched off"
  defp until(nil), do: "off"
  defp until(unix), do: "until " <> Calendar.strftime(DateTime.from_unix!(unix), "%Y-%m-%d %H:%M UTC")

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div>
        <h1 class="text-2xl font-bold">Debug Recording</h1>
        <p class="text-base-content/70">
          While on, the stream also records positions (every 2 s), every cast and hit, and every client message for the
          character (or everyone). Rows are kept {Bezgelor.Events.Retention.debug_days()} days. A global toggle writes
          about 1,800 position rows per player-hour.
        </p>
      </div>

      <div class="card bg-base-100 shadow">
        <div class="card-body p-4 space-y-3">
          <div class="flex items-center gap-3">
            <span class="font-semibold">Everyone:</span>
            <span id="global-state" class={["badge", if(@toggles.global, do: "badge-warning", else: "badge-ghost")]}>
              {until(@toggles.global)}
            </span>
            <form method="post" :if={@can_toggle and !@toggles.global} id="global-on" phx-submit="global" class="flex gap-2 items-center">
              <input type="hidden" name="on" value="true" />
              <input name="hours" value="1" class="input input-bordered input-xs w-16" /> h
              <button class="btn btn-warning btn-xs">Record everyone</button>
            </form>
            <button :if={@can_toggle and @toggles.global} id="global-off" class="btn btn-xs" phx-click="global" phx-value-on="false">
              Stop
            </button>
          </div>

          <div>
            <span class="font-semibold">Characters:</span>
            <span :if={@toggles.characters == []} class="text-base-content/50">none</span>
            <ul id="debug-characters" class="list-disc ml-6 text-sm">
              <li :for={{cid, exp} <- @toggles.characters} id={"debug-character-#{cid}"}>
                <.link patch={~p"/admin/event-stream/debug?#{%{character: cid}}"} class="link">character {cid}</.link>
                {until(exp)}
                <button :if={@can_toggle} class="btn btn-ghost btn-xs" phx-click="character" phx-value-character={cid} phx-value-on="false">
                  stop
                </button>
              </li>
            </ul>
          </div>

          <form method="post" :if={@can_toggle} id="character-on" phx-submit="character" class="flex gap-2 items-center">
            <input name="character" placeholder="Character id" class="input input-bordered input-xs w-32" />
            <input name="hours" value="24" class="input input-bordered input-xs w-16" /> h
            <button class="btn btn-xs">Record character</button>
          </form>
        </div>
      </div>

      <div class="card bg-base-100 shadow">
        <div class="card-body p-4">
          <form method="post" id="show-character" phx-submit="show" class="flex gap-2 items-center">
            <span class="font-semibold">Debug rows of character</span>
            <input name="character" value={@character_id} class="input input-bordered input-xs w-32" />
            <button class="btn btn-xs">Show</button>
          </form>
          <table :if={@character_id} id="debug-rows" class="table table-xs">
            <thead><tr><th>Time</th><th>Type</th><th>Where</th><th>Data</th></tr></thead>
            <tbody>
              <tr :if={@rows == []}><td colspan="4" class="text-base-content/50">No debug rows.</td></tr>
              <tr :for={r <- @rows}>
                <td class="font-mono">{Calendar.strftime(r.occurred_at, "%H:%M:%S")}</td>
                <td>{r.type}</td>
                <td>{r.world_id}</td>
                <td class="font-mono">{Jason.encode!(r.data)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </div>
    """
  end
end
