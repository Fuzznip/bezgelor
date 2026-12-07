defmodule BezgelorPortalWeb.Admin.MarketplaceLive do
  @moduledoc """
  The marketplace admin page (`BezgelorWorld.Marketplace.Admin`): the
  commodity exchange (CX) and the auction house (AH). Needs `market.view`;
  the actions need `market.manage`.

    * **Overview**: what the marketplace holds (credits in buy orders and
      bids, units on sale), the switches that turn the CX and the AH off,
      the busiest commodities and the credits the fees destroyed, from the
      event stream.
    * **Orders** and **Auctions**: every open one with its owner, item,
      prices and time left. Staff can cancel one: the owner is mailed what
      it held (the unfilled part's credits or items; the bid back to a
      leading bidder and the item to the seller), told if online, and the
      action is audit-logged (`market.cancel_order`, `market.cancel_auction`).
    * **Charts**: trades per hour or day from the event stream (`market.trade`):
      volume in credits and in units, and the average price, for every
      commodity or one.
  """
  use BezgelorPortalWeb, :live_view

  alias BezgelorDb.Authorization
  alias BezgelorPortalWeb.StreamCharts
  alias BezgelorWorld.Marketplace
  alias BezgelorWorld.Marketplace.Admin

  @windows %{"24h" => 24, "3d" => 72, "7d" => 168, "30d" => 720}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: :timer.send_interval(10_000, self(), :refresh)

    permissions = Authorization.get_account_permissions(socket.assigns.current_account) |> Enum.map(& &1.key)

    socket =
      assign(socket,
        page_title: "Marketplace",
        permissions: permissions,
        can_view: "market.view" in permissions,
        can_manage: "market.manage" in permissions,
        tab: :overview,
        window: "24h",
        item: "",
        orders: [],
        auctions: [],
        holdings: nil,
        activity: nil,
        disabled: Marketplace.disabled(),
        series: []
      )

    {:ok, socket, layout: {BezgelorPortalWeb.Layouts, :admin}}
  end

  defp view?(socket), do: socket.assigns.can_view
  defp manage?(socket), do: socket.assigns.can_manage

  @impl true
  def handle_params(params, _uri, socket) do
    tab =
      case params["tab"] do
        "orders" -> :orders
        "auctions" -> :auctions
        "charts" -> :charts
        _ -> :overview
      end

    window = if Map.has_key?(@windows, params["window"]), do: params["window"], else: "24h"
    socket = assign(socket, tab: tab, window: window, item: params["item"] || "")
    {:noreply, if(view?(socket), do: load(socket), else: socket)}
  end

  @impl true
  def handle_info(:refresh, socket), do: {:noreply, if(view?(socket), do: load(socket), else: socket)}

  defp load(socket) do
    hours = Map.fetch!(@windows, socket.assigns.window)

    case socket.assigns.tab do
      :overview ->
        assign(socket, holdings: Admin.holdings(), activity: Admin.activity(hours), disabled: Marketplace.disabled())

      :orders ->
        assign(socket, orders: Admin.orders(limit: 200, item_id: item_filter(socket)))

      :auctions ->
        assign(socket, auctions: Admin.auctions(limit: 200, item_id: item_filter(socket)))

      :charts ->
        assign(socket, series: Admin.trade_series(hours, item_filter(socket)))
    end
  end

  defp item_filter(socket) do
    case Integer.parse(socket.assigns.item) do
      {id, ""} when id > 0 -> id
      _ -> nil
    end
  end

  @impl true
  def handle_event("filter", params, socket) do
    query = %{"tab" => to_string(socket.assigns.tab), "window" => params["window"] || socket.assigns.window, "item" => params["item"] || ""}
    {:noreply, push_patch(socket, to: ~p"/admin/marketplace?#{query}")}
  end

  def handle_event("cancel_order", %{"id" => id}, socket) do
    with true <- manage?(socket), {order_id, ""} <- Integer.parse(id), {:ok, r} <- Admin.cancel_order(order_id, socket.assigns.current_account.id) do
      Authorization.log_action(socket.assigns.current_account, "market.cancel_order", "market_order", order_id, %{
        character_id: r.order.character_id,
        item_id: r.order.item_id,
        side: r.order.side,
        remaining: r.order.remaining,
        refund_credits: r.refund_credits,
        refund_items: r.refund_items
      })

      {:noreply, socket |> put_flash(:info, "Order #{order_id} cancelled; its owner is mailed the refund") |> load()}
    else
      false -> {:noreply, put_flash(socket, :error, "You need the market.manage permission")}
      _ -> {:noreply, socket |> put_flash(:error, "That order is already closed") |> load()}
    end
  end

  def handle_event("cancel_auction", %{"id" => id}, socket) do
    with true <- manage?(socket), {auction_id, ""} <- Integer.parse(id), {:ok, r} <- Admin.cancel_auction(auction_id, socket.assigns.current_account.id) do
      Authorization.log_action(socket.assigns.current_account, "market.cancel_auction", "market_auction", auction_id, %{
        seller_id: r.auction.seller_id,
        item_id: r.auction.item_id,
        quantity: r.auction.quantity,
        top_bidder_id: r.auction.top_bidder_id,
        refund_credits: r.refund_credits
      })

      {:noreply, socket |> put_flash(:info, "Auction #{auction_id} cancelled; the item is mailed back and a leading bid refunded") |> load()}
    else
      false -> {:noreply, put_flash(socket, :error, "You need the market.manage permission")}
      _ -> {:noreply, socket |> put_flash(:error, "That auction is already closed") |> load()}
    end
  end

  def handle_event("switch", %{"exchange" => exchange, "to" => to}, socket) do
    with true <- manage?(socket), exchange when exchange in [:commodities, :auctions] <- exchange_atom(exchange) do
      disabled = Marketplace.disabled()
      new = if to == "off", do: Enum.uniq([exchange | disabled]), else: List.delete(disabled, exchange)
      :ok = Marketplace.set_disabled(new)

      Authorization.log_action(socket.assigns.current_account, "market.switch", "marketplace", 0, %{exchange: exchange, to: to})
      {:noreply, socket |> put_flash(:info, "#{label(exchange)} switched #{to}") |> load()}
    else
      _ -> {:noreply, put_flash(socket, :error, "You need the market.manage permission")}
    end
  end

  defp exchange_atom("commodities"), do: :commodities
  defp exchange_atom("auctions"), do: :auctions
  defp exchange_atom(_), do: nil

  defp label(:commodities), do: "The commodity exchange"
  defp label(:auctions), do: "The auction house"

  # -- view -----------------------------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div>
        <h1 class="text-2xl font-bold">Marketplace</h1>
        <p class="text-base-content/70">
          The commodity exchange (buy and sell orders by price, then time) and the auction house.
          Everything a listing holds is in the database; payouts and refunds go out by mail.
        </p>
      </div>

      <div :if={not @can_view} class="alert alert-warning">You need the market.view permission</div>

      <div :if={@can_view} class="space-y-6">
        <div role="tablist" class="tabs tabs-boxed w-fit">
          <.link :for={{key, name} <- [overview: "Overview", orders: "Orders", auctions: "Auctions", charts: "Charts"]} patch={~p"/admin/marketplace?#{%{tab: key}}"} role="tab" id={"tab-#{key}"} class={["tab", @tab == key && "tab-active"]}>
            {name}
          </.link>
        </div>

        <.overview :if={@tab == :overview} holdings={@holdings} activity={@activity} disabled={@disabled} window={@window} can_manage={@can_manage} />
        <.orders_tab :if={@tab == :orders} orders={@orders} item={@item} window={@window} can_manage={@can_manage} />
        <.auctions_tab :if={@tab == :auctions} auctions={@auctions} item={@item} window={@window} can_manage={@can_manage} />
        <.charts_tab :if={@tab == :charts} series={@series} item={@item} window={@window} />
      </div>
    </div>
    """
  end

  attr :holdings, :map, default: nil
  attr :activity, :map, default: nil
  attr :disabled, :list, default: []
  attr :window, :string, required: true
  attr :can_manage, :boolean, default: false

  defp overview(assigns) do
    ~H"""
    <div class="space-y-6" id="market-overview">
      <div :if={@holdings} class="grid grid-cols-2 lg:grid-cols-4 gap-4">
        <div class="stat bg-base-100 shadow rounded-box">
          <div class="stat-title">Open orders</div>
          <div class="stat-value text-2xl" id="stat-orders">{@holdings.open_orders}</div>
        </div>
        <div class="stat bg-base-100 shadow rounded-box">
          <div class="stat-title">Open auctions</div>
          <div class="stat-value text-2xl" id="stat-auctions">{@holdings.open_auctions}</div>
        </div>
        <div class="stat bg-base-100 shadow rounded-box">
          <div class="stat-title">Held in buy orders</div>
          <div class="stat-value text-2xl" id="stat-escrow">{money(@holdings.buy_escrow)}</div>
        </div>
        <div class="stat bg-base-100 shadow rounded-box">
          <div class="stat-title">Held in bids</div>
          <div class="stat-value text-2xl" id="stat-bids">{money(@holdings.bids)}</div>
        </div>
      </div>

      <div class="card bg-base-100 shadow">
        <div class="card-body">
          <h2 class="card-title">Switches</h2>
          <p class="text-sm text-base-content/70">
            Switching an exchange off closes its windows and refuses new orders, listings and bids; what is open keeps running and expiring.
          </p>
          <div class="flex gap-6">
            <div :for={{exchange, name} <- [commodities: "Commodity exchange", auctions: "Auction house"]} class="flex items-center gap-3" id={"switch-#{exchange}"}>
              <span class="font-medium">{name}</span>
              <span class={["badge", exchange in @disabled && "badge-error" || "badge-success"]}>{if exchange in @disabled, do: "off", else: "on"}</span>
              <button :if={@can_manage} type="button" class="btn btn-xs" phx-click="switch" phx-value-exchange={exchange} phx-value-to={if exchange in @disabled, do: "on", else: "off"} data-confirm={"Switch the #{name} #{if exchange in @disabled, do: "on", else: "off"}?"}>
                Switch {if exchange in @disabled, do: "on", else: "off"}
              </button>
            </div>
          </div>
        </div>
      </div>

      <form method="post" phx-change="filter" id="window-form" class="flex items-center gap-2">
        <label for="window" class="text-sm">Statistics window</label>
        <select name="window" id="window" class="select select-sm select-bordered">
          <option :for={w <- ["24h", "3d", "7d", "30d"]} value={w} selected={w == @window}>{w}</option>
        </select>
      </form>

      <div class="grid grid-cols-1 lg:grid-cols-2 gap-6" :if={@activity}>
        <div class="card bg-base-100 shadow">
          <div class="card-body">
            <h2 class="card-title">Busiest commodities</h2>
            <p :if={@activity.top_items == []} class="text-base-content/50">No trades in this window</p>
            <table :if={@activity.top_items != []} id="top-items" class="table table-sm">
              <thead><tr><th>Item</th><th>Trades</th><th>Units</th><th>Volume</th></tr></thead>
              <tbody>
                <tr :for={t <- @activity.top_items}>
                  <td>{BezgelorWorld.Marketplace.Rules.item_name(t.item_id)} <span class="opacity-50">({t.item_id})</span></td>
                  <td>{t.trades}</td>
                  <td>{StreamCharts.num(t.units)}</td>
                  <td>{money(StreamCharts.num(t.volume))}</td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
        <div class="card bg-base-100 shadow">
          <div class="card-body">
            <h2 class="card-title">Fees destroyed (a sink)</h2>
            <p :if={@activity.activity.fees == []} class="text-base-content/50">No fees in this window</p>
            <table :if={@activity.activity.fees != []} id="fees" class="table table-sm">
              <thead><tr><th>Fee</th><th>Count</th><th>Credits</th></tr></thead>
              <tbody>
                <tr :for={f <- @activity.activity.fees}>
                  <td>{f.kind}</td>
                  <td>{f.count}</td>
                  <td>{money(StreamCharts.num(f.amount))}</td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
      </div>

      <div class="card bg-base-100 shadow" :if={@holdings && @holdings.named_items != []}>
        <div class="card-body">
          <h2 class="card-title">Units held</h2>
          <table id="held-items" class="table table-sm">
            <thead><tr><th>Item</th><th>Units</th></tr></thead>
            <tbody>
              <tr :for={i <- Enum.take(@holdings.named_items, 15)}>
                <td>{i.item} <span class="opacity-50">({i.item_id})</span></td>
                <td>{i.units}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </div>
    """
  end

  attr :orders, :list, required: true
  attr :item, :string, required: true
  attr :window, :string, required: true
  attr :can_manage, :boolean, default: false

  defp orders_tab(assigns) do
    ~H"""
    <div class="card bg-base-100 shadow" id="market-orders">
      <div class="card-body">
        <h2 class="card-title">Open commodity orders</h2>
        <.filter_form item={@item} tab="orders" window={@window} />
        <p :if={@orders == []} class="text-base-content/50">No open orders</p>
        <table :if={@orders != []} id="orders-table" class="table table-sm">
          <thead>
            <tr><th>Id</th><th>Owner</th><th>Item</th><th>Side</th><th>Left / total</th><th>Per unit</th><th>Value</th><th>Expires</th><th></th></tr>
          </thead>
          <tbody>
            <tr :for={o <- @orders} id={"order-#{o.id}"}>
              <td>{o.id}</td>
              <td><a href={"/admin/characters/#{o.character_id}"} class="link link-hover">{o.character}</a></td>
              <td>{o.item} <span class="opacity-50">({o.item_id})</span></td>
              <td><span class={["badge badge-sm", o.side == :buy && "badge-info" || "badge-warning"]}>{o.side}</span></td>
              <td>{o.remaining} / {o.quantity}</td>
              <td>{money(o.unit_price)}</td>
              <td>{money(o.value)}</td>
              <td>{time_left(o.expires_at)}</td>
              <td>
                <button :if={@can_manage} type="button" class="btn btn-ghost btn-xs text-error" phx-click="cancel_order" phx-value-id={o.id} data-confirm={"Cancel order #{o.id}? #{o.character} is mailed what it holds."}>
                  Cancel
                </button>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
    """
  end

  attr :auctions, :list, required: true
  attr :item, :string, required: true
  attr :window, :string, required: true
  attr :can_manage, :boolean, default: false

  defp auctions_tab(assigns) do
    ~H"""
    <div class="card bg-base-100 shadow" id="market-auctions">
      <div class="card-body">
        <h2 class="card-title">Open auctions</h2>
        <.filter_form item={@item} tab="auctions" window={@window} />
        <p :if={@auctions == []} class="text-base-content/50">No open auctions</p>
        <table :if={@auctions != []} id="auctions-table" class="table table-sm">
          <thead>
            <tr><th>Id</th><th>Seller</th><th>Item</th><th>Min bid</th><th>Buyout</th><th>Leading bid</th><th>Bids</th><th>Expires</th><th></th></tr>
          </thead>
          <tbody>
            <tr :for={a <- @auctions} id={"auction-#{a.id}"}>
              <td>{a.id}</td>
              <td><a href={"/admin/characters/#{a.seller_id}"} class="link link-hover">{a.seller}</a></td>
              <td>{a.quantity} x {a.item} <span class="opacity-50">({a.item_id})</span></td>
              <td>{money(a.min_bid)}</td>
              <td>{if a.buyout > 0, do: money(a.buyout), else: "-"}</td>
              <td>{if a.current_bid > 0, do: "#{money(a.current_bid)} (#{a.top_bidder})", else: "-"}</td>
              <td>{a.bids}</td>
              <td>{time_left(a.expires_at)}</td>
              <td>
                <button :if={@can_manage} type="button" class="btn btn-ghost btn-xs text-error" phx-click="cancel_auction" phx-value-id={a.id} data-confirm={"Cancel auction #{a.id}? The item is mailed to #{a.seller}#{if a.top_bidder, do: " and #{a.top_bidder}'s bid refunded"}."}>
                  Cancel
                </button>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
    """
  end

  attr :series, :list, required: true
  attr :item, :string, required: true
  attr :window, :string, required: true

  defp charts_tab(assigns) do
    assigns =
      assign(assigns,
        price: Enum.map(assigns.series, &{stamp(&1.at), StreamCharts.num(&1.avg_price) |> round()}),
        units: Enum.map(assigns.series, &{stamp(&1.at), StreamCharts.num(&1.units)}),
        volume: Enum.map(assigns.series, &{stamp(&1.at), StreamCharts.num(&1.volume)})
      )

    ~H"""
    <div class="space-y-4" id="market-charts">
      <.filter_form item={@item} tab="charts" window={@window} />
      <div class="grid grid-cols-1 lg:grid-cols-2 gap-4">
        <StreamCharts.line id="price-chart" title="Average price per unit (copper)" points={@price} />
        <StreamCharts.line id="units-chart" title="Units traded" points={@units} />
        <StreamCharts.line id="volume-chart" title="Volume (credits)" points={@volume} />
        <StreamCharts.bars id="trades-chart" title="Trades per period" rows={Enum.map(@series, &{stamp(&1.at), &1.trades})} />
      </div>
    </div>
    """
  end

  attr :item, :string, required: true
  attr :tab, :string, required: true
  attr :window, :string, required: true

  defp filter_form(assigns) do
    ~H"""
    <form method="post" phx-change="filter" phx-submit="filter" id="item-filter" class="flex flex-wrap items-center gap-2">
      <label for="item" class="text-sm">Item id</label>
      <input type="text" name="item" id="item" value={@item} placeholder="all" class="input input-sm input-bordered w-28" phx-debounce="400" />
      <label for="window-select" class="text-sm">Window</label>
      <select name="window" id="window-select" class="select select-sm select-bordered">
        <option :for={w <- ["24h", "3d", "7d", "30d"]} value={w} selected={w == @window}>{w}</option>
      </select>
    </form>
    """
  end

  defp money(nil), do: "-"
  defp money(copper) when is_integer(copper), do: "#{copper} c"
  defp money(other), do: to_string(other)

  defp stamp(%NaiveDateTime{} = at), do: Calendar.strftime(at, "%d %b %H:%M")
  defp stamp(%DateTime{} = at), do: Calendar.strftime(at, "%d %b %H:%M")
  defp stamp(other), do: to_string(other)

  defp time_left(at) do
    seconds = DateTime.diff(at, DateTime.utc_now(), :second)

    cond do
      seconds <= 0 -> "ended"
      seconds < 3600 -> "#{div(seconds, 60)} m"
      seconds < 86_400 -> "#{div(seconds, 3600)} h"
      true -> "#{div(seconds, 86_400)} d #{div(rem(seconds, 86_400), 3600)} h"
    end
  end
end
