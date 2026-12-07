defmodule BezgelorPortalWeb.Admin.GuildDetailLive do
  @moduledoc """
  One guild in the admin portal: the roster (who is online, kick, make leader),
  the ranks and their permissions, the perks (unlock for free), the bank (items
  per tab, the credits, put items in, take them out) and the logs the clients
  see (news, money, repairs, each bank tab).

  Permissions:

    * `guilds.view` - the page and the logs
    * `guilds.manage` - disband, rename, ask for a new name, make a member the
      leader, kick a member
    * `guilds.manage_bank` - credits and items in the bank, influence, perks

  Every change goes through `BezgelorWorld.Portal.guild_action/3` (the same
  `Guild.Manager` and `Guild.Bank` paths the game uses, members are told
  live) and is written to the admin audit log as `guild.<action>` with the
  guild as target.
  """
  use BezgelorPortalWeb, :live_view

  alias BezgelorDb.Authorization
  alias BezgelorPortal.GameData
  alias BezgelorWorld.Guild.Permissions
  alias BezgelorWorld.Portal

  @news %{
    0 => "Achievement",
    1 => "Perk unlocked",
    2 => "Perk activated",
    3 => "Member joined",
    4 => "Member left",
    5 => "Rank changed",
    6 => "Message of the day"
  }

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    permissions = Authorization.get_account_permissions(socket.assigns.current_account) |> Enum.map(& &1.key)

    socket =
      assign(socket,
        page_title: "Guild",
        permissions: permissions,
        guild_id: id |> Integer.parse() |> then(fn {n, _} -> n; :error -> 0 end),
        guild: nil,
        log_kind: "news",
        log: [],
        perk_catalog: [],
        tab_filter: 0
      )

    socket = if "guilds.view" in permissions and connected?(socket), do: load(socket), else: socket
    if connected?(socket), do: :timer.send_interval(10_000, self(), :refresh)
    {:ok, socket, layout: {BezgelorPortalWeb.Layouts, :admin}}
  end

  @impl true
  def handle_info(:refresh, socket) do
    if "guilds.view" in socket.assigns.permissions, do: {:noreply, load(socket)}, else: {:noreply, socket}
  end

  defp load(socket) do
    guild = Portal.guild_detail(socket.assigns.guild_id)

    socket =
      assign(socket,
        guild: guild,
        log: Portal.guild_log(socket.assigns.guild_id, log_kind(socket.assigns.log_kind), 60),
        perk_catalog: if(socket.assigns.perk_catalog == [], do: Portal.guild_perk_catalog(), else: socket.assigns.perk_catalog)
      )

    if guild, do: assign(socket, page_title: guild.name), else: socket
  end

  defp log_kind("news"), do: :news
  defp log_kind("money"), do: :money
  defp log_kind("repair"), do: :repair
  defp log_kind("tab" <> n), do: {:tab, String.to_integer(n)}

  ## Events

  @impl true
  def handle_event("log", %{"kind" => kind}, socket) when kind in ~w(news money repair tab0 tab1 tab2 tab3 tab4 tab5 tab6 tab7 tab8 tab9) do
    {:noreply, socket |> assign(log_kind: kind) |> load()}
  end

  def handle_event("disband", _params, socket), do: act(socket, "guilds.manage", :disband, %{})
  def handle_event("force_rename", _params, socket), do: act(socket, "guilds.manage", :force_rename, %{})

  def handle_event("rename", %{"name" => name}, socket) do
    act(socket, "guilds.manage", {:rename, String.trim(name)}, %{name: String.trim(name)})
  end

  def handle_event("leader", %{"character" => cid}, socket) do
    case Integer.parse(cid) do
      {id, ""} -> act(socket, "guilds.manage", {:leader, id}, %{character_id: id})
      _ -> invalid(socket)
    end
  end

  def handle_event("kick", %{"character" => cid}, socket) do
    case Integer.parse(cid) do
      {id, ""} -> act(socket, "guilds.manage", {:kick, id}, %{character_id: id})
      _ -> invalid(socket)
    end
  end

  def handle_event("influence", %{"amount" => amount}, socket) do
    case Integer.parse(String.trim(amount)) do
      {n, ""} -> act(socket, "guilds.manage_bank", {:influence, n}, %{amount: n})
      _ -> invalid(socket)
    end
  end

  def handle_event("perk", %{"perk" => perk}, socket) do
    case Integer.parse(perk) do
      {id, ""} -> act(socket, "guilds.manage_bank", {:perk, id}, %{perk_id: id})
      _ -> invalid(socket)
    end
  end

  def handle_event("money", %{"amount" => amount}, socket) do
    case Integer.parse(String.trim(amount)) do
      {n, ""} -> act(socket, "guilds.manage_bank", {:money, n}, %{copper: n})
      _ -> invalid(socket)
    end
  end

  def handle_event("give", %{"tab" => tab, "item" => item, "count" => count}, socket) do
    with {tab, ""} <- Integer.parse(tab),
         {item, ""} <- Integer.parse(String.trim(item)),
         {count, ""} <- Integer.parse(String.trim(count)),
         true <- count > 0 do
      act(socket, "guilds.manage_bank", {:give, tab, item, count}, %{tab: tab, item_id: item, count: count})
    else
      _ -> invalid(socket)
    end
  end

  def handle_event("take", %{"id" => id}, socket) do
    with {id, ""} <- Integer.parse(id) do
      item = Enum.find(socket.assigns.guild.bank_items, &(&1.id == id))
      details = if item, do: %{bank_item_id: id, item_id: item.item_id, count: item.quantity, tab: item.tab}, else: %{bank_item_id: id}
      act(socket, "guilds.manage_bank", {:take, id}, details)
    else
      _ -> invalid(socket)
    end
  end

  defp invalid(socket), do: {:noreply, put_flash(socket, :error, "Invalid value")}

  defp act(socket, permission, action, details) do
    admin = socket.assigns.current_account

    if permission in socket.assigns.permissions do
      gid = socket.assigns.guild_id

      case Portal.guild_action(gid, action, "portal:" <> admin.email) do
        :ok ->
          name = if socket.assigns.guild, do: socket.assigns.guild.name
          Authorization.log_action(admin, "guild.#{action_name(action)}", "guild", gid, Map.put(details, :guild, name))
          {:noreply, socket |> put_flash(:info, "Done") |> load()}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, "Refused: #{reason |> to_string() |> String.replace("_", " ")}")}
      end
    else
      {:noreply, put_flash(socket, :error, "You need the #{permission} permission")}
    end
  end

  defp action_name(action) when is_atom(action), do: action
  defp action_name(action), do: elem(action, 0)

  ## View helpers

  defp money(copper) when is_integer(copper) do
    sign = if copper < 0, do: "-", else: ""
    c = abs(copper)
    "#{sign}#{div(c, 1_000_000)}p #{rem(div(c, 10_000), 100)}g #{rem(div(c, 100), 100)}s #{rem(c, 100)}c"
  end

  defp money(_), do: "0c"

  defp time(nil), do: ""
  defp time(%DateTime{} = t), do: Calendar.strftime(t, "%Y-%m-%d %H:%M")
  defp time(%NaiveDateTime{} = t), do: Calendar.strftime(t, "%Y-%m-%d %H:%M")

  defp item_name(id) do
    with {:ok, item} <- BezgelorData.Store.get(:items, id),
         name when is_binary(name) <- BezgelorData.text_or_nil(Map.get(item, :name_text_id, 0)) do
      name
    else
      _ -> "Item #{id}"
    end
  end

  defp perk_name(id) do
    case Enum.find(Portal.guild_perk_catalog(), &(&1.id == id)) do
      %{name: name} -> name
      nil -> "Perk #{id}"
    end
  end

  defp permission_names(mask), do: mask |> Permissions.names() |> Enum.map_join(", ", &String.replace(to_string(&1), "_", " "))

  defp bank_tab_count(guild), do: BezgelorWorld.Guild.View.bank_tabs(guild)

  defp tab_name(guild, tab) do
    case Enum.at(Map.get(guild, :bank_tab_names, []), tab) do
      name when is_binary(name) and name != "" -> name
      _ -> "Tab #{tab + 1}"
    end
  end

  defp log_line(%{type: type} = e) when type in 0..6 do
    who = e.character_name || if(type in 3..5, do: "#" <> to_string(e.character_id), else: "")
    subject = if type in 1..2, do: perk_name(e.character_id), else: who
    "#{Map.get(@news, type)}: #{subject}"
  end

  defp log_line(%{type: type} = e) when type in 1000..1001 do
    "#{e.character_name || "?"} #{if type == 1000, do: "deposited", else: "withdrew"} #{money(e.amount)}"
  end

  defp log_line(%{type: type} = e) when type in 2000..2001 do
    "#{e.character_name || "?"} repaired for #{money(e.amount)}"
  end

  defp log_line(%{type: type} = e) when type >= 100_000 do
    verb = if rem(type, 1000) == 0, do: "deposited", else: "withdrew"
    "#{e.character_name || "GM"} #{verb} #{e.amount} x #{item_name(e.item_id)}"
  end

  defp log_line(e), do: "Event #{e.type}"

  defp class_name(id), do: GameData.class_name(id)

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div :if={"guilds.view" not in @permissions} class="alert alert-warning">
        You need the guilds.view permission
      </div>

      <div :if={"guilds.view" in @permissions and is_nil(@guild)} class="alert">
        There is no such guild. <.link navigate={~p"/admin/guilds"} class="link">Back to the list</.link>
      </div>

      <div :if={@guild} class="space-y-6">
        <div>
          <.link navigate={~p"/admin/guilds"} class="text-sm link link-hover">&larr; All guilds</.link>
          <h1 class="text-2xl font-bold" id="guild-name">
            {@guild.name}
            <span :if={@guild.disbanded} class="badge badge-ghost align-middle">Disbanded {time(@guild.deleted_at)}</span>
          </h1>
          <p class="text-base-content/70">
            {BezgelorWorld.Guild.Types.name(@guild.type)} #{@guild.id}
            <span :if={not @guild.disbanded}>
              &middot; {length(@guild.members_view)} members &middot; influence {@guild.influence} &middot; bank {money(@guild.money)}
            </span>
          </p>
          <p :if={@guild[:motd] not in [nil, ""]} class="italic">{@guild.motd}</p>
        </div>

        <div :if={not @guild.disbanded} class="grid grid-cols-1 lg:grid-cols-2 gap-6">
          <div class="card bg-base-100 shadow lg:col-span-2">
            <div class="card-body">
              <h2 class="card-title">Roster</h2>
              <table id="guild-roster" class="table table-sm">
                <thead>
                  <tr>
                    <th>Name</th>
                    <th>Class</th>
                    <th>Level</th>
                    <th>Rank</th>
                    <th>Note</th>
                    <th>Joined</th>
                    <th></th>
                  </tr>
                </thead>
                <tbody>
                  <tr :for={m <- @guild.members_view} id={"member-#{m.character_id}"}>
                    <td>
                      <span :if={m.online} class="inline-block w-2 h-2 rounded-full bg-success mr-1" title="Online"></span>
                      <a href={"/admin/characters/#{m.character_id}"} class="link link-hover">{m.name}</a>
                      <span :if={m.character_id == @guild.leader_id} class="badge badge-sm badge-primary">Leader</span>
                    </td>
                    <td>{class_name(m.class)}</td>
                    <td>{m.level}</td>
                    <td>{get_in(@guild.ranks, [m.rank, :name]) || m.rank}</td>
                    <td class="max-w-xs truncate">{m.note}</td>
                    <td>{time(m.joined_at)}</td>
                    <td class="whitespace-nowrap">
                      <button
                        :if={"guilds.manage" in @permissions and m.character_id != @guild.leader_id}
                        type="button"
                        class="btn btn-ghost btn-xs"
                        phx-click="leader"
                        phx-value-character={m.character_id}
                        data-confirm={"Make #{m.name} the leader?"}
                      >
                        Make leader
                      </button>
                      <button
                        :if={"guilds.manage" in @permissions and m.character_id != @guild.leader_id}
                        type="button"
                        class="btn btn-ghost btn-xs text-error"
                        phx-click="kick"
                        phx-value-character={m.character_id}
                        data-confirm={"Remove #{m.name} from #{@guild.name}?"}
                      >
                        Kick
                      </button>
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>
          </div>

          <div class="card bg-base-100 shadow">
            <div class="card-body">
              <h2 class="card-title">Ranks</h2>
              <table id="guild-ranks" class="table table-sm">
                <thead>
                  <tr>
                    <th>#</th>
                    <th>Name</th>
                    <th>Permissions</th>
                  </tr>
                </thead>
                <tbody>
                  <tr :for={{index, rank} <- Enum.sort(@guild.ranks)} :if={rank.name not in [nil, ""]}>
                    <td>{index}</td>
                    <td>{rank.name}</td>
                    <td class="text-xs">{permission_names(rank.permissions)}</td>
                  </tr>
                </tbody>
              </table>
            </div>
          </div>

          <div class="card bg-base-100 shadow">
            <div class="card-body">
              <h2 class="card-title">Perks</h2>
              <p :if={map_size(@guild.perks) == 0} class="text-base-content/50">None unlocked</p>
              <ul id="guild-perks" class="text-sm">
                <li :for={{id, active_until} <- Enum.sort(@guild.perks)}>
                  {perk_name(id)}
                  <span :if={active_until} class="badge badge-sm badge-success">active</span>
                </li>
              </ul>
              <form method="post" :if={"guilds.manage_bank" in @permissions} id="perk-form" phx-submit="perk" class="flex gap-2 items-end">
                <select name="perk" class="select select-bordered select-sm">
                  <option :for={p <- @perk_catalog} :if={not Map.has_key?(@guild.perks, p.id)} value={p.id}>{p.name} ({p.id})</option>
                </select>
                <button type="submit" class="btn btn-sm">Unlock free</button>
              </form>

              <form method="post" :if={"guilds.manage_bank" in @permissions} id="influence-form" phx-submit="influence" class="flex gap-2 items-end">
                <input type="text" name="amount" placeholder="Influence (+/-)" class="input input-bordered input-sm" />
                <button type="submit" class="btn btn-sm">Add influence</button>
              </form>
            </div>
          </div>

          <div class="card bg-base-100 shadow lg:col-span-2">
            <div class="card-body">
              <h2 class="card-title">Bank</h2>
              <p>Credits: <strong id="bank-money">{money(@guild.money)}</strong></p>
              <p :if={bank_tab_count(@guild) == 0} class="text-base-content/50">No bank tabs (a guild buys them with perks)</p>
              <div :for={tab <- 0..(bank_tab_count(@guild) - 1)//1} class="mb-2">
                <h3 class="font-semibold">{tab_name(@guild, tab)}</h3>
                <table class="table table-xs" id={"bank-tab-#{tab}"}>
                  <tbody>
                    <tr :for={i <- Enum.filter(@guild.bank_items, &(&1.tab == tab))} id={"bank-item-#{i.id}"}>
                      <td>#{i.slot}</td>
                      <td>{item_name(i.item_id)}</td>
                      <td>x{i.quantity}</td>
                      <td>
                        <button
                          :if={"guilds.manage_bank" in @permissions}
                          type="button"
                          class="btn btn-ghost btn-xs text-error"
                          phx-click="take"
                          phx-value-id={i.id}
                          data-confirm={"Remove #{i.quantity} x #{item_name(i.item_id)} from the bank?"}
                        >
                          Remove
                        </button>
                      </td>
                    </tr>
                  </tbody>
                </table>
              </div>

              <div :if={"guilds.manage_bank" in @permissions} class="flex flex-wrap gap-4">
                <form method="post" id="money-form" phx-submit="money" class="flex gap-2 items-end">
                  <input type="text" name="amount" placeholder="Copper (+/-)" class="input input-bordered input-sm" />
                  <button type="submit" class="btn btn-sm">Change credits</button>
                </form>
                <form method="post" :if={bank_tab_count(@guild) > 0} id="give-form" phx-submit="give" class="flex gap-2 items-end">
                  <select name="tab" class="select select-bordered select-sm">
                    <option :for={tab <- 0..(bank_tab_count(@guild) - 1)//1} value={tab}>{tab_name(@guild, tab)}</option>
                  </select>
                  <input type="text" name="item" placeholder="Item id" class="input input-bordered input-sm w-28" />
                  <input type="text" name="count" value="1" class="input input-bordered input-sm w-20" />
                  <button type="submit" class="btn btn-sm">Put in bank</button>
                </form>
              </div>
            </div>
          </div>
        </div>

        <div class="card bg-base-100 shadow">
          <div class="card-body">
            <h2 class="card-title">Logs</h2>
            <div class="flex flex-wrap gap-1">
              <button
                :for={{kind, label} <- [{"news", "News"}, {"money", "Credits"}, {"repair", "Repairs"}] ++ for(t <- 0..(max(bank_tab_count(@guild), 1) - 1), do: {"tab#{t}", tab_name(@guild, t)})}
                type="button"
                class={["btn btn-xs", @log_kind == kind && "btn-primary"]}
                phx-click="log"
                phx-value-kind={kind}
              >
                {label}
              </button>
            </div>
            <p :if={@log == []} class="text-base-content/50">Nothing logged</p>
            <ul id="guild-log" class="text-sm">
              <li :for={e <- @log}>
                <span class="text-base-content/50">{time(e.at)}</span> {log_line(e)}
              </li>
            </ul>
          </div>
        </div>

        <div :if={not @guild.disbanded and "guilds.manage" in @permissions} class="card bg-base-100 shadow">
          <div class="card-body">
            <h2 class="card-title">Game master</h2>
            <form method="post" id="rename-form" phx-submit="rename" class="flex gap-2 items-end">
              <input type="text" name="name" value={@guild.name} class="input input-bordered input-sm" />
              <button type="submit" class="btn btn-sm">Rename</button>
            </form>
            <div class="flex gap-2">
              <button type="button" class="btn btn-sm" phx-click="force_rename" data-confirm="Ask the leader for a new name?">
                Ask for a new name
              </button>
              <button
                type="button"
                id="disband"
                class="btn btn-sm btn-error"
                phx-click="disband"
                data-confirm={"Disband #{@guild.name}? This cannot be undone."}
              >
                Disband
              </button>
            </div>
          </div>
        </div>
      </div>
    </div>
    """
  end
end
