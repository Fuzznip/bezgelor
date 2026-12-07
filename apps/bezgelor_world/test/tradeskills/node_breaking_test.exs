defmodule BezgelorWorld.Tradeskills.NodeBreakingTest do
  @moduledoc """
  A gathering node broken by damage: the materials and tradeskill XP of the node and no monster
  loot or kill XP, with no tool needed; a player without the skill or tier cannot damage it and is
  told why. Quest objects of the same unit type still die like creatures.
  """
  use ExUnit.Case, async: false

  import BezgelorWorld.MailFixtures, only: [player: 2]

  alias BezgelorCore.{Entity, EntityId}
  alias BezgelorWorld.Tradeskills
  alias BezgelorWorld.Zone.{Instance, InstanceSupervisor}

  @moduletag :database

  @position {3606.116, -844.536, -2145.469}
  @iron_node 18_563
  @fallen_tree 30_796
  # Mining, and its tier 1 pickaxe's gathering spell (Novice's Laser Pickaxe 42389).
  @mining 13
  @pickaxe_spell 42_389
  @iron_chunk 81_821

  setup do
    BezgelorDb.DataCase.checkout_sandbox(%{async: false})
    world_id = 980_000 + System.unique_integer([:positive])

    {:ok, pid} =
      InstanceSupervisor.start_instance(world_id, 1, %{id: world_id, name: "NodeBreakingTest"})

    on_exit(fn -> InstanceSupervisor.stop_instance(world_id, 1) end)
    {:ok, zone: {world_id, 1}, world_id: world_id, pid: pid}
  end

  # Spawned as a zone spawns its nodes (the faction is the creature's own), then given the same
  # health for every test.
  defp node_unit(ctx, creature_id) do
    {x, y, z} = @position
    spawn_def = %{entity_type: 5, creature_id: creature_id, position: [x, y, z], display_info: 27_356}
    send(ctx.pid, {:harvest_respawn, spawn_def})
    [%{entity: %{guid: guid}}] = Instance.creatures_in_range(ctx.zone, @position, 5.0)
    :ok = Instance.update_creature(ctx.zone, guid, fn c -> %{c | entity: %{c.entity | health: 1000, max_health: 1000}} end)
    {guid, spawn_def}
  end

  defp connection do
    test = self()

    spawn_link(fn ->
      loop = fn loop ->
        receive do
          {:"$gen_cast", {:send_packet, opcode, data}} -> send(test, {:sent, opcode, data})
        end

        loop.(loop)
      end

      loop.(loop)
    end)
  end

  defp join(ctx, name) do
    c = player(name, level: 10).character

    entity = %Entity{
      guid: EntityId.player(c.id),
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
      | race: 1,
        level: 10,
        total_xp: 0,
        faction_id: 167,
        active_path: 0,
        world_id: elem(ctx.zone, 0),
        world_zone_id: 0,
        title: 0
    }

    :ok = Instance.enter(ctx.zone, entity, character, connection())
    %{guid: entity.guid, cid: c.id, name: c.name}
  end

  defp learn(p, tradeskill),
    do: {:ok, _} = Tradeskills.learn(%{id: p.cid, name: p.name}, tradeskill, 0)

  defp sync(ctx), do: Instance.loot_list(ctx.pid)
  defp hit(ctx, p, guid, amount), do: Instance.damage_creature(ctx.zone, guid, p.guid, amount)

  defp xp(p, tradeskill),
    do: Enum.find(Tradeskills.list(p.cid), &(&1.tradeskill_id == tradeskill)).xp

  defp health(ctx, guid), do: Instance.get_creature(ctx.zone, guid).entity.health

  defp flush(acc \\ []) do
    receive do
      {:sent, opcode, _} -> flush([opcode | acc])
    after
      200 -> Enum.reverse(acc)
    end
  end

  defp pickaxe(ctx, p, guid) do
    Instance.cast_spell(ctx.zone, p.guid, %{
      spell4_id: @pickaxe_spell,
      target_id: guid,
      client_cast_id: 1,
      user_initiated: false
    })
  end

  test "a miner who breaks an iron node with no tool gets iron and XP, no monster loot; it comes back",
       ctx do
    p = join(ctx, "Breaker")
    learn(p, @mining)
    {guid, spawn_def} = node_unit(ctx, @iron_node)

    assert {:ok, :damaged, _} = hit(ctx, p, guid, 400)
    assert health(ctx, guid) == 600
    assert {:ok, :killed, _} = hit(ctx, p, guid, 600)

    assert Instance.get_creature(ctx.zone, guid) == nil
    drops = Instance.loot_list(ctx.pid).drops
    assert Enum.any?(drops, &(&1.drop[:item_id] == @iron_chunk))
    assert Enum.all?(drops, &(&1.drop.source == :harvest and &1.members == [p.guid]))
    assert xp(p, @mining) == 60

    send(ctx.pid, {:harvest_respawn, spawn_def})
    sync(ctx)

    assert Instance.creatures_in_range(ctx.zone, @position, 5.0)
           |> Enum.any?(&(&1.entity.creature_id == @iron_node))
  end

  test "breaking a node gives no kill experience", ctx do
    p = join(ctx, "NoKillXp")
    learn(p, @mining)
    {guid, _} = node_unit(ctx, @iron_node)
    flush()
    assert {:ok, :killed, _} = hit(ctx, p, guid, 1000)
    sync(ctx)
    refute :server_experience_gained in flush()
  end

  test "without Mining a hit is refused with one message and the node stays", ctx do
    p = join(ctx, "Unskilled")
    {guid, _} = node_unit(ctx, @iron_node)
    flush()

    assert {:error, {:cannot_gather, :tradeskill}} = hit(ctx, p, guid, 1000)
    assert health(ctx, guid) == 1000
    assert Instance.loot_list(ctx.pid).drops == []
    assert Enum.count(flush(), &(&1 == :server_chat)) == 1

    # told once, not once per pulse
    assert {:error, _} = hit(ctx, p, guid, 10)
    assert Enum.count(flush(), &(&1 == :server_chat)) == 0
  end

  test "a pickaxe pulse from a player without Mining deals nothing and shows no damage", ctx do
    p = join(ctx, "UnskilledTool")
    {guid, _} = node_unit(ctx, @iron_node)
    flush()

    pickaxe(ctx, p, guid)
    Process.sleep(1_800)
    sync(ctx)
    sent = flush()
    assert health(ctx, guid) == 1000
    assert :server_chat in sent
    refute :server_combat_log in sent
  end

  test "a miner's pickaxe channel breaks the node and yields", ctx do
    p = join(ctx, "ToolMiner")
    learn(p, @mining)
    {guid, _} = node_unit(ctx, @iron_node)
    # Partly mined already, so a few pulses finish it whatever the rolls.
    :ok = Instance.update_creature(ctx.zone, guid, fn c -> put_in(c.entity.health, 300) end)

    pickaxe(ctx, p, guid)

    BezgelorWorld.TestHelpers.wait_until(
      fn -> Instance.get_creature(ctx.zone, guid) == nil end,
      11_000
    )

    assert Enum.any?(Instance.loot_list(ctx.pid).drops, &(&1.drop[:item_id] == @iron_chunk))
  end

  test "a Fallen Tree (a quest object, no tradeskill) still dies to ordinary damage", ctx do
    p = join(ctx, "Feller")
    {guid, _} = node_unit(ctx, @fallen_tree)
    assert {:ok, :killed, _} = hit(ctx, p, guid, 1000)
    assert Instance.loot_list(ctx.pid).drops == []
  end
end
