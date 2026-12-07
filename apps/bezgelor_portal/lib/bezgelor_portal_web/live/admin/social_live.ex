defmodule BezgelorPortalWeb.Admin.SocialLive do
  @moduledoc """
  Who is online and a character's friend graph (needs `characters.view`).

  - **Online:** every character the social services have as online, with
    zone, level, class and presence (available, away, busy, invisible),
    filterable by name. Backed by `BezgelorWorld.Social.Presence`.
  - **Character:** a character's friends, rivals and ignores, who lists it
    (and who ignores it), its invites sent and received, its chat channels and
    its mutes. Viewing a character's graph is audited (`social.view_graph`).
    Links to the chat console to mute it or whisper to it.
  """
  use BezgelorPortalWeb, :live_view

  alias BezgelorDb.{Authorization, Friendships}
  alias BezgelorPortal.GameData
  alias BezgelorWorld.Portal

  @presence ["available", "away", "busy", "invisible"]

  @impl true
  def mount(params, _session, socket) do
    if connected?(socket), do: :timer.send_interval(10_000, self(), :refresh)

    socket =
      assign(socket,
        page_title: "Online & Social",
        tab: :online,
        filter: "",
        online: Portal.online_characters(),
        lookup: "",
        social: nil,
        subject: nil,
        permissions: permissions(socket.assigns.current_account)
      )

    {:ok, load_character(socket, params["character"]), layout: {BezgelorPortalWeb.Layouts, :admin}}
  end

  defp permissions(admin), do: admin |> Authorization.get_account_permissions() |> Enum.map(& &1.key)

  defp load_character(socket, nil), do: socket

  defp load_character(socket, id) do
    with {character_id, ""} <- Integer.parse(id),
         %{} = character <- Friendships.character(character_id) do
      show_character(socket, character)
    else
      _ -> put_flash(socket, :error, "Character not found")
    end
  end

  defp show_character(socket, character) do
    Authorization.log_action(socket.assigns.current_account, "social.view_graph", "character", character.id, %{})

    assign(socket,
      tab: :character,
      subject: character,
      lookup: character.name,
      social: Portal.character_social(character.id)
    )
  end

  @impl true
  def handle_info(:refresh, socket), do: {:noreply, assign(socket, online: Portal.online_characters())}

  @impl true
  def handle_event("change_tab", %{"tab" => tab}, socket) when tab in ["online", "character"],
    do: {:noreply, assign(socket, tab: String.to_existing_atom(tab))}

  def handle_event("filter", %{"filter" => filter}, socket), do: {:noreply, assign(socket, filter: filter)}

  def handle_event("lookup", %{"name" => name}, socket) do
    case Friendships.character_by_name(name) do
      nil -> {:noreply, put_flash(socket, :error, "No such character")}
      character -> {:noreply, show_character(socket, character)}
    end
  end

  def handle_event("open", %{"id" => id}, socket), do: {:noreply, load_character(socket, id)}

  ## Render helpers

  defp visible(online, filter) do
    needle = String.downcase(String.trim(filter))
    if needle == "", do: online, else: Enum.filter(online, &String.contains?(String.downcase(&1.name), needle))
  end

  defp presence_label(p), do: Enum.at(@presence, p, "available")

  defp type_label(0), do: "friend"
  defp type_label(1), do: "ignore"
  defp type_label(3), do: "rival"
  defp type_label(4), do: "friend and rival"
  defp type_label(other), do: "type #{other}"

  defp time(nil), do: ""
  defp time(%DateTime{} = t), do: Calendar.strftime(t, "%Y-%m-%d %H:%M UTC")

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div>
        <h1 class="text-2xl font-bold">Online &amp; Social</h1>
        <p class="text-base-content/70">Who is online, and who is friends with, ignores or chats with whom.</p>
      </div>

      <div role="tablist" class="tabs tabs-boxed bg-base-100 p-1 w-fit">
        <button
          :for={{tab, label} <- [online: "Online players", character: "Character graph"]}
          type="button"
          role="tab"
          class={"tab #{if @tab == tab, do: "tab-active"}"}
          phx-click="change_tab"
          phx-value-tab={tab}
        >
          {label}
        </button>
      </div>

      <%= if @tab == :online do %>
        <div class="card bg-base-100 shadow">
          <div class="card-body">
            <div class="flex items-center justify-between">
              <h2 class="card-title">Online ({length(@online)})</h2>
              <form method="post" phx-change="filter" id="online-filter">
                <input type="text" name="filter" value={@filter} placeholder="Filter by name" class="input input-bordered input-sm" phx-debounce="200" />
              </form>
            </div>
            <p :if={@online == []} class="text-base-content/50">Nobody is online.</p>
            <div class="overflow-x-auto" :if={@online != []}>
              <table class="table table-sm" id="online-table">
                <thead>
                  <tr><th>Name</th><th>Level</th><th>Class</th><th>Zone</th><th>Presence</th><th>Since</th><th></th></tr>
                </thead>
                <tbody>
                  <tr :for={c <- visible(@online, @filter)} class="hover">
                    <td class="font-semibold">{c.name}</td>
                    <td>{c.level}</td>
                    <td>{GameData.class_name(c.class)}</td>
                    <td>{c.world_zone_id}</td>
                    <td>{presence_label(c.presence)}</td>
                    <td class="font-mono text-xs">{time(c.logged_in_at)}</td>
                    <td>
                      <button type="button" class="btn btn-ghost btn-xs" phx-click="open" phx-value-id={c.character_id}>
                        Friends &amp; chat
                      </button>
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>
          </div>
        </div>
      <% else %>
        <div class="card bg-base-100 shadow">
          <div class="card-body">
            <form method="post" id="character-lookup" phx-submit="lookup" class="flex gap-2 items-end">
              <label class="form-control">
                <span class="label-text">Character name</span>
                <input type="text" name="name" value={@lookup} class="input input-bordered" />
              </label>
              <button type="submit" class="btn btn-primary">Show</button>
            </form>
          </div>
        </div>

        <.graph :if={@social} subject={@subject} social={@social} permissions={@permissions} />
      <% end %>
    </div>
    """
  end

  attr :subject, :map, required: true
  attr :social, :map, required: true
  attr :permissions, :list, required: true

  defp graph(assigns) do
    ~H"""
    <div class="space-y-4" id="social-graph">
      <div class="flex items-center justify-between">
        <h2 class="text-xl font-semibold">
          {@subject.name}
          <span class="badge badge-sm">{if @social.online, do: "online", else: "offline"}</span>
        </h2>
        <div class="flex gap-2">
          <.link :if={"chat.mute" in @permissions} navigate={~p"/admin/chat?tab=mutes&name=#{@subject.name}"} class="btn btn-warning btn-sm">
            Mute
          </.link>
          <.link :if={"chat.whisper" in @permissions and @social.online} navigate={~p"/admin/chat?tab=whisper&name=#{@subject.name}"} class="btn btn-sm">
            GM whisper
          </.link>
        </div>
      </div>

      <div class="grid grid-cols-1 lg:grid-cols-2 gap-4">
        <.list_card title="Their list" empty="Their list is empty." rows={@social.listed} id="listed" />
        <.list_card title="Who lists them" empty="Nobody has them listed." rows={@social.listed_by} id="listed-by" />
      </div>

      <div class="grid grid-cols-1 lg:grid-cols-2 gap-4">
        <.invite_card title="Invites received" rows={@social.invites_received} id="invites-received" />
        <.invite_card title="Invites sent" rows={@social.invites_sent} id="invites-sent" />
      </div>

      <div class="card bg-base-100 shadow">
        <div class="card-body">
          <h3 class="card-title text-base">Account settings</h3>
          <p class="text-sm">
            presence {presence_label(@social.account.presence)};
            {if @social.account.block_friend_requests, do: "blocks friend requests; "}
            {if @social.account.ignore_strangers, do: "ignores strangers' invites; "}
            {if @social.account.away_message, do: "away message: " <> @social.account.away_message <> "; "}
            {if @social.account.busy_message, do: "busy message: " <> @social.account.busy_message}
          </p>
        </div>
      </div>

      <div class="grid grid-cols-1 lg:grid-cols-2 gap-4">
        <div class="card bg-base-100 shadow">
          <div class="card-body">
            <h3 class="card-title text-base">Chat channels</h3>
            <p :if={@social.channels == []} class="text-base-content/50">None.</p>
            <ul id="channels">
              <li :for={{channel, member} <- @social.channels}>
                {channel.name}
                <span :if={member.flags != 0} class="text-xs text-base-content/70">
                  (flags {member.flags})
                </span>
              </li>
            </ul>
          </div>
        </div>
        <div class="card bg-base-100 shadow">
          <div class="card-body">
            <h3 class="card-title text-base">Mutes</h3>
            <p :if={@social.mutes == []} class="text-base-content/50">None.</p>
            <ul id="mutes">
              <li :for={mute <- @social.mutes}>
                {time(mute.inserted_at)}: {mute.reason || "no reason"}
                <span class="text-xs text-base-content/70">
                  {cond do
                    mute.lifted_at -> "lifted #{time(mute.lifted_at)}"
                    mute.expires_at -> "until #{time(mute.expires_at)}"
                    true -> "until lifted"
                  end}
                </span>
              </li>
            </ul>
          </div>
        </div>
      </div>
    </div>
    """
  end

  attr :title, :string, required: true
  attr :empty, :string, required: true
  attr :rows, :list, required: true
  attr :id, :string, required: true

  defp list_card(assigns) do
    ~H"""
    <div class="card bg-base-100 shadow">
      <div class="card-body">
        <h3 class="card-title text-base">{@title} ({length(@rows)})</h3>
        <p :if={@rows == []} class="text-base-content/50">{@empty}</p>
        <table :if={@rows != []} class="table table-sm" id={@id}>
          <thead><tr><th>Character</th><th>Type</th><th>Note</th></tr></thead>
          <tbody>
            <tr :for={{entry, other} <- @rows}>
              <td>{other.name} <span class="text-xs text-base-content/60">lvl {other.level}</span></td>
              <td>{type_label(entry.type)}</td>
              <td>{entry.note}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
    """
  end

  attr :title, :string, required: true
  attr :rows, :list, required: true
  attr :id, :string, required: true

  defp invite_card(assigns) do
    ~H"""
    <div class="card bg-base-100 shadow">
      <div class="card-body">
        <h3 class="card-title text-base">{@title} ({length(@rows)})</h3>
        <p :if={@rows == []} class="text-base-content/50">None.</p>
        <ul id={@id}>
          <li :for={{invite, other} <- @rows}>
            {other.name}
            <span class="text-xs text-base-content/70">
              {if invite.seen, do: "seen, "}expires {time(invite.expires_at)}
            </span>
          </li>
        </ul>
      </div>
    </div>
    """
  end
end
