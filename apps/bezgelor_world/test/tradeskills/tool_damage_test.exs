defmodule BezgelorWorld.Tradeskills.ToolDamageTest do
  @moduledoc """
  A gathering tool's damage to its nodes is the client's own (its spell's share of the node's
  health, ignoring the node's armor and the damage rolls), scaled by `:gathering_tool_damage_multiplier` (1.0 unless configured). The yield does
  not depend on it.
  """
  use ExUnit.Case, async: false

  import BezgelorWorld.MailFixtures, only: [player: 2]

  alias BezgelorCore.{Entity, EntityId}
  alias BezgelorWorld.Tradeskills
  alias BezgelorWorld.Harvest.Tools
  alias BezgelorWorld.Spell.DamageCalculator
  alias BezgelorWorld.Zone.{Instance, InstanceSupervisor}

  @moduletag :database

  @position {3606.116, -844.536, -2145.469}
  @iron_node 18_563
  @relic_node 26_369
  @pickaxe 12_631
  @pickaxe_spell 42_389

  setup do
    BezgelorDb.DataCase.checkout_sandbox(%{async: false})
    world_id = 990_000 + System.unique_integer([:positive])
    {:ok, pid} = InstanceSupervisor.start_instance(world_id, 1, %{id: world_id, name: "ToolDamageTest"})

    on_exit(fn ->
      InstanceSupervisor.stop_instance(world_id, 1)
      Application.delete_env(:bezgelor_world, :gathering_tool_damage_multiplier)
    end)

    c = player("ToolHand", level: 10).character
    {:ok, zone: {world_id, 1}, world_id: world_id, pid: pid, character: c}
  end

  defp equip_pickaxe(c) do
    {:ok, _} = Tradeskills.learn(%{id: c.id, name: c.name}, 13, 0)
    item = c.id |> BezgelorDb.Inventory.get_items(:bag) |> Enum.find(&(&1.item_id == @pickaxe))
    {:ok, _} = BezgelorDb.Inventory.move_item(item, :equipped, 0, 6)
  end

  defp node_view(creature_id), do: %{entity_type: 5, creature_id: creature_id}
  defp attacker(c), do: %{type: :player, character_id: c.id}

  # {pickaxe, relic blaster and chainsaw spells by tool tier}, and the client's pulses to break a
  # node: 15, 18, 20, 22 and 25% a pulse.
  @tool_spells [
    {[42_389, 35_736, 42_394], 7},
    {[42_390, 42_413, 42_407], 6},
    {[42_391, 42_414, 42_410], 5},
    {[42_392, 42_415, 42_411], 5},
    {[42_393, 42_416, 42_412], 4}
  ]

  test "a tool pulse takes its tier's share of any node: no armor, spread, dodge or critical hit" do
    # The least favourable rolls, and a node with armor and a dodge chance.
    worst = fn low, _high -> low end
    caster = %{guid: 1, type: :player, level: 10, properties: %{}}

    for {spells, pulses} <- @tool_spells, spell <- spells, health <- [1992, 2156, 2310, 7974] do
      effect = spell |> BezgelorData.Store.get_spell4_effects() |> hd()
      node = %{guid: 2, type: :creature, level: 10, max_health: health, health: health, properties: %{}}
      assert {:hit, d} = DamageCalculator.calculate(caster, node, effect, exact: true, random: worst)
      assert d.combat_result == 2 and d.shield_absorb_amount == 0 and d.glance_amount == 0

      assert ceil(health / d.adjusted_damage) == pulses,
             "spell #{spell}: #{d.adjusted_damage} a pulse of #{health}"
    end
  end

  test "the multiplier is 1.0 unless configured", %{character: c} do
    equip_pickaxe(c)
    assert Tools.damage_multiplier(node_view(@iron_node), attacker(c), @pickaxe_spell) == 1.0
  end

  test "it applies to the equipped tool's own spell on a node of its tradeskill only", %{character: c} do
    Application.put_env(:bezgelor_world, :gathering_tool_damage_multiplier, 1.5)
    # No tool equipped yet.
    assert Tools.damage_multiplier(node_view(@iron_node), attacker(c), @pickaxe_spell) == 1.0
    equip_pickaxe(c)

    assert Tools.damage_multiplier(node_view(@iron_node), attacker(c), @pickaxe_spell) == 1.5
    # An ordinary attack with the pickaxe equipped, the wrong node, a creature.
    assert Tools.damage_multiplier(node_view(@iron_node), attacker(c), 18_309) == 1.0
    assert Tools.damage_multiplier(node_view(@relic_node), attacker(c), @pickaxe_spell) == 1.0
    assert Tools.damage_multiplier(%{entity_type: 0, creature_id: @iron_node}, attacker(c), @pickaxe_spell) == 1.0
  end

  test "only the worn tool's own spell on its node lands exactly", %{character: c} do
    refute Tools.node_pulse?(node_view(@iron_node), attacker(c), @pickaxe_spell)
    equip_pickaxe(c)
    assert Tools.node_pulse?(node_view(@iron_node), attacker(c), @pickaxe_spell)
    refute Tools.node_pulse?(node_view(@iron_node), attacker(c), 18_309)
    refute Tools.node_pulse?(node_view(@relic_node), attacker(c), @pickaxe_spell)
    refute Tools.node_pulse?(%{entity_type: 0, creature_id: @iron_node}, attacker(c), @pickaxe_spell)
  end

  # The player in the zone with a node of `health` in front of it.
  defp stand_at_node(ctx, health) do
    c = ctx.character
    guid = EntityId.player(c.id)

    entity = %Entity{
      guid: guid,
      type: :player,
      name: c.name,
      level: 10,
      position: @position,
      rotation: {0.0, 0.0, 0.0},
      health: 600,
      max_health: 600
    }

    character = %{
      c
      | race: 1, level: 10, total_xp: 0, faction_id: 167, active_path: 0, world_id: ctx.world_id, world_zone_id: 0, title: 0
    }

    conn = spawn_link(fn -> Process.sleep(:infinity) end)
    :ok = Instance.enter(ctx.zone, entity, character, conn)

    {x, y, z} = @position
    send(ctx.pid, {:harvest_respawn, %{entity_type: 5, creature_id: @iron_node, position: [x, y, z], display_info: 27_356}})
    [%{entity: %{guid: node}}] = Enum.filter(Instance.creatures_in_range(ctx.zone, @position, 5.0), &(&1.entity.creature_id == @iron_node))
    :ok = Instance.update_creature(ctx.zone, node, fn n -> %{n | entity: %{n.entity | health: health, max_health: health}} end)
    {guid, node}
  end

  defp pickaxe(ctx, guid, node),
    do: Instance.cast_spell(ctx.zone, guid, %{spell4_id: @pickaxe_spell, target_id: node, client_cast_id: 1, user_initiated: false})

  defp health(ctx, node), do: Instance.get_creature(ctx.zone, node)

  test "a Novice pickaxe breaks an iron node in the client's seven pulses, about 6.5 s", ctx do
    equip_pickaxe(ctx.character)
    {guid, node} = stand_at_node(ctx, 2310)
    started = System.monotonic_time(:millisecond)
    pickaxe(ctx, guid, node)

    BezgelorWorld.TestHelpers.wait_until(fn -> health(ctx, node).entity.health < 2310 end, 3_000)
    # 15% of 2310, rounded up; one more while the spell's farm-plant row (a flat 1) also lands.
    assert (2310 - health(ctx, node).entity.health) in [347, 348]

    BezgelorWorld.TestHelpers.wait_until(fn -> health(ctx, node) == nil end, 10_000)
    assert System.monotonic_time(:millisecond) - started in 5_500..8_500
  end

  test "a configured multiplier scales the pickaxe's pulse on an iron node", ctx do
    Application.put_env(:bezgelor_world, :gathering_tool_damage_multiplier, 4.0)
    equip_pickaxe(ctx.character)
    {guid, node} = stand_at_node(ctx, 10_000)
    pickaxe(ctx, guid, node)

    BezgelorWorld.TestHelpers.wait_until(fn -> health(ctx, node).entity.health < 10_000 end, 3_000)
    # Four times 15% (and four times the farm-plant row's 1, while it also lands).
    assert (10_000 - health(ctx, node).entity.health) in [6_000, 6_004]
  end
end
