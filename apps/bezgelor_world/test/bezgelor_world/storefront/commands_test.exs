defmodule BezgelorWorld.Storefront.CommandsTest do
  @moduledoc """
  The GM commands of the store economy: the audited `!currency account` grants, `!store`,
  `!rewardtrack` and `!dailylogin`; and the entitlement XP bonus in `PlayerQuests.grant_xp/3`.
  """
  use BezgelorDb.DataCase

  alias BezgelorDb.{AccountCurrencies, Authorization, DailyLogins, Storefront}
  alias BezgelorProtocol.Packets.World
  alias BezgelorWorld.Storefront.{Catalog, Commands, Mode}
  alias BezgelorWorld.Zone.PlayerQuests

  setup do
    {account, character} = account_with_character()
    ctx = %{account_id: account.id, character_id: character.id, character: character}
    on_exit(fn -> Mode.put(:paid) end)
    Mode.put(:paid)
    {:ok, account: account, character: character, ctx: ctx}
  end

  defp run(ctx, category, args), do: Commands.run(category, args, ctx)

  describe "!currency account" do
    test "add, remove and set change the balance, tell the client and are audited", %{ctx: ctx, account: account} do
      assert {text, [%World.ServerAccountCurrencyGrant{type: 11, new_amount: 100}], []} =
               run(ctx, "currency", ["account", "add", "protobucks", "100"])

      assert text =~ "100"
      assert {_, [%World.ServerAccountCurrencyGrant{new_amount: 70}], []} = run(ctx, "currency", ["account", "remove", "protobucks", "30"])
      assert {_, [%World.ServerAccountCurrencyGrant{new_amount: 5}], []} = run(ctx, "currency", ["account", "set", "11", "5"])
      assert AccountCurrencies.balance(account.id, 11) == 5

      assert {text, [], []} = run(ctx, "currency", ["account", "remove", "protobucks", "50"])
      assert text =~ "insufficient_funds"

      actions = Authorization.list_audit_log(admin_id: account.id)
      assert actions |> Enum.map(& &1.action) |> Enum.sort() == ["gm.currency_add", "gm.currency_remove", "gm.currency_set"]
      add = Enum.find(actions, &(&1.action == "gm.currency_add"))
      assert add.target_id == account.id
      assert %{"amount" => 100, "currency_id" => 11, "storefront_mode" => "paid"} = add.details

      assert [%{actor: "gm character" <> _} | _] = AccountCurrencies.transactions(account.id)
    end

    test "a character name targets another account", %{ctx: ctx} do
      other = create_account("target")
      friend = create_character!(other.id, %{name: "Target#{System.unique_integer([:positive])}"})

      assert {text, [], []} = run(ctx, "currency", ["account", "add", "omnibits", "40", friend.name])
      assert text =~ friend.name
      assert AccountCurrencies.balance(other.id, 6) == 40
      assert AccountCurrencies.balance(ctx.account_id, 6) == 0

      assert {"No character with that name.", [], []} = run(ctx, "currency", ["account", "add", "omnibits", "1", "Nobody Here"])
    end

    test "bad input gets the usage", %{ctx: ctx} do
      assert {"Usage:" <> _, [], []} = run(ctx, "currency", ["account", "add", "nonsense", "1"])
      assert {"Usage:" <> _, [], []} = run(ctx, "currency", ["account", "add", "protobucks", "x"])
    end
  end

  describe "!store" do
    test "mode shows and switches, and the switch is audited", %{ctx: ctx, account: account} do
      assert {"Storefront mode: paid" <> _, [], []} = run(ctx, "store", ["mode"])
      assert {_, [], []} = run(ctx, "store", ["mode", "free"])
      assert Mode.current() == :free
      assert {"Storefront mode: free" <> _, [], []} = run(ctx, "store", ["mode"])
      assert Enum.any?(Authorization.list_audit_log(admin_id: account.id), &(&1.action == "gm.store_mode"))
    end

    test "list, info, off/on, price and reset", %{ctx: ctx} do
      offer = Enum.find(Catalog.offers(), &(&1.kind == :mount and &1.premium_price == 18))

      assert {"Offers: " <> body, [], []} = run(ctx, "store", ["list", String.slice(offer.name, 0, 6)])
      assert body =~ "#{offer.id}"
      assert {info, [], []} = run(ctx, "store", ["info", "#{offer.id}"])
      assert info =~ "premium 18"

      run(ctx, "store", ["off", "#{offer.id}"])
      refute BezgelorWorld.Storefront.offer(offer.id).active
      run(ctx, "store", ["on", "#{offer.id}"])
      assert BezgelorWorld.Storefront.offer(offer.id).active

      run(ctx, "store", ["price", "#{offer.id}", "9", "900"])
      assert %{premium_price: 9, alternative_price: 900} = Storefront.setting(offer.id)
      run(ctx, "store", ["reset", "#{offer.id}"])
      assert Storefront.setting(offer.id) == nil
    end

    test "buy goes through the same purchase rules", %{ctx: ctx} do
      offer = Enum.find(Catalog.offers(), &(&1.kind == :dye))
      {_, packets, []} = run(ctx, "store", ["buy", "#{offer.id}"])
      assert %{success: false} = Enum.find(packets, &match?(%World.ServerStorePurchaseOfferResult{}, &1))

      run(ctx, "currency", ["account", "add", "protobucks", "100"])
      {_, packets, []} = run(ctx, "store", ["buy", "#{offer.id}"])
      assert %{success: true} = Enum.find(packets, &match?(%World.ServerStorePurchaseOfferResult{}, &1))
    end
  end

  describe "!rewardtrack and !dailylogin" do
    test "track points, listing and reset", %{ctx: ctx} do
      assert {text, [%World.ServerRewardTrackUpdate{track_id: 17, points: 300}], []} = run(ctx, "rewardtrack", ["points", "17", "300"])
      assert text =~ "300"
      assert {"Cosmic Reward Points: 0. Tracks: " <> list, [], []} = run(ctx, "rewardtrack", ["list"])
      assert list =~ "17 "
      assert {text, [], []} = run(ctx, "rewardtrack", ["points", "9", "100"])
      assert text =~ "loyalty"
      assert {_, [], []} = run(ctx, "rewardtrack", ["reset", "17"])
    end

    test "login days can be set, claimed and reset", %{ctx: ctx, account: account} do
      assert {"Daily login: no login days counted yet.", [], []} = run(ctx, "dailylogin", [])
      assert {_, [%World.ServerDailyLoginUpdate{login_days_total: 3, claimed_days: 0}], []} = run(ctx, "dailylogin", ["set", "3"])
      # into the bags of the character that typed it
      assert {_, packets, [:items_changed]} = run(ctx, "dailylogin", ["claim"])
      assert Enum.count(packets, &match?(%World.ServerItemAdd{}, &1)) == 3
      assert DailyLogins.get(account.id).claimed_through == 3
      assert {_, [%World.ServerDailyLoginUpdate{login_days_total: 0}], []} = run(ctx, "dailylogin", ["reset"])
    end
  end

  describe "the XP bonus" do
    test "grant_xp multiplies by the entitlement bonus, except for GM grants" do
      info = %{character: %{level: 1, total_xp: 0, rest_bonus_xp: 0}, xp_bonus: 0.05}

      {plain, _} = PlayerQuests.grant_xp(%{info | xp_bonus: 0.0}, 100, 2)
      {boosted, _} = PlayerQuests.grant_xp(info, 100, 2)
      {gm, _} = PlayerQuests.grant_xp(info, 100, 1)

      assert plain.character.total_xp == 100
      assert boosted.character.total_xp == 105
      assert gm.character.total_xp == 100
    end
  end
end
