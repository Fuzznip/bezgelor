defmodule BezgelorWorld.E2E.CharacterRenameSessionTest do
  @moduledoc """
  The character screen's Rename Character over the wire, through the real world listener
  (`BezgelorWorld.TestClient`; every packet is checked by the real client's parser when it is
  available).

  The client sends ClientCharacterRename and waits for ServerCharacterRenameResult. With no
  answer the character screen stays unresponsive: what a bought Character Rename Token led to.
  """
  # Changes the realm id in application env: not async.
  use BezgelorDb.DataCase, async: false

  alias BezgelorDb.{AccountCurrencies, Accounts, Characters}
  alias BezgelorProtocol.{PacketReader, PacketWriter, TcpListener}
  alias BezgelorWorld.TestClient

  @moduletag timeout: 120_000

  # AccountCurrencyType 3: one is granted by the Character Rename Token (AccountItem 31).
  @rename_token 3
  # CharacterModifyResult.
  @rename_ok 0x12
  @no_currency 0x13

  setup_all do
    {:ok, _} =
      TcpListener.start_link(
        port: 0,
        handler: BezgelorProtocol.Connection,
        handler_opts: [connection_type: :world],
        name: :e2e_character_rename_listener
      )

    on_exit(fn -> TcpListener.stop(:e2e_character_rename_listener) end)
    {:ok, port: TcpListener.get_port(:e2e_character_rename_listener)}
  end

  setup do
    realm = ensure_realm()
    previous = Application.get_env(:bezgelor_realm, :realm_id)
    Application.put_env(:bezgelor_realm, :realm_id, realm.id)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:bezgelor_realm, :realm_id, previous),
        else: Application.delete_env(:bezgelor_realm, :realm_id)
    end)

    email = "rename#{System.unique_integer([:positive])}@test.com"
    {:ok, account} = Accounts.create_account(email, "password123")
    session_key = :crypto.strong_rand_bytes(16)
    {:ok, account} = Accounts.update_session_key(account, Base.encode16(session_key))
    character = create_character!(account.id, %{realm_id: realm.id, name: name("Before")})

    {:ok, account: account, email: email, session_key: session_key, character: character}
  end

  defp name(prefix), do: "#{prefix} #{rem(System.unique_integer([:positive]), 100_000_000)}"

  defp log_in(ctx) do
    client =
      ctx.port
      |> TestClient.connect()
      |> TestClient.hello_realm(ctx.account.id, ctx.session_key, ctx.email)
      |> TestClient.send_packet(:client_character_list, <<>>)

    {client, _} = TestClient.expect(client, :server_character_list)
    client
  end

  # What the client's pack function writes: the character id (64 bits) and the name.
  defp rename(client, character_id, name) do
    payload =
      PacketWriter.new()
      |> PacketWriter.write_bits(character_id, 64)
      |> PacketWriter.write_wide_string(name)
      |> PacketWriter.flush_bits()
      |> PacketWriter.to_binary()

    client = TestClient.send_packet(client, :client_character_rename, payload)
    {client, data} = TestClient.expect(client, :server_character_rename_result, 5_000)

    reader = PacketReader.new(data)
    {:ok, code, reader} = PacketReader.read_bits(reader, 6)
    {:ok, id, reader} = PacketReader.read_bits(reader, 64)
    {:ok, name, _reader} = PacketReader.read_wide_string(reader)
    {client, %{code: code, character_id: id, name: name}}
  end

  test "a bought token renames the character from the character screen, and a second try is refused",
       ctx do
    {:ok, 1} = AccountCurrencies.add(ctx.account.id, @rename_token, 1, "test")
    client = log_in(ctx)
    new = name("After")

    {client, result} = rename(client, ctx.character.id, new)

    assert result == %{code: @rename_ok, character_id: ctx.character.id, name: new}
    assert Characters.get_character(ctx.character.id).name == new
    assert AccountCurrencies.balance(ctx.account.id, @rename_token) == 0

    # The token is gone: the screen is still answered.
    {client, result} = rename(client, ctx.character.id, name("Again"))
    assert %{code: @no_currency, name: ^new} = result
    assert Characters.get_character(ctx.character.id).name == new

    # The character list the screen asks for next has the new name's row.
    client = TestClient.send_packet(client, :client_character_list, <<>>)
    {client, _list} = TestClient.expect(client, :server_character_list)
    TestClient.close(client)
  end

  test "a character already selected for entry keeps its name and token while loading", ctx do
    {:ok, 1} = AccountCurrencies.add(ctx.account.id, @rename_token, 1, "test")
    client = log_in(ctx)

    select =
      PacketWriter.new()
      |> PacketWriter.write_uint64(ctx.character.id)
      |> PacketWriter.to_binary()

    client = TestClient.send_packet(client, :client_character_select, select)
    {client, _} = TestClient.expect(client, :server_player_create)
    assert [{_, _}] = Registry.lookup(BezgelorProtocol.AbilityEntryGuard, ctx.character.id)
    refute BezgelorWorld.Services.online?(ctx.character.id)
    {client, result} = rename(client, ctx.character.id, name("Loading"))
    TestClient.close(client)
    assert result.code == 0x2B
    assert Characters.get_character(ctx.character.id).name == ctx.character.name
    assert AccountCurrencies.balance(ctx.account.id, @rename_token) == 1
  end
end
