defmodule BezgelorWorld.Tradeskills.ReagentVendorsTest do
  @moduledoc """
  The basic crafting reagents (wiring, framework, composite, thread and the two catalysts) are on
  sale at the U-Craft vendbots at the client's price, on top of the stock `vendor_stock.json` gives
  them (`designed_vendor_stock.json`). Without a vendor, a gear crafter had only the one-time
  starter quest's materials.
  """
  use ExUnit.Case, async: true

  alias BezgelorWorld.Vendor

  # item id => credits (the client's Item2 vendor price, copper)
  @reagents Map.merge(
              Map.new([81_866, 81_867, 81_868, 81_869, 84_010], &{&1, 100}),
              Map.new([81_870, 81_871, 81_872, 81_873, 84_011], &{&1, 500})
            )

  # U-Craft Lite, Express, U-Craft, Plus and Ultimate (two creatures)
  @vendbots [35_997, 36_130, 36_131, 36_132, 36_133, 67_549]

  test "every U-Craft vendbot offers the ten reagents once, after its own stock" do
    for creature <- @vendbots do
      assert {:ok, shop} = Vendor.stock(creature)
      offered = Enum.map(shop.items, & &1.item_id)

      for item <- Map.keys(@reagents) do
        assert Enum.count(offered, &(&1 == item)) == 1, "vendbot #{creature}: item #{item}"
      end

      assert Enum.map(shop.items, & &1.index) == Enum.to_list(1..length(shop.items))
      assert length(shop.items) > map_size(@reagents)
    end
  end

  test "each costs the client's vendor price in credits" do
    for {item, copper} <- @reagents do
      assert Enum.filter(Vendor.buy_price(item), fn {currency, _} -> currency != 0 end) == [{1, copper}]
    end
  end

  test "no other vendor was given them" do
    assert {:ok, shop} = Vendor.stock(312)
    refute Enum.any?(shop.items, &Map.has_key?(@reagents, &1.item_id))
  end
end
