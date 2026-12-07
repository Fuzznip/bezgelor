defmodule BezgelorPortalWeb.Live.Hooks do
  @moduledoc """
  LiveView lifecycle hooks for authentication and authorization.

  ## Usage

  In your LiveView:

      on_mount {BezgelorPortalWeb.Live.Hooks, :require_auth}

  Or in your router for a group of LiveViews:

      live_session :authenticated, on_mount: [{BezgelorPortalWeb.Live.Hooks, :require_auth}] do
        live "/dashboard", DashboardLive
      end

  ## Available Hooks

  - `:fetch_current_account` - Loads the current account if logged in (does not require auth)
  - `:require_auth` - Requires authentication, redirects to login if not authenticated
  - `:require_verified` - `:require_auth`, and a verified email address
  - `:require_admin` - Requires authentication AND at least one admin permission AND TOTP enabled
  - `:require_admin_page` - `:require_admin`, and the key the page declares in
    `BezgelorPortalWeb.AdminPages` (every admin LiveView route uses it)
  - `{:require_permission, key}` - `:require_admin`, and the permission `key` (Phoenix LiveDashboard
    uses `"server.view_metrics"`)
  """

  import Phoenix.LiveView
  import Phoenix.Component

  alias BezgelorDb.{Accounts, Authorization}
  alias BezgelorPortal.TOTP
  alias BezgelorPortalWeb.AdminPages

  @session_key :current_account_id

  @doc """
  Mount callback for fetching current account or requiring authentication.

  - `:fetch_current_account` - Loads the current account if logged in (does not require auth)
  - `:require_auth` - Requires authentication, redirects to login if not authenticated
  - `:require_admin` - Requires authentication AND at least one admin permission
  """
  def on_mount(action, params, session, socket)

  def on_mount(:fetch_current_account, _params, session, socket) do
    socket = assign_current_account(socket, session)
    {:cont, socket}
  end

  def on_mount(:require_auth, _params, session, socket) do
    socket = assign_current_account(socket, session)

    if socket.assigns.current_account do
      socket =
        socket
        |> assign(:has_admin_access, has_admin_access?(socket.assigns.current_account))
        |> assign_server_status()
        |> maybe_schedule_status_refresh()

      {:cont, socket}
    else
      socket =
        socket
        |> put_flash(:error, "You must be logged in to access this page.")
        |> redirect(to: "/login")

      {:halt, socket}
    end
  end

  # Signed in and with a verified email address: sign-in refuses an unverified account, and this
  # holds for a session that was made some other way or before the address changed.
  def on_mount(:require_verified, params, session, socket) do
    case on_mount(:require_auth, params, session, socket) do
      {:cont, socket} ->
        if Accounts.email_verified?(socket.assigns.current_account) do
          {:cont, socket}
        else
          socket =
            socket
            |> put_flash(:error, "Verify your email address to use this page.")
            |> redirect(to: "/dashboard")

          {:halt, socket}
        end

      {:halt, socket} ->
        {:halt, socket}
    end
  end

  def on_mount(:require_admin, _params, session, socket) do
    socket = assign_current_account(socket, session)
    account = socket.assigns.current_account

    cond do
      is_nil(account) ->
        socket =
          socket
          |> put_flash(:error, "You must be logged in to access this page.")
          |> redirect(to: "/login")

        {:halt, socket}

      not has_admin_access?(account) ->
        socket =
          socket
          |> put_flash(:error, "You don't have permission to access the admin panel.")
          |> redirect(to: "/dashboard")

        {:halt, socket}

      not TOTP.enabled?(account) ->
        # Admin users must have TOTP enabled
        socket =
          socket
          |> put_flash(:warning, "Two-factor authentication is required for admin access. Please set it up first.")
          |> redirect(to: "/settings/totp/setup")

        {:halt, socket}

      true ->
        {:cont, socket}
    end
  end

  def on_mount(:require_admin_page, params, session, socket) do
    case on_mount(:require_admin, params, session, socket) do
      {:cont, socket} ->
        keys =
          socket.assigns.current_account
          |> Authorization.get_account_permissions()
          |> Enum.map(& &1.key)

        if AdminPages.allowed?(socket.view, keys) do
          {:cont, socket}
        else
          requirement = describe(AdminPages.requirement(socket.view))

          socket =
            socket
            |> put_flash(:error, "You don't have the #{requirement} permission.")
            |> redirect(to: "/admin")

          {:halt, socket}
        end

      {:halt, socket} ->
        {:halt, socket}
    end
  end

  def on_mount({:require_permission, key}, params, session, socket) do
    case on_mount(:require_admin, params, session, socket) do
      {:cont, socket} ->
        if Authorization.has_permission?(socket.assigns.current_account, key) do
          {:cont, socket}
        else
          socket =
            socket
            |> put_flash(:error, "You don't have the #{key} permission.")
            |> redirect(to: "/admin")

          {:halt, socket}
        end

      {:halt, socket} ->
        {:halt, socket}
    end
  end

  defp describe(nil), do: "page's"
  defp describe(:staff), do: "admin"
  defp describe(keys), do: keys |> List.wrap() |> Enum.join(" or ")

  defp assign_current_account(socket, session) do
    case session[@session_key] || session["current_account_id"] do
      nil ->
        assign(socket, :current_account, nil)

      account_id ->
        account = BezgelorPortal.Auth.open_account(account_id)
        assign(socket, :current_account, account)
    end
  end

  # Any staff permission (every declared key but the account entitlements) opens the admin panel;
  # each page then needs its own key (BezgelorPortalWeb.AdminPages).
  defp has_admin_access?(account) do
    Authorization.has_any_permission?(account, BezgelorDb.Authorization.Registry.staff_keys())
  end

  # Server status helpers
  @status_refresh_interval :timer.seconds(30)

  defp assign_server_status(socket) do
    assign(socket, :server_status, fetch_server_status())
  end

  defp maybe_schedule_status_refresh(socket) do
    if connected?(socket) do
      attach_hook(socket, :server_status_refresh, :handle_info, &handle_status_refresh/2)
      |> tap(fn _ -> Process.send_after(self(), :refresh_server_status, @status_refresh_interval) end)
    else
      socket
    end
  end

  defp handle_status_refresh(:refresh_server_status, socket) do
    Process.send_after(self(), :refresh_server_status, @status_refresh_interval)
    {:halt, assign(socket, :server_status, fetch_server_status())}
  end

  defp handle_status_refresh(_msg, socket), do: {:cont, socket}

  # nil when the world server does not answer: the navbar then shows no status at all
  defp fetch_server_status, do: BezgelorPortalWeb.ServerStatus.navbar()
end
