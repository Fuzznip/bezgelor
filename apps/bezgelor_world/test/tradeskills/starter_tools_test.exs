defmodule BezgelorWorld.Harvest.StarterToolsTest do
  @moduledoc """
  The Novice gathering tool a character gets on learning Mining, Survivalist or
  Relic Hunter, and the login backfill for a gatherer without one. (Gathering
  with the granted tool is covered in zone_harvest_test.)
  """
  use BezgelorDb.DataCase

  alias BezgelorDb.Tradeskills, as: Db
  alias BezgelorProtocol.Packets.World.ServerItemAdd
  alias BezgelorWorld.{Inventory, Tradeskills}
  alias BezgelorWorld.Harvest.{StarterTools, Tools}

  @mining 13
  @survivalist 15
  @relic_hunter 18
  @weaponsmith 1

  @pickaxe 12_631
  @chainsaw 16_051
  @blaster 17_978
  @expert_pickaxe 19_026
  @multi_tool 81_893

  setup do
    {_account, character} = account_with_character()
    %{character: %{id: character.id, name: character.name, level: 10}, cid: character.id}
  end

  defp bag_count(cid, item_id), do: cid |> Inventory.load() |> Inventory.item_count(item_id)

  defp give(cid, item_id) do
    {:ok, model} = cid |> Inventory.load() |> Inventory.create(item_id, 1, :admin)
    {:ok, _} = Inventory.commit(model)
  end

  defp equip(cid, item_id) do
    give(cid, item_id)
    item = cid |> BezgelorDb.Inventory.get_items() |> Enum.find(&(&1.item_id == item_id))
    {:ok, _} = BezgelorDb.Inventory.move_item(item, :equipped, 0, Tools.slot())
  end

  describe "pure rules" do
    test "the Novice tools are the tier 1 tool of their tradeskill" do
      assert StarterTools.novice_tool(@mining) == @pickaxe
      assert StarterTools.novice_tool(@survivalist) == @chainsaw
      assert StarterTools.novice_tool(@relic_hunter) == @blaster
      assert StarterTools.novice_tool(@weaponsmith) == nil
      assert StarterTools.novice_tool(nil) == nil

      for {ts, item} <- [{@mining, @pickaxe}, {@survivalist, @chainsaw}, {@relic_hunter, @blaster}] do
        assert Tools.matches?(item, ts)
        assert Tools.tier(item) == 1
      end
    end

    test "any tool of the tradeskill, or the Multi-Tool, counts as having one" do
      assert StarterTools.has_tool?([%{item_id: @expert_pickaxe}], @mining)
      assert StarterTools.has_tool?([%{item_id: @multi_tool}], @relic_hunter)
      refute StarterTools.has_tool?([%{item_id: @pickaxe}], @relic_hunter)
      refute StarterTools.has_tool?([], @mining)
    end
  end

  describe "learning" do
    test "Mining, Survivalist and Relic Hunter each hand out their Novice tool, with an item packet" do
      # (a character may hold two primary tradeskills: one each)
      for {ts, item} <- [{@mining, @pickaxe}, {@survivalist, @chainsaw}, {@relic_hunter, @blaster}] do
        {_account, ch} = account_with_character()
        cid = ch.id
        assert {:ok, packets} = Tradeskills.learn(%{id: cid, name: ch.name}, ts, 0)
        assert [%ServerItemAdd{item_id: ^item, reason: :quest}] = Enum.filter(packets, &match?(%ServerItemAdd{}, &1))
        assert bag_count(cid, item) == 1
      end
    end

    test "the tool lands in the bags, not in the Tool slot", %{character: c, cid: cid} do
      {:ok, _} = Tradeskills.learn(c, @mining, 0)
      assert [%{item_id: @pickaxe}] = BezgelorDb.Inventory.get_items(cid, :bag)
      assert BezgelorDb.Inventory.get_items(cid, :equipped) |> Tools.equipped_tool() == nil
    end

    test "a tradeskill without tools grants nothing", %{character: c, cid: cid} do
      {:ok, packets} = Tradeskills.learn(c, @weaponsmith, 0)
      refute Enum.any?(packets, &match?(%ServerItemAdd{}, &1))
      assert BezgelorDb.Inventory.get_items(cid) == []
    end

    test "a character who already has a tool for it gets none (equipped, in the bags, or a Multi-Tool)", %{cid: cid} do
      equip(cid, @expert_pickaxe)
      assert StarterTools.grant(cid, @mining) == []
      assert bag_count(cid, @pickaxe) == 0

      give(cid, @blaster)
      assert StarterTools.grant(cid, @relic_hunter) == []

      give(cid, @multi_tool)
      assert StarterTools.grant(cid, @survivalist) == []
      assert bag_count(cid, @chainsaw) == 0
    end

    test "granting twice does not duplicate the tool; a tool kept through a swap is not granted again", %{character: c, cid: cid} do
      {:ok, _} = Tradeskills.learn(c, @mining, 0)
      assert StarterTools.grant(cid, @mining) == []
      assert bag_count(cid, @pickaxe) == 1

      # swap Mining out for Survivalist and back: the pickaxe never left the bags
      {:ok, _} = Tradeskills.learn(c, @survivalist, @mining)
      assert bag_count(cid, @chainsaw) == 1
      assert StarterTools.grant(cid, @mining) == []
      assert bag_count(cid, @pickaxe) == 1
    end

  end

  describe "backfill at world entry" do
    test "a gatherer without a tool gets the Novice tool once", %{cid: cid} do
      Db.put_tradeskill(cid, @mining, %{xp: 0, active: true})
      Db.put_tradeskill(cid, @relic_hunter, %{xp: 0, active: true})

      assert :ok = StarterTools.backfill(cid)
      assert bag_count(cid, @pickaxe) == 1
      assert bag_count(cid, @blaster) == 1
      assert bag_count(cid, @chainsaw) == 0

      assert :ok = StarterTools.backfill(cid)
      assert bag_count(cid, @pickaxe) == 1
      assert bag_count(cid, @blaster) == 1
    end

    test "a gatherer who owns a tool, a dropped tradeskill and a non-gatherer get nothing", %{cid: cid} do
      Db.put_tradeskill(cid, @mining, %{xp: 0, active: true})
      Db.put_tradeskill(cid, @survivalist, %{xp: 120, active: false})
      Db.put_tradeskill(cid, @weaponsmith, %{xp: 0, active: true})
      equip(cid, @expert_pickaxe)

      assert :ok = StarterTools.backfill(cid)
      assert bag_count(cid, @pickaxe) == 0
      assert bag_count(cid, @chainsaw) == 0
      assert length(BezgelorDb.Inventory.get_items(cid)) == 1
    end

    test "a character with no tradeskills is untouched", %{cid: cid} do
      assert :ok = StarterTools.backfill(cid)
      assert BezgelorDb.Inventory.get_items(cid) == []
    end
  end
end
