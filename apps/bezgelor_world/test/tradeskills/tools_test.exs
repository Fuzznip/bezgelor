defmodule BezgelorWorld.Harvest.ToolsTest do
  @moduledoc """
  Gathering tools: which items they are, their tiers from their power level,
  and the tool a node needs (with the zone flow in zone_harvest_test).
  """
  use ExUnit.Case, async: true

  alias BezgelorWorld.Harvest.Tools

  # Novice's / Apprentice's / Expert's Laser Pickaxe, Novice's Relic Blaster and Laser Chainsaw, the Multi-Tool
  @novice_pickaxe 12_631
  @apprentice_pickaxe 19_023
  @expert_pickaxe 19_026
  @relic_blaster 17_978
  @chainsaw 16_051
  @multi_tool 81_893

  @mining 13
  @survivalist 15
  @relic_hunter 18
  @farmer 20

  describe "pure rules" do
    test "tool item types and the tradeskills that need one" do
      for t <- [201, 272, 273, 538], do: assert(Tools.tool_type?(t))
      refute Tools.tool_type?(218)
      for ts <- [@mining, @survivalist, @relic_hunter], do: assert(Tools.needs_tool?(ts))
      refute Tools.needs_tool?(@farmer)
      refute Tools.needs_tool?(nil)
    end

    test "tiers follow the power level; tools match their tradeskill, the Multi-Tool every one" do
      assert Enum.map([@novice_pickaxe, @apprentice_pickaxe, @expert_pickaxe], &Tools.tier/1) == [1, 2, 5]
      assert Tools.tier(@multi_tool) == 5
      assert Tools.tier(26_828) == 0
      assert Tools.matches?(@novice_pickaxe, @mining)
      refute Tools.matches?(@novice_pickaxe, @relic_hunter)
      assert Tools.matches?(@relic_blaster, @relic_hunter)
      assert Tools.matches?(@chainsaw, @survivalist)
      for ts <- [@mining, @survivalist, @relic_hunter], do: assert(Tools.matches?(@multi_tool, ts))
      refute Tools.matches?(14_426, @mining)
    end

    test "the equipped tool is the one in the Tool slot (6)" do
      assert Tools.equipped_tool([%{slot: 3, item_id: 1}, %{slot: 6, item_id: @novice_pickaxe}]) == @novice_pickaxe
      assert Tools.equipped_tool([%{slot: 3, item_id: 1}]) == nil
    end
  end
end
