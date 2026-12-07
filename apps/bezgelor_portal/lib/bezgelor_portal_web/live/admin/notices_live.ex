defmodule BezgelorPortalWeb.Admin.NoticesLive do
  @moduledoc """
  Login notices (docs/design/login-notices.md): the short server messages players see at login,
  as the realm messages at character select and as chat lines or a window in game. Staff with
  `events.broadcast_message` (the announcement permission) create, edit, publish and delete them;
  every change is audited (`notices.create`, `notices.update`, `notices.publish`,
  `notices.unpublish`, `notices.delete`).

  The page previews what a player sees: the character select lines and each notice's in-game
  text. Changes reach the next login; nobody online is sent anything.
  """
  use BezgelorPortalWeb, :live_view

  alias BezgelorDb.{Authorization, Notices}
  alias BezgelorDb.Schema.Notice
  alias BezgelorProtocol.Notices, as: Packets

  @fields ~w(title body link kind status delivery show_at_character_select position starts_at ends_at)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Login Notices", editing: nil, form: blank_form(), errors: %{})
     |> load(), layout: {BezgelorPortalWeb.Layouts, :admin}}
  end

  defp load(socket) do
    now = DateTime.utc_now()
    notices = Notices.list()
    active = Enum.filter(notices, &Notice.active?(&1, now))

    assign(socket,
      notices: notices,
      active_ids: MapSet.new(active, & &1.id),
      character_select: Packets.realm_messages(active).messages,
      in_world: Packets.in_world(active, %{})
    )
  end

  defp blank_form do
    %{
      "title" => "",
      "body" => "",
      "link" => "",
      "kind" => "reminder",
      "status" => "draft",
      "delivery" => "chat",
      "show_at_character_select" => "true",
      "position" => "0",
      "starts_at" => "",
      "ends_at" => ""
    }
  end

  defp form_for(%Notice{} = n) do
    %{
      "title" => n.title,
      "body" => n.body || "",
      "link" => n.link || "",
      "kind" => n.kind,
      "status" => n.status,
      "delivery" => n.delivery,
      "show_at_character_select" => to_string(n.show_at_character_select),
      "position" => to_string(n.position),
      "starts_at" => datetime_input(n.starts_at),
      "ends_at" => datetime_input(n.ends_at)
    }
  end

  # ---------------------------------------------------------------------------
  # Events
  # ---------------------------------------------------------------------------

  @impl true
  def handle_event("new", _params, socket) do
    {:noreply, assign(socket, editing: :new, form: blank_form(), errors: %{})}
  end

  def handle_event("edit", %{"id" => id}, socket) do
    case find(id) do
      nil -> {:noreply, put_flash(socket, :error, "No such notice")}
      n -> {:noreply, assign(socket, editing: n.id, form: form_for(n), errors: %{})}
    end
  end

  def handle_event("cancel", _params, socket), do: {:noreply, assign(socket, editing: nil, errors: %{})}

  def handle_event("save", params, socket) do
    form = Map.merge(blank_form(), Map.take(params, @fields))
    form = Map.put(form, "show_at_character_select", if(params["show_at_character_select"] == "true", do: "true", else: "false"))
    attrs = attrs(form, socket.assigns.current_account)

    result =
      case socket.assigns.editing do
        :new -> Notices.create(attrs)
        id when is_integer(id) -> update(Notices.get(id), attrs)
      end

    case result do
      {:ok, notice} ->
        action = if socket.assigns.editing == :new, do: "notices.create", else: "notices.update"
        audit(socket, action, notice)

        {:noreply,
         socket
         |> assign(editing: nil, errors: %{})
         |> put_flash(:info, "Saved \"#{notice.title}\" (#{notice.status})")
         |> load()}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, form: form, errors: errors(cs))}

      {:error, :not_found} ->
        {:noreply, socket |> assign(editing: nil) |> put_flash(:error, "No such notice") |> load()}
    end
  end

  def handle_event("toggle", %{"id" => id}, socket) do
    with %Notice{} = n <- find(id),
         status = if(n.status == "published", do: "draft", else: "published"),
         {:ok, n} <- Notices.update(n, %{status: status, updated_by_account_id: socket.assigns.current_account.id}) do
      audit(socket, if(status == "published", do: "notices.publish", else: "notices.unpublish"), n)
      {:noreply, socket |> put_flash(:info, "\"#{n.title}\" is #{status}") |> load()}
    else
      _ -> {:noreply, put_flash(socket, :error, "Could not change that notice")}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    with %Notice{} = n <- find(id), {:ok, n} <- Notices.delete(n) do
      audit(socket, "notices.delete", n)
      {:noreply, socket |> assign(editing: nil) |> put_flash(:info, "Deleted \"#{n.title}\"") |> load()}
    else
      _ -> {:noreply, put_flash(socket, :error, "Could not delete that notice")}
    end
  end

  defp update(nil, _attrs), do: {:error, :not_found}
  defp update(%Notice{} = n, attrs), do: Notices.update(n, attrs)

  defp find(id) do
    case Integer.parse(to_string(id)) do
      {int, ""} -> Notices.get(int)
      _ -> nil
    end
  end

  defp attrs(form, account) do
    %{
      title: form["title"],
      body: form["body"],
      link: form["link"],
      kind: form["kind"],
      status: form["status"],
      delivery: form["delivery"],
      show_at_character_select: form["show_at_character_select"] == "true",
      position: form["position"],
      starts_at: parse_datetime(form["starts_at"]),
      ends_at: parse_datetime(form["ends_at"]),
      updated_by_account_id: account.id
    }
  end

  defp audit(socket, action, %Notice{} = n) do
    Authorization.log_action(socket.assigns.current_account, action, "notice", n.id, %{
      title: n.title,
      status: n.status,
      delivery: n.delivery,
      version: n.version
    })
  end

  defp errors(cs) do
    Ecto.Changeset.traverse_errors(cs, fn {msg, opts} ->
      Enum.reduce(opts, msg, fn {k, v}, acc -> String.replace(acc, "%{#{k}}", to_string(v)) end)
    end)
  end

  # datetime-local inputs carry no zone; the page works in UTC.
  defp parse_datetime(nil), do: nil
  defp parse_datetime(""), do: nil

  defp parse_datetime(value) do
    value = if String.length(value) == 16, do: value <> ":00", else: value

    case NaiveDateTime.from_iso8601(value) do
      {:ok, naive} -> DateTime.from_naive!(naive, "Etc/UTC")
      _ -> nil
    end
  end

  defp datetime_input(nil), do: ""
  defp datetime_input(%DateTime{} = dt), do: dt |> DateTime.truncate(:second) |> DateTime.to_naive() |> NaiveDateTime.to_iso8601() |> String.slice(0, 16)

  defp format_dt(nil), do: "—"
  defp format_dt(%DateTime{} = dt), do: Calendar.strftime(dt, "%Y-%m-%d %H:%M UTC")

  # ---------------------------------------------------------------------------
  # Render
  # ---------------------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div class="flex items-start justify-between gap-4">
        <div>
          <h1 class="text-2xl font-bold">Login Notices</h1>
          <p class="text-base-content/70 max-w-3xl">
            Short server messages players see when they log in: the titles in the realm message box at
            character select, and in game a few seconds after entering the world, as a chat line or as a
            window (shown once per account, again after the text changes). Changes reach the next login.
          </p>
        </div>
        <button :if={@editing == nil} type="button" class="btn btn-primary" phx-click="new" id="new-notice">
          New notice
        </button>
      </div>

      <.notice_form :if={@editing != nil} form={@form} errors={@errors} editing={@editing} />

      <div class="card bg-base-100 shadow">
        <div class="card-body">
          <h2 class="card-title">Notices</h2>
          <div class="overflow-x-auto">
            <table class="table table-sm" id="notices-table">
              <thead>
                <tr>
                  <th>Order</th>
                  <th>Title</th>
                  <th>Kind</th>
                  <th>Status</th>
                  <th>In game</th>
                  <th>Character select</th>
                  <th>Shown</th>
                  <th>Version</th>
                  <th></th>
                </tr>
              </thead>
              <tbody>
                <tr :for={n <- @notices} id={"notice-#{n.id}"}>
                  <td>{n.position}</td>
                  <td class="max-w-md">
                    <div class="font-medium">{n.title}</div>
                    <div class="text-xs text-base-content/60 truncate">{n.body}</div>
                  </td>
                  <td>{kind_label(n.kind)}</td>
                  <td>
                    <span class={"badge #{if n.status == "published", do: "badge-success", else: "badge-ghost"}"}>{n.status}</span>
                    <span :if={MapSet.member?(@active_ids, n.id)} class="badge badge-info ml-1">live now</span>
                  </td>
                  <td>{if n.delivery == "window", do: "window once, then chat", else: "chat line"}</td>
                  <td>{if n.show_at_character_select, do: "yes", else: "no"}</td>
                  <td class="text-xs whitespace-nowrap">{format_dt(n.starts_at)}<br />to {format_dt(n.ends_at)}</td>
                  <td>{n.version}</td>
                  <td class="whitespace-nowrap">
                    <button type="button" class="btn btn-xs" phx-click="edit" phx-value-id={n.id}>Edit</button>
                    <button type="button" class="btn btn-xs" phx-click="toggle" phx-value-id={n.id}>
                      {if n.status == "published", do: "Unpublish", else: "Publish"}
                    </button>
                    <button
                      type="button"
                      class="btn btn-xs btn-error btn-outline"
                      phx-click="delete"
                      phx-value-id={n.id}
                      data-confirm={"Delete the notice \"#{n.title}\"?"}
                    >
                      Delete
                    </button>
                  </td>
                </tr>
                <tr :if={@notices == []}>
                  <td colspan="9" class="text-base-content/60">No notices yet.</td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
      </div>

      <div class="grid gap-6 lg:grid-cols-2">
        <div class="card bg-base-100 shadow" id="preview-character-select">
          <div class="card-body">
            <h2 class="card-title">Character select (now)</h2>
            <p class="text-sm text-base-content/70">
              The realm message box at the top left; it shows about five lines, so the first
              {Packets.character_select_limit()} titles.
            </p>
            <div class="bg-neutral text-warning font-bold text-sm p-3 rounded min-h-12">
              <div :for={m <- @character_select}>{m.message}</div>
              <div :if={@character_select == []} class="text-neutral-content/60 font-normal">(nothing: the box stays hidden)</div>
            </div>
          </div>
        </div>

        <div class="card bg-base-100 shadow" id="preview-in-world">
          <div class="card-body">
            <h2 class="card-title">In game, at a first login (now)</h2>
            <p class="text-sm text-base-content/70">
              In order, at most {Packets.in_world_limit()}. A window notice opens the realm broadcast window the
              first time an account sees it; later logins get the chat line.
            </p>
            <ul class="space-y-2 text-sm">
              <li :for={{n, tier} <- @in_world}>
                <span class={"badge badge-sm mr-1 #{if tier == :high, do: "badge-warning", else: "badge-ghost"}"}>
                  {if tier == :high, do: "window", else: "chat"}
                </span>
                {Packets.text(n)}
              </li>
              <li :if={@in_world == []} class="text-base-content/60">(nothing)</li>
            </ul>
          </div>
        </div>
      </div>
    </div>
    """
  end

  attr :form, :map, required: true
  attr :errors, :map, required: true
  attr :editing, :any, required: true

  defp notice_form(assigns) do
    ~H"""
    <div class="card bg-base-100 shadow">
      <div class="card-body">
        <h2 class="card-title">{if @editing == :new, do: "New notice", else: "Edit notice"}</h2>
        <form method="post" id="notice-form" phx-submit="save" class="space-y-3">
          <div class="form-control">
            <label class="label" for="notice-title"><span class="label-text">Title (character select line)</span></label>
            <input id="notice-title" name="title" value={@form["title"]} maxlength={Notice.max_title()} class="input input-bordered" required />
            <.field_error errors={@errors} field={:title} />
          </div>
          <div class="form-control">
            <label class="label" for="notice-body"><span class="label-text">Text (in game, after the title)</span></label>
            <textarea id="notice-body" name="body" maxlength={Notice.max_body()} rows="3" class="textarea textarea-bordered">{@form["body"]}</textarea>
            <.field_error errors={@errors} field={:body} />
            <span class="label-text-alt text-base-content/60">Plain text; no &lt;, &gt; or &amp; (the game reads them as markup).</span>
          </div>
          <div class="form-control">
            <label class="label" for="notice-link"><span class="label-text">Link (optional, shown after the text)</span></label>
            <input id="notice-link" name="link" value={@form["link"]} class="input input-bordered" placeholder="https://" />
            <.field_error errors={@errors} field={:link} />
          </div>
          <div class="grid gap-3 md:grid-cols-4">
            <div class="form-control">
              <label class="label" for="notice-kind"><span class="label-text">Kind</span></label>
              <select id="notice-kind" name="kind" class="select select-bordered">
                <option :for={k <- Notice.kinds()} value={k} selected={@form["kind"] == k}>{kind_label(k)}</option>
              </select>
            </div>
            <div class="form-control">
              <label class="label" for="notice-status"><span class="label-text">Status</span></label>
              <select id="notice-status" name="status" class="select select-bordered">
                <option :for={s <- Notice.statuses()} value={s} selected={@form["status"] == s}>{s}</option>
              </select>
            </div>
            <div class="form-control">
              <label class="label" for="notice-delivery"><span class="label-text">In game</span></label>
              <select id="notice-delivery" name="delivery" class="select select-bordered">
                <option value="chat" selected={@form["delivery"] == "chat"}>Chat line</option>
                <option value="window" selected={@form["delivery"] == "window"}>Window once, then chat</option>
              </select>
            </div>
            <div class="form-control">
              <label class="label" for="notice-position"><span class="label-text">Order</span></label>
              <input id="notice-position" name="position" type="number" min="0" value={@form["position"]} class="input input-bordered" />
              <.field_error errors={@errors} field={:position} />
            </div>
          </div>
          <div class="grid gap-3 md:grid-cols-3 items-end">
            <div class="form-control">
              <label class="label" for="notice-starts"><span class="label-text">From (UTC, empty: now)</span></label>
              <input id="notice-starts" name="starts_at" type="datetime-local" value={@form["starts_at"]} class="input input-bordered" />
            </div>
            <div class="form-control">
              <label class="label" for="notice-ends"><span class="label-text">Until (UTC, empty: no end)</span></label>
              <input id="notice-ends" name="ends_at" type="datetime-local" value={@form["ends_at"]} class="input input-bordered" />
              <.field_error errors={@errors} field={:ends_at} />
            </div>
            <label class="label cursor-pointer justify-start gap-2">
              <input type="checkbox" name="show_at_character_select" value="true" checked={@form["show_at_character_select"] == "true"} class="checkbox" />
              <span class="label-text">Show the title at character select</span>
            </label>
          </div>
          <div class="flex gap-2">
            <button type="submit" class="btn btn-primary">Save</button>
            <button type="button" class="btn" phx-click="cancel">Cancel</button>
          </div>
        </form>
      </div>
    </div>
    """
  end

  attr :errors, :map, required: true
  attr :field, :atom, required: true

  defp field_error(assigns) do
    ~H"""
    <span :for={msg <- Map.get(@errors, @field, [])} class="text-error text-sm" data-error={@field}>{msg}</span>
    """
  end

  defp kind_label("release_notes"), do: "Release notes"
  defp kind_label("reminder"), do: "Reminder"
  defp kind_label("community"), do: "Community"
  defp kind_label(_), do: "Other"
end
