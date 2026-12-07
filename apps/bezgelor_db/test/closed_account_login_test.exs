defmodule BezgelorDb.ClosedAccountLoginTest do
  @moduledoc """
  The values the realm and world servers log a player in with are refused for a closed account.
  """
  use BezgelorDb.DataCase, async: false

  @moduletag :database
  @moduletag :no_client_data

  alias BezgelorDb.{Accounts, Repo}
  alias BezgelorDb.Schema.Account

  setup do
    {:ok, account} =
      Accounts.create_account("closed-db#{System.unique_integer([:positive])}@test.local", "hunter22")

    %{account: account}
  end

  # Closed first, then the values written, so the refusal does not rest on closing clearing them.
  defp closed_with_values(account) do
    {:ok, closed} = Accounts.soft_delete_account(account)
    {:ok, closed} = Accounts.update_game_token(closed, "AABB")
    {:ok, closed} = Accounts.update_session_key(closed, "CCDD")
    closed
  end

  test "a game token is not redeemed", %{account: account} do
    closed_with_values(account)
    assert {:error, _} = Accounts.consume_game_token(account.email, "AABB")
  end

  test "a session key is not accepted", %{account: account} do
    closed_with_values(account)
    assert {:error, :session_not_found} = Accounts.validate_session_key(account.email, "CCDD")

    assert {:error, :session_not_found} =
             Accounts.validate_session_key_with_account(account.email, "CCDD", account.id)
  end

  test "closing clears the login values already issued", %{account: account} do
    {:ok, account} = Accounts.update_game_token(account, "AABB")
    {:ok, account} = Accounts.update_session_key(account, "CCDD")

    {:ok, _} = Accounts.soft_delete_account(account)

    assert %{game_token: nil, session_key: nil} = Repo.get!(Account, account.id)
  end
end
