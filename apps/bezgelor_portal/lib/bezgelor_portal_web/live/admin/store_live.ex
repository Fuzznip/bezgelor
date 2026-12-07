defmodule BezgelorPortalWeb.Admin.StoreLive do
  @moduledoc """
  The in-game store, for staff (`store.view`; changes need `store.manage`):

    * **Catalog**: the designed offers (`BezgelorWorld.Storefront.Catalog`: built from the
      client's AccountItem, Item2 and StoreDisplayInfo tables, priced by
      `BezgelorWorld.Storefront.Pricing`, all designed values). Search, filter by category,
      kind and sale state; switch an offer off, change its premium and Omnibit prices and
      its display flags, or put it back to the defaults. Changes are audited
      (`store.offer_update`, `store.offer_reset`) and reach a client at its next catalog
      request.
    * **Purchases**: the log of every purchase (buyer, price, list price, mode, gift), and
      the totals by currency and mode.
    * **Rewards**: an account's Cosmic Reward Points and tiers and its daily login
      counters (grants are on the account's page, which links here).

  The storefront mode (`:paid` or `:free`) is configuration; it is shown at the top. In
  `:paid` mode the premium currencies exist only by grant: use the account page or
  `/c currency account add`.
  """
  use BezgelorPortalWeb, :live_view

  alias BezgelorDb.{Accounts, Authorization}
  alias BezgelorWorld.Portal

  @per_page 40
  @tabs ~w(catalog purchases rewards)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Store",
       tabs: @tabs,
       tab: "catalog",
       mode: Portal.store_mode(),
       categories: Portal.store_categories(),
       kinds: Portal.store_kinds(),
       filters: %{"query" => "", "category" => "", "kind" => "", "state" => "all"},
       page: 0,
       offers: %{rows: [], total: 0},
       purchases: [],
       purchase_filter: %{"account" => "", "mode" => ""},
       totals: [],
       lookup: "",
       rewards: nil,
       lookup_account: nil,
       notice: nil,
       can_manage: false
     )
     |> assign(can_manage: Authorization.has_permission?(socket.assigns.current_account, "store.manage")),
     layout: {BezgelorPortalWeb.Layouts, :admin}}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tab = if params["tab"] in @tabs, do: params["tab"], else: "catalog"
    {:noreply, socket |> assign(tab: tab) |> load()}
  end

  # -- loading -----------------------------------------------------------------------------

  defp load(%{assigns: %{tab: "catalog"}} = socket) do
    f = socket.assigns.filters

    opts = [
      query: f["query"],
      category_id: int(f["category"]),
      kind: kind(f["kind"], socket.assigns.kinds),
      state: String.to_existing_atom(f["state"]),
      limit: @per_page,
      offset: socket.assigns.page * @per_page
    ]

    assign(socket, offers: Portal.store_offers(opts))
  end

  defp load(%{assigns: %{tab: "purchases"}} = socket) do
    f = socket.assigns.purchase_filter

    opts =
      [limit: 100]
      |> put_opt(:account_id, int(f["account"]))
      |> put_opt(:mode, if(f["mode"] in ["paid", "free"], do: f["mode"]))

    assign(socket, purchases: Portal.store_purchases(opts), totals: Portal.store_totals())
  end

  defp load(socket), do: socket

  defp put_opt(opts, _key, nil), do: opts
  defp put_opt(opts, key, value), do: Keyword.put(opts, key, value)

  defp int(v) when v in [nil, ""], do: nil

  defp int(v) do
    case Integer.parse(v) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp kind(v, kinds), do: Enum.find(kinds, &(Atom.to_string(&1) == v))

  # -- events ------------------------------------------------------------------------------

  @impl true
  def handle_event("filter", %{"filters" => filters}, socket) do
    {:noreply, socket |> assign(filters: Map.merge(socket.assigns.filters, filters), page: 0, notice: nil) |> load()}
  end

  def handle_event("page", %{"to" => to}, socket) do
    page = max(String.to_integer(to), 0)
    {:noreply, socket |> assign(page: page) |> load()}
  end

  def handle_event("purchase_filter", %{"pf" => pf}, socket) do
    {:noreply, socket |> assign(purchase_filter: Map.merge(socket.assigns.purchase_filter, pf)) |> load()}
  end

  def handle_event("save_offer", %{"offer_id" => id} = params, socket) do
    if socket.assigns.can_manage do
      offer_id = String.to_integer(id)
      attrs = Map.take(params, ["premium_price", "alternative_price", "active"])
      attrs = Map.put_new(attrs, "active", "off")

      case Portal.store_update_offer(offer_id, attrs, "admin #{socket.assigns.current_account.email}") do
        {:ok, setting} ->
          audit(socket, "store.offer_update", offer_id, %{
            active: setting.active,
            premium_price: setting.premium_price,
            alternative_price: setting.alternative_price
          })

          {:noreply, socket |> assign(notice: {:info, "Offer #{offer_id} saved"}) |> load()}

        {:error, message} ->
          {:noreply, assign(socket, notice: {:error, message})}
      end
    else
      {:noreply, assign(socket, notice: {:error, "You may not change the store (store.manage)"})}
    end
  end

  def handle_event("reset_offer", %{"id" => id}, socket) do
    if socket.assigns.can_manage do
      offer_id = String.to_integer(id)
      Portal.store_reset_offer(offer_id)
      audit(socket, "store.offer_reset", offer_id, %{})
      {:noreply, socket |> assign(notice: {:info, "Offer #{offer_id} is back to the defaults"}) |> load()}
    else
      {:noreply, assign(socket, notice: {:error, "You may not change the store (store.manage)"})}
    end
  end

  def handle_event("lookup", %{"account" => text}, socket) do
    account =
      case int(String.trim(text)) do
        nil -> Accounts.get_by_email(String.trim(text))
        id -> Accounts.get_by_id(id)
      end

    case account do
      nil ->
        {:noreply, assign(socket, lookup: text, rewards: nil, lookup_account: nil, notice: {:error, "No such account"})}

      account ->
        {:noreply,
         assign(socket, lookup: text, lookup_account: account, rewards: Portal.account_rewards(account.id), notice: nil)}
    end
  end

  defp audit(socket, action, offer_id, details) do
    Authorization.log_action(socket.assigns.current_account, action, "store_offer", offer_id, details)
  end

  # -- rendering helpers ---------------------------------------------------------------------

  defp time(%DateTime{} = t), do: Calendar.strftime(t, "%Y-%m-%d %H:%M")
  defp time(%NaiveDateTime{} = t), do: Calendar.strftime(t, "%Y-%m-%d %H:%M")
  defp time(_), do: ""

  defp category_name(categories, id) do
    case Enum.find(categories, &(&1.id == id)) do
      nil -> "#{id}"
      c -> c.name
    end
  end

  defp pages(total), do: max(div(total + @per_page - 1, @per_page), 1)

  defp notice_class({:info, _}), do: "alert-success"
  defp notice_class({:error, _}), do: "alert-error"

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div>
        <h1 class="text-2xl font-bold">Store</h1>
        <p class="text-base-content/70">
          The in-game store. Offers are designed from the client's tables and priced by us (the client has no prices).
          Storefront mode:
          <span id="store-mode" class={"badge #{if @mode == :free, do: "badge-warning", else: "badge-info"}"}>{@mode}</span>
          <span :if={@mode == :paid}>
            Premium currencies and service tokens exist only by grant (the account page, or <SiteComponents.game_command>/c currency account add</SiteComponents.game_command>).
          </span>
          <span :if={@mode == :free}>Every price shows as 0 and purchases are granted.</span>
        </p>
      </div>

      <div role="tablist" class="tabs tabs-boxed bg-base-100 p-1 w-fit">
        <.link :for={t <- @tabs} patch={~p"/admin/store?tab=#{t}"} role="tab" class={"tab #{if @tab == t, do: "tab-active"}"} id={"tab-#{t}"}>
          {String.capitalize(t)}
        </.link>
      </div>

      <div :if={@notice} id="store-notice" class={"alert #{notice_class(@notice)}"}>{elem(@notice, 1)}</div>

      <div :if={@tab == "catalog"} class="space-y-4">
        <form method="post" id="catalog-filter" phx-change="filter" phx-submit="filter" class="card bg-base-100 shadow">
          <div class="card-body flex flex-row flex-wrap gap-3 items-end">
            <label class="form-control">
              <span class="label-text">Name or id</span>
              <input name="filters[query]" value={@filters["query"]} class="input input-bordered input-sm w-48" phx-debounce="300" />
            </label>
            <label class="form-control">
              <span class="label-text">Category</span>
              <select name="filters[category]" class="select select-bordered select-sm">
                <option value="">All</option>
                <option :for={c <- @categories} value={c.id} selected={@filters["category"] == "#{c.id}"}>
                  {if c.parent_id != 0, do: "- "}{c.name}
                </option>
              </select>
            </label>
            <label class="form-control">
              <span class="label-text">Kind</span>
              <select name="filters[kind]" class="select select-bordered select-sm">
                <option value="">All</option>
                <option :for={k <- @kinds} value={k} selected={@filters["kind"] == "#{k}"}>{k}</option>
              </select>
            </label>
            <label class="form-control">
              <span class="label-text">State</span>
              <select name="filters[state]" class="select select-bordered select-sm">
                <option :for={s <- ~w(all on off)} value={s} selected={@filters["state"] == s}>{s}</option>
              </select>
            </label>
            <span class="text-sm text-base-content/60" id="offer-total">{@offers.total} offers</span>
          </div>
        </form>

        <div class="card bg-base-100 shadow overflow-x-auto">
          <table id="offer-rows" class="table table-sm">
            <thead>
              <tr><th>Id</th><th>Offer</th><th>Category</th><th>Sold</th><th>Premium</th><th>Omnibits</th><th>On sale</th><th></th></tr>
            </thead>
            <tbody>
              <tr :if={@offers.rows == []}><td colspan="8" class="text-center text-base-content/50">No offers</td></tr>
              <tr :for={o <- @offers.rows} id={"offer-#{o.id}"}>
                <td class="font-mono text-xs">{o.id}</td>
                <td>
                  {o.name}
                  <span class="badge badge-ghost badge-xs ml-1">{o.kind}</span>
                  <span :if={o.changed?} class="badge badge-warning badge-xs ml-1">changed</span>
                </td>
                <td class="text-xs">{category_name(@categories, o.category_id)}</td>
                <td class="text-xs">{o.sold}</td>
                <td>
                  <input form={"offer-form-#{o.id}"} type="hidden" name="offer_id" value={o.id} />
                  <input form={"offer-form-#{o.id}"} name="premium_price" value={o.premium_price} class="input input-bordered input-xs w-20" disabled={not @can_manage} />
                </td>
                <td>
                  <input form={"offer-form-#{o.id}"} name="alternative_price" value={o.alternative_price} class="input input-bordered input-xs w-24" disabled={not @can_manage} />
                </td>
                <td>
                  <input form={"offer-form-#{o.id}"} type="checkbox" name="active" value="on" checked={o.active} class="checkbox checkbox-sm" disabled={not @can_manage} />
                </td>
                <td class="whitespace-nowrap">
                  <button :if={@can_manage} form={"offer-form-#{o.id}"} class="btn btn-primary btn-xs">Save</button>
                  <button :if={@can_manage and o.changed?} type="button" class="btn btn-ghost btn-xs" phx-click="reset_offer" phx-value-id={o.id}>Reset</button>
                </td>
              </tr>
            </tbody>
          </table>
          <form method="post" :for={o <- @offers.rows} id={"offer-form-#{o.id}"} phx-submit="save_offer"></form>
        </div>

        <div class="flex gap-2 items-center">
          <button :if={@page > 0} id="prev-page" class="btn btn-sm" phx-click="page" phx-value-to={@page - 1}>Previous</button>
          <span class="text-sm">Page {@page + 1} of {pages(@offers.total)}</span>
          <button :if={@page + 1 < pages(@offers.total)} id="next-page" class="btn btn-sm" phx-click="page" phx-value-to={@page + 1}>Next</button>
        </div>
      </div>

      <div :if={@tab == "purchases"} class="space-y-4">
        <div class="card bg-base-100 shadow">
          <div class="card-body">
            <h2 class="card-title">Spent in the store</h2>
            <p :if={@totals == []} class="text-base-content/50">No purchases yet</p>
            <table :if={@totals != []} id="store-totals" class="table table-sm w-fit">
              <thead><tr><th>Currency</th><th>Mode</th><th>Purchases</th><th>Spent</th></tr></thead>
              <tbody>
                <tr :for={t <- @totals}><td>{t.currency}</td><td>{t.mode}</td><td>{t.purchases}</td><td>{t.spent}</td></tr>
              </tbody>
            </table>
          </div>
        </div>

        <form method="post" id="purchase-filter" phx-change="purchase_filter" class="card bg-base-100 shadow">
          <div class="card-body flex flex-row flex-wrap gap-3 items-end">
            <label class="form-control">
              <span class="label-text">Account id</span>
              <input name="pf[account]" value={@purchase_filter["account"]} class="input input-bordered input-sm w-32" phx-debounce="300" />
            </label>
            <label class="form-control">
              <span class="label-text">Mode</span>
              <select name="pf[mode]" class="select select-bordered select-sm">
                <option value="">Both</option>
                <option value="paid" selected={@purchase_filter["mode"] == "paid"}>paid</option>
                <option value="free" selected={@purchase_filter["mode"] == "free"}>free</option>
              </select>
            </label>
          </div>
        </form>

        <div class="card bg-base-100 shadow overflow-x-auto">
          <table id="purchase-rows" class="table table-sm">
            <thead>
              <tr><th>Time (UTC)</th><th>Account</th><th>Offer</th><th>Qty</th><th>Paid</th><th>List price</th><th>Mode</th><th>Gift to</th><th>Cosmic points</th></tr>
            </thead>
            <tbody>
              <tr :if={@purchases == []}><td colspan="9" class="text-center text-base-content/50">No purchases</td></tr>
              <tr :for={p <- @purchases} id={"purchase-#{p.id}"}>
                <td class="whitespace-nowrap font-mono text-xs">{time(p.at)}</td>
                <td class="text-xs">
                  <.link navigate={~p"/admin/users/#{p.account_id}"} class="link">{p.email || p.account_id}</.link>
                </td>
                <td>{p.offer_name} <span class="font-mono text-xs text-base-content/50">#{p.offer_id}</span></td>
                <td>{p.quantity}</td>
                <td>{p.price} <span class="text-xs">{p.currency}</span></td>
                <td>{p.list_price}</td>
                <td><span class={"badge badge-sm #{if p.mode == "free", do: "badge-warning", else: "badge-info"}"}>{p.mode}</span></td>
                <td class="text-xs">{p.gift_to}</td>
                <td>{p.loyalty_points}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>

      <div :if={@tab == "rewards"} class="space-y-4">
        <form method="post" id="reward-lookup" phx-submit="lookup" class="card bg-base-100 shadow">
          <div class="card-body flex flex-row gap-3 items-end">
            <label class="form-control">
              <span class="label-text">Account id or email</span>
              <input name="account" value={@lookup} class="input input-bordered input-sm w-64" />
            </label>
            <button class="btn btn-primary btn-sm">Show</button>
          </div>
        </form>

        <div :if={@rewards} id="account-rewards" class="card bg-base-100 shadow">
          <div class="card-body">
            <h2 class="card-title">
              <.link navigate={~p"/admin/users/#{@lookup_account.id}"} class="link">{@lookup_account.email}</.link>
            </h2>
            <p>Cosmic Reward Points: <strong id="cosmic-points">{@rewards.cosmic_points}</strong> (active tier: track {@rewards.active_tier})</p>
            <table class="table table-sm w-fit">
              <thead><tr><th>Track</th><th>Points</th><th>Max</th><th>Claimed (bits)</th></tr></thead>
              <tbody>
                <tr :for={t <- @rewards.tiers}>
                  <td>{t.track_id}</td><td>{t.points}</td><td>{t.max}</td><td class="font-mono">{Integer.to_string(t.claimed, 2)}</td>
                </tr>
              </tbody>
            </table>
            <p :if={@rewards.daily} id="daily-login">
              Daily login: day {@rewards.daily.total_days}, streak {@rewards.daily.streak_days},
              claimed through day {@rewards.daily.claimed_through}, {@rewards.daily.waiting} waiting
              (last counted {@rewards.daily.last_login_on}).
            </p>
            <p :if={!@rewards.daily} class="text-base-content/50">No login days counted yet.</p>
          </div>
        </div>
      </div>
    </div>
    """
  end
end
