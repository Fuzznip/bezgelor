defmodule BezgelorPortalWeb.Admin.LoggingLive do
  @moduledoc """
  Log levels per subsystem, changeable while the server runs (foundation F9,
  `/admin/logging`).

  Each row is a subsystem of `BezgelorWorld.Telemetry.LogLevels` (spells, zone
  loop, mail, packet logging, ...); choosing a level puts it on the subsystem's
  modules with `Logger.put_module_level/2`, `default` removes the override.
  The global level (the logger's primary level) is a row of its own.

  Viewing needs `server.view_metrics`; changing needs `server.set_log_levels`.
  Every change is written to the admin audit log (`logging.set_level`,
  `logging.set_global`) with the previous level. Changes last until the node
  restarts; permanent defaults live in `config :bezgelor_world, :log_levels`.
  """
  use BezgelorPortalWeb, :live_view

  on_mount {BezgelorPortalWeb.Live.Hooks, {:require_permission, "server.view_metrics"}}

  alias BezgelorDb.Authorization
  alias BezgelorWorld.Telemetry.LogLevels

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "Log Levels",
       can_set: Authorization.has_permission?(socket.assigns.current_account, "server.set_log_levels"),
       levels: LogLevels.levels()
     )
     |> refresh(), layout: {BezgelorPortalWeb.Layouts, :admin}}
  end

  defp refresh(socket) do
    assign(socket, subsystems: LogLevels.subsystems(), current: LogLevels.current(), global: LogLevels.global())
  end

  @impl true
  def handle_event("set", %{"subsystem" => id, "level" => level}, socket) do
    with true <- socket.assigns.can_set || :forbidden,
         %{} = sub <- LogLevels.subsystem(id) || {:error, :unknown_subsystem},
         previous = Map.get(LogLevels.current(), sub.id),
         {:ok, modules} <- LogLevels.set(sub.id, level) do
      Authorization.log_action(
        socket.assigns.current_account,
        "logging.set_level",
        "logging",
        nil,
        %{subsystem: Atom.to_string(sub.id), level: level, previous: Atom.to_string(previous), modules: modules}
      )

      {:noreply, socket |> put_flash(:info, "#{sub.label}: #{level}") |> refresh()}
    else
      :forbidden -> {:noreply, put_flash(socket, :error, "You don't have permission to change log levels")}
      {:error, reason} -> {:noreply, put_flash(socket, :error, "Level not changed: #{inspect(reason)}")}
    end
  end

  def handle_event("set_global", %{"level" => level}, socket) do
    with true <- socket.assigns.can_set || :forbidden,
         previous = LogLevels.global(),
         :ok <- LogLevels.set_global(level) do
      Authorization.log_action(
        socket.assigns.current_account,
        "logging.set_global",
        "logging",
        nil,
        %{level: level, previous: Atom.to_string(previous)}
      )

      {:noreply, socket |> put_flash(:info, "Global level: #{level}") |> refresh()}
    else
      :forbidden -> {:noreply, put_flash(socket, :error, "You don't have permission to change log levels")}
      {:error, reason} -> {:noreply, put_flash(socket, :error, "Level not changed: #{inspect(reason)}")}
    end
  end

  def handle_event("refresh", _params, socket), do: {:noreply, refresh(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div class="flex items-start justify-between gap-4 flex-wrap">
        <div>
          <h1 class="text-2xl font-bold">Log Levels</h1>
          <p class="text-base-content/70">
            Per-subsystem log levels, applied to the running server. They last until the node restarts;
            every change is written to the audit log.
          </p>
        </div>
        <.link navigate="/admin/metrics" class="btn btn-sm btn-outline">Metrics</.link>
      </div>

      <div class="card bg-base-100 shadow">
        <div class="card-body">
          <h2 class="card-title">Global level</h2>
          <p class="text-sm text-base-content/70">
            The primary level, used by every module without a subsystem override. Currently
            <span class="badge" id="global-level">{@global}</span>.
          </p>
          <form method="post" :if={@can_set} phx-submit="set_global" class="flex gap-2 items-center" id="global-form">
            <select name="level" class="select select-bordered select-sm">
              <option :for={l <- @levels} value={l} selected={l == @global}>{l}</option>
            </select>
            <button type="submit" class="btn btn-sm btn-primary">Set</button>
          </form>
        </div>
      </div>

      <div class="card bg-base-100 shadow">
        <div class="card-body">
          <h2 class="card-title">Subsystems</h2>
          <div class="overflow-x-auto">
            <table class="table table-sm" id="subsystems-table">
              <thead>
                <tr>
                  <th>Subsystem</th>
                  <th>Covers</th>
                  <th>Level</th>
                  <th :if={@can_set}>Change</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={sub <- @subsystems} id={"subsystem-#{sub.id}"}>
                  <td class="font-medium">{sub.label}</td>
                  <td class="text-sm text-base-content/70">{sub.description}</td>
                  <td>
                    <span class={["badge", level_class(@current[sub.id])]} id={"level-#{sub.id}"}>
                      {@current[sub.id]}
                    </span>
                  </td>
                  <td :if={@can_set}>
                    <form method="post" phx-submit="set" class="flex gap-1 items-center" id={"form-#{sub.id}"}>
                      <input type="hidden" name="subsystem" value={sub.id} />
                      <select name="level" class="select select-bordered select-xs">
                        <option value="default">default</option>
                        <option :for={l <- @levels} value={l} selected={l == @current[sub.id]}>{l}</option>
                      </select>
                      <button type="submit" class="btn btn-xs btn-primary">Set</button>
                    </form>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp level_class(:debug), do: "badge-info"
  defp level_class(:default), do: "badge-ghost"
  defp level_class(:mixed), do: "badge-warning"
  defp level_class(_level), do: "badge-outline"
end
