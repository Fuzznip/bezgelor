defmodule BezgelorPortalWeb.Admin.ChatLive do
  @moduledoc """
  Chat moderation console (designed; backed by `BezgelorWorld.Social.Moderation`
  and `BezgelorDb.ChatModeration`):

  - **Log:** search the chat log (whispers and channel lines) by text, sender,
    recipient, channel and age. Needs `chat.view_logs`. Every search is written
    to the audit log with its filters.
  - **Mutes:** silence a character (optionally its whole account) for a number
    of minutes or until lifted, see who is muted, lift a mute. Needs
    `chat.mute`. The player gets a System message and every chat line it sends
    is refused by the server until the mute ends.
  - **Whisper:** whisper to an online player as a GM ("GM <name>" in the
    chat). Needs `chat.whisper`.
  - **Channels:** the custom chat channels with their owners and members;
    close one. Needs `chat.mute`.
  - **Announce:** a realm-wide announcement (ServerRealmBroadcast, the same
    path as Server Operations), also kept in the log. Needs
    `events.broadcast_message`.

  Every action is audited (`chat.search`, `chat.mute`, `chat.unmute`,
  `chat.gm_whisper`, `chat.close_channel`, `chat.announce`,
  `chat.delete_logs`). The log keeps what players wrote to each other,
  whispers included: it is kept `:chat_log_retention_days` (default 7) and only
  the channel types in `:chat_log_channels`; see `docs/research/2026-10-11-social.md`.
  """
  use BezgelorPortalWeb, :live_view

  alias BezgelorDb.{Authorization, ChatModeration, Friendships}
  alias BezgelorWorld.Portal
  alias BezgelorWorld.Social.Config

  @tabs [
    {:log, "Chat log", "chat.view_logs"},
    {:mutes, "Mutes", "chat.mute"},
    {:whisper, "GM whisper", "chat.whisper"},
    {:channels, "Channels", "chat.mute"},
    {:announce, "Announce", "events.broadcast_message"}
  ]

  @channel_names %{
    2 => "System",
    4 => "Say",
    5 => "Yell",
    6 => "Whisper",
    7 => "Party",
    9 => "Zone",
    11 => "Trade",
    15 => "Guild",
    18 => "Custom",
    33 => "Nexus",
    34 => "Account whisper"
  }

  @impl true
  def mount(params, _session, socket) do
    admin = socket.assigns.current_account
    permissions = admin |> Authorization.get_account_permissions() |> Enum.map(& &1.key)
    tabs = for {tab, label, permission} <- @tabs, permission in permissions, do: {tab, label}
    first = tabs |> List.first() |> then(fn {tab, _} -> tab; nil -> :log end)

    socket =
      assign(socket,
        page_title: "Chat Moderation",
        permissions: permissions,
        tabs: tabs,
        tab: first,
        search: %{"text" => "", "sender" => "", "recipient" => "", "channel" => "", "hours" => ""},
        results: nil,
        result_count: 0,
        mutes: [],
        channels: [],
        online: [],
        retention_days: Config.chat_log_retention_days(),
        logged_channels: Config.chat_log_channels()
      )

    socket = if connected?(socket), do: load_tab(socket), else: socket
    {:ok, apply_params(socket, params), layout: {BezgelorPortalWeb.Layouts, :admin}}
  end

  # /admin/chat?tab=mutes&name=Foo prefills the forms (links from character pages).
  defp apply_params(socket, params) do
    tab = Enum.find(socket.assigns.tabs, fn {t, _} -> Atom.to_string(t) == params["tab"] end)
    socket = if tab, do: assign(socket, tab: elem(tab, 0)), else: socket
    socket = assign(socket, prefill: params["name"] || "")
    if tab, do: load_tab(socket), else: socket
  end

  defp load_tab(%{assigns: %{tab: :mutes}} = socket),
    do: assign(socket, mutes: load_mutes())

  defp load_tab(%{assigns: %{tab: :channels}} = socket),
    do: assign(socket, channels: Portal.chat_channels())

  defp load_tab(%{assigns: %{tab: :whisper}} = socket),
    do: assign(socket, online: Portal.online_characters())

  defp load_tab(socket), do: socket

  defp load_mutes do
    names = Map.new(Portal.online_characters(), &{&1.character_id, &1.name})

    for mute <- ChatModeration.active_mutes() do
      name =
        names[mute.character_id] ||
          case Friendships.character(mute.character_id) do
            %{name: name} -> name
            _ -> "##{mute.character_id}"
          end

      Map.put(mute, :character_name, name)
    end
  end

  ## Events

  @impl true
  def handle_event("change_tab", %{"tab" => tab}, socket) do
    case Enum.find(socket.assigns.tabs, fn {t, _} -> Atom.to_string(t) == tab end) do
      {tab, _} -> {:noreply, socket |> assign(tab: tab) |> load_tab()}
      nil -> {:noreply, put_flash(socket, :error, "Not allowed")}
    end
  end

  def handle_event("search", params, socket) do
    with :ok <- allowed(socket, "chat.view_logs") do
      opts = search_options(params)
      admin = socket.assigns.current_account

      # Reading private messages is itself an audited act.
      Authorization.log_action(admin, "chat.search", "chat_log", nil, %{
        filters: Map.take(params, ["text", "sender", "recipient", "channel", "hours"])
      })

      {:noreply,
       assign(socket,
         search: Map.take(params, ["text", "sender", "recipient", "channel", "hours"]),
         results: ChatModeration.search(opts),
         result_count: ChatModeration.count(opts)
       )}
    else
      error -> {:noreply, error}
    end
  end

  def handle_event("mute", params, socket) do
    with :ok <- allowed(socket, "chat.mute"),
         {:ok, character} <- find_character(params["name"]),
         minutes <- parse_minutes(params["minutes"]),
         {:ok, mute} <-
           Portal.mute_character(character.id,
             minutes: minutes,
             reason: blank(params["reason"]),
             account_wide: params["account_wide"] == "true",
             admin_account_id: socket.assigns.current_account.id
           ) do
      Authorization.log_action(socket.assigns.current_account, "chat.mute", "character", character.id, %{
        mute_id: mute.id,
        minutes: minutes,
        reason: blank(params["reason"]),
        account_wide: mute.account_wide
      })

      {:noreply, socket |> put_flash(:info, "#{character.name} is muted") |> load_tab()}
    else
      {:error, :not_found} -> {:noreply, put_flash(socket, :error, "No such character")}
      {:error, %Ecto.Changeset{}} -> {:noreply, put_flash(socket, :error, "Could not mute (check the reason)")}
      {:error, _} = error -> {:noreply, error_flash(socket, error)}
      %Phoenix.LiveView.Socket{} = socket -> {:noreply, socket}
    end
  end

  def handle_event("lift", %{"id" => id}, socket) do
    with :ok <- allowed(socket, "chat.mute"),
         {mute_id, ""} <- Integer.parse(id),
         {:ok, mute} <- Portal.lift_mute(mute_id, socket.assigns.current_account.id) do
      Authorization.log_action(socket.assigns.current_account, "chat.unmute", "character", mute.character_id, %{
        mute_id: mute.id
      })

      {:noreply, socket |> put_flash(:info, "Mute lifted") |> load_tab()}
    else
      {:error, _} = error -> {:noreply, error_flash(socket, error)}
      %Phoenix.LiveView.Socket{} = socket -> {:noreply, socket}
      _ -> {:noreply, put_flash(socket, :error, "Invalid mute")}
    end
  end

  def handle_event("gm_whisper", %{"name" => name, "label" => label, "text" => text}, socket) do
    text = String.trim(text)

    with :ok <- allowed(socket, "chat.whisper"),
         true <- text != "" or {:error, :empty},
         {:ok, character} <- find_character(name),
         :ok <- Portal.gm_whisper(sign(label), character.id, text, socket.assigns.current_account.id) do
      Authorization.log_action(socket.assigns.current_account, "chat.gm_whisper", "character", character.id, %{
        as: "GM " <> sign(label),
        text: text
      })

      {:noreply, put_flash(socket, :info, "Whispered to #{character.name}")}
    else
      {:error, :empty} -> {:noreply, put_flash(socket, :error, "The message is empty")}
      {:error, :not_found} -> {:noreply, put_flash(socket, :error, "No such character")}
      {:error, :not_online} -> {:noreply, put_flash(socket, :error, "That character is not online")}
      %Phoenix.LiveView.Socket{} = socket -> {:noreply, socket}
    end
  end

  def handle_event("close_channel", %{"id" => id}, socket) do
    with :ok <- allowed(socket, "chat.mute"),
         {chat_id, ""} <- Integer.parse(id) do
      Portal.close_chat_channel(chat_id)
      Authorization.log_action(socket.assigns.current_account, "chat.close_channel", "chat_channel", chat_id, %{})
      # The service handles the close asynchronously.
      Process.sleep(100)
      {:noreply, socket |> put_flash(:info, "Channel closed") |> load_tab()}
    else
      %Phoenix.LiveView.Socket{} = socket -> {:noreply, socket}
      _ -> {:noreply, put_flash(socket, :error, "Invalid channel")}
    end
  end

  def handle_event("announce", %{"message" => message} = params, socket) do
    message = String.trim(message)

    with :ok <- allowed(socket, "events.broadcast_message"),
         true <- message != "" or {:error, :empty} do
      tier = parse_tier(params["tier"])
      count = Portal.broadcast_system_message(message, tier)

      # Kept with the chat so moderators see it in context (not subject to the channel filter).
      ChatModeration.insert_logs([
        %{
          channel_type: 2,
          channel_name: "Announcement",
          sender_account_id: socket.assigns.current_account.id,
          sender_name: "Announcement",
          text: message,
          gm: true
        }
      ])

      Authorization.log_action(socket.assigns.current_account, "chat.announce", "system", nil, %{
        message: message,
        tier: tier,
        recipients: count
      })

      {:noreply, put_flash(socket, :info, "Announcement sent to #{count} player(s)")}
    else
      {:error, :empty} -> {:noreply, put_flash(socket, :error, "Message is empty")}
      %Phoenix.LiveView.Socket{} = socket -> {:noreply, socket}
    end
  end

  def handle_event("delete_logs", %{"name" => name}, socket) do
    with :ok <- allowed(socket, "chat.view_logs"),
         {:ok, character} <- find_character(name) do
      deleted = ChatModeration.delete_logs_for(character.id)

      Authorization.log_action(socket.assigns.current_account, "chat.delete_logs", "character", character.id, %{
        rows: deleted
      })

      {:noreply, put_flash(socket, :info, "Deleted #{deleted} logged line(s) of #{character.name}")}
    else
      {:error, :not_found} -> {:noreply, put_flash(socket, :error, "No such character")}
      %Phoenix.LiveView.Socket{} = socket -> {:noreply, socket}
    end
  end

  ## Helpers

  defp allowed(socket, permission) do
    if permission in socket.assigns.permissions,
      do: :ok,
      else: put_flash(socket, :error, "You need the #{permission} permission")
  end

  defp error_flash(socket, {:error, reason}), do: put_flash(socket, :error, "Failed: #{inspect(reason)}")

  defp find_character(name) when is_binary(name) do
    case Friendships.character_by_name(name) do
      nil -> {:error, :not_found}
      character -> {:ok, character}
    end
  end

  defp find_character(_), do: {:error, :not_found}

  defp search_options(params) do
    channel = parse_int(params["channel"])
    hours = parse_int(params["hours"])

    [
      text: params["text"],
      sender: params["sender"],
      recipient: params["recipient"],
      channel_type: channel,
      since: hours && DateTime.add(DateTime.utc_now(), -hours * 3600, :second),
      limit: 200
    ]
  end

  defp parse_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} when n > 0 -> n
      _ -> nil
    end
  end

  defp parse_int(_), do: nil

  defp parse_minutes(value), do: parse_int(value)

  defp parse_tier("high"), do: :high
  defp parse_tier("low"), do: :low
  defp parse_tier(_), do: :medium

  defp blank(nil), do: nil
  defp blank(text), do: if(String.trim(text) == "", do: nil, else: String.trim(text))

  defp sign(label), do: blank(label) |> Kernel.||("Team") |> String.slice(0, 24)

  defp channel_name(type), do: Map.get(@channel_names, type, "Channel #{type}")

  defp time(nil), do: ""
  defp time(%DateTime{} = t), do: Calendar.strftime(t, "%Y-%m-%d %H:%M:%S")

  defp flags_label(flags) do
    [{1, "owner"}, {2, "moderator"}, {4, "muted"}]
    |> Enum.filter(fn {bit, _} -> Bitwise.band(flags, bit) != 0 end)
    |> Enum.map_join(", ", &elem(&1, 1))
  end

  ## Render

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div>
        <h1 class="text-2xl font-bold">Chat Moderation</h1>
        <p class="text-base-content/70">
          Chat log, mutes, GM whispers and announcements. Every action here is written to the
          <a href="/admin/audit-log" class="link">audit log</a>.
        </p>
      </div>

      <div class="alert alert-warning text-sm" id="privacy-notice">
        <.icon name="hero-lock-closed" class="size-5" />
        <span>
          The log holds what players said to each other, whispers included. Lines are kept for
          <strong>{@retention_days}</strong>
          day(s) and then deleted ({if @retention_days == 0, do: "logging is off", else: "channels: " <> Enum.map_join(@logged_channels, ", ", &channel_name/1)}).
          Searches are audited. Use it to handle reports and abuse, not to browse.
        </span>
      </div>

      <div :if={@tabs == []} class="alert alert-error">
        You have no chat moderation permissions (chat.view_logs, chat.mute, chat.whisper).
      </div>

      <div role="tablist" class="tabs tabs-boxed bg-base-100 p-1 w-fit">
        <button
          :for={{tab, label} <- @tabs}
          type="button"
          role="tab"
          class={"tab #{if @tab == tab, do: "tab-active"}"}
          phx-click="change_tab"
          phx-value-tab={tab}
        >
          {label}
        </button>
      </div>

      <%= case @tab do %>
        <% :log -> %>
          <.log_tab search={@search} results={@results} count={@result_count} />
        <% :mutes -> %>
          <.mutes_tab mutes={@mutes} prefill={@prefill} />
        <% :whisper -> %>
          <.whisper_tab online={@online} prefill={@prefill} />
        <% :channels -> %>
          <.channels_tab channels={@channels} />
        <% :announce -> %>
          <.announce_tab />
      <% end %>
    </div>
    """
  end

  attr :search, :map, required: true
  attr :results, :any, required: true
  attr :count, :integer, required: true

  defp log_tab(assigns) do
    ~H"""
    <div class="card bg-base-100 shadow">
      <div class="card-body">
        <form method="post" id="log-search" phx-submit="search" class="grid grid-cols-1 md:grid-cols-6 gap-3 items-end">
          <label class="form-control md:col-span-2">
            <span class="label-text">Text contains</span>
            <input type="text" name="text" value={@search["text"]} class="input input-bordered" />
          </label>
          <label class="form-control">
            <span class="label-text">Sender</span>
            <input type="text" name="sender" value={@search["sender"]} class="input input-bordered" />
          </label>
          <label class="form-control">
            <span class="label-text">Recipient</span>
            <input type="text" name="recipient" value={@search["recipient"]} class="input input-bordered" />
          </label>
          <label class="form-control">
            <span class="label-text">Channel</span>
            <select name="channel" class="select select-bordered">
              <option value="">Any</option>
              <option
                :for={{type, name} <- [{6, "Whisper"}, {34, "Account whisper"}, {18, "Custom"}, {11, "Trade"}, {33, "Nexus"}, {9, "Zone"}, {4, "Say"}, {5, "Yell"}, {7, "Party"}, {2, "System"}]}
                value={type}
                selected={@search["channel"] == to_string(type)}
              >
                {name}
              </option>
            </select>
          </label>
          <label class="form-control">
            <span class="label-text">Last (hours)</span>
            <input type="number" min="1" name="hours" value={@search["hours"]} class="input input-bordered" />
          </label>
          <div class="md:col-span-6">
            <button type="submit" class="btn btn-primary">
              <.icon name="hero-magnifying-glass" class="size-4" /> Search
            </button>
          </div>
        </form>

        <p :if={@results == nil} class="text-base-content/60 mt-4">
          Run a search to see logged lines. Searching is recorded in the audit log.
        </p>

        <div :if={@results != nil} class="mt-4">
          <p class="text-sm text-base-content/70" id="log-count">
            {@count} matching line(s){if @count > length(@results), do: ", newest #{length(@results)} shown"}
          </p>
          <div class="overflow-x-auto">
            <table class="table table-sm" id="log-table">
              <thead>
                <tr>
                  <th>Time (UTC)</th>
                  <th>Channel</th>
                  <th>From</th>
                  <th>To</th>
                  <th>Text</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={line <- @results} class="hover">
                  <td class="font-mono text-xs whitespace-nowrap">{time(line.inserted_at)}</td>
                  <td>{channel_name(line.channel_type)}</td>
                  <td>
                    {line.sender_name}
                    <span :if={line.gm} class="badge badge-info badge-xs">GM</span>
                  </td>
                  <td>{line.recipient_name || line.channel_name}</td>
                  <td class="max-w-xl break-words">{line.text}</td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>

        <details class="mt-6">
          <summary class="cursor-pointer text-sm text-base-content/70">Erase a player's logged lines</summary>
          <form method="post" id="delete-logs" phx-submit="delete_logs" class="flex gap-2 mt-2 items-end">
            <label class="form-control">
              <span class="label-text">Character name</span>
              <input type="text" name="name" required class="input input-bordered input-sm" />
            </label>
            <button
              type="submit"
              class="btn btn-error btn-sm"
              data-confirm="Delete every logged line this character sent or received?"
            >
              Delete
            </button>
          </form>
        </details>
      </div>
    </div>
    """
  end

  attr :mutes, :list, required: true
  attr :prefill, :string, default: ""

  defp mutes_tab(assigns) do
    ~H"""
    <div class="grid grid-cols-1 lg:grid-cols-2 gap-6">
      <div class="card bg-base-100 shadow">
        <div class="card-body">
          <h2 class="card-title">Silence a character</h2>
          <p class="text-sm text-base-content/70">
            Its chat lines (say, yell, zone, party, whispers, channels) are refused by the server
            until the mute ends. It is told when and why. Commands still work.
          </p>
          <form method="post" id="mute-form" phx-submit="mute" class="space-y-3 mt-2">
            <label class="form-control">
              <span class="label-text">Character name</span>
              <input type="text" name="name" value={@prefill} required class="input input-bordered" />
            </label>
            <label class="form-control">
              <span class="label-text">Minutes (empty: until lifted)</span>
              <input type="number" min="1" name="minutes" class="input input-bordered" />
            </label>
            <label class="form-control">
              <span class="label-text">Reason (shown to the player)</span>
              <input type="text" name="reason" maxlength="255" class="input input-bordered" />
            </label>
            <label class="label cursor-pointer justify-start gap-3">
              <input type="checkbox" name="account_wide" value="true" class="checkbox" />
              <span class="label-text">Also silence the account's other characters</span>
            </label>
            <button type="submit" class="btn btn-warning">
              <.icon name="hero-speaker-x-mark" class="size-4" /> Mute
            </button>
          </form>
        </div>
      </div>

      <div class="card bg-base-100 shadow">
        <div class="card-body">
          <h2 class="card-title">Active mutes ({length(@mutes)})</h2>
          <p :if={@mutes == []} class="text-base-content/50">Nobody is muted.</p>
          <table :if={@mutes != []} class="table table-sm" id="mutes-table">
            <thead>
              <tr><th>Character</th><th>Until</th><th>Reason</th><th></th></tr>
            </thead>
            <tbody>
              <tr :for={mute <- @mutes}>
                <td>
                  {mute.character_name}
                  <span :if={mute.account_wide} class="badge badge-ghost badge-xs">account</span>
                </td>
                <td class="font-mono text-xs">{if mute.expires_at, do: time(mute.expires_at), else: "until lifted"}</td>
                <td>{mute.reason}</td>
                <td>
                  <button type="button" class="btn btn-ghost btn-xs" phx-click="lift" phx-value-id={mute.id}>
                    Lift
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

  attr :online, :list, required: true
  attr :prefill, :string, default: ""

  defp whisper_tab(assigns) do
    ~H"""
    <div class="card bg-base-100 shadow max-w-2xl">
      <div class="card-body">
        <h2 class="card-title">Whisper as a GM</h2>
        <p class="text-sm text-base-content/70">
          The player sees a whisper from "GM &lt;sign-as&gt;" and can't reply to it. It is logged
          and audited like any other action.
        </p>
        <form method="post" id="whisper-form" phx-submit="gm_whisper" class="space-y-3 mt-2">
          <label class="form-control">
            <span class="label-text">To (online character)</span>
            <input type="text" name="name" value={@prefill} list="online-characters" required class="input input-bordered" />
            <datalist id="online-characters">
              <option :for={c <- @online} value={c.name}></option>
            </datalist>
          </label>
          <label class="form-control">
            <span class="label-text">Sign as (after "GM ")</span>
            <input type="text" name="label" value="Team" maxlength="24" class="input input-bordered" />
          </label>
          <label class="form-control">
            <span class="label-text">Message</span>
            <textarea name="text" rows="3" maxlength="400" required class="textarea textarea-bordered"></textarea>
          </label>
          <button type="submit" class="btn btn-primary">
            <.icon name="hero-chat-bubble-left-ellipsis" class="size-4" /> Send
          </button>
        </form>
      </div>
    </div>
    """
  end

  attr :channels, :list, required: true

  defp channels_tab(assigns) do
    ~H"""
    <div class="card bg-base-100 shadow">
      <div class="card-body">
        <h2 class="card-title">Custom channels ({length(@channels)})</h2>
        <p :if={@channels == []} class="text-base-content/50">No custom channels.</p>
        <div :for={channel <- @channels} class="border border-base-300 rounded-lg p-3 mb-3" id={"channel-#{channel.id}"}>
          <div class="flex items-center justify-between">
            <div>
              <span class="font-semibold">{channel.name}</span>
              <span class="text-sm text-base-content/70">
                owner {channel.owner_name || "?"}, {length(channel.members)} member(s)
              </span>
            </div>
            <button
              type="button"
              class="btn btn-error btn-xs"
              phx-click="close_channel"
              phx-value-id={channel.id}
              data-confirm={"Close #{channel.name}? Every member is removed."}
            >
              Close
            </button>
          </div>
          <div class="text-sm mt-1">
            <span :for={m <- channel.members} class="badge badge-ghost mr-1">
              {m.name}{if m.flags != 0, do: " (#{flags_label(m.flags)})"}
            </span>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp announce_tab(assigns) do
    ~H"""
    <div class="card bg-base-100 shadow max-w-2xl">
      <div class="card-body">
        <h2 class="card-title">Realm announcement</h2>
        <p class="text-sm text-base-content/70">
          Sent to everyone online as a realm broadcast (the same as
          <a href="/admin/server" class="link">Server Operations</a>) and kept in the chat log.
        </p>
        <form method="post" id="announce-form" phx-submit="announce" class="space-y-3 mt-2">
          <label class="form-control">
            <span class="label-text">Display</span>
            <select name="tier" class="select select-bordered">
              <option value="medium">Centre screen + chat</option>
              <option value="high">Notification window + chat</option>
              <option value="low">Chat only</option>
            </select>
          </label>
          <label class="form-control">
            <span class="label-text">Message</span>
            <textarea name="message" rows="3" required class="textarea textarea-bordered"></textarea>
          </label>
          <button type="submit" class="btn btn-primary">
            <.icon name="hero-megaphone" class="size-4" /> Announce
          </button>
        </form>
      </div>
    </div>
    """
  end
end
