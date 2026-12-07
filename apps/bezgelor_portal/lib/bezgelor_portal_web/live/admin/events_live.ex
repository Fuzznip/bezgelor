defmodule BezgelorPortalWeb.Admin.EventsLive do
  @moduledoc """
  Admin LiveView for public events and challenges
  (`BezgelorWorld.Zone.PublicEvents`, `BezgelorWorld.Zone.PlayerChallenges`):

    * running events per zone instance (members, objectives with their
      progress), with **Stop** (success, failure, reset) and **Advance** an
      objective;
    * the events each zone defines (how they start, cooldown, next timer) with
      **Start**;
    * the history (finished runs from the database) and per-event totals;
    * challenge totals across characters, and **Clear cooldown** for a
      character's challenge.

  Viewing needs `server.view_logs`; the actions need `events.manage` and are
  written to the audit log (`public_events.start`, `public_events.stop`,
  `public_events.advance`, `challenges.clear_cooldown`). Refreshes every 5 s.
  """
  use BezgelorPortalWeb, :live_view

  import BezgelorPortalWeb.ActivityComponents, only: [event_name: 1, challenge_name: 1]

  alias BezgelorDb.Authorization
  alias BezgelorWorld.Portal

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: :timer.send_interval(5_000, self(), :refresh)

    {:ok,
     socket
     |> assign(page_title: "Public Events")
     |> assign(can_manage: Authorization.has_permission?(socket.assigns.current_account, "events.manage"))
     |> refresh(), layout: {BezgelorPortalWeb.Layouts, :admin}}
  end

  @impl true
  def handle_info(:refresh, socket), do: {:noreply, refresh(socket)}

  defp refresh(socket) do
    assign(socket,
      zones: Portal.list_public_events(),
      history: safe(fn -> Portal.public_event_history(30) end, []),
      event_stats: safe(fn -> Portal.public_event_stats() end, []),
      challenge_stats: safe(fn -> Portal.challenge_stats(50) end, [])
    )
  end

  defp safe(fun, default) do
    fun.()
  rescue
    _ -> default
  end

  # -- actions ----------------------------------------------------------------------

  @impl true
  def handle_event("start", %{"zone" => z, "instance" => i, "event" => e}, socket) do
    act(socket, "public_events.start", %{zone: z, instance: i, event: e}, fn ->
      Portal.start_public_event(int(z), int(i), int(e))
    end)
  end

  def handle_event("stop", %{"zone" => z, "instance" => i, "event" => e, "how" => how}, socket) do
    how = Map.get(%{"success" => :success, "reset" => :reset}, how, :failure)

    act(socket, "public_events.stop", %{zone: z, instance: i, event: e, how: how}, fn ->
      Portal.stop_public_event(int(z), int(i), int(e), how)
    end)
  end

  def handle_event("advance", %{"zone" => z, "instance" => i, "event" => e, "objective" => o} = params, socket) do
    n = int(Map.get(params, "n", "1"))

    act(socket, "public_events.advance", %{zone: z, instance: i, event: e, objective: o, n: n}, fn ->
      Portal.advance_public_event(int(z), int(i), int(e), int(o), n)
    end)
  end

  def handle_event("clear_cooldown", %{"character_id" => c, "challenge_id" => ch}, socket) do
    act(socket, "challenges.clear_cooldown", %{character_id: c, challenge_id: ch}, fn ->
      Portal.clear_challenge_cooldown(int(c), int(ch))
    end)
  end

  defp act(socket, action, details, fun) do
    if socket.assigns.can_manage do
      result = fun.()

      Authorization.log_action(socket.assigns.current_account, action, "public_events", nil, Map.put(details, :result, inspect(result)))

      socket =
        case result do
          :ok -> put_flash(socket, :info, "#{action}: done")
          {:error, reason} -> put_flash(socket, :error, "#{action}: #{inspect(reason)}")
          other -> put_flash(socket, :info, "#{action}: #{inspect(other)}")
        end

      {:noreply, refresh(socket)}
    else
      {:noreply, put_flash(socket, :error, "You don't have permission to manage events")}
    end
  end

  defp int(v) when is_integer(v), do: v

  defp int(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, _} -> n
      :error -> 0
    end
  end

  # -- view ---------------------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div>
        <h1 class="text-2xl font-bold">Public Events</h1>
        <p class="text-base-content/70">Open-world public events running in each zone, their history, and challenges.</p>
      </div>

      <div class="stats shadow bg-base-100">
        <div class="stat">
          <div class="stat-title">Running events</div>
          <div class="stat-value">{Enum.sum(Enum.map(@zones, &length(&1.running)))}</div>
        </div>
        <div class="stat">
          <div class="stat-title">Defined in running zones</div>
          <div class="stat-value">{Enum.sum(Enum.map(@zones, &length(&1.defined)))}</div>
        </div>
        <div class="stat">
          <div class="stat-title">Runs recorded</div>
          <div class="stat-value">{Enum.sum(Enum.map(@event_stats, & &1.runs))}</div>
        </div>
      </div>

      <div class="card bg-base-100 shadow">
        <div class="card-body">
          <h2 class="card-title">Running and defined events</h2>
          <p :if={@zones == []} class="text-base-content/50">No zone with public events is running</p>
          <div :for={zone <- @zones} class="mb-6" id={"events-#{zone.zone_id}-#{zone.instance_id}"}>
            <h3 class="font-semibold">World {zone.zone_id} / instance {zone.instance_id}</h3>

            <div :for={e <- zone.running} class="border rounded p-3 my-2">
              <div class="flex items-center justify-between gap-2">
                <div>
                  <span class="font-medium">{e.name}</span>
                  <span class="text-xs text-base-content/50">({e.id})</span>
                  <span class="badge badge-success badge-sm">{e.status}</span>
                  <span class="text-sm">{e.members} in the area, {e.participants} took part, started by {e.started_by}, {div(e.elapsed_ms, 1000)} s</span>
                </div>
                <div :if={@can_manage} class="flex gap-1">
                  <button :for={how <- ~w(success failure reset)} type="button" class="btn btn-xs"
                    id={"stop-#{zone.zone_id}-#{e.id}-#{how}"}
                    phx-click="stop" phx-value-zone={zone.zone_id} phx-value-instance={zone.instance_id}
                    phx-value-event={e.id} phx-value-how={how}>
                    End: {how}
                  </button>
                </div>
              </div>
              <table class="table table-xs mt-2">
                <thead><tr><th>Objective</th><th>Type</th><th>Category</th><th>Status</th><th>Progress</th><th :if={@can_manage}></th></tr></thead>
                <tbody>
                  <tr :for={o <- e.objective_states}>
                    <td>{o.id}</td>
                    <td>{o.type}</td>
                    <td>{o.category}</td>
                    <td>{o.status}</td>
                    <td>{o.count} / {o.required}</td>
                    <td :if={@can_manage}>
                      <button :if={o.status in [:active, :inactive]} type="button" class="btn btn-ghost btn-xs"
                        id={"advance-#{zone.zone_id}-#{e.id}-#{o.id}"}
                        phx-click="advance" phx-value-zone={zone.zone_id} phx-value-instance={zone.instance_id}
                        phx-value-event={e.id} phx-value-objective={o.id}>
                        Advance
                      </button>
                    </td>
                  </tr>
                </tbody>
              </table>
              <p :if={e.members_list != []} class="text-xs mt-1">
                Members: {Enum.map_join(e.members_list, ", ", &"#{&1.name || &1.character_id} (#{&1.contribution})")}
              </p>
            </div>

            <table :if={zone.defined != []} class="table table-sm">
              <thead><tr><th>Event</th><th>Start</th><th>Cooldown</th><th>Next timer</th><th :if={@can_manage}></th></tr></thead>
              <tbody>
                <tr :for={d <- zone.defined}>
                  <td>{d.name} <span class="text-xs text-base-content/50">({d.id})</span></td>
                  <td>{d.start}</td>
                  <td>{if d.cooldown_until_ms > 0, do: "#{div(d.cooldown_until_ms, 1000)} s", else: "-"}</td>
                  <td>{if d.next_timer_ms, do: "#{div(d.next_timer_ms, 1000)} s", else: "-"}</td>
                  <td :if={@can_manage}>
                    <button :if={not d.active} type="button" class="btn btn-primary btn-xs"
                      id={"start-#{zone.zone_id}-#{d.id}"}
                      phx-click="start" phx-value-zone={zone.zone_id} phx-value-instance={zone.instance_id} phx-value-event={d.id}>
                      Start
                    </button>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
      </div>

      <div class="card bg-base-100 shadow">
        <div class="card-body">
          <h2 class="card-title">History</h2>
          <p :if={@history == []} class="text-base-content/50">No finished events recorded</p>
          <table :if={@history != []} id="event-history" class="table table-sm">
            <thead><tr><th>Event</th><th>World</th><th>Result</th><th>Started by</th><th>Length</th><th>Participants</th><th>Finished</th></tr></thead>
            <tbody>
              <tr :for={r <- @history}>
                <td>{event_name(r.event_id)} <span class="text-xs text-base-content/50">({r.event_id})</span></td>
                <td>{r.world_id}</td>
                <td>{r.result}</td>
                <td>{r.started_by}</td>
                <td>{div(r.duration_ms, 1000)} s</td>
                <td>{r.participants}</td>
                <td class="text-xs">{Calendar.strftime(r.finished_at, "%Y-%m-%d %H:%M:%S")}</td>
              </tr>
            </tbody>
          </table>

          <h3 :if={@event_stats != []} class="font-semibold mt-4">Per event</h3>
          <table :if={@event_stats != []} id="event-stats" class="table table-sm">
            <thead><tr><th>Event</th><th>Runs</th><th>Successes</th><th>Failures</th><th>Average length</th><th>Participants</th></tr></thead>
            <tbody>
              <tr :for={s <- @event_stats}>
                <td>{event_name(s.event_id)}</td>
                <td>{s.runs}</td>
                <td>{s.successes}</td>
                <td>{s.failures}</td>
                <td>{div(s.avg_duration_ms, 1000)} s</td>
                <td>{s.participants}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>

      <div class="card bg-base-100 shadow">
        <div class="card-body">
          <h2 class="card-title">Challenges</h2>
          <p :if={@challenge_stats == []} class="text-base-content/50">No challenge records yet</p>
          <table :if={@challenge_stats != []} id="challenge-stats" class="table table-sm">
            <thead><tr><th>Challenge</th><th>Characters</th><th>Completions</th><th>Failures</th><th>Gold</th><th>Silver</th><th>Bronze</th></tr></thead>
            <tbody>
              <tr :for={c <- @challenge_stats}>
                <td>{challenge_name(c.challenge_id)} <span class="text-xs text-base-content/50">({c.challenge_id})</span></td>
                <td>{c.characters}</td>
                <td>{c.completions}</td>
                <td>{c.failures}</td>
                <td>{c.gold}</td>
                <td>{c.silver}</td>
                <td>{c.bronze}</td>
              </tr>
            </tbody>
          </table>

          <form method="post" :if={@can_manage} id="clear-cooldown" phx-submit="clear_cooldown" class="flex gap-2 items-end mt-4">
            <label class="form-control">
              <span class="label-text">Character id</span>
              <input type="number" name="character_id" class="input input-bordered input-sm" />
            </label>
            <label class="form-control">
              <span class="label-text">Challenge id</span>
              <input type="number" name="challenge_id" class="input input-bordered input-sm" />
            </label>
            <button type="submit" class="btn btn-sm">Clear cooldown</button>
          </form>
        </div>
      </div>
    </div>
    """
  end
end
