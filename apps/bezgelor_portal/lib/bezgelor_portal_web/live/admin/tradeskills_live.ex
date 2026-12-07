defmodule BezgelorPortalWeb.Admin.TradeskillsLive do
  @moduledoc """
  The tradeskills admin page (`BezgelorWorld.Tradeskills.Admin`), needs
  `tradeskills.view`:

    * **Schematics**: the client's 2,867 TradeskillSchematic2 rows, filtered
      by tradeskill, tier and output name: tier, flags (auto-learn,
      discoverable, one-use, auto-craft), materials, output, whether a spell
      teaches it; a schematic's page lists its grid variants.
    * **Gathering nodes**: the HarvestUnit spawns per world, by node creature
      (tradeskill, tier, count), with a node's positions.

  A character's tradeskills are on its page (Tradeskills tab).
  """
  use BezgelorPortalWeb, :live_view

  alias BezgelorData.Tradeskills, as: Data
  alias BezgelorDb.Authorization
  alias BezgelorWorld.Tradeskills.Admin

  @impl true
  def mount(_params, _session, socket) do
    permissions = Authorization.get_account_permissions(socket.assigns.current_account) |> Enum.map(& &1.key)

    socket =
      assign(socket,
        page_title: "Tradeskills",
        permissions: permissions,
        tab: :schematics,
        filter: %{"tradeskill" => "", "tier" => "", "q" => ""},
        schematics: [],
        schematic: nil,
        nodes: [],
        positions: nil
      )

    {:ok, socket, layout: {BezgelorPortalWeb.Layouts, :admin}}
  end

  defp view?(socket), do: "tradeskills.view" in socket.assigns.permissions

  @impl true
  def handle_params(params, _uri, socket) do
    cond do
      not view?(socket) ->
        {:noreply, socket}

      id = params["schematic"] ->
        {:noreply, assign(socket, tab: :schematics, schematic: Admin.schematic(int(id)))}

      params["tab"] == "nodes" ->
        positions =
          with w when is_binary(w) <- params["world"], c when is_binary(c) <- params["creature"],
               do: {int(w), int(c), Admin.node_positions(int(w), int(c))}

        {:noreply, assign(socket, tab: :nodes, nodes: Admin.node_spawns(), positions: positions, schematic: nil)}

      true ->
        {:noreply, socket |> assign(tab: :schematics, schematic: nil) |> load_schematics()}
    end
  end

  defp load_schematics(socket) do
    f = socket.assigns.filter

    assign(socket,
      schematics:
        Admin.schematics(
          tradeskill: if(f["tradeskill"] in [nil, ""], do: nil, else: int(f["tradeskill"])),
          tier: if(f["tier"] in [nil, ""], do: nil, else: int(f["tier"])),
          search: f["q"] || ""
        )
    )
  end

  @impl true
  def handle_event("filter", params, socket) do
    filter = Map.take(params, ["tradeskill", "tier", "q"])
    {:noreply, socket |> assign(filter: Map.merge(socket.assigns.filter, filter)) |> load_schematics()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-4">
      <h1 class="text-2xl font-bold">Tradeskills</h1>
      <p :if={!("tradeskills.view" in @permissions)} class="alert alert-warning">
        You need the tradeskills.view permission.
      </p>

      <div :if={"tradeskills.view" in @permissions}>
        <div class="tabs tabs-boxed mb-4">
          <.link patch={~p"/admin/tradeskills"} class={"tab #{if @tab == :schematics, do: "tab-active"}"}>Schematics</.link>
          <.link patch={~p"/admin/tradeskills?tab=nodes"} class={"tab #{if @tab == :nodes, do: "tab-active"}"} id="tab-nodes">
            Gathering nodes
          </.link>
        </div>

        <div :if={@tab == :schematics and @schematic == nil}>
          <form method="post" phx-change="filter" id="schematic-filter" class="flex gap-2 mb-2">
            <select name="tradeskill" class="select select-sm">
              <option value="">All tradeskills</option>
              <option :for={t <- Data.tradeskills()} value={t.id} selected={@filter["tradeskill"] == to_string(t.id)}>
                {Data.name(t.id)}
              </option>
            </select>
            <input name="tier" value={@filter["tier"]} placeholder="tier" class="input input-sm w-20" />
            <input name="q" value={@filter["q"]} placeholder="output name" class="input input-sm" />
          </form>
          <table class="table table-xs" id="schematic-list">
            <thead>
              <tr><th>Id</th><th>Output</th><th>Tradeskill</th><th>Tier</th><th>Flags</th><th>Materials</th></tr>
            </thead>
            <tbody>
              <tr :for={s <- @schematics} id={"schematic-#{s.id}"}>
                <td><.link patch={~p"/admin/tradeskills?schematic=#{s.id}"} class="link">{s.id}</.link></td>
                <td>{s.name} x{elem(s.output, 1)}</td>
                <td>{s.tradeskill}</td>
                <td>{s.tier}</td>
                <td>{Enum.join(s.flags ++ if(s.taught, do: ["taught"], else: []), ", ")}{if s.parent != 0, do: " (variant of #{s.parent})"}</td>
                <td>{Enum.map_join(s.materials, ", ", &"#{&1.count} #{&1.name}")}</td>
              </tr>
            </tbody>
          </table>
        </div>

        <div :if={@schematic} id="schematic-detail" class="space-y-2">
          <.link patch={~p"/admin/tradeskills"} class="link">Back</.link>
          <h2 class="text-xl">{@schematic.id}: {@schematic.name} ({@schematic.tradeskill}, tier {@schematic.tier})</h2>
          <p>Flags: {Enum.join(@schematic.flags, ", ")} {if @schematic.taught, do: "· taught by a spell"}</p>
          <p>Materials: {Enum.map_join(@schematic.materials, ", ", &"#{&1.count} #{&1.name} (#{&1.item_id})")}</p>
          <h3 class="font-semibold">Grid variants</h3>
          <ul id="schematic-variants">
            <li :for={v <- @schematic.variants} id={"variant-#{v.id}"}>
              {v.id} {v.name}: {Enum.join(v.flags, ", ")} {inspect(v.grid)}
            </li>
          </ul>
          <p :if={@schematic.variants == []}>None.</p>
        </div>

        <div :if={@tab == :nodes} id="node-spawns">
          <div :for={w <- @nodes} class="mb-4" id={"node-world-#{w.world_id}"}>
            <h3 class="font-semibold">World {w.world_id} {w.zone}: {w.total} nodes</h3>
            <table class="table table-xs">
              <tbody>
                <tr :for={n <- w.nodes} id={"node-#{w.world_id}-#{n.creature_id}"}>
                  <td>
                    <.link patch={~p"/admin/tradeskills?tab=nodes&world=#{w.world_id}&creature=#{n.creature_id}"} class="link">
                      {n.creature_id}
                    </.link>
                  </td>
                  <td>{n.name}</td>
                  <td>{n.tradeskill} {if n.tier, do: "tier #{n.tier}"}</td>
                  <td>{n.spawns}</td>
                </tr>
              </tbody>
            </table>
          </div>
          <div :if={@positions} id="node-positions">
            <h3 class="font-semibold">Positions of {elem(@positions, 1)} in world {elem(@positions, 0)}</h3>
            <ul class="text-xs">
              <li :for={p <- elem(@positions, 2)}>{Enum.map_join(p, ", ", &Float.round(&1 / 1, 1))}</li>
            </ul>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp int(s) do
    case Integer.parse(to_string(s)) do
      {n, _} -> n
      :error -> 0
    end
  end
end
