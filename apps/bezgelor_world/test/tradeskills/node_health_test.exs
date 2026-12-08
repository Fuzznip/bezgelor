defmodule BezgelorWorld.Tradeskills.NodeHealthTest do
  @moduledoc """
  A gathering node spawns with the health and level captured with it, and the client is told
  both (ServerEntityCreate): NexusForever's world database holds them for every node.
  """
  use ExUnit.Case, async: false

  alias BezgelorProtocol.Packets.World.ServerEntityCreate
  alias BezgelorWorld.Zone.{Instance, InstanceSupervisor}

  defmodule Data do
    def faction(creature_id) do
      {:ok, creature} = BezgelorData.Store.get_creature_full(creature_id)
      Map.get(creature, :factionId)
    end
  end

  @position {3606.116, -844.536, -2145.469}
  @iron_node 18_563

  setup do
    world_id = 985_000 + System.unique_integer([:positive])
    {:ok, pid} = InstanceSupervisor.start_instance(world_id, 1, %{id: world_id, name: "NodeHealthTest"})
    on_exit(fn -> InstanceSupervisor.stop_instance(world_id, 1) end)
    {:ok, zone: {world_id, 1}, pid: pid}
  end

  test "an iron node has its captured health and level, and they are sent", ctx do
    {x, y, z} = @position

    spawn_def = %{
      entity_type: 5,
      creature_id: @iron_node,
      position: [x, y, z],
      display_info: 27_356,
      stat_overrides: [%{stat_id: 0, value: 1540.0}, %{stat_id: 10, value: 10.0}]
    }

    send(ctx.pid, {:harvest_respawn, spawn_def})
    [node] = Instance.creatures_in_range(ctx.zone, @position, 5.0)

    assert %{health: 1540, max_health: 1540, level: 10} = node.entity

    packet = ServerEntityCreate.from_creature(node)
    assert packet.entity_type == 5
    assert {0, 0, 1540} in packet.stats
    assert Enum.any?(packet.stats, &match?({10, 0, level} when level == 10, &1))
    assert Enum.count(packet.stats) == 2
    assert packet.properties == [{7, 1540.0, 1540.0}]
  end

  # Retest case A1 round 3 ("No target frame"): the log says whether the client selected the node
  # (ClientEntitySelect reached the zone) or never did.
  test "selecting a gathering node is logged; selecting anything else is not", ctx do
    {x, y, z} = @position
    spawn_def = %{entity_type: 5, creature_id: @iron_node, position: [x, y, z], display_info: 27_356}
    send(ctx.pid, {:harvest_respawn, spawn_def})
    [node] = Instance.creatures_in_range(ctx.zone, @position, 5.0)
    guid = node.entity.guid

    previous = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: previous) end)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        Instance.set_target(ctx.zone, 77, guid)
        Instance.set_target(ctx.zone, 77, 0)
        Instance.set_target(ctx.zone, 77, guid + 999_999)
        Instance.creatures_in_range(ctx.zone, @position, 5.0)
      end)

    assert log =~ "[Harvest] 77 selected node #{guid}"
    assert length(Regex.scan(~r/selected node/, log)) == 1
  end

  # Retest case A1: the iron node by Algoroc's mine in world 22, spawned from the zone's own
  # definitions, is sent with its captured health, its maximum and its level.
  test "a zone's iron node, from its own spawn definitions, is sent with health and level", ctx do
    {:ok, defs, _designed} = BezgelorWorld.Zone.Creatures.world_spawn_defs(22)
    target = [-4903.2, -962.8, -1116.5]

    spawn_def =
      Enum.find(defs, fn d ->
        d[:creature_id] == @iron_node and
          Enum.zip(d.position, target) |> Enum.all?(fn {a, b} -> abs(a - b) < 1.0 end)
      end)

    assert spawn_def, "no iron node definition at #{inspect(target)} in world 22"
    assert spawn_def.entity_type == 5

    [x, y, z] = spawn_def.position
    send(ctx.pid, {:harvest_respawn, spawn_def})
    [node] = Instance.creatures_in_range(ctx.zone, {x, y, z}, 1.0)

    assert %{health: 2310, max_health: 2310, level: 10} = node.entity

    packet = ServerEntityCreate.from_creature(node)
    assert {0, 0, 2310} in packet.stats
    assert Enum.any?(packet.stats, &match?({10, 0, level} when level == 10, &1))
    assert {7, 2310.0, 2310.0} in packet.properties
  end

  test "the committed spawn data gives every gathering node health and a level" do
    path = Application.app_dir(:bezgelor_data, "priv/data/creature_spawns.json")
    %{"zone_spawns" => zones} = path |> File.read!() |> Jason.decode!()

    units = for zone <- zones, s <- zone["object_spawns"], s["entity_type"] == 5, do: s
    # Mining, farming, tree and relic nodes; quest objects of the same type are left as they were.
    {nodes, objects} = Enum.split_with(units, &(Data.faction(&1["creature_id"]) in [876, 994, 995, 996]))
    assert Enum.all?(objects, &(&1["stat_overrides"] == nil))
    assert length(nodes) > 4_900

    for node <- nodes do
      stats = Map.new(node["stat_overrides"] || [], &{&1["stat_id"], &1["value"]})
      assert stats[0] > 0 and stats[10] > 0, "node #{node["creature_id"]} at #{inspect(node["position"])}"
    end
  end
end
