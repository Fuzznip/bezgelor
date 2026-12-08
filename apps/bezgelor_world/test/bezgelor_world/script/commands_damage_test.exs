defmodule BezgelorWorld.Script.CommandsDamageTest do
  @moduledoc """
  `/c script damage <percent>` and the loot pinata kill (`Loot.Commands.kill_target/3`) tell the truth: when the
  target refuses the damage (a script made it invulnerable, it is evading, it is dead) the reply says so, and
  when damage was dealt it says what was really lost.
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorWorld.Loot.Commands, as: LootCommands
  alias BezgelorWorld.Script.Commands

  @at {4157.45, -744.21, -5536.05}

  setup do
    zone = start_zone()
    player = enter(zone, connection(), position: @at, id: 9_115)
    {:ok, guid} = Instance.spawn_creature(zone, 1, @at)

    :ok =
      Instance.update_creature(zone, guid, fn c ->
        %{c | entity: %{c.entity | health: 1_000, max_health: 1_000, position: @at}}
      end)

    Instance.set_target(zone, player, guid)
    {:ok, zone: zone, player: player, guid: guid}
  end

  defp health(zone, guid), do: Instance.get_creature(zone, guid).entity.health

  test "a normal creature: the reply names the real loss and the health left", %{zone: zone, player: player, guid: guid} do
    assert Commands.run(["damage", "10"], zone, player) == "Your target took 10.0% of its health (900 left)."
    assert health(zone, guid) == 900
  end

  test "a script-invulnerable creature: nothing happened, and the reply says so", %{zone: zone, player: player, guid: guid} do
    :ok = Instance.update_creature(zone, guid, &Map.put(&1, :script_flags, %{invulnerable: true}))

    assert Commands.run(["damage", "5"], zone, player) == "Your target is invulnerable right now, nothing happened."
    assert health(zone, guid) == 1_000
  end

  test "an evading creature: nothing happened, and the reply says so", %{zone: zone, player: player, guid: guid} do
    :ok = Instance.update_creature(zone, guid, &%{&1 | ai: %{&1.ai | state: :evade}})

    assert Commands.run(["damage", "5"], zone, player) == "Your target is evading right now, nothing happened."
    assert health(zone, guid) == 1_000
  end

  test "a dead creature: the reply says it is already dead", %{zone: zone, player: player, guid: guid} do
    :ok = Instance.update_creature(zone, guid, &%{&1 | ai: %{&1.ai | state: :dead}})

    assert Commands.run(["damage", "5"], zone, player) == "Your target is already dead."
  end

  test "no target: still asked to target a creature", %{zone: zone, player: player} do
    Instance.set_target(zone, player, 0)
    assert Commands.run(["damage", "5"], zone, player) == "Target a creature first."
  end

  describe "the loot pinata kill" do
    test "kills a normal creature", %{zone: zone, player: player, guid: guid} do
      assert LootCommands.kill_target(zone, player, nil) == :ok
      assert health(zone, guid) == 0 or Instance.get_creature(zone, guid).ai.state == :dead
    end

    test "reports the refusal of an invulnerable creature the same way", %{zone: zone, player: player, guid: guid} do
      :ok = Instance.update_creature(zone, guid, &Map.put(&1, :script_flags, %{invulnerable: true}))

      assert LootCommands.kill_target(zone, player, nil) == {:error, :invulnerable}

      assert LootCommands.run(["pinata", "kill"], zone, player, nil) ==
               "Your target is invulnerable right now, nothing happened."

      assert health(zone, guid) == 1_000
    end
  end
end
