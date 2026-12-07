defmodule BezgelorPortalWeb.Admin.HousingLive do
  @moduledoc """
  Housing administration (`BezgelorWorld.Housing.Admin`, through
  `BezgelorWorld.Portal`), needs `housing.view`:

  - `/admin/housing`: residences (owner, name, privacy, placed and crated
    decor, neighbours, players inside when loaded), searchable;
  - `/admin/housing/:id`: one residence: privacy, remodel, plugs per plot,
    neighbours and roommates, its decor, who is inside.

  GM actions (audited): send an online character into the residence
  (`characters.teleport`, `housing.teleport`), reset it (`housing.manage`,
  `housing.reset`), add decor to its crate (`housing.decor_grant`) or remove a
  decor (`housing.decor_remove`), set its privacy (`housing.privacy`), repair a decayed
  plug (`housing.plug_repair`).
  """
  use BezgelorPortalWeb, :live_view

  alias BezgelorDb.Authorization
  alias BezgelorWorld.Housing.Admin
  alias BezgelorWorld.Portal

  @impl true
  def mount(_params, _session, socket) do
    permissions =
      Authorization.get_account_permissions(socket.assigns.current_account) |> Enum.map(& &1.key)

    socket =
      assign(socket,
        page_title: "Housing",
        permissions: permissions,
        search: "",
        residences: [],
        residence: nil,
        notice: nil
      )

    {:ok, socket, layout: {BezgelorPortalWeb.Layouts, :admin}}
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    socket = assign(socket, notice: nil)

    case Integer.parse(id) do
      {rid, ""} when is_integer(rid) -> {:noreply, load_residence(socket, rid)}
      _ -> {:noreply, assign(socket, residence: nil)}
    end
  end

  def handle_params(_params, _uri, socket), do: {:noreply, load_list(socket)}

  defp upkeep_left({:running, seconds}) do
    days = div(seconds, 86_400)
    if days > 0, do: "#{days} d left", else: "#{div(seconds, 3600)} h #{rem(div(seconds, 60), 60)} min left"
  end

  defp view?(socket), do: "housing.view" in socket.assigns.permissions
  defp manage?(socket), do: "housing.manage" in socket.assigns.permissions

  defp load_list(socket) do
    if view?(socket),
      do:
        assign(socket,
          residences: Portal.list_residences(search: socket.assigns.search),
          residence: nil
        ),
      else: socket
  end

  defp load_residence(socket, rid) do
    if view?(socket),
      do: assign(socket, residence: Portal.residence(rid), page_title: "Residence #{rid}"),
      else: socket
  end

  @impl true
  def handle_event("search", %{"q" => q}, socket),
    do: {:noreply, socket |> assign(search: q) |> load_list()}

  def handle_event("reset", params, socket) do
    with true <- manage?(socket) || {:error, "Needs housing.manage"},
         %{id: rid} <- socket.assigns.residence do
      keep = params["keep"] == "true"

      case Portal.reset_residence(rid, keep_decor: keep) do
        :ok ->
          Authorization.log_action(
            socket.assigns.current_account,
            "housing.reset",
            "residence",
            rid,
            %{keep_decor: keep}
          )

          {:noreply, socket |> load_residence(rid) |> assign(notice: {:ok, "Residence reset"})}

        error ->
          {:noreply, assign(socket, notice: {:error, "Reset failed: #{inspect(error)}"})}
      end
    else
      {:error, text} -> {:noreply, assign(socket, notice: {:error, text})}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("grant", %{"decor_info_id" => id, "count" => count}, socket) do
    with true <- manage?(socket) || {:error, "Needs housing.manage"},
         %{id: rid} <- socket.assigns.residence,
         {decor_id, ""} <- Integer.parse(id),
         {n, ""} when n in 1..100 <- Integer.parse(count) do
      case Portal.grant_residence_decor(rid, decor_id, n) do
        {:ok, added} ->
          Authorization.log_action(
            socket.assigns.current_account,
            "housing.decor_grant",
            "residence",
            rid,
            %{decor_info_id: decor_id, count: added}
          )

          {:noreply,
           socket
           |> load_residence(rid)
           |> assign(notice: {:ok, "#{added} decor added to the crate"})}

        {:error, reason} ->
          {:noreply, assign(socket, notice: {:error, "Can't add decor: #{reason}"})}
      end
    else
      {:error, text} -> {:noreply, assign(socket, notice: {:error, text})}
      _ -> {:noreply, assign(socket, notice: {:error, "A decor id and a count of 1-100"})}
    end
  end

  def handle_event("remove_decor", %{"id" => id}, socket) do
    with true <- manage?(socket) || {:error, "Needs housing.manage"},
         %{id: rid} <- socket.assigns.residence,
         {decor_id, ""} <- Integer.parse(id),
         :ok <- Portal.remove_residence_decor(rid, decor_id) do
      Authorization.log_action(
        socket.assigns.current_account,
        "housing.decor_remove",
        "residence",
        rid,
        %{decor_id: decor_id}
      )

      {:noreply,
       socket |> load_residence(rid) |> assign(notice: {:ok, "Decor #{decor_id} removed"})}
    else
      {:error, text} when is_binary(text) -> {:noreply, assign(socket, notice: {:error, text})}
      other -> {:noreply, assign(socket, notice: {:error, "Can't remove: #{inspect(other)}"})}
    end
  end

  def handle_event("privacy", %{"level" => level}, socket) do
    with true <- manage?(socket) || {:error, "Needs housing.manage"},
         %{id: rid} <- socket.assigns.residence,
         {l, ""} <- Integer.parse(level),
         :ok <- Portal.set_residence_privacy(rid, l) do
      Authorization.log_action(
        socket.assigns.current_account,
        "housing.privacy",
        "residence",
        rid,
        %{level: l}
      )

      {:noreply,
       socket |> load_residence(rid) |> assign(notice: {:ok, "Privacy: #{Admin.privacy_name(l)}"})}
    else
      {:error, text} when is_binary(text) ->
        {:noreply, assign(socket, notice: {:error, text})}

      other ->
        {:noreply, assign(socket, notice: {:error, "Can't set privacy: #{inspect(other)}"})}
    end
  end

  def handle_event("repair_plug", %{"index" => index}, socket) do
    with true <- manage?(socket) || {:error, "Needs housing.manage"},
         %{id: rid} <- socket.assigns.residence,
         {i, ""} <- Integer.parse(index),
         :ok <- Portal.repair_residence_plug(rid, i) do
      Authorization.log_action(
        socket.assigns.current_account,
        "housing.plug_repair",
        "residence",
        rid,
        %{plot: i}
      )

      {:noreply, socket |> load_residence(rid) |> assign(notice: {:ok, "Plot #{i} repaired"})}
    else
      {:error, text} when is_binary(text) -> {:noreply, assign(socket, notice: {:error, text})}
      other -> {:noreply, assign(socket, notice: {:error, "Can't repair: #{inspect(other)}"})}
    end
  end

  def handle_event("teleport", %{"character_id" => cid}, socket) do
    with true <-
           "characters.teleport" in socket.assigns.permissions ||
             {:error, "Needs characters.teleport"},
         %{id: rid} <- socket.assigns.residence,
         {character_id, ""} <- Integer.parse(cid),
         :ok <- Portal.teleport_into_residence(character_id, rid) do
      Authorization.log_action(
        socket.assigns.current_account,
        "housing.teleport",
        "character",
        character_id,
        %{residence_id: rid}
      )

      {:noreply,
       assign(socket, notice: {:ok, "Character #{character_id} sent into the residence"})}
    else
      {:error, text} when is_binary(text) -> {:noreply, assign(socket, notice: {:error, text})}
      other -> {:noreply, assign(socket, notice: {:error, "Can't teleport: #{inspect(other)}"})}
    end
  end

  # -- rendering ----------------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div>
        <h1 class="text-2xl font-bold">Housing</h1>
        <p class="text-base-content/70">Residences, their decor, plugs, privacy and neighbours.</p>
      </div>

      <div :if={"housing.view" not in @permissions} class="alert alert-warning">
        You need the housing.view permission
      </div>

      <div
        :if={@notice}
        id="housing-notice"
        class={"alert py-2 #{if elem(@notice, 0) == :ok, do: "alert-success", else: "alert-error"}"}
      >
        {elem(@notice, 1)}
      </div>

      <%= if "housing.view" in @permissions do %>
        <%= if @live_action == :show do %>
          <.residence_detail residence={@residence} permissions={@permissions} />
        <% else %>
          <.residence_list residences={@residences} search={@search} />
        <% end %>
      <% end %>
    </div>
    """
  end

  defp residence_list(assigns) do
    ~H"""
    <div class="card bg-base-100 shadow">
      <div class="card-body">
        <form method="post" id="residence-search" phx-change="search" phx-submit="search">
          <input
            type="text"
            name="q"
            value={@search}
            class="input input-bordered input-sm"
            placeholder="Owner or residence name..."
          />
        </form>
        <p :if={@residences == []} class="text-base-content/50">No residences</p>
        <table :if={@residences != []} id="residence-list" class="table table-sm">
          <thead>
            <tr>
              <th>Residence</th>
              <th>Owner</th>
              <th>Privacy</th>
              <th>Placed</th>
              <th>Crated</th>
              <th>Neighbours</th>
              <th>Inside</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={r <- @residences} id={"residence-#{r.id}"}>
              <td>
                <.link navigate={~p"/admin/housing/#{r.id}"} class="link link-hover font-semibold">
                  {r.name}
                </.link>
              </td>
              <td>
                <a :if={r.owner_id} href={"/admin/characters/#{r.owner_id}"} class="link link-hover">
                  {r.owner_name}
                </a>
              </td>
              <td>{r.privacy}</td>
              <td>{r.placed}</td>
              <td>{r.crated}</td>
              <td>{r.neighbours}</td>
              <td>{if r.players, do: "#{r.players} (loaded)", else: "-"}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
    """
  end

  defp residence_detail(%{residence: nil} = assigns) do
    ~H"""
    <div class="alert alert-warning">
      No such residence. <.link navigate={~p"/admin/housing"} class="link">Back</.link>
    </div>
    """
  end

  defp residence_detail(assigns) do
    assigns =
      assign(assigns,
        manage: "housing.manage" in assigns.permissions,
        teleport: "characters.teleport" in assigns.permissions
      )

    ~H"""
    <div id="residence-detail" class="space-y-4">
      <.link navigate={~p"/admin/housing"} class="link text-sm">All residences</.link>
      <div class="card bg-base-100 shadow">
        <div class="card-body">
          <h2 class="card-title">{@residence.name}</h2>
          <p class="text-sm">
            Residence {@residence.id}, owned by <a
              href={"/admin/characters/#{@residence.owner_id}"}
              class="link"
            >{@residence.owner_name}</a>.
            Privacy: <span id="residence-privacy" class="font-semibold">{@residence.privacy}</span>.
            Decor: <span id="residence-placed">{@residence.placed}</span>
            placed, <span id="residence-crated">{@residence.crated}</span>
            crated. {if @residence.loaded?,
              do: "Loaded: #{Enum.map_join(@residence.players, ", ", & &1.name)}",
              else: "Not loaded."}
          </p>
          <p class="text-xs text-base-content/60">
            Remodel: {Enum.map_join(@residence.remodel, ", ", fn {k, v} -> "#{k} #{v}" end)}
          </p>
          <p :if={@residence[:exterior]} id="residence-exterior" class="text-xs text-base-content/60">
            Exterior sent: residence info {@residence.exterior.residence_info_id}, roof
            {@residence.exterior.roof} {@residence.exterior.names.roof}, entryway
            {@residence.exterior.entryway} {@residence.exterior.names.entryway}, door
            {@residence.exterior.door} {@residence.exterior.names.door}, wallpaper
            {@residence.exterior.wallpaper}
          </p>

          <div :if={@manage} class="flex flex-wrap gap-3 items-end">
            <form method="post" id="residence-privacy-form" phx-submit="privacy" class="flex gap-2 items-end">
              <select name="level" class="select select-bordered select-sm">
                <option
                  :for={{level, name} <- Admin.privacy_levels()}
                  value={level}
                  selected={level == @residence.privacy_level}
                >
                  {name}
                </option>
              </select>
              <button class="btn btn-sm">Set privacy</button>
            </form>
            <form method="post" id="residence-grant-form" phx-submit="grant" class="flex gap-2 items-end">
              <input
                type="number"
                name="decor_info_id"
                placeholder="Decor id"
                class="input input-bordered input-sm w-28"
              />
              <input type="number" name="count" value="1" class="input input-bordered input-sm w-20" />
              <button class="btn btn-sm">Add to crate</button>
            </form>
            <button
              id="residence-reset"
              phx-click="reset"
              phx-value-keep="false"
              class="btn btn-sm btn-error"
              data-confirm="Delete all decor and reset the residence?"
            >
              Reset
            </button>
            <button
              id="residence-reset-keep"
              phx-click="reset"
              phx-value-keep="true"
              class="btn btn-sm btn-warning"
            >
              Reset (crate decor)
            </button>
          </div>
          <form
            method="post"
            :if={@teleport}
            id="residence-teleport-form"
            phx-submit="teleport"
            class="flex gap-2 items-end"
          >
            <input
              type="number"
              name="character_id"
              placeholder="Online character id"
              class="input input-bordered input-sm w-48"
            />
            <button class="btn btn-sm">Teleport into the residence</button>
          </form>
        </div>
      </div>

      <div class="card bg-base-100 shadow">
        <div class="card-body">
          <h3 class="font-semibold">Plots</h3>
          <table id="residence-plots" class="table table-sm">
            <thead>
              <tr>
                <th>Plot</th>
                <th>Plot info</th>
                <th>Plug</th>
                <th>Build state</th>
                <th>Upkeep</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={p <- @residence.plots} id={"plot-#{p.index}"}>
                <td>{p.index}</td>
                <td>{p.plot_info_id}</td>
                <td>{if p.plug_item_id > 0, do: "#{p.plug_name} (#{p.plug_item_id})", else: "-"}</td>
                <td>{p.build_state}</td>
                <td>
                  <span :if={p.upkeep == :none}>-</span>
                  <span :if={match?({:running, _}, p.upkeep)}>{upkeep_left(p.upkeep)}</span>
                  <span :if={p.upkeep == :decayed} class="text-warning">Needs repair</span>
                  <button
                    :if={p.upkeep == :decayed and @manage}
                    id={"plot-repair-#{p.index}"}
                    class="btn btn-xs btn-outline ml-2"
                    phx-click="repair_plug"
                    phx-value-index={p.index}
                  >
                    Repair
                  </button>
                </td>
              </tr>
            </tbody>
          </table>

          <h3 class="font-semibold">Neighbours</h3>
          <p :if={@residence.neighbours == []} class="text-base-content/50">No neighbours</p>
          <ul :if={@residence.neighbours != []} id="residence-neighbours" class="text-sm">
            <li :for={n <- @residence.neighbours}>
              {n.name}{if n.permission == 1, do: " (roommate)"}
            </li>
          </ul>

          <h3 class="font-semibold">Decor</h3>
          <p :if={@residence.decor == []} class="text-base-content/50">No decor</p>
          <table :if={@residence.decor != []} id="residence-decor" class="table table-sm">
            <thead>
              <tr>
                <th>Id</th>
                <th>Decor</th>
                <th>Where</th>
                <th></th>
              </tr>
            </thead>
            <tbody>
              <tr :for={d <- @residence.decor} id={"decor-#{d.id}"}>
                <td>{d.id}</td>
                <td>{d.name} ({d.decor_info_id})</td>
                <td>{if d.placed?, do: "Placed", else: "Crate"}</td>
                <td>
                  <button
                    :if={@manage}
                    phx-click="remove_decor"
                    phx-value-id={d.id}
                    class="btn btn-xs"
                  >
                    Remove
                  </button>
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
