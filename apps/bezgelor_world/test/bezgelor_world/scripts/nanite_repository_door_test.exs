defmodule BezgelorWorld.Scripts.NaniteRepositoryDoorTest do
  @moduledoc """
  Player report 996: the Explorer door of Celestion's Nanite Repository does not open. The captured door (33455)
  is spawned shut and its controller (33456) opens it (`BezgelorWorld.Scripts.NaniteRepositoryDoor`).
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorWorld.Quest.MemoryStore
  alias BezgelorWorld.Scripts.NaniteRepositoryDoor

  @door 33_455
  @controller 33_456
  @door_at {2558.706, -1514.254, -1426.199}
  @controller_at {2562.358, -1509.274, -1431.343}

  setup do
    id = 76_000 + System.unique_integer([:positive])
    MemoryStore.reset(id)
    on_exit(fn -> MemoryStore.reset(id) end)

    zone =
      start_zone(
        world_id: 51,
        instance_id: 860_000 + System.unique_integer([:positive]),
        scripts: [{:map, :all, NaniteRepositoryDoor, nil}]
      )

    {:ok, id: id, zone: zone}
  end

  defp open?(zone, door), do: Instance.get_creature(zone, door)[:door_open] == true

  test "the door stands shut on its map prop; the controller opens it, and it closes again", %{
    id: id,
    zone: zone
  } do
    {x, y, z} = @controller_at
    guid = enter(zone, connection(), id: id, position: {x + 1.0, y, z}, health: 100_000)
    collect_packets(200)

    assert [%{entity: %{guid: controller}}] = creatures_of(zone, @controller, @controller_at, 0.1)
    assert [%{entity: %{guid: door}} = unit] = creatures_of(zone, @door, @door_at, 3.0)
    assert unit.spawn_def[:active_prop_id] == 1_547_489
    refute open?(zone, door)

    Instance.activate_unit(zone, guid, controller)
    assert eventually(fn -> open?(zone, door) end, 5_000)

    trigger(zone, "NaniteRepositoryDoor", :on_timer, [:close, 1])
    assert eventually(fn -> not open?(zone, door) end, 3_000)
  end

  test "the script is bound to Algoroc and Celestion's world, with the designed time" do
    assert {NaniteRepositoryDoor, nil} in BezgelorWorld.Script.Registry.lookup(:map, 51)
    assert NaniteRepositoryDoor.open_ms() == 600_000
  end
end
