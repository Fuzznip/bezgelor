defmodule BezgelorPortalWeb.ClosedAccountTest do
  @moduledoc """
  A closed account (Account Settings, Close Account, or a staff member) cannot sign in on the website,
  and a browser session it already has stops working at the next page. The settings page and the privacy
  policy both say so.
  """

  use BezgelorPortalWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias BezgelorDb.Accounts
  alias BezgelorPortal.Auth

  @password "A1bbbbbbbbbbbb"

  setup do
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(BezgelorDb.Repo, shared: true)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(owner) end)

    {:ok, account} =
      Accounts.create_account("closed-#{System.unique_integer([:positive])}@example.invalid", @password)

    %{account: account}
  end

  defp close(account) do
    {:ok, closed} = Accounts.soft_delete_account(account)
    closed
  end

  defp with_session(account_id) do
    Plug.Test.init_test_session(build_conn(), %{"current_account_id" => account_id})
  end

  test "the password no longer signs a closed account in", %{account: account} do
    assert {:ok, _} = Auth.authenticate(account.email, @password)
    close(account)
    assert {:error, :account_closed} = Auth.authenticate(account.email, @password)
  end

  test "a wrong password does not tell that the account is closed", %{account: account} do
    close(account)
    assert {:error, :invalid_credentials} = Auth.authenticate(account.email, "wrong-password")
  end

  test "the sign-in page says the account is closed", %{account: account} do
    close(account)
    {:ok, view, _html} = live(build_conn(), ~p"/login")

    html = render_submit(view, "login", %{"login" => %{"email" => account.email, "password" => @password}})

    assert html =~ "This account is closed."
  end

  test "a session made before the account was closed no longer opens signed-in pages", %{account: account} do
    close(account)

    assert {:error, {:redirect, %{to: "/login"}}} = live(with_session(account.id), ~p"/dashboard")
    assert {:error, {:redirect, %{to: "/login"}}} = live(with_session(account.id), ~p"/settings")
  end

  test "that session does not download the account's activity", %{account: account} do
    close(account)
    conn = get(with_session(account.id), "/activity/export/json")
    assert redirected_to(conn) == "/login"
  end

  test "the sign-in page opens for it instead of looping to the dashboard", %{account: account} do
    close(account)
    {:ok, _view, html} = live(with_session(account.id), ~p"/login")
    assert html =~ "Sign In"
  end

  test "a sign-in started before the account was closed does not finish", %{account: account} do
    token = Phoenix.Token.sign(BezgelorPortalWeb.Endpoint, "login_token", {account.id, account.email})
    second = Phoenix.Token.sign(BezgelorPortalWeb.Endpoint, "totp_verified_login", account.id)
    close(account)

    for params <- [%{"login_token" => token}, %{"totp_token" => second}] do
      conn =
        build_conn()
        |> Plug.Test.init_test_session(%{})
        |> post(~p"/auth/callback", params)

      assert redirected_to(conn) == "/login"
      refute get_session(conn, :current_account_id)
    end
  end

  test "an account staff restored signs in again", %{account: account} do
    {:ok, _} = account |> close() |> Accounts.restore_account()
    assert {:ok, _} = Auth.authenticate(account.email, @password)
  end
end
