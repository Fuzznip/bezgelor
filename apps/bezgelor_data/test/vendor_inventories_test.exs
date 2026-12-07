defmodule BezgelorData.VendorInventoriesTest do
  use ExUnit.Case, async: true

  # vendor_stock.json (tools/vendor_inventory_generator.py): a vendor with an archived
  # retail page has exactly that list (provenance reference); a vendor without one keeps a filtered
  # list chosen by vendor type (provenance guess) that the server offers. The one captured vendor
  # is `derived`. The tests that compare with the harvested page facts need
  # `priv/data/ground_truth` and are skipped without it.

  alias BezgelorData.Store

  @data Path.join(:code.priv_dir(:bezgelor_data), "data") |> to_string()

  defp load(path), do: @data |> Path.join(path) |> File.read!() |> Jason.decode!()

  defp facts, do: load("ground_truth/jabbithole_vendors.json")["creatures"]

  # A list from an archived page (a list from Jabbithole's database is reference too, but has no page).
  defp page?(inv),
    do:
      inv["provenance"] == "reference" and
        not String.starts_with?(inv["basis"], "Jabbithole's database")

  # A client table: BEZGELOR_DATA_DIR first, then priv/data (BezgelorData.DataDir).
  defp load_extracted(name),
    do: name |> BezgelorData.DataDir.resolve() |> File.read!() |> Jason.decode!()

  setup_all do
    inventories = load("vendor_stock.json")["vendor_stock"]
    items = load_extracted("items.json")["items"]
    texts = load_extracted("texts.json")["texts"]
    {:ok, inventories: inventories, items: items, texts: texts}
  end

  @tag :ground_truth
  test "a vendor with an archived page sells exactly the page's list, in its order",
       %{inventories: inventories} do
    facts = facts()
    reference = Enum.filter(inventories, &page?/1)
    assert length(reference) >= 60

    for inv <- reference do
      fact = Map.fetch!(facts, to_string(inv["creature_id"]))
      retail = fact["stock"]["value"] |> Enum.map(&hd/1) |> Enum.uniq()
      ours = Enum.map(inv["items"], & &1["item_id"])

      assert ours == retail,
             "#{inv["name"]} (#{inv["creature_id"]}) differs from its archived page"

      assert inv["basis"] =~ fact["stock"]["source"], "#{inv["name"]}: basis cites the page"

      for item_id <- ours, do: assert({:ok, _} = Store.get(:items, item_id))
    end
  end

  @tag :ground_truth
  test "a vendor with a page has no guess record, and a vendor without one has no page",
       %{inventories: inventories} do
    facts = facts()

    for inv <- inventories, inv["provenance"] != "derived" do
      key = to_string(inv["creature_id"])
      has_page = Map.has_key?(facts, key) and facts[key]["stock"]["value"] != []
      assert has_page == page?(inv), "vendor #{inv["vendor_id"]}"
    end
  end

  test "a guessed list holds no retail-only or unbuyable item, and its basis says what was filtered",
       %{inventories: inventories, items: items, texts: texts} do
    by_id = Map.new(items, &{&1["id"], &1})
    guessed = Enum.filter(inventories, &(&1["provenance"] == "guess"))
    assert length(guessed) >= 300

    for inv <- guessed do
      assert inv["basis"] =~ "filtered",
             "vendor #{inv["vendor_id"]}: basis does not mention the filter"

      for entry <- inv["items"] do
        item = Map.fetch!(by_id, entry["item_id"])
        name = Map.get(texts, to_string(item["name_text_id"])) || ""
        name = String.trim(name)

        refute String.starts_with?(name, ["Deprecated", "DEPRECATED", "zz", "TEST", "[PH]"]),
               "vendor #{inv["vendor_id"]} offers #{entry["item_id"]} \"#{name}\""

        # The filtered list still names real client items.
        assert {:ok, _item} = Store.get(:items, entry["item_id"])
      end
    end
  end

  test "Amylee Silverstand (the case that opened issue 213) sells her archived 16 items, not 100",
       %{inventories: inventories} do
    amylee = Enum.find(inventories, &(&1["creature_id"] == 312))
    assert amylee["provenance"] == "reference"
    assert length(amylee["items"]) == 16
    assert Enum.all?(amylee["items"], &(&1["retail_price_copper"] > 0))
  end

  test "archived prices are kept as the pages showed them", %{inventories: inventories} do
    items =
      for inv <- inventories, inv["provenance"] == "reference", item <- inv["items"], do: item

    # An archived entry shows a price in credits, or none where the item is bought with another
    # currency. The server prices every item from the client's tables, not from these.
    priced = Enum.filter(items, &Map.has_key?(&1, "retail_price_copper"))
    assert priced != []
    assert Enum.all?(priced, &(&1["retail_price_copper"] > 0))
  end

  test "the store reaches a creature's inventory", %{inventories: inventories} do
    inv = Enum.find(inventories, &(&1["creature_id"] == 312))
    assert {:ok, record} = Store.get_vendor_inventory_for_creature(312)
    assert record.provenance == "reference"
    assert length(record.items) == length(inv["items"])
    assert Store.get_vendor_inventory_for_creature(1) == :error
  end

  test "a vendor with no archived page sells its list from Jabbithole's database, in its order (Merchant Jonas)",
       %{inventories: inventories} do
    jonas = Enum.find(inventories, &(&1["creature_id"] == 38_259))
    assert jonas["provenance"] == "reference"
    assert jonas["basis"] =~ ~s(vendor "Merchant Jonas") and jonas["basis"] =~ "matched by world"

    assert [%{"item_id" => 14_963, "retail_price_copper" => 7950}, %{"item_id" => 14_968} | _] =
             jonas["items"]

    database =
      Enum.filter(inventories, &String.starts_with?(&1["basis"] || "", "Jabbithole's database"))

    assert length(database) >= 150

    for inv <- database, item <- inv["items"] do
      assert inv["provenance"] == "reference"

      assert {:ok, _} = Store.get(:items, item["item_id"]),
             "#{inv["name"]}: item #{item["item_id"]}"
    end
  end
end
