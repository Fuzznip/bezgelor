defmodule BezgelorPortalWeb.Admin.ScriptsLive do
  @moduledoc """
  Admin LiveView for zone scripts (F3, `BezgelorWorld.Script`): the scripts
  loaded in each running zone instance (type, owner, timers, state, errors,
  disabled), the recent script errors across zones, a zone's recent script
  actions, every binding (modules and instance-JSON encounters), a reload
  action (changed modules load where safe, the encounter data is read again)
  and a "trigger hook" debug action (call a script's hook as if its event
  happened). Reload and trigger need `server.reload_data` and are written to
  the audit log. Refreshes every 5 s.
  """
  use BezgelorPortalWeb, :live_view

  alias BezgelorDb.Authorization
  alias BezgelorWorld.Portal

  # Hooks the debug action may call (any script type; a hook the script doesn't
  # define does nothing).
  @hooks ~w(on_signal on_timer on_load on_unload on_enter_combat on_evade on_reset on_death
            on_add_to_map on_remove_from_map on_enter_zone on_unit_death on_public_event_finish update)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: :timer.send_interval(5_000, self(), :refresh)

    {:ok,
     socket
     |> assign(page_title: "Zone Scripts", selected: nil, hooks: @hooks, last_reload: nil)
     |> assign(
       can_manage:
         Authorization.has_permission?(socket.assigns.current_account, "server.reload_data")
     )
     |> refresh(), layout: {BezgelorPortalWeb.Layouts, :admin}}
  end

  @impl true
  def handle_info(:refresh, socket), do: {:noreply, refresh(socket)}

  defp refresh(socket) do
    actions =
      case socket.assigns[:selected] do
        {zone_id, instance_id} -> Portal.script_actions(zone_id, instance_id)
        nil -> []
      end

    assign(socket,
      zones: Portal.list_zone_scripts(),
      errors: Portal.script_errors(25),
      bindings: Portal.script_bindings(),
      actions: Enum.take(actions, 50)
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div class="flex items-start justify-between gap-4">
        <div>
          <h1 class="text-2xl font-bold">Zone Scripts</h1>
          <p class="text-base-content/70">
            Map, creature, quest, spell, player and public event scripts running inside each zone instance.
          </p>
        </div>
        <button
          :if={@can_manage}
          id="reload-scripts"
          type="button"
          class="btn btn-primary btn-sm"
          phx-click="reload"
          data-confirm="Reload changed script modules and the encounter data in every zone?"
        >
          Reload scripts
        </button>
      </div>

      <div :if={@last_reload} id="last-reload" class="alert alert-info">
        Reloaded {length(@last_reload.reloaded)} modules; {@last_reload.bindings} bindings; {@last_reload.zones} zones refreshed.
        <span :if={@last_reload.skipped != []}>Skipped: {inspect(@last_reload.skipped)}</span>
      </div>

      <div class="stats shadow bg-base-100">
        <div class="stat">
          <div class="stat-title">Zones with scripts</div>
          <div class="stat-value">{Enum.count(@zones, &(&1.scripts != []))}</div>
        </div>
        <div class="stat">
          <div class="stat-title">Script instances</div>
          <div class="stat-value">{Enum.sum(Enum.map(@zones, &length(&1.scripts)))}</div>
        </div>
        <div class="stat">
          <div class="stat-title">Recent errors</div>
          <div class="stat-value">{length(@errors)}</div>
        </div>
        <div class="stat">
          <div class="stat-title">Bindings</div>
          <div class="stat-value">{length(@bindings)}</div>
        </div>
      </div>

      <div class="card bg-base-100 shadow">
        <div class="card-body">
          <h2 class="card-title">Loaded scripts</h2>
          <p :if={Enum.all?(@zones, &(&1.scripts == []))} class="text-base-content/50">
            No scripts loaded
          </p>
          <div :for={zone <- @zones} :if={zone.scripts != []} class="mb-4">
            <div class="flex items-center gap-2">
              <h3 class="font-semibold">World {zone.zone_id} / instance {zone.instance_id}</h3>
              <button
                type="button"
                class="btn btn-ghost btn-xs"
                phx-click="select"
                phx-value-zone={zone.zone_id}
                phx-value-instance={zone.instance_id}
              >
                Recent actions
              </button>
            </div>
            <table id={"scripts-#{zone.zone_id}-#{zone.instance_id}"} class="table table-sm">
              <thead>
                <tr>
                  <th>Script</th>
                  <th>Type</th>
                  <th>Owner</th>
                  <th>Timers</th>
                  <th>Errors</th>
                  <th>State</th>
                  <th :if={@can_manage}>Trigger hook</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={s <- zone.scripts}>
                  <td>
                    {s.name}
                    <span :if={s.disabled} class="badge badge-error badge-sm">disabled</span>
                  </td>
                  <td><span class="badge badge-sm">{s.type}</span></td>
                  <td>{if s.owner, do: s.owner, else: "-"}</td>
                  <td class="text-xs">{Enum.map_join(s.timers, ", ", &inspect/1)}</td>
                  <td>{s.errors}</td>
                  <td class="text-xs font-mono max-w-md truncate" title={s.state}>{s.state}</td>
                  <td :if={@can_manage}>
                    <form method="post" phx-submit="trigger" class="flex gap-1 items-center">
                      <input type="hidden" name="zone" value={zone.zone_id} />
                      <input type="hidden" name="instance" value={zone.instance_id} />
                      <input type="hidden" name="key" value={s.id} />
                      <select name="hook" class="select select-bordered select-xs">
                        <option :for={h <- @hooks} value={h}>{h}</option>
                      </select>
                      <input
                        type="text"
                        name="args"
                        value="[]"
                        class="input input-bordered input-xs w-40 font-mono"
                        title='JSON array of arguments, e.g. ["summon", null]; ":name" strings become existing atoms'
                      />
                      <button type="submit" class="btn btn-xs">Run</button>
                    </form>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
      </div>

      <div :if={@selected} class="card bg-base-100 shadow">
        <div class="card-body">
          <h2 class="card-title">
            Recent actions: world {elem(@selected, 0)} / instance {elem(@selected, 1)}
          </h2>
          <p :if={@actions == []} class="text-base-content/50">No actions yet</p>
          <table :if={@actions != []} id="script-actions" class="table table-xs">
            <thead>
              <tr>
                <th>When</th>
                <th>Script</th>
                <th>Action</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={a <- @actions}>
                <td class="whitespace-nowrap">{format_ms(a.at)}</td>
                <td>{a.name}</td>
                <td class="font-mono text-xs">{BezgelorWorld.Script.Actions.describe(a.action)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>

      <div class="card bg-base-100 shadow">
        <div class="card-body">
          <h2 class="card-title">Recent errors</h2>
          <p :if={@errors == []} class="text-base-content/50">No script errors</p>
          <table :if={@errors != []} id="script-errors" class="table table-xs">
            <thead>
              <tr>
                <th>When</th>
                <th>Zone</th>
                <th>Script</th>
                <th>Where</th>
                <th>Error</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={e <- @errors}>
                <td class="whitespace-nowrap">{Calendar.strftime(e.at, "%H:%M:%S")}</td>
                <td>{e.zone_id}/{e.instance_id}</td>
                <td>{e.name}</td>
                <td class="font-mono text-xs">{inspect(e.hook)}</td>
                <td class="font-mono text-xs" title={e.stacktrace}>
                  {String.slice(e.message, 0, 200)}
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>

      <div class="card bg-base-100 shadow">
        <div class="card-body">
          <h2 class="card-title">Bindings</h2>
          <table id="script-bindings" class="table table-xs">
            <thead>
              <tr>
                <th>Type</th>
                <th>Id</th>
                <th>Script</th>
                <th>Source</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={b <- Enum.sort_by(@bindings, &{&1.type, inspect(&1.id)})}>
                <td>{b.type}</td>
                <td>{inspect(b.id)}</td>
                <td>{b.name}</td>
                <td class="text-xs">{b.source}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </div>
    """
  end

  @impl true
  def handle_event("select", %{"zone" => zone, "instance" => instance}, socket) do
    with {zone_id, ""} <- Integer.parse(zone), {instance_id, ""} <- Integer.parse(instance) do
      {:noreply, socket |> assign(selected: {zone_id, instance_id}) |> refresh()}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("reload", _params, socket) do
    if socket.assigns.can_manage do
      result = Portal.reload_scripts()

      Authorization.log_action(
        socket.assigns.current_account,
        "scripts.reload",
        "scripts",
        nil,
        %{
          reloaded: Enum.map(result.reloaded, &inspect/1),
          skipped: Enum.map(result.skipped, &inspect/1),
          bindings: result.bindings
        }
      )

      {:noreply,
       socket |> assign(last_reload: result) |> put_flash(:info, "Scripts reloaded") |> refresh()}
    else
      {:noreply, put_flash(socket, :error, "You don't have permission to reload scripts")}
    end
  end

  def handle_event(
        "trigger",
        %{"zone" => zone, "instance" => instance, "key" => key, "hook" => hook, "args" => args},
        socket
      ) do
    with true <- socket.assigns.can_manage || :forbidden,
         {zone_id, ""} <- Integer.parse(zone),
         {instance_id, ""} <- Integer.parse(instance),
         true <- hook in @hooks || :bad_hook,
         {:ok, args} <- parse_args(args),
         :ok <-
           Portal.trigger_script_hook(
             zone_id,
             instance_id,
             key,
             String.to_existing_atom(hook),
             args
           ) do
      Authorization.log_action(
        socket.assigns.current_account,
        "scripts.trigger",
        "zone",
        zone_id,
        %{
          instance_id: instance_id,
          hook: hook,
          args: inspect(args)
        }
      )

      {:noreply,
       socket
       |> assign(selected: {zone_id, instance_id})
       |> put_flash(:info, "#{hook} triggered")
       |> refresh()}
    else
      :forbidden ->
        {:noreply, put_flash(socket, :error, "You don't have permission to trigger hooks")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Not triggered: #{inspect(reason)}")}

      other ->
        {:noreply, put_flash(socket, :error, "Not triggered: #{inspect(other)}")}
    end
  end

  # A JSON array; strings written ":name" become existing atoms (no new atoms).
  defp parse_args(text) do
    case Jason.decode(text) do
      {:ok, list} when is_list(list) -> {:ok, Enum.map(list, &atomize/1)}
      _ -> {:error, :args_must_be_a_json_array}
    end
  rescue
    ArgumentError -> {:error, :unknown_atom}
  end

  defp atomize(":" <> name), do: String.to_existing_atom(name)
  defp atomize(list) when is_list(list), do: Enum.map(list, &atomize/1)
  defp atomize(other), do: other

  defp format_ms(ms), do: ms |> DateTime.from_unix!(:millisecond) |> Calendar.strftime("%H:%M:%S")
end
