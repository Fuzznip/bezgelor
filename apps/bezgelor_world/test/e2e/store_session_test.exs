defmodule BezgelorWorld.E2E.StoreSessionTest do
  @moduledoc """
  The storefront, the reward tracks and the daily login over the wire with the headless
  client; every packet the server sends is checked by the real client's parser.

  In `:paid` mode a player with nothing to spend is refused; after a game master grant
  (`!currency account add protobucks 100`) the purchase goes through, the account item
  arrives, a character takes it, Cosmic Reward Points are earned, the purchase history lists
  it; the daily login and a reward track claim work from the client's own messages.
  """
  use BezgelorDb.DataCase

  alias BezgelorDb.{AccountCurrencies, AccountItems, Accounts, Characters, DailyLogins, Realms, Storefront}
  alias BezgelorProtocol.{PacketWriter, TcpListener}
  alias BezgelorWorld.Storefront.{Catalog, Mode}
  alias BezgelorWorld.TestClient

  @moduletag timeout: 300_000

  @position {4150.8, -724.1, -5382.8}
  @protobucks 11

  setup_all do
    {:ok, _} =
      TcpListener.start_link(
        port: 0,
        handler: BezgelorProtocol.Connection,
        handler_opts: [connection_type: :world],
        name: :e2e_store_listener
      )

    on_exit(fn -> TcpListener.stop(:e2e_store_listener) end)
    {:ok, port: TcpListener.get_port(:e2e_store_listener)}
  end

  setup do
    Application.put_env(:bezgelor_world, :gm_commands_for_all, true)
    Mode.put(:paid)

    on_exit(fn ->
      Application.delete_env(:bezgelor_world, :gm_commands_for_all)
      Mode.put(:paid)
    end)

    email = "e2estore#{System.unique_integer([:positive])}@test.com"
    {:ok, account} = Accounts.create_account(email, "password123")
    session_key = :crypto.strong_rand_bytes(16)
    {:ok, account} = Accounts.update_session_key(account, Base.encode16(session_key))

    realm =
      List.first(Realms.list_realms()) ||
        elem(Realms.create_realm(%{name: "E2E", address: "127.0.0.1", port: 24000, type: :pve}), 1)

    {x, y, z} = @position

    {:ok, character} =
      Characters.create_character(account.id, %{
        realm_id: realm.id,
        name: "Robot#{System.unique_integer([:positive])}",
        sex: 0,
        race: 1,
        class: 1,
        level: 10,
        faction_id: 167,
        world_id: 426,
        world_zone_id: 647,
        location_x: x,
        location_y: y,
        location_z: z
      })

    {:ok, account: account, email: email, session_key: session_key, character: character}
  end

  defp log_in(ctx) do
    ctx.port
    |> TestClient.connect()
    |> TestClient.hello_realm(ctx.account.id, ctx.session_key, ctx.email)
    |> TestClient.send_packet(:client_character_list, <<>>)
    |> TestClient.expect(:server_character_list)
    |> elem(0)
  end

  defp enter_world(client, character) do
    select = PacketWriter.new() |> PacketWriter.write_uint64(character.id) |> PacketWriter.to_binary()
    client = TestClient.send_packet(client, :client_character_select, select)
    {client, _} = TestClient.expect(client, :server_player_create, 30_000)
    client = TestClient.send_packet(client, :client_entered_world, <<647::little-16>>)
    {client, _} = TestClient.expect(client, :server_player_entered_world, 90_000)
    client
  end

  defp chat(client, text) do
    payload =
      PacketWriter.new()
      |> PacketWriter.write_bits(1, 14)
      |> PacketWriter.write_uint64(0)
      |> PacketWriter.write_wide_string(text)
      |> PacketWriter.write_bits(0, 5)
      |> PacketWriter.write_uint16(0)
      |> PacketWriter.to_binary()

    TestClient.send_packet(client, :client_chat, payload)
  end

  defp bits(w, value, count), do: PacketWriter.write_bits(w, value, count)

  defp fields(payload, widths) do
    reader = BezgelorProtocol.PacketReader.new(payload)

    {values, _} =
      Enum.map_reduce(widths, reader, fn width, r ->
        {:ok, v, r} = BezgelorProtocol.PacketReader.read_bits(r, width)
        {v, r}
      end)

    values
  end

  # ClientStorefrontPurchaseAccount: the purchase body, a u32, an Identity and the gift name.
  defp purchase_account(offer, currency, price, opts \\ []) do
    PacketWriter.new()
    |> bits(offer.id, 32)
    |> bits(currency, 5)
    |> PacketWriter.write_float32(price / 1)
    |> bits(offer.category_id, 14)
    |> bits(Keyword.get(opts, :quantity, 1), 32)
    |> bits(1, 14)
    |> bits(0, 64)
    |> bits(0, 32)
    |> bits(0, 32)
    |> bits(1, 14)
    |> bits(0, 64)
    |> PacketWriter.write_wide_string(Keyword.get(opts, :gift, ""))
    |> PacketWriter.to_binary()
  end

  defp cheap_dye do
    Catalog.offers() |> Enum.filter(&(&1.kind == :dye)) |> Enum.min_by(&{&1.premium_price, &1.id})
  end

  test "the catalog is sent at the character list, the offers in packets the client accepts", ctx do
    # The client drops a message over 131,070 bytes (the default limit of a message without an entry
    # in its size table; ServerStoreOffers has none) and the catalog is 560 KB, so it comes in
    # packets of at most 20 groups. The oracle checks every one of them.
    client = log_in(ctx)
    client = TestClient.send_packet(client, :client_storefront_request_catalog, <<0::16>>)
    {client, categories} = TestClient.expect(client, :server_store_categories)
    {client, _} = TestClient.expect(client, :server_store_finalise)
    {client, inbox} = TestClient.collect(client, 0)
    offers = for {:server_store_offers, payload} <- inbox, do: payload

    assert byte_size(categories) > 100
    assert length(offers) > 50
    assert Enum.all?(offers, &(byte_size(&1) <= 60_000))
    assert offers |> Enum.map(&byte_size/1) |> Enum.sum() > 50_000
    TestClient.close(client)
  end

  test "world entry sends the reward tracks and the daily login update", ctx do
    client = ctx |> log_in() |> enter_world(ctx.character)
    {client, packets} = TestClient.collect(client, 500)
    ops = Enum.map(packets, &elem(&1, 0))

    assert :server_reward_tracks_reload in ops
    assert :server_daily_login_update in ops

    {_, update} = List.keyfind(packets, :server_daily_login_update, 0)
    # total days 1, streak 1, 0 days claimed (first u32s): the client counts day 1 as waiting
    assert fields(update, [32, 32, 32]) == [1, 1, 0]
    assert DailyLogins.get(ctx.account.id).total_days == 1
    TestClient.close(client)
  end

  test "paid mode: refused without a grant, bought after one, taken, in the history", ctx do
    offer = cheap_dye()
    price = offer.premium_price

    client = ctx |> log_in() |> TestClient.skip_oracle([:server_store_offers]) |> enter_world(ctx.character)
    {client, _} = TestClient.collect(client, 500)
    client = TestClient.clear(client)

    # No coins: refused, nothing changes.
    client = TestClient.send_packet(client, :client_storefront_purchase_account, purchase_account(offer, @protobucks, price))
    {client, refused} = TestClient.expect(client, :server_store_purchase_offer_result)
    assert fields(refused, [1, 5]) == [0, 3]
    assert AccountItems.list(ctx.account.id) == []

    # A game master grants the premium currency (audited); the client gets the new balance.
    client = chat(client, "!currency account add protobucks 100")
    {client, grant} = TestClient.expect(client, :server_account_currency_grant)
    assert fields(grant, [5, 64]) == [@protobucks, 100]
    assert [%{action: "gm.currency_add", details: %{"amount" => 100}}] = gm_audit(ctx.account.id)

    client = TestClient.clear(client)
    client = TestClient.send_packet(client, :client_storefront_purchase_account, purchase_account(offer, @protobucks, price))
    {client, bought} = TestClient.expect(client, :server_store_purchase_offer_result)
    assert fields(bought, [1, 5]) == [1, 0]
    {client, _} = TestClient.expect(client, :server_account_item_add)
    {client, new_balance} = TestClient.expect(client, :server_account_currency_grant)
    assert fields(new_balance, [5, 64]) == [@protobucks, 100 - price]

    assert AccountCurrencies.balance(ctx.account.id, @protobucks) == 100 - price
    assert [%{account_item_id: item_id, id: row_id}] = AccountItems.list(ctx.account.id)
    assert item_id == offer.account_item_id
    assert [%{price: ^price, mode: "paid", offer_id: offer_id}] = Storefront.purchases(ctx.account.id)
    assert offer_id == offer.id

    # The character takes it into its bags.
    client = TestClient.send_packet(client, :client_account_item_take, <<row_id::little-64>>)
    {client, _} = TestClient.expect(client, :server_account_item_remove)
    {client, result} = TestClient.expect(client, :server_account_operation_result)
    assert fields(result, [32, 32]) == [3, 0]
    assert AccountItems.list(ctx.account.id) == []

    # The purchase history window.
    client = TestClient.send_packet(client, :client_storefront_request_history, <<>>)
    {client, history} = TestClient.expect(client, :server_store_purchase_history)
    assert fields(history, [32]) == [1]
    TestClient.close(client)
  end

  test "free mode: prices are 0 and the purchase is granted", ctx do
    Mode.put(:free)
    offer = cheap_dye()

    client = ctx |> log_in() |> enter_world(ctx.character)
    {client, _} = TestClient.collect(client, 500)
    client = TestClient.clear(client)

    client = TestClient.send_packet(client, :client_storefront_purchase_account, purchase_account(offer, @protobucks, 0))
    {client, bought} = TestClient.expect(client, :server_store_purchase_offer_result)
    assert fields(bought, [1, 5]) == [1, 0]
    {client, grant} = TestClient.expect(client, :server_account_currency_grant)
    assert fields(grant, [5, 64]) == [@protobucks, 0]
    assert [%{price: 0, mode: "free"}] = Storefront.purchases(ctx.account.id)
    assert length(AccountItems.list(ctx.account.id)) == 1
    TestClient.close(client)
  end

  test "the daily login reward is claimed from the client's message", ctx do
    client = ctx |> log_in() |> enter_world(ctx.character)
    {client, _} = TestClient.collect(client, 500)
    client = TestClient.clear(client)

    client = TestClient.send_packet(client, :client_daily_login_rewards_request, <<>>)
    # day 1's reward (AccountItem 180, Item2 83615) goes into the claiming character's bags
    {client, _} = TestClient.expect(client, :server_item_add)
    {client, update} = TestClient.expect(client, :server_daily_login_update)
    # login days 1, streak 1, 1 day claimed: nothing left for the client to count as waiting
    assert fields(update, [32, 32, 32]) == [1, 1, 1]
    {client, result} = TestClient.expect(client, :server_account_operation_result)
    assert fields(result, [32, 32]) == [16, 0]

    assert AccountItems.list(ctx.account.id) == []
    assert Enum.any?(BezgelorDb.Inventory.get_items(ctx.character.id, :bag), &(&1.item_id == 83_615))
    TestClient.close(client)
  end

  test "a reward track claim: Cosmic Reward Points from a grant unlock the first reward", ctx do
    client = ctx |> log_in() |> enter_world(ctx.character)
    {client, _} = TestClient.collect(client, 500)
    client = TestClient.clear(client)

    client = chat(client, "!account currency add loyalty 800")
    {client, _} = TestClient.expect(client, :server_account_currency_grant)

    claim = PacketWriter.new() |> bits(276, 14) |> bits(0, 32) |> PacketWriter.to_binary()
    client = TestClient.send_packet(client, :client_reward_track_claim_reward_point, claim)
    {client, update} = TestClient.expect(client, :server_reward_track_update)
    # track 9, 800 points, reward point 0 claimed
    assert fields(update, [14, 32, 32]) == [9, 800, 1]
    {client, _} = TestClient.expect(client, :server_account_item_add)
    assert Enum.any?(AccountItems.list(ctx.account.id), &(&1.account_item_id == 103))

    # choose a challenge track, ask for rotations
    client = TestClient.send_packet(client, :client_reward_track_choose_track, <<17::little-16>>)
    {client, chosen} = TestClient.expect(client, :server_reward_track_update)
    assert fields(chosen, [14]) == [17]
    client = TestClient.send_packet(client, :client_reward_rotations_request_update, <<0::32>>)
    {client, _} = TestClient.expect(client, :server_reward_rotations)
    {client, _} = TestClient.expect(client, :server_reward_rotation_locked_list)
    TestClient.close(client)
  end

  test "2-Step Verification reward (#119): entitlement 9, title 294 and the buff at world entry", ctx do
    {:ok, _} = BezgelorDb.TwoFactor.enable(ctx.account, :crypto.strong_rand_bytes(20), ["hash"])

    client = ctx |> log_in() |> enter_world(ctx.character)
    {client, packets} = TestClient.collect(client, 800)
    ops = Enum.map(packets, &elem(&1, 0))
    assert :server_titles in ops

    assert BezgelorDb.Entitlements.list_character(ctx.character.id)[9] == 1
    assert %{revoked: false} = Enum.find(BezgelorDb.Titles.list(ctx.character.id), &(&1.title_id == 294))

    # the zone put the entitlement's buff (spell 70391) on the player
    guid = BezgelorCore.EntityId.player(ctx.character.id)
    state = BezgelorWorld.Zone.Instance.spell_state({426, 1}, guid)
    assert Enum.any?(state.auras, &(&1.spell4_id == 70_391))
    TestClient.close(client)
  end

  test "an account without 2-Step Verification gets no reward", ctx do
    client = ctx |> log_in() |> enter_world(ctx.character)
    {client, _} = TestClient.collect(client, 300)

    assert BezgelorDb.Entitlements.list_character(ctx.character.id)[9] in [nil, 0]
    assert Enum.all?(BezgelorDb.Titles.list(ctx.character.id), &(&1.title_id != 294))
    TestClient.close(client)
  end

  defp gm_audit(account_id) do
    import Ecto.Query
    BezgelorDb.Repo.all(from a in BezgelorDb.Schema.AdminAuditLog, where: a.admin_account_id == ^account_id, order_by: a.id)
  end

end
