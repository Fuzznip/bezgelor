defmodule BezgelorPortalWeb.CharacterDetailLive do
  @moduledoc """
  LiveView for displaying detailed character information.

  Tabs:
  - Overview: Basic info, location, play time statistics
  - Inventory: Equipped items, bags, bank contents
  - Currencies: Gold and other in-game currencies
  - Duels: the character's duel record and recent duels
  - Mail: the character's mailbox as the game shows it (read-only; mail is
    read, collected and deleted in game at a mailbox)
  - Social: friends, rivals, ignores and invites waiting, read-only (the list is
    changed in the game; `BezgelorWorld.Social.Friends`)
  - Services: the bank, the equipment's durability and repair cost, and the
    bind point with the recall cooldown (read-only; `CharacterServicesComponent`)
  - Paths: path levels and the active path's missions (read-only;
    `CharacterPathsComponent`)

  Guild and tradeskill tabs were removed in the F1 cleanup (backed by invented
  schemas); they return with the guild and crafting ports.
  """
  use BezgelorPortalWeb, :live_view

  import BezgelorPortalWeb.DuelComponents

  alias BezgelorDb.{Characters, Friendships, Inventory}
  alias BezgelorWorld.Social.Presence
  alias BezgelorPortal.GameData
  alias BezgelorPortal.MailView

  @tabs ~w(overview inventory currencies duels guild events mail market services instances housing tradeskills paths achievements titles reputation lore zones npe abilities social wardrobe pets account)a

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    account = socket.assigns.current_account
    character_id = String.to_integer(id)

    case Characters.get_character(account.id, character_id) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "Character not found.")
         |> push_navigate(to: ~p"/characters")}

      character ->
        {:ok,
         socket
         |> assign(
           page_title: character.name,
           character: character,
           active_tab: :overview,
           tabs: @tabs,
           inventory_items: [],
           equipped_items: [],
           mails: [],
           mail_now: DateTime.utc_now(),
           market: %{orders: [], auctions: [], trades: []},
           social: %{friends: [], rivals: [], ignores: [], invites: []},
           guilds: [],
           currencies: [],
           show_delete_modal: false
         )
         |> load_tab_data(:overview)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="max-w-6xl mx-auto">
      <!-- Breadcrumb -->
      <nav class="breadcrumbs text-sm mb-4">
        <ul>
          <li><.link navigate={~p"/dashboard"}>Dashboard</.link></li>
          <li><.link navigate={~p"/characters"}>Characters</.link></li>
          <li>{@character.name}</li>
        </ul>
      </nav>

      <!-- Header -->
      <div class="flex items-center gap-4 mb-6">
        <.character_avatar character={@character} size="lg" />
        <div class="flex-1">
          <h1 class="text-2xl font-bold flex items-center gap-2">
            {@character.name}
            <.faction_badge faction_id={@character.faction_id} />
          </h1>
          <p class="text-base-content/70">
            Level <span class="font-bold">{@character.level}</span>
            <span style={"color: #{GameData.class_color(@character.class)}"}>
              {GameData.class_name(@character.class)}
            </span>
            &bull; {GameData.race_name(@character.race)}
          </p>
        </div>

        <button type="button" class="btn btn-error btn-outline btn-sm" phx-click="show_delete_modal">
          <.icon name="hero-trash" class="size-4" />
          Delete
        </button>
      </div>

      <!-- Tabs -->
      <div class="tabs tabs-boxed mb-6">
        <button
          :for={tab <- @tabs}
          type="button"
          class={"tab #{if @active_tab == tab, do: "tab-active"}"}
          phx-click="switch_tab"
          phx-value-tab={tab}
        >
          {tab_label(tab)}
        </button>
      </div>

      <!-- Tab Content -->
      <div class="space-y-6">
        {render_tab_content(assigns)}
      </div>

      <!-- Delete Confirmation Modal -->
      <.delete_modal
        :if={@show_delete_modal}
        character={@character}
      />
    </div>
    """
  end

  # Tab labels
  defp tab_label(:overview), do: "Overview"
  defp tab_label(:inventory), do: "Inventory"
  defp tab_label(:currencies), do: "Currencies"
  defp tab_label(:duels), do: "Duels"
  defp tab_label(:guild), do: "Guild"
  defp tab_label(:events), do: "Events & Challenges"
  defp tab_label(:mail), do: "Mail"
  defp tab_label(:market), do: "Marketplace"
  defp tab_label(:services), do: "Services"
  defp tab_label(:paths), do: "Paths"
  defp tab_label(:instances), do: "Instances"
  defp tab_label(:npe), do: "Tutorial"
  defp tab_label(:housing), do: "Housing"
  defp tab_label(:tradeskills), do: "Tradeskills"
  defp tab_label(:achievements), do: "Achievements"
  defp tab_label(:titles), do: "Titles"
  defp tab_label(:reputation), do: "Reputation"
  defp tab_label(:abilities), do: "Abilities"
  defp tab_label(:lore), do: "Lore"
  defp tab_label(:zones), do: "Zones"
  defp tab_label(:social), do: "Friends"
  defp tab_label(:wardrobe), do: "Costumes"
  defp tab_label(:pets), do: "Pets"
  defp tab_label(:account), do: "Account"

  # Render tab content based on active tab
  defp render_tab_content(%{active_tab: :overview} = assigns), do: render_overview(assigns)
  defp render_tab_content(%{active_tab: :inventory} = assigns), do: render_inventory(assigns)
  defp render_tab_content(%{active_tab: :currencies} = assigns), do: render_currencies(assigns)
  defp render_tab_content(%{active_tab: :duels} = assigns), do: render_duels(assigns)
  defp render_tab_content(%{active_tab: :guild} = assigns), do: render_guild(assigns)

  defp render_tab_content(%{active_tab: :events} = assigns) do
    ~H"""
    <div class="card bg-base-100 shadow">
      <div class="card-body">
        <h2 class="card-title">Public events and challenges</h2>
        <BezgelorPortalWeb.ActivityComponents.activities medals={@activities.medals} events={@activities.events} challenges={@activities.challenges} />
      </div>
    </div>
    """
  end
  defp render_tab_content(%{active_tab: :social} = assigns), do: render_social(assigns)
  defp render_tab_content(%{active_tab: :mail} = assigns), do: render_mail(assigns)
  defp render_tab_content(%{active_tab: :market} = assigns), do: render_market(assigns)
  defp render_tab_content(%{active_tab: :services} = assigns), do: render_services(assigns)
  defp render_tab_content(%{active_tab: :paths} = assigns), do: render_paths(assigns)

  # Lockouts and the current instance (instanced maps): the admin page's read-only view.
  defp render_tab_content(%{active_tab: :instances} = assigns) do
    ~H"""
    <div class="card bg-base-100 shadow">
      <div class="card-body">
        <h2 class="card-title">Instances</h2>
        <.live_component
          module={BezgelorPortalWeb.Admin.CharacterInstancesComponent}
          id="instances-tab"
          character={@character}
          admin={nil}
          permissions={[]}
          viewer={:player}
        />
      </div>
    </div>
    """
  end
  # The New Player Experience: the tutorial chain's progress, read only.
  defp render_tab_content(%{active_tab: :npe} = assigns) do
    ~H"""
    <div class="card bg-base-100 shadow">
      <div class="card-body">
        <h2 class="card-title">New Player Experience</h2>
        <.live_component
          module={BezgelorPortalWeb.Admin.CharacterTutorialComponent}
          id="npe-tab"
          character={@character}
          admin={nil}
          permissions={[]}
          viewer={:player}
        />
      </div>
    </div>
    """
  end

  # The character's residence: read only.
  defp render_tab_content(%{active_tab: :housing} = assigns) do
    ~H"""
    <div class="card bg-base-100 shadow">
      <div class="card-body">
        <h2 class="card-title">Housing</h2>
        <.live_component
          module={BezgelorPortalWeb.Admin.CharacterHousingComponent}
          id="housing-tab"
          character={@character}
          viewer={:player}
        />
      </div>
    </div>
    """
  end
  # Tradeskills, schematics and the supply satchel: read only.
  defp render_tab_content(%{active_tab: :tradeskills} = assigns) do
    ~H"""
    <div class="card bg-base-100 shadow">
      <div class="card-body">
        <h2 class="card-title">Tradeskills</h2>
        <.live_component
          module={BezgelorPortalWeb.Admin.CharacterTradeskillsComponent}
          id="tradeskills-tab"
          character={@character}
          viewer={:player}
        />
      </div>
    </div>
    """
  end

  defp render_tab_content(%{active_tab: :abilities} = assigns), do: render_abilities(assigns)

  # Costumes, dyes, pets and the account's currencies and items: read-only views.
  defp render_tab_content(%{active_tab: section} = assigns) when section in [:wardrobe, :pets] do
    ~H"""
    <div class="card bg-base-100 shadow">
      <div class="card-body">
        <.live_component
          module={BezgelorPortalWeb.Admin.CharacterAppearanceComponent}
          id={"appearance-#{@active_tab}"}
          character={@character}
          admin={nil}
          permissions={[]}
          section={@active_tab}
          viewer={:player}
        />
      </div>
    </div>
    """
  end

  defp render_tab_content(%{active_tab: :account} = assigns) do
    ~H"""
    <.live_component
      module={BezgelorPortalWeb.Admin.AccountLayerComponent}
      id="account-layer"
      account={@current_account}
      admin={nil}
      permissions={[]}
      viewer={:player}
    />
    """
  end
  defp render_tab_content(%{active_tab: tab} = assigns) when tab in [:lore, :zones], do: render_lore(assigns)
  defp render_tab_content(%{active_tab: _} = assigns), do: render_progress(assigns)

  # Action sets, tiers and AMPs: the admin page's read-only view.
  defp render_abilities(assigns) do
    ~H"""
    <.live_component
      module={BezgelorPortalWeb.Admin.CharacterAbilitiesComponent}
      id="abilities-tab"
      character={@character}
      admin={nil}
      permissions={[]}
      viewer={:player}
    />
    """
  end

  # Lore (datacubes, the Galactic Archive) and zone completion: read-only.
  defp render_lore(assigns) do
    ~H"""
    <.live_component
      module={BezgelorPortalWeb.Admin.CharacterLoreComponent}
      id={"lore-#{@active_tab}"}
      character={@character}
      admin={nil}
      permissions={[]}
      section={@active_tab}
      viewer={:player}
    />
    """
  end

  # Duels tab (read-only)
  defp render_duels(assigns) do
    ~H"""
    <div class="card bg-base-100 shadow">
      <div class="card-body space-y-4">
        <h2 class="card-title">Duels</h2>
        <.duel_record record={@duel_record} />
        <.duel_history duels={@duels} />
      </div>
    </div>
    """
  end

  # Bank, durability and bind point: the admin page's read-only view.
  defp render_services(assigns) do
    ~H"""
    <div class="space-y-6" id="services-tab">
      <div :for={{title, section} <- [{"Bank", :bank}, {"Durability", :durability}, {"Bind point", :bind_point}]} class="card bg-base-100 shadow">
        <div class="card-body">
          <h2 class="card-title">{title}</h2>
          <.live_component
            module={BezgelorPortalWeb.Admin.CharacterServicesComponent}
            id={"services-#{section}"}
            character={@character}
            admin={nil}
            permissions={[]}
            section={section}
            viewer={:player}
          />
        </div>
      </div>
    </div>
    """
  end

  # Paths: levels and missions, the admin page's read-only view.
  defp render_paths(assigns) do
    ~H"""
    <div class="card bg-base-100 shadow" id="paths-tab">
      <div class="card-body">
        <h2 class="card-title">Paths</h2>
        <.live_component
          module={BezgelorPortalWeb.Admin.CharacterPathsComponent}
          id="paths"
          character={@character}
          admin={nil}
          permissions={[]}
          viewer={:player}
        />
      </div>
    </div>
    """
  end

  # Achievements, titles and reputation: the admin page's read-only view.
  defp render_progress(assigns) do
    ~H"""
    <.live_component
      module={BezgelorPortalWeb.Admin.CharacterProgressComponent}
      id={"progress-#{@active_tab}"}
      character={@character}
      admin={nil}
      permissions={[]}
      section={@active_tab}
      viewer={:player}
    />
    """
  end

  # Guild tab: read-only; guilds are run in the game (the guild window).
  defp render_guild(assigns) do
    ~H"""
    <div class="space-y-6" id="guild-tab">
      <div :if={@guilds == []} class="card bg-base-100 shadow-xl">
        <div class="card-body">
          <p class="text-base-content/50">
            Not in a guild or circle. Register one at a guild registrar in Thayd or Illium, or accept an invitation in the game.
          </p>
        </div>
      </div>

      <div :for={g <- @guilds} class="card bg-base-100 shadow-xl" id={"guild-#{g.id}"}>
        <div class="card-body">
          <h2 class="card-title">{g.name} <span class="badge badge-sm">{g.type_name}</span></h2>
          <p class="text-sm">Your rank: <strong>{g.rank_name}</strong></p>
          <p :if={g.motd not in [nil, ""]} class="italic">{g.motd}</p>
          <ul class="text-sm">
            <li :for={m <- g.members} class="flex items-center gap-2 py-0.5">
              <span class={"badge badge-xs #{if m.online, do: "badge-success", else: "badge-ghost"}"}></span>
              <span class="font-semibold">{m.name}</span>
              <span class="text-base-content/60">level {m.level}, {m.rank_name}</span>
              <span :if={m.leader} class="badge badge-sm badge-primary">Leader</span>
            </li>
          </ul>
        </div>
      </div>
    </div>
    """
  end

  # Friends tab: read-only; friends are added and removed in the game.
  defp render_social(assigns) do
    ~H"""
    <div class="grid grid-cols-1 lg:grid-cols-2 gap-6" id="social-tab">
      <.social_card title="Friends" icon="hero-user-group" rows={@social.friends} empty="No friends yet. Add them in the game with /friend or the Social window." />
      <.social_card title="Rivals" icon="hero-fire" rows={@social.rivals} empty="No rivals." />
      <.social_card title="Ignored" icon="hero-no-symbol" rows={@social.ignores} empty="Nobody is ignored." />

      <div class="card bg-base-100 shadow-xl">
        <div class="card-body">
          <h2 class="card-title"><.icon name="hero-envelope" class="size-5" /> Friend invites waiting</h2>
          <p :if={@social.invites == []} class="text-base-content/50">None.</p>
          <ul :if={@social.invites != []} id="friend-invites">
            <li :for={invite <- @social.invites}>
              <span class="font-semibold">{invite.name}</span>
              <span class="text-base-content/60">level {invite.level}</span>
              <span :if={invite.note}>&mdash; {invite.note}</span>
            </li>
          </ul>
          <p class="text-xs text-base-content/50">Answer invites in the game.</p>
        </div>
      </div>
    </div>
    """
  end

  attr :title, :string, required: true
  attr :icon, :string, required: true
  attr :rows, :list, required: true
  attr :empty, :string, required: true

  defp social_card(assigns) do
    ~H"""
    <div class="card bg-base-100 shadow-xl">
      <div class="card-body">
        <h2 class="card-title"><.icon name={@icon} class="size-5" /> {@title} ({length(@rows)})</h2>
        <p :if={@rows == []} class="text-base-content/50">{@empty}</p>
        <ul :if={@rows != []}>
          <li :for={row <- @rows} class="flex items-center gap-2 py-1">
            <span class={"badge badge-xs #{if row.online, do: "badge-success", else: "badge-ghost"}"}></span>
            <span class="font-semibold">{row.name}</span>
            <span class="text-base-content/60">level {row.level} {GameData.class_name(row.class)}</span>
            <span :if={row.note} class="text-base-content/70">&mdash; {row.note}</span>
          </li>
        </ul>
      </div>
    </div>
    """
  end

  # Overview Tab
  defp render_overview(assigns) do

    ~H"""
    <div class="grid grid-cols-1 lg:grid-cols-2 gap-6">
      <!-- Basic Info Card -->
      <div class="card bg-base-100 shadow-xl">
        <div class="card-body">
          <h2 class="card-title">
            <.icon name="hero-user" class="size-5" />
            Basic Info
          </h2>
          <div class="grid grid-cols-2 gap-4 mt-4">
            <.info_row label="Name" value={@character.name} />
            <.info_row label="Level" value={@character.level} />
            <.info_row label="Class" value={GameData.class_name(@character.class)} />
            <.info_row label="Race" value={GameData.race_name(@character.race)} />
            <.info_row label="Faction" value={GameData.faction_name(@character.faction_id)} />
            <.info_row label="Path" value={GameData.path_name(@character.active_path)} />
            <.info_row label="Title" value={title_display(@character.title)} />
            <.info_row label="Active Spec" value={"Spec #{@character.active_spec + 1}"} />
          </div>
        </div>
      </div>

      <!-- Play Time Card -->
      <div class="card bg-base-100 shadow-xl">
        <div class="card-body">
          <h2 class="card-title">
            <.icon name="hero-clock" class="size-5" />
            Play Time
          </h2>
          <div class="grid grid-cols-2 gap-4 mt-4">
            <.info_row label="Total Time" value={GameData.format_play_time(@character.time_played_total)} />
            <.info_row label="This Level" value={GameData.format_play_time(@character.time_played_level)} />
            <.info_row label="Last Online" value={GameData.format_relative_time(@character.last_online)} />
            <.info_row label="Created" value={format_date(@character.inserted_at)} />
          </div>
        </div>
      </div>

      <!-- Location Card -->
      <div class="card bg-base-100 shadow-xl">
        <div class="card-body">
          <h2 class="card-title">
            <.icon name="hero-map-pin" class="size-5" />
            Location
          </h2>
          <div class="grid grid-cols-2 gap-4 mt-4">
            <.info_row label="World" value={GameData.world_name(@character.world_id)} />
            <.info_row label="Position" value={format_position(@character)} />
          </div>
        </div>
      </div>

      <!-- Experience Card -->
      <div class="card bg-base-100 shadow-xl">
        <div class="card-body">
          <h2 class="card-title">
            <.icon name="hero-chart-bar" class="size-5" />
            Experience
          </h2>
          <div class="grid grid-cols-2 gap-4 mt-4">
            <.info_row label="Total XP" value={format_number(@character.total_xp)} />
            <.info_row label="Rest Bonus" value={format_number(@character.rest_bonus_xp)} />
          </div>
          <.xp_progress character={@character} />
        </div>
      </div>
    </div>
    """
  end

  # Inventory Tab
  defp render_inventory(assigns) do

    ~H"""
    <div class="space-y-6">
      <!-- Equipped Items -->
      <div class="card bg-base-100 shadow-xl">
        <div class="card-body">
          <h2 class="card-title">
            <.icon name="hero-shield-check" class="size-5" />
            Equipped Items
          </h2>
          <%= if Enum.empty?(@equipped_items) do %>
            <div class="text-center py-8 text-base-content/50">
              <.icon name="hero-inbox" class="size-12 mx-auto mb-2" />
              <p>No items equipped</p>
            </div>
          <% else %>
            <div class="grid grid-cols-2 md:grid-cols-4 gap-2 mt-4">
              <.item_slot :for={item <- @equipped_items} item={item} />
            </div>
          <% end %>
        </div>
      </div>

      <!-- Bag Contents -->
      <div class="card bg-base-100 shadow-xl">
        <div class="card-body">
          <h2 class="card-title">
            <.icon name="hero-archive-box" class="size-5" />
            Inventory
          </h2>
          <%= if Enum.empty?(@inventory_items) do %>
            <div class="text-center py-8 text-base-content/50">
              <.icon name="hero-inbox" class="size-12 mx-auto mb-2" />
              <p>Inventory is empty</p>
            </div>
          <% else %>
            <div class="overflow-x-auto mt-4">
              <table class="table table-sm">
                <thead>
                  <tr>
                    <th>Item ID</th>
                    <th>Location</th>
                    <th>Qty</th>
                    <th>Durability</th>
                    <th>Bound</th>
                  </tr>
                </thead>
                <tbody>
                  <tr :for={item <- @inventory_items}>
                    <td class="font-mono">{item.item_id}</td>
                    <td>Bag {item.bag_index}, Slot {item.slot}</td>
                    <td>{item.quantity}/{item.max_stack}</td>
                    <td>
                      <.durability_bar current={item.durability} max={item.max_durability} />
                    </td>
                    <td>
                      <span class={if item.bound, do: "badge badge-warning badge-sm", else: "text-base-content/50"}>
                        {if item.bound, do: "Yes", else: "No"}
                      </span>
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>
            <p class="text-sm text-base-content/50 mt-2">
              {length(@inventory_items)} items in inventory
            </p>
          <% end %>
        </div>
      </div>
    </div>
    """
  end

  # Currencies Tab
  defp render_currencies(assigns) do

    ~H"""
    <div class="card bg-base-100 shadow-xl">
      <div class="card-body">
        <h2 class="card-title">
          <.icon name="hero-currency-dollar" class="size-5" />
          Currencies
        </h2>
        <div id="currency-cards" class="grid grid-cols-2 md:grid-cols-4 gap-4 mt-4">
          <.currency_card
            :for={c <- @currencies}
            name={c.name}
            value={c.value}
            icon={c.icon}
            color={c.color}
          />
        </div>
        <p class="text-sm text-base-content/50 mt-4">
          What this character holds now, as last saved by the game. Credits are shown in gold, silver and copper.
        </p>
      </div>
    </div>
    """
  end

  # Marketplace Tab: the character's orders, auctions and recent trades, read-only
  defp render_market(assigns) do
    ~H"""
    <div class="card bg-base-100 shadow-xl" id="market-tab">
      <div class="card-body space-y-4">
        <h2 class="card-title">Marketplace</h2>
        <p class="text-sm text-base-content/70">
          Orders and listings are made, bid on and cancelled in game at a commodities broker or an auctioneer.
          Proceeds, refunds and goods arrive by mail. This is a read-only copy.
        </p>

        <h3 class="font-semibold">Commodity orders</h3>
        <p :if={@market.orders == []} class="text-base-content/50" id="market-no-orders">No open orders</p>
        <table :if={@market.orders != []} class="table table-sm" id="market-orders">
          <thead><tr><th>Item</th><th>Side</th><th>Left</th><th>Per unit</th><th>Expires</th></tr></thead>
          <tbody>
            <tr :for={o <- @market.orders}>
              <td>{BezgelorWorld.Marketplace.Rules.item_name(o.item_id)}</td>
              <td>{o.side}</td>
              <td>{o.remaining} / {o.quantity}</td>
              <td>{o.unit_price} c</td>
              <td>{Calendar.strftime(o.expires_at, "%d %b %H:%M")}</td>
            </tr>
          </tbody>
        </table>

        <h3 class="font-semibold">Auctions</h3>
        <p :if={@market.auctions == []} class="text-base-content/50" id="market-no-auctions">No open auctions</p>
        <table :if={@market.auctions != []} class="table table-sm" id="market-auctions">
          <thead><tr><th>Item</th><th>Role</th><th>Min bid</th><th>Buyout</th><th>Leading bid</th><th>Expires</th></tr></thead>
          <tbody>
            <tr :for={a <- @market.auctions}>
              <td>{a.quantity} x {BezgelorWorld.Marketplace.Rules.item_name(a.item_id)}</td>
              <td>{if a.seller_id == @character.id, do: "seller", else: "leading bidder"}</td>
              <td>{a.min_bid} c</td>
              <td>{if a.buyout > 0, do: "#{a.buyout} c", else: "-"}</td>
              <td>{if a.current_bid > 0, do: "#{a.current_bid} c", else: "-"}</td>
              <td>{Calendar.strftime(a.expires_at, "%d %b %H:%M")}</td>
            </tr>
          </tbody>
        </table>

        <h3 class="font-semibold">Recent commodity trades</h3>
        <p :if={@market.trades == []} class="text-base-content/50" id="market-no-trades">No trades yet</p>
        <table :if={@market.trades != []} class="table table-sm" id="market-trades">
          <thead><tr><th>When</th><th>Item</th><th></th><th>Units</th><th>Per unit</th></tr></thead>
          <tbody>
            <tr :for={t <- @market.trades}>
              <td>{Calendar.strftime(t.at, "%d %b %H:%M")}</td>
              <td>{BezgelorWorld.Marketplace.Rules.item_name(t.item_id)}</td>
              <td>{if t.buyer_id == @character.id, do: "bought", else: "sold"}</td>
              <td>{t.quantity}</td>
              <td>{t.unit_price} c</td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
    """
  end

  # Mail Tab: what the character's inbox holds, read-only
  defp render_mail(assigns) do
    ~H"""
    <div class="card bg-base-100 shadow-xl" id="mail-tab">
      <div class="card-body">
        <h2 class="card-title">
          <.icon name="hero-envelope" class="size-5" />
          Mailbox
        </h2>
        <p class="text-sm text-base-content/70">
          Mail is read, collected and answered in game at a mailbox. This is a read-only copy.
        </p>
        <%= if Enum.empty?(@mails) do %>
          <div class="text-center py-8 text-base-content/50">
            <.icon name="hero-inbox" class="size-12 mx-auto mb-2" />
            <p>No mail</p>
          </div>
        <% else %>
          <div class="space-y-3 mt-2">
            <details :for={m <- @mails} class="collapse collapse-arrow bg-base-200" id={"mail-#{m.id}"}>
              <summary class="collapse-title font-medium flex flex-wrap items-center gap-2 pr-10">
                <span>{m.subject}</span>
                <span class="text-sm text-base-content/70 font-normal">from {MailView.sender_label(m)}</span>
                <span :if={Bitwise.band(m.flags, 0x02) == 0} class="badge badge-primary badge-sm">new</span>
                <span :if={m.is_cash_on_delivery and not m.has_paid_or_collected_currency} class="badge badge-warning badge-sm">COD</span>
                <span :if={m.attachments != [] or (m.currency_amount > 0 and not m.has_paid_or_collected_currency and not m.is_cash_on_delivery)} class="badge badge-ghost badge-sm">
                  <.icon name="hero-paper-clip" class="size-3" />
                </span>
                <span class="text-xs text-base-content/50 font-normal ml-auto">
                  expires in {MailView.expires_in(m, @mail_now)}
                </span>
              </summary>
              <div class="collapse-content space-y-2">
                <p class="whitespace-pre-wrap text-sm">{m.message}</p>
                <div :if={m.currency_amount > 0 and not m.has_paid_or_collected_currency} class="text-sm">
                  <span class="text-base-content/70">{if m.is_cash_on_delivery, do: "Cash on delivery:", else: "Credits:"}</span>
                  {MailView.format_credits(m.currency_amount)}
                </div>
                <div :if={m.attachments != []} class="text-sm">
                  <span class="text-base-content/70">Attachments:</span>
                  {MailView.attachments_label(m.attachments)}
                </div>
                <div class="text-xs text-base-content/50">Received {MailView.format_time(m.deliver_at)}</div>
              </div>
            </details>
          </div>
        <% end %>
      </div>
    </div>
    """
  end

  # Delete confirmation modal
  defp delete_modal(assigns) do
    ~H"""
    <div class="modal modal-open">
      <div class="modal-box">
        <h3 class="font-bold text-lg text-error">Delete Character</h3>
        <p class="py-4">
          Are you sure you want to delete <strong>{@character.name}</strong>?
          This action cannot be undone.
        </p>
        <p class="text-sm text-base-content/70 mb-4">
          Type the character name to confirm:
        </p>
        <form method="post" phx-submit="delete_character">
          <input
            type="text"
            name="confirm_name"
            class="input input-bordered w-full"
            placeholder={@character.name}
            autocomplete="off"
          />
          <div class="modal-action">
            <button type="button" class="btn" phx-click="hide_delete_modal">
              Cancel
            </button>
            <button type="submit" class="btn btn-error">
              Delete Forever
            </button>
          </div>
        </form>
      </div>
      <div class="modal-backdrop" phx-click="hide_delete_modal"></div>
    </div>
    """
  end

  # Character avatar component
  defp character_avatar(assigns) do
    size_class =
      case assigns[:size] do
        "lg" -> "w-16 h-16"
        _ -> "w-12 h-12"
      end

    assigns = assign(assigns, :size_class, size_class)

    ~H"""
    <div class="avatar placeholder">
      <div class={"#{@size_class} rounded-full bg-base-300 text-base-content"}>
        <span class="text-xl">{String.first(@character.name)}</span>
      </div>
    </div>
    """
  end

  # Faction badge
  defp faction_badge(assigns) do
    faction = GameData.get_faction(assigns.faction_id)
    assigns = assign(assigns, :faction, faction)

    ~H"""
    <span class="badge badge-sm" style={"background-color: #{@faction.color}; color: white"}>
      {@faction.name}
    </span>
    """
  end

  # Info row for key-value display
  defp info_row(assigns) do
    ~H"""
    <div>
      <div class="text-sm text-base-content/50">{@label}</div>
      <div class="font-medium">{@value}</div>
    </div>
    """
  end

  # Item slot component
  defp item_slot(assigns) do
    ~H"""
    <div class="bg-base-200 rounded p-2 text-center">
      <div class="font-mono text-sm">{@item.item_id}</div>
      <div class="text-xs text-base-content/50">Slot {@item.slot}</div>
    </div>
    """
  end

  # Durability progress bar
  defp durability_bar(assigns) do
    pct = if assigns.max > 0, do: round(assigns.current / assigns.max * 100), else: 0

    color =
      cond do
        pct >= 75 -> "progress-success"
        pct >= 25 -> "progress-warning"
        true -> "progress-error"
      end

    assigns = assign(assigns, :pct, pct)
    assigns = assign(assigns, :color, color)

    ~H"""
    <div class="flex items-center gap-2">
      <progress class={"progress #{@color} w-16 h-2"} value={@pct} max="100"></progress>
      <span class="text-xs">{@current}/{@max}</span>
    </div>
    """
  end

  # Currency card component
  defp currency_card(assigns) do
    ~H"""
    <div class="bg-base-200 rounded-lg p-4 text-center">
      <.icon name={@icon} class={"size-8 mx-auto text-#{@color}"} />
      <div class="font-bold text-lg mt-2">{format_number(@value)}</div>
      <div class="text-sm text-base-content/50">{@name}</div>
    </div>
    """
  end

  # XP progress bar
  defp xp_progress(assigns) do
    # Simple XP to next level calculation (would need real data)
    current = rem(assigns.character.total_xp, 1000)
    total = 1000

    assigns = assign(assigns, :current, current)
    assigns = assign(assigns, :total, total)

    ~H"""
    <div class="mt-4">
      <div class="flex justify-between text-sm mb-1">
        <span>XP Progress</span>
        <span>{format_number(@current)}/{format_number(@total)}</span>
      </div>
      <progress class="progress progress-info w-full" value={@current} max={@total}></progress>
    </div>
    """
  end

  # Helper functions
  # The character's money by CurrencyType id (1 credits ... 7 glory), as cards; credits in g/s/c.
  @currency_cards [
    {1, "Credits", "hero-banknotes", "warning"},
    {3, "Elder Gems", "hero-sparkles", "secondary"},
    {2, "Renown", "hero-star", "primary"},
    {5, "Prestige", "hero-trophy", "accent"},
    {7, "Glory", "hero-fire", "info"},
    {4, "Crafting Vouchers", "hero-wrench", "neutral"},
    {6, "Shade Silver", "hero-moon", "neutral"}
  ]

  @doc false
  def currency_cards(money) do
    for {id, name, icon, color} <- @currency_cards do
      amount = Map.get(money, id, 0)
      value = if id == 1, do: credits_label(amount), else: amount
      %{id: id, name: name, icon: icon, color: color, value: value}
    end
  end

  defp credits_label(0), do: "0c"
  defp credits_label(n), do: MailView.format_credits(n)

  defp title_display(0), do: "None"
  defp title_display(title_id), do: "Title ##{title_id}"

  defp format_position(character) do
    x = Float.round(character.location_x, 1)
    y = Float.round(character.location_y, 1)
    z = Float.round(character.location_z, 1)
    "(#{x}, #{y}, #{z})"
  end

  defp format_date(nil), do: "Unknown"

  defp format_date(datetime) do
    Calendar.strftime(datetime, "%b %d, %Y")
  end

  defp format_number(nil), do: "0"

  defp format_number(n) when is_integer(n) do
    n
    |> Integer.to_string()
    |> String.graphemes()
    |> Enum.reverse()
    |> Enum.chunk_every(3)
    |> Enum.join(",")
    |> String.reverse()
  end

  defp format_number(n), do: to_string(n)


  # Load data for the active tab
  defp load_tab_data(socket, :overview), do: socket

  defp load_tab_data(socket, :inventory) do
    character_id = socket.assigns.character.id
    all_items = Inventory.get_items(character_id)
    equipped = Enum.filter(all_items, &(&1.container_type == :equipped))
    bag_items = Enum.filter(all_items, &(&1.container_type == :bag))

    assign(socket, equipped_items: equipped, inventory_items: bag_items)
  end

  defp load_tab_data(socket, :currencies) do
    assign(socket, currencies: currency_cards(Inventory.money(socket.assigns.character.id)))
  end

  defp load_tab_data(socket, tab)
       when tab in [:achievements, :titles, :reputation, :lore, :zones, :npe, :services, :instances, :housing, :tradeskills, :abilities, :paths, :wardrobe, :pets, :account],
       do: socket

  defp load_tab_data(socket, :events),
    do: assign(socket, activities: BezgelorWorld.Portal.character_activities(socket.assigns.character.id))

  defp load_tab_data(socket, :duels) do
    id = socket.assigns.character.id
    assign(socket, duel_record: BezgelorDb.Duels.record_for(id), duels: BezgelorDb.Duels.recent(20, id))
  end

  # Delivered and unexpired mail newest first, as the game shows it.
  defp load_tab_data(socket, :mail) do
    now = DateTime.utc_now()
    mails = socket.assigns.character.id |> BezgelorDb.Mail.list_inbox(now) |> Enum.reverse()
    assign(socket, mails: mails, mail_now: now)
  end

  # Open commodity orders, the auctions listed or led, and the last trades (read-only; the game's windows are the way to act).
  defp load_tab_data(socket, :market) do
    id = socket.assigns.character.id
    now = DateTime.utc_now()

    assign(socket,
      market: %{
        now: now,
        orders: BezgelorDb.Marketplace.owned_orders(id, now),
        auctions: BezgelorDb.Marketplace.owned_auctions(id, now),
        trades: BezgelorDb.Marketplace.character_trades(id, 20)
      }
    )
  end

  defp load_tab_data(socket, :guild),
    do: assign(socket, guilds: BezgelorWorld.Portal.player_guilds(socket.assigns.character.id))

  defp load_tab_data(socket, :social) do
    character_id = socket.assigns.character.id

    entries =
      for {entry, other} <- Friendships.list_with_characters(character_id) do
        %{
          name: other.name,
          level: other.level,
          class: other.class,
          note: entry.note,
          type: entry.type,
          online: Presence.online?(other.id)
        }
      end

    invites =
      for {invite, inviter} <- Friendships.invites_for(character_id),
          do: %{name: inviter.name, level: inviter.level, note: invite.note, expires_at: invite.expires_at}

    assign(socket,
      social: %{
        friends: Enum.filter(entries, &(&1.type in [0, 4])),
        rivals: Enum.filter(entries, &(&1.type in [3, 4])),
        ignores: Enum.filter(entries, &(&1.type == 1)),
        invites: invites
      }
    )
  end

  # Event handlers
  @impl true
  def handle_event("switch_tab", %{"tab" => tab}, socket)
      when tab in ["overview", "inventory", "currencies", "duels", "guild", "events", "mail", "market", "services", "instances", "housing", "tradeskills", "paths", "achievements", "titles", "reputation", "lore", "zones", "npe", "abilities", "social", "wardrobe", "pets", "account"] do
    tab = String.to_existing_atom(tab)

    socket =
      socket
      |> assign(active_tab: tab)
      |> load_tab_data(tab)

    {:noreply, socket}
  end

  def handle_event("show_delete_modal", _, socket) do
    {:noreply, assign(socket, show_delete_modal: true)}
  end

  def handle_event("hide_delete_modal", _, socket) do
    {:noreply, assign(socket, show_delete_modal: false)}
  end

  def handle_event("delete_character", %{"confirm_name" => name}, socket) do
    character = socket.assigns.character

    if String.downcase(name) == String.downcase(character.name) do
      account_id = socket.assigns.current_account.id

      case Characters.delete_character(account_id, character.id) do
        {:ok, _} ->
          BezgelorWorld.Guild.Manager.character_deleted(character.id)

          {:noreply,
           socket
           |> put_flash(:info, "Character #{character.name} has been deleted.")
           |> push_navigate(to: ~p"/characters")}

        {:error, {:guild_leader, _}} ->
          {:noreply,
           socket
           |> put_flash(:error, "#{character.name} leads a guild. Hand over the leadership or disband it in the game first.")
           |> assign(show_delete_modal: false)}

        {:error, _} ->
          {:noreply,
           socket
           |> put_flash(:error, "Failed to delete character.")
           |> assign(show_delete_modal: false)}
      end
    else
      {:noreply,
       socket
       |> put_flash(:error, "Character name doesn't match.")
       |> assign(show_delete_modal: false)}
    end
  end
end
