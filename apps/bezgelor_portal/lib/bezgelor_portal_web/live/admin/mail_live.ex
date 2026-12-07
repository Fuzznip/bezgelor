defmodule BezgelorPortalWeb.Admin.MailLive do
  @moduledoc """
  Admin mail: compose system mail, templates, and the mail log.

    * **Compose** - system mail from a named sender to one character, a list of
      names, everyone online, or every character, with credits and attachments
      (item id and count). Credits need `economy.grant_currency`, attachments
      `economy.grant_items`, everyone-at-once `mail.send_broadcast`. A mail to
      a recipient who is online arrives at once (a new-mail notice).
    * **Templates** - built-in ones for common rewards and notices, and saved
      ones (`mail.manage_templates`). Use fills the compose form.
    * **Log** - who sent what to whom, with attachments: sends, returns, COD
      payments, takes, expiry, admin deletes (`mail.view_log`). Expired or
      deleted mail with contents can be sent again (`mail.delete`).

  Everything that changes something is also written to the admin audit log.
  A character's own mailbox is `BezgelorPortalWeb.Admin.CharacterMailLive`.
  """
  use BezgelorPortalWeb, :live_view

  alias BezgelorDb.{Authorization, Characters}
  alias BezgelorDb.Mail, as: Db
  alias BezgelorPortal.MailView
  alias BezgelorWorld.Mail.{Admin, Templates}

  @tabs ~w(compose templates log)a
  @page_size 50
  @events ~w(sent admin_sent returned cod_paid credits_taken attachment_taken expired_returned expired_deleted admin_deleted)

  @impl true
  def mount(_params, _session, socket) do
    admin = socket.assigns.current_account
    permissions = Authorization.get_account_permissions(admin) |> Enum.map(& &1.key)

    {:ok,
     socket
     |> assign(
       page_title: "Mail",
       permissions: permissions,
       tabs: @tabs,
       active_tab: :compose,
       events: @events,
       form: default_form(),
       templates: Templates.all(),
       preview: nil,
       log_filters: %{
         "event" => "",
         "character" => "",
         "text" => "",
         "item_id" => "",
         "from" => "",
         "to" => ""
       },
       log_rows: [],
       log_total: 0,
       log_page: 0,
       log_admins: %{},
       log_error: nil
     ), layout: {BezgelorPortalWeb.Layouts, :admin}}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tab =
      case params["tab"] do
        t when t in ["compose", "templates", "log"] -> String.to_existing_atom(t)
        _ -> :compose
      end

    socket = assign(socket, active_tab: tab)

    socket =
      case params["to"] do
        name when is_binary(name) and name != "" ->
          assign(socket, form: %{socket.assigns.form | "mode" => "names", "recipients" => name})

        _ ->
          socket
      end

    {:noreply,
     if(tab == :log and can?(socket, "mail.view_log"), do: load_log(socket), else: socket)}
  end

  defp default_form do
    %{
      "mode" => "names",
      "recipients" => "",
      "sender_name" => "Server",
      "subject" => "",
      "message" => "",
      "credits" => "0",
      "items" => "",
      "expiry" => "default",
      "expiry_days" => "30",
      "confirm" => "false",
      "template_name" => ""
    }
  end

  defp can?(socket, key), do: key in socket.assigns.permissions

  # -- render ------------------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <div class="space-y-6">
      <div>
        <h1 class="text-2xl font-bold">Mail</h1>
        <p class="text-base-content/70">
          Send system mail, manage templates, and see who sent what to whom
        </p>
      </div>

      <div role="tablist" class="tabs tabs-boxed bg-base-100 p-1 w-fit">
        <.link
          :for={tab <- @tabs}
          patch={~p"/admin/mail?tab=#{tab}"}
          role="tab"
          class={"tab #{if @active_tab == tab, do: "tab-active"}"}
        >
          {tab_label(tab)}
        </.link>
      </div>

      <%= case @active_tab do %>
        <% :compose -> %>
          <.compose_tab
            form={@form}
            preview={@preview}
            permissions={@permissions}
            templates={@templates}
          />
        <% :templates -> %>
          <.templates_tab templates={@templates} permissions={@permissions} />
        <% :log -> %>
          <.log_tab
            :if={"mail.view_log" in @permissions}
            events={@events}
            filters={@log_filters}
            rows={@log_rows}
            total={@log_total}
            page={@log_page}
            admins={@log_admins}
            error={@log_error}
            permissions={@permissions}
          />
          <div :if={"mail.view_log" not in @permissions} class="alert alert-warning">
            You need the mail.view_log permission to see the mail log.
          </div>
      <% end %>
    </div>
    """
  end

  defp tab_label(:compose), do: "Compose"
  defp tab_label(:templates), do: "Templates"
  defp tab_label(:log), do: "Mail log"

  attr :form, :map, required: true
  attr :preview, :any, default: nil
  attr :permissions, :list, required: true
  attr :templates, :list, required: true

  defp compose_tab(assigns) do
    ~H"""
    <div class="card bg-base-100 shadow max-w-3xl">
      <div class="card-body">
        <h2 class="card-title">Send system mail</h2>
        <p class="text-sm text-base-content/70">
          Arrives from the sender name below; players can't reply to or return it. Recipients who are
          online get a new-mail notice at once; everyone else finds it at their next login.
        </p>

        <form method="post" id="compose-form" phx-change="validate" phx-submit="send" class="space-y-4 mt-2">
          <div class="form-control">
            <label class="label"><span class="label-text">Recipients</span></label>
            <select name="mode" class="select select-bordered" id="compose-mode">
              <option value="names" selected={@form["mode"] == "names"}>Characters by name</option>
              <option value="online" selected={@form["mode"] == "online"}>Everyone online</option>
              <option
                :if={"mail.send_broadcast" in @permissions}
                value="all"
                selected={@form["mode"] == "all"}
              >
                Every character
              </option>
            </select>
          </div>

          <div :if={@form["mode"] == "names"} class="form-control">
            <label class="label">
              <span class="label-text">Character names (one per line or comma separated)</span>
            </label>
            <textarea
              name="recipients"
              rows="3"
              class="textarea textarea-bordered"
              id="compose-recipients"
            >{@form["recipients"]}</textarea>
          </div>

          <div :if={@preview} class="alert alert-info text-sm" id="compose-preview">{@preview}</div>

          <div class="grid grid-cols-1 md:grid-cols-2 gap-4">
            <div class="form-control">
              <label class="label"><span class="label-text">Sender name</span></label>
              <input
                type="text"
                name="sender_name"
                value={@form["sender_name"]}
                maxlength="64"
                class="input input-bordered"
              />
            </div>
            <div class="form-control">
              <label class="label"><span class="label-text">Subject</span></label>
              <input
                type="text"
                name="subject"
                value={@form["subject"]}
                maxlength="128"
                class="input input-bordered"
              />
            </div>
          </div>

          <div class="form-control">
            <label class="label"><span class="label-text">Message</span></label>
            <textarea name="message" rows="5" class="textarea textarea-bordered">{@form["message"]}</textarea>
          </div>

          <div class="grid grid-cols-1 md:grid-cols-2 gap-4">
            <div class="form-control">
              <label class="label">
                <span class="label-text">
                  Credits (copper; 100 copper = 1 silver, 100 silver = 1 gold)
                </span>
              </label>
              <input
                type="number"
                min="0"
                name="credits"
                value={@form["credits"]}
                disabled={"economy.grant_currency" not in @permissions}
                class="input input-bordered"
              />
              <label class="label">
                <span class="label-text-alt">
                  {MailView.format_credits(to_int(@form["credits"]))}
                </span>
              </label>
            </div>
            <div class="form-control">
              <label class="label"><span class="label-text">Expires</span></label>
              <div class="join">
                <select name="expiry" class="select select-bordered join-item">
                  <option value="default" selected={@form["expiry"] == "default"}>
                    After 30 days
                  </option>
                  <option value="days" selected={@form["expiry"] == "days"}>After N days</option>
                  <option value="never" selected={@form["expiry"] == "never"}>Never</option>
                </select>
                <input
                  :if={@form["expiry"] == "days"}
                  type="number"
                  min="1"
                  name="expiry_days"
                  value={@form["expiry_days"]}
                  class="input input-bordered join-item w-24"
                />
              </div>
            </div>
          </div>

          <div class="form-control">
            <label class="label">
              <span class="label-text">
                Attachments (one per line: item id, then count; at most 10 stacks)
              </span>
            </label>
            <textarea
              name="items"
              rows="3"
              placeholder="12886 3"
              disabled={"economy.grant_items" not in @permissions}
              class="textarea textarea-bordered font-mono"
            >{@form["items"]}</textarea>
          </div>

          <div :if={@form["mode"] == "all"} class="form-control">
            <label class="label cursor-pointer justify-start gap-3">
              <input
                type="checkbox"
                name="confirm"
                value="true"
                checked={@form["confirm"] == "true"}
                class="checkbox checkbox-warning"
              />
              <span class="label-text">I understand this mails every character on the realm</span>
            </label>
          </div>

          <div class="flex flex-wrap gap-2 items-end">
            <button
              type="submit"
              class="btn btn-primary"
              id="send-mail"
              disabled={"mail.send_system" not in @permissions}
            >
              <.icon name="hero-paper-airplane" class="size-4" /> Send mail
            </button>

            <div :if={"mail.manage_templates" in @permissions} class="join ml-auto">
              <input
                type="text"
                name="template_name"
                value={@form["template_name"]}
                placeholder="Template name"
                class="input input-bordered join-item input-sm"
              />
              <button
                type="button"
                class="btn btn-outline btn-sm join-item"
                phx-click="save_template"
                id="save-template"
              >
                Save as template
              </button>
            </div>
          </div>
        </form>

        <div :if={@templates != []} class="mt-4">
          <div class="text-sm text-base-content/70 mb-1">Start from a template</div>
          <div class="flex flex-wrap gap-2">
            <button
              :for={t <- @templates}
              type="button"
              class="btn btn-ghost btn-xs border border-base-300"
              phx-click="use_template"
              phx-value-id={t.id}
            >
              {t.name}
            </button>
          </div>
        </div>
      </div>
    </div>
    """
  end

  attr :templates, :list, required: true
  attr :permissions, :list, required: true

  defp templates_tab(assigns) do
    ~H"""
    <div class="card bg-base-100 shadow">
      <div class="card-body">
        <h2 class="card-title">Templates</h2>
        <div class="overflow-x-auto">
          <table class="table table-sm" id="templates-table">
            <thead>
              <tr>
                <th>Name</th>
                <th>Sender</th>
                <th>Subject</th>
                <th>Credits</th>
                <th>Attachments</th>
                <th></th>
              </tr>
            </thead>
            <tbody>
              <tr :for={t <- @templates}>
                <td class="font-semibold">
                  {t.name}
                  <span
                    :if={String.starts_with?(t.id, "builtin:")}
                    class="badge badge-ghost badge-sm ml-1"
                  >
                    built-in
                  </span>
                </td>
                <td>{t.sender_name}</td>
                <td>{t.subject}</td>
                <td>{MailView.format_credits(t.credits)}</td>
                <td class="text-sm">{MailView.attachments_label(t.attachments)}</td>
                <td class="whitespace-nowrap">
                  <button
                    type="button"
                    class="btn btn-xs btn-primary"
                    phx-click="use_template"
                    phx-value-id={t.id}
                  >
                    Use
                  </button>
                  <button
                    :if={
                      String.starts_with?(t.id, "custom:") and "mail.manage_templates" in @permissions
                    }
                    type="button"
                    class="btn btn-xs btn-error btn-outline"
                    phx-click="delete_template"
                    phx-value-id={t.id}
                    data-confirm={"Delete the template #{t.name}?"}
                  >
                    Delete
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

  attr :events, :list, required: true
  attr :filters, :map, required: true
  attr :rows, :list, required: true
  attr :total, :integer, required: true
  attr :page, :integer, required: true
  attr :admins, :map, required: true
  attr :error, :string, default: nil
  attr :permissions, :list, required: true

  defp log_tab(assigns) do
    ~H"""
    <div class="card bg-base-100 shadow">
      <div class="card-body">
        <h2 class="card-title">Mail log</h2>

        <form
          method="post"
          id="log-filter-form"
          phx-submit="filter_log"
          class="grid grid-cols-2 md:grid-cols-6 gap-2 items-end"
        >
          <div class="form-control">
            <label class="label py-0"><span class="label-text text-xs">Event</span></label>
            <select name="event" class="select select-bordered select-sm">
              <option value="">Any</option>
              <option :for={e <- @events} value={e} selected={@filters["event"] == e}>{e}</option>
            </select>
          </div>
          <div class="form-control">
            <label class="label py-0">
              <span class="label-text text-xs">Character (name or id)</span>
            </label>
            <input
              type="text"
              name="character"
              value={@filters["character"]}
              class="input input-bordered input-sm"
            />
          </div>
          <div class="form-control">
            <label class="label py-0"><span class="label-text text-xs">Text</span></label>
            <input
              type="text"
              name="text"
              value={@filters["text"]}
              class="input input-bordered input-sm"
            />
          </div>
          <div class="form-control">
            <label class="label py-0"><span class="label-text text-xs">Item id</span></label>
            <input
              type="number"
              name="item_id"
              value={@filters["item_id"]}
              class="input input-bordered input-sm"
            />
          </div>
          <div class="form-control">
            <label class="label py-0"><span class="label-text text-xs">From</span></label>
            <input
              type="date"
              name="from"
              value={@filters["from"]}
              class="input input-bordered input-sm"
            />
          </div>
          <div class="form-control">
            <label class="label py-0"><span class="label-text text-xs">To</span></label>
            <input type="date" name="to" value={@filters["to"]} class="input input-bordered input-sm" />
          </div>
          <button type="submit" class="btn btn-primary btn-sm col-span-2 md:col-span-1">
            Search
          </button>
        </form>

        <div :if={@error} class="alert alert-warning text-sm">{@error}</div>

        <div class="text-sm text-base-content/70">{@total} entries</div>

        <div class="overflow-x-auto">
          <table class="table table-xs" id="log-table">
            <thead>
              <tr>
                <th>Time (UTC)</th>
                <th>Event</th>
                <th>Mail</th>
                <th>From</th>
                <th>To</th>
                <th>Subject</th>
                <th>Credits</th>
                <th>COD</th>
                <th>Attachments</th>
                <th>Admin</th>
                <th></th>
              </tr>
            </thead>
            <tbody>
              <tr :for={r <- @rows} class="hover">
                <td class="whitespace-nowrap">{MailView.format_time(r.at)}</td>
                <td><span class="badge badge-sm">{r.event}</span></td>
                <td class="font-mono">{r.mail_id}</td>
                <td>{r.sender_name || r.sender_id}</td>
                <td>{r.recipient_name || r.recipient_id}</td>
                <td class="max-w-xs truncate" title={r.subject}>{r.subject}</td>
                <td>{MailView.format_credits(r.credits)}</td>
                <td>{MailView.format_credits(r.cod)}</td>
                <td class="text-xs">{MailView.attachments_label(r.attachments)}</td>
                <td>{Map.get(@admins, r.admin_account_id, "")}</td>
                <td>
                  <button
                    :if={
                      "mail.delete" in @permissions and
                        r.event in ["expired_deleted", "admin_deleted"] and
                        (r.attachments != [] or r.credits > 0)
                    }
                    type="button"
                    class="btn btn-xs btn-outline"
                    phx-click="restore"
                    phx-value-id={r.id}
                    data-confirm="Send this mail's contents to the recipient again?"
                  >
                    Restore
                  </button>
                </td>
              </tr>
            </tbody>
          </table>
        </div>

        <div class="join mt-2">
          <button
            type="button"
            class="btn btn-sm join-item"
            phx-click="log_page"
            phx-value-page={@page - 1}
            disabled={@page == 0}
          >
            Previous
          </button>
          <button class="btn btn-sm join-item btn-disabled">Page {@page + 1}</button>
          <button
            type="button"
            class="btn btn-sm join-item"
            phx-click="log_page"
            phx-value-page={@page + 1}
            disabled={(@page + 1) * 50 >= @total}
          >
            Next
          </button>
        </div>
      </div>
    </div>
    """
  end

  # -- events -------------------------------------------------------------------------

  @impl true
  def handle_event("validate", params, socket) do
    form = merge_form(socket.assigns.form, params)
    {:noreply, assign(socket, form: form, preview: preview(form))}
  end

  def handle_event("send", params, socket) do
    form = merge_form(socket.assigns.form, params)
    socket = assign(socket, form: form)

    with :ok <- check_permissions(socket, form),
         {:ok, spec, opts} <- build_request(form),
         {:ok, summary} <- Admin.send_system(spec, opts, socket.assigns.current_account.id) do
      audit_send(socket, form, spec, opts, summary)

      {:noreply,
       socket
       |> put_flash(:info, send_summary(summary))
       |> assign(
         form: %{
           form
           | "subject" => "",
             "message" => "",
             "items" => "",
             "credits" => "0",
             "confirm" => "false"
         },
         preview: nil
       )}
    else
      {:error, reason} -> {:noreply, put_flash(socket, :error, error_text(reason))}
    end
  end

  def handle_event("use_template", %{"id" => id}, socket) do
    case Templates.get(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "Template not found")}

      t ->
        form = %{
          socket.assigns.form
          | "sender_name" => t.sender_name,
            "subject" => t.subject,
            "message" => t.message,
            "credits" => to_string(t.credits),
            "items" => MailView.attachments_text(t.attachments)
        }

        {:noreply,
         socket
         |> assign(form: form, active_tab: :compose)
         |> push_patch(to: ~p"/admin/mail?tab=compose")}
    end
  end

  def handle_event("save_template", _params, socket) do
    form = socket.assigns.form
    name = String.trim(form["template_name"])

    with true <- can?(socket, "mail.manage_templates") || {:error, :forbidden},
         true <- name != "" || {:error, "Give the template a name."},
         {:ok, items} <- MailView.parse_attachments(form["items"]),
         {:ok, template} <-
           Db.create_template(%{
             name: name,
             sender_name: form["sender_name"],
             subject: form["subject"],
             message: form["message"],
             credits: to_int(form["credits"]),
             attachments:
               Enum.map(items, fn {id, qty} -> %{"item_id" => id, "quantity" => qty} end),
             created_by_account_id: socket.assigns.current_account.id
           }) do
      Authorization.log_action(
        socket.assigns.current_account,
        "mail.template_create",
        "mail_template",
        template.id,
        %{name: name}
      )

      {:noreply,
       socket
       |> assign(templates: Templates.all(), form: %{form | "template_name" => ""})
       |> put_flash(:info, "Template saved")}
    else
      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "You do not have permission to manage templates.")}

      {:error, %Ecto.Changeset{}} ->
        {:noreply, put_flash(socket, :error, "A template with that name exists already.")}

      {:error, message} when is_binary(message) ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("delete_template", %{"id" => "custom:" <> n}, socket) do
    with true <- can?(socket, "mail.manage_templates"),
         {id, ""} <- Integer.parse(n),
         %{} = template <- Db.get_template(id),
         {:ok, _} <- Db.delete_template(template) do
      Authorization.log_action(
        socket.assigns.current_account,
        "mail.template_delete",
        "mail_template",
        id,
        %{name: template.name}
      )

      {:noreply,
       socket |> assign(templates: Templates.all()) |> put_flash(:info, "Template deleted")}
    else
      _ -> {:noreply, put_flash(socket, :error, "Could not delete the template.")}
    end
  end

  def handle_event("filter_log", params, socket) do
    filters = Map.take(params, ~w(event character text item_id from to))
    {:noreply, socket |> assign(log_filters: filters, log_page: 0) |> load_log()}
  end

  def handle_event("log_page", %{"page" => page}, socket) do
    page = max(String.to_integer(page), 0)
    {:noreply, socket |> assign(log_page: page) |> load_log()}
  end

  def handle_event("restore", %{"id" => id}, socket) do
    admin = socket.assigns.current_account

    with true <- can?(socket, "mail.delete") || {:error, :forbidden},
         {log_id, ""} <- Integer.parse(id),
         {:ok, mail} <- Admin.restore(log_id, admin.id) do
      Authorization.log_action(admin, "mail.restore", "character", mail.recipient_id, %{
        log_id: log_id,
        mail_id: mail.id,
        credits: mail.currency_amount,
        items: Enum.map(mail.attachments, &[&1.item_id, &1.quantity])
      })

      {:noreply, socket |> put_flash(:info, "Contents sent again") |> load_log()}
    else
      {:error, reason} -> {:noreply, put_flash(socket, :error, error_text(reason))}
      _ -> {:noreply, put_flash(socket, :error, "Could not restore that mail.")}
    end
  end

  # -- helpers ------------------------------------------------------------------------

  @form_keys ~w(mode recipients sender_name subject message credits items expiry expiry_days template_name)

  defp merge_form(form, params) do
    updated = Map.take(params, @form_keys)
    # an unchecked checkbox isn't sent
    confirm = if params["confirm"] == "true", do: "true", else: "false"
    form |> Map.merge(updated) |> Map.put("confirm", confirm)
  end

  defp preview(%{"mode" => "names", "recipients" => text}) do
    case MailView.parse_names(text) do
      [] ->
        nil

      names ->
        {:ok, found, unknown} = Admin.resolve({:names, names})

        "#{length(found)} character(s) found" <>
          if(unknown == [], do: "", else: "; not found: " <> Enum.join(unknown, ", "))
    end
  end

  defp preview(%{"mode" => "online"}) do
    {:ok, found, _} = Admin.resolve(:online)
    "#{length(found)} character(s) online now"
  end

  defp preview(%{"mode" => "all"}), do: "#{length(Characters.list_character_ids())} characters"
  defp preview(_), do: nil

  defp check_permissions(socket, form) do
    cond do
      not can?(socket, "mail.send_system") ->
        {:error, :forbidden}

      form["mode"] in ["all"] and not can?(socket, "mail.send_broadcast") ->
        {:error, :forbidden}

      to_int(form["credits"]) > 0 and not can?(socket, "economy.grant_currency") ->
        {:error, :forbidden}

      String.trim(form["items"]) != "" and not can?(socket, "economy.grant_items") ->
        {:error, :forbidden}

      form["mode"] == "all" and form["confirm"] != "true" ->
        {:error, :confirm_all}

      true ->
        :ok
    end
  end

  defp build_request(form) do
    with {:ok, items} <- MailView.parse_attachments(form["items"]),
         {:ok, spec} <- recipient_spec(form),
         {:ok, expires} <- expiry(form) do
      sender = String.trim(form["sender_name"])

      {:ok, spec,
       [
         sender: {:name, if(sender == "", do: "Server", else: sender)},
         subject: String.trim(form["subject"]),
         message: form["message"],
         credits: to_int(form["credits"]),
         items: items,
         expires: expires
       ]}
    end
  end

  defp recipient_spec(%{"mode" => "names", "recipients" => text}) do
    case MailView.parse_names(text) do
      [] -> {:error, :no_recipients}
      names -> {:ok, {:names, names}}
    end
  end

  defp recipient_spec(%{"mode" => "online"}), do: {:ok, :online}
  defp recipient_spec(%{"mode" => "all"}), do: {:ok, :all}
  defp recipient_spec(_), do: {:error, :no_recipients}

  defp expiry(%{"expiry" => "never"}), do: {:ok, :never}

  defp expiry(%{"expiry" => "days", "expiry_days" => d}),
    do:
      if((n = to_int(d)) > 0,
        do: {:ok, {:days, n}},
        else: {:error, "Expiry days must be at least 1."}
      )

  defp expiry(_), do: {:ok, :default}

  defp to_int(value) do
    case Integer.parse(to_string(value || "")) do
      {n, _} when n >= 0 -> n
      _ -> 0
    end
  end

  defp audit_send(socket, form, spec, opts, summary) do
    single =
      case summary.recipients do
        [%{id: id}] -> id
        _ -> nil
      end

    Authorization.log_action(
      socket.assigns.current_account,
      "mail.send_system",
      if(single, do: "character", else: "system"),
      single,
      %{
        mode: form["mode"],
        spec: inspect(spec, limit: 5),
        recipients: length(summary.recipients),
        sent: summary.sent,
        failed: length(summary.failed),
        recipient_ids: summary.recipients |> Enum.take(50) |> Enum.map(& &1.id),
        sender: elem(opts[:sender], 1),
        subject: opts[:subject],
        credits: opts[:credits],
        items: Enum.map(opts[:items], fn {id, qty} -> [id, qty] end),
        expires: inspect(opts[:expires])
      }
    )
  end

  defp send_summary(%{sent: sent, failed: failed, unknown: unknown}) do
    "Mail sent to #{sent} character(s)" <>
      if(failed == [], do: "", else: "; #{length(failed)} failed") <>
      if(unknown == [], do: "", else: "; not found: " <> Enum.join(unknown, ", "))
  end

  defp error_text(:forbidden),
    do:
      "You do not have permission for part of that mail (credits, attachments and everyone-at-once each need their own permission)."

  defp error_text(:confirm_all), do: "Tick the box to confirm mailing every character."
  defp error_text(:no_recipients), do: "No recipients: check the names."
  defp error_text(:no_subject), do: "The mail needs a subject."
  defp error_text(:invalid_credits), do: "Credits must be a whole number of copper, zero or more."
  defp error_text(:too_many_attachments), do: "At most 10 attachment stacks."
  defp error_text({:unknown_item, id}), do: "Item #{id} is not in the game data."
  defp error_text({:invalid_item, other}), do: "Cannot use the attachment #{inspect(other)}."
  defp error_text(:nothing_to_restore), do: "That mail held nothing to restore."
  defp error_text(:not_restorable), do: "Only expired or deleted mail can be restored."
  defp error_text(:not_found), do: "Not found."
  defp error_text(message) when is_binary(message), do: message
  defp error_text(other), do: "Could not send: #{inspect(other)}"

  defp load_log(socket) do
    f = socket.assigns.log_filters

    case log_opts(f) do
      {:ok, opts} ->
        rows =
          Db.search_log(opts ++ [limit: @page_size, offset: socket.assigns.log_page * @page_size])

        admin_ids =
          rows |> Enum.map(& &1.admin_account_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()

        assign(socket,
          log_rows: rows,
          log_total: Db.count_log(opts),
          log_admins: Db.admin_emails(admin_ids),
          log_error: nil
        )

      {:error, message} ->
        assign(socket, log_rows: [], log_total: 0, log_error: message)
    end
  end

  defp log_opts(f) do
    with {:ok, character} <- character_filter(f["character"]) do
      {:ok,
       [
         event: f["event"],
         character_id: character,
         text: f["text"],
         item_id: int_or_nil(f["item_id"]),
         from: date(f["from"], ~T[00:00:00]),
         to: date(f["to"], ~T[23:59:59])
       ]
       |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)}
    end
  end

  defp character_filter(nil), do: {:ok, nil}
  defp character_filter(""), do: {:ok, nil}

  defp character_filter(text) do
    text = String.trim(text)

    case Integer.parse(text) do
      {id, ""} ->
        {:ok, id}

      _ ->
        case Characters.get_character_by_name(text) do
          nil -> {:error, "No character called #{inspect(text)}."}
          c -> {:ok, c.id}
        end
    end
  end

  defp int_or_nil(v) do
    case Integer.parse(to_string(v || "")) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp date(nil, _), do: nil
  defp date("", _), do: nil

  defp date(text, time) do
    case Date.from_iso8601(text) do
      {:ok, d} -> DateTime.new!(d, time, "Etc/UTC")
      _ -> nil
    end
  end
end
