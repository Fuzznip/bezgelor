defmodule BezgelorWorld.Zone.HazardsTest do
  @moduledoc """
  Idle hazard units cast their spell while a player is in reach (reports 551 and 1058: the
  Exo-Lab 71 beam did nothing). Each hazard of the designed list is walked
  into in a live zone and must hurt the player; out of reach it must do nothing.
  """
  # Real zone timers.
  use BezgelorDb.DataCase

  alias BezgelorCore.{AI, Entity, EntityId}
  alias BezgelorWorld.{CreatureManager, CreatureViewers}
  alias BezgelorWorld.Zone.{Hazards, Instance, InstanceSupervisor}

  @player EntityId.player(92)
  @at {1000.0, 10.0, 1000.0}

  setup do
    world_id = 950_000 + System.unique_integer([:positive])
    {:ok, _} = InstanceSupervisor.start_instance(world_id, 1, %{id: world_id, name: "Test"})
    on_exit(fn -> InstanceSupervisor.stop_instance(world_id, 1) end)
    {:ok, zone: {world_id, 1}, world_id: world_id}
  end

  # The captured faction and level of a spawn of the unit.
  defp captured(creature_id) do
    Enum.find_value(BezgelorData.Store.get_all_spawn_zones(), fn zone ->
      Enum.find(zone.creature_spawns, &(&1.creature_id == creature_id))
    end)
  end

  defp hazard(world_id, creature_id, position) do
    spawn = captured(creature_id)
    assert spawn, "no captured spawn of #{creature_id}"
    {:ok, guid} = CreatureManager.spawn_creature(1, position, world_id)

    :ok =
      Instance.update_creature({world_id, 1}, guid, fn c ->
        %{
          c
          | entity: %{c.entity | creature_id: creature_id, level: 3, faction: spawn.faction1},
            ai: AI.new(position, wander_enabled: false)
        }
        |> Map.put(:spawn_def, %{
          faction1: spawn.faction1,
          faction2: spawn.faction2,
          entity_type: 0
        })
      end)

    guid
  end

  defp enter(zone, faction) do
    conn =
      spawn_link(fn ->
        loop = fn loop ->
          receive do
            _ -> loop.(loop)
          end
        end

        loop.(loop)
      end)

    player = %Entity{
      guid: @player,
      type: :player,
      name: "Walker",
      level: 3,
      position: @at,
      rotation: {0.0, 0.0, 0.0},
      health: 100,
      max_health: 100
    }

    character = %{
      id: 92,
      name: "Walker",
      race: 1,
      sex: 0,
      class: 1,
      level: 3,
      faction_id: faction
    }

    :ok = Instance.enter(zone, player, character, conn)
    conn
  end

  defp health(zone) do
    {:ok, %Entity{health: health}} = Instance.get_entity(zone, @player)
    health
  end

  defp hurt_within?(zone, full, ms) do
    cond do
      health(zone) < full -> true
      ms <= 0 -> false
      true -> Process.sleep(100) && hurt_within?(zone, full, ms - 100)
    end
  end

  # The player faction each hazard is met by (166 Dominion, 167 Exile).
  for {creature_id, name, faction} <- [
        {36_198, "Eldan Security Beam of Exo-Lab 71", 167},
        {33_874, "Eldan Security Beam of Celestion", 167},
        {31_507, "Snap Trap", 167},
        {52_367, "Elderoot Tendril", 167},
        {39_598, "falling rock", 167},
        {38_674, "lightning strike", 167},
        {46_431, "Bee Swarm", 167}
      ] do
    test "the #{name} (#{creature_id}) hurts a player who walks into it", %{
      zone: zone,
      world_id: w
    } do
      conn = enter(zone, unquote(faction))
      full = health(zone)
      guid = hazard(w, unquote(creature_id), {1000.5, 10.0, 1000.0})
      CreatureViewers.add(guid, conn)

      # Long enough for a second cast: a first one can be deflected.
      assert hurt_within?(zone, full, 20_000), "no damage"
      IO.puts("#{unquote(name)}: #{full} -> #{health(zone)}")
    end

    test "the #{name} (#{creature_id}) does nothing to a player out of reach", %{
      zone: zone,
      world_id: w
    } do
      conn = enter(zone, unquote(faction))
      full = health(zone)
      reach = Hazards.all()[unquote(creature_id)].reach
      guid = hazard(w, unquote(creature_id), {1000.0 + reach + 4.0, 10.0, 1000.0})
      CreatureViewers.add(guid, conn)

      refute hurt_within?(zone, full, 2_500)
    end
  end

  test "every listed hazard casts the spell recorded as its ability" do
    for {creature_id, %{spell: spell}} <- Hazards.all() do
      assert spell in BezgelorData.CreatureAbilities.spell_ids(creature_id)
      assert {:ok, _} = BezgelorData.Store.get(:spells, spell)
    end
  end

  test "a scripted unit is left to its script" do
    c = %{entity: %Entity{creature_id: 36_198}}
    assert Hazards.hazard?(c)
    refute Hazards.hazard?(Map.put(c, :script_flags, %{}))
  end
end
