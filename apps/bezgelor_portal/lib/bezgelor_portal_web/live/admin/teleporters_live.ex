defmodule BezgelorPortalWeb.Admin.TeleportersLive do
  @moduledoc """
  Admin LiveView for the Eldan Teleporters (`BezgelorWorld.Teleporters`): every pad the server knows, in and out of
  the Exo-Labs and the other doors, with the rule that found it, its provenance and basis, the quests that point at
  it, and the `/c teleport coordinates` command that takes a GM to it. Read-only: the pairs are generated data
  (`tools/teleporters/generate.py`); `config :bezgelor_world, :teleporters, false` turns them all off.
  """
  use BezgelorPortalWeb, :live_view

  alias BezgelorWorld.Portal

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Teleporters", filter: "")
     |> assign(pads: Portal.list_teleporters()), layout: {BezgelorPortalWeb.Layouts, :admin}}
  end

  @impl true
  def handle_event("filter", %{"filter" => filter}, socket),
    do: {:noreply, assign(socket, filter: filter)}

  defp shown(pads, ""), do: pads

  defp shown(pads, filter) do
    needle = String.downcase(filter)

    Enum.filter(pads, fn p ->
      String.contains?(String.downcase(p.name <> " " <> p.id), needle) or
        Integer.to_string(p.world_id) == filter or
        Enum.any?(p.quests, &(Integer.to_string(&1) == filter))
    end)
  end

  defp at({x, y, z}), do: "#{round(x)} #{round(y)} #{round(z)}"

  defp command(%{world_id: w, position: {x, y, z}}),
    do: "/c teleport coordinates #{round(x)} #{round(y + 1)} #{round(z)} #{w}"

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :visible, shown(assigns.pads, assigns.filter))

    ~H"""
    <div class="space-y-6">
      <div>
        <h1 class="text-2xl font-bold">Teleporters</h1>
        <p class="text-base-content/70">
          Eldan Teleporter pads: a player who steps into one is carried to the other end. {length(@pads)} pads,
          {@pads |> Enum.map(& &1.provenance) |> Enum.frequencies() |> Enum.map_join(", ", fn {k, v} -> "#{v} #{k}" end)}.
        </p>
      </div>

      <form method="post" phx-change="filter">
        <input
          type="text"
          name="filter"
          value={@filter}
          placeholder="Filter by name, world or quest"
          class="input input-bordered input-sm w-80"
        />
      </form>

      <div class="card bg-base-100 shadow">
        <div class="card-body overflow-x-auto">
          <table id="teleporters" class="table table-sm">
            <thead>
              <tr>
                <th>Pad</th>
                <th>World</th>
                <th>Steps in at</th>
                <th>Arrives at</th>
                <th>Rule</th>
                <th>Quests</th>
                <th>GM</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={p <- @visible}>
                <td>
                  <div class="font-medium">{p.name}</div>
                  <div class="text-xs text-base-content/50">{p.id}</div>
                </td>
                <td>{p.world_id}</td>
                <td>{at(p.position)}</td>
                <td>{at(p.to.position)}</td>
                <td>
                  <span class="badge badge-sm">{p.rule}</span>
                  <span class={["badge badge-sm", p.provenance == "guess" && "badge-warning"]}>{p.provenance}</span>
                </td>
                <td>{Enum.join(p.quests, ", ")}</td>
                <td><code class="text-xs">{command(p)}</code></td>
              </tr>
            </tbody>
          </table>
          <p :if={@visible == []} class="text-base-content/50">No pad matches.</p>
        </div>
      </div>
    </div>
    """
  end
end
