defmodule BezgelorPortalWeb.AuthController do
  @moduledoc """
  Controller for authentication actions that require session manipulation.

  LiveView cannot directly modify Plug sessions, so we use this controller
  for login callbacks and logout.
  """
  use BezgelorPortalWeb, :controller

  alias BezgelorPortal.Auth

  @doc """
  Finish a sign-in started in a LiveView (the sign-in page or the two-factor page).

  The LiveView signs a token valid for 60 seconds and submits it in a POST form
  (`phx-trigger-action`, CSRF-protected by the `:browser` pipeline), so the token never
  travels in a URL: a URL lands in the server log (Phoenix's navigate warning), the browser
  history and proxy logs. Production report 21 stored such a URL, with an e-mail address.

    * `login_token` (password sign-in, salt "login_token") holds `{account_id, email}`: the
      account must still exist and still have that address.
    * `totp_token` (after the two-factor code, salt "totp_verified_login") holds the account id.

  A closed account is refused. Anything else, an expired or forged token included, goes back to the sign-in page.
  """
  def callback(conn, %{"login_token" => token}) when is_binary(token) do
    case Phoenix.Token.verify(BezgelorPortalWeb.Endpoint, "login_token", token, max_age: 60) do
      {:ok, {account_id, email}} ->
        # Double-check the account exists and still has the address it signed in with
        case Auth.open_account(account_id) do
          %{email: ^email} = account -> sign_in(conn, account)
          _ -> refuse(conn, "Invalid login attempt.")
        end

      _ ->
        refuse(conn, "Login session expired. Please try again.")
    end
  end

  def callback(conn, %{"totp_token" => token}) when is_binary(token) do
    case Phoenix.Token.verify(BezgelorPortalWeb.Endpoint, "totp_verified_login", token,
           max_age: 60
         ) do
      {:ok, account_id} when is_integer(account_id) ->
        case Auth.open_account(account_id) do
          nil -> refuse(conn, "Account not found.")
          account -> sign_in(conn, account)
        end

      _ ->
        refuse(conn, "Login session expired. Please try again.")
    end
  end

  def callback(conn, _params), do: refuse(conn, "Invalid login attempt.")

  defp sign_in(conn, account) do
    conn
    |> Auth.login(account)
    |> put_flash(:info, "Welcome back!")
    |> redirect(to: ~p"/dashboard")
  end

  defp refuse(conn, message) do
    conn
    |> put_flash(:error, message)
    |> redirect(to: ~p"/login")
  end

  @doc """
  Log out the current user.
  """
  def logout(conn, _params) do
    conn
    |> Auth.logout()
    |> put_flash(:info, "You have been logged out.")
    |> redirect(to: ~p"/")
  end
end
