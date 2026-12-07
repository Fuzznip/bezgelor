defmodule BezgelorPortalWeb.Admin.GuildsLive do
  @moduledoc """
  Admin list of guilds, circles, war parties, arena teams and communities
  (`BezgelorDb.Guilds`, through `BezgelorWorld.Portal.list_guilds/1`): search
  by name, filter by type, optionally with the disbanded ones. A row opens the
  detail page (`GuildDetailLive`) with the roster, ranks, bank, logs and the GM
  actions. Needs `guilds.view`.
  """
  use BezgelorPortalWeb, :live_view

  alias BezgelorDb.Authorization
  alias BezgelorWorld.Portal

  @types [
    {"", "All types"},
    {"1", "Guild"},
    {"2", "Circle"},
    {"3", "War party"},
    {"4", "Arena team (2v2)"},
    {"5", "Arena team (3v3)"},
    {"6", "Arena team (5v5)"},
    {"7", "Community"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    permissions = Authorization.get_account_permissions(socket.assigns.current_account) |> Enum.map(& &1.key)

    socket =
      assign(socket,
        page_title: "Guilds",
        permissions: permissions,
        types: @types,
        search: %{"q" => "", "type" => "", "deleted" => "false"},
        guilds: []
      )

    socket = if "guilds.view" in permissions, do: load(socket), else: socket
    {:ok, socket, layout: {BezgelorPortalWeb.Layouts, :admin}}
  end

  @impl true
  def handle_event("search", params, socket) do
    search = Map.take(params, ["q", "type", "deleted"])
    {:noreply, socket |> assign(search: Map.merge(socket.assigns.search, search)) |> load()}
  end

  defp load(socket) do
    search = socket.assigns.search

    opts = [
      search: search["q"],
      include_deleted: search["deleted"] == "true",
      limit: 200
    ]

    opts =
      case Integer.parse(search["type"] || "") do
        {type, ""} -> Keyword.put(opts, :type, type)
        _ -> opts
      end

    assign(socket, guilds: Portal.list_guilds(opts))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div>
        <h1 class="text-2xl font-bold">Guilds</h1>
        <p class="text-base-content/70">
          Guilds, circles and the other player groups. Open one for its roster, bank and logs.
        </p>
      </div>

      <div :if={"guilds.view" not in @permissions} class="alert alert-warning">
        You need the guilds.view permission
      </div>

      <div :if={"guilds.view" in @permissions} class="card bg-base-100 shadow">
        <div class="card-body">
          <form method="post" id="guild-search" phx-submit="search" phx-change="search" class="flex flex-wrap gap-3 items-end">
            <label class="form-control">
              <span class="label-text text-xs">Name</span>
              <input type="text" name="q" value={@search["q"]} class="input input-bordered input-sm" placeholder="Search..." />
            </label>
            <label class="form-control">
              <span class="label-text text-xs">Type</span>
              <select name="type" class="select select-bordered select-sm">
                <option :for={{value, label} <- @types} value={value} selected={@search["type"] == value}>{label}</option>
              </select>
            </label>
            <label class="label cursor-pointer gap-2">
              <input type="hidden" name="deleted" value="false" />
              <input type="checkbox" name="deleted" value="true" class="checkbox checkbox-sm" checked={@search["deleted"] == "true"} />
              <span class="label-text">Disbanded too</span>
            </label>
          </form>

          <p :if={@guilds == []} class="text-base-content/50">No guilds match</p>
          <table :if={@guilds != []} id="guild-list" class="table table-sm">
            <thead>
              <tr>
                <th>Name</th>
                <th>Type</th>
                <th>Members</th>
                <th>Leader</th>
                <th>Created</th>
                <th></th>
              </tr>
            </thead>
            <tbody>
              <tr :for={g <- @guilds} id={"guild-#{g.id}"}>
                <td>
                  <.link navigate={~p"/admin/guilds/#{g.id}"} class="link link-hover font-semibold">{g.name}</.link>
                </td>
                <td>{g.type_name}</td>
                <td>{g.member_count}</td>
                <td>
                  <a :if={g.leader_id} href={"/admin/characters/#{g.leader_id}"} class="link link-hover">#{g.leader_id}</a>
                </td>
                <td>{Calendar.strftime(g.inserted_at, "%Y-%m-%d")}</td>
                <td>
                  <span :if={g.deleted_at} class="badge badge-sm badge-ghost">Disbanded</span>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </div>
    """
  end
end
