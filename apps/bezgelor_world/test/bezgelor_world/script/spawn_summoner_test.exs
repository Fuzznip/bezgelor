defmodule BezgelorWorld.Script.SpawnSummonerTest.Spawner do
  @moduledoc false
  use BezgelorWorld.Script

  @impl true
  def on_signal(:spawn, {creature_id, position}, _ctx),
    do: [{:spawn, creature_id, position, tag: :boss}]

  def on_signal(_name, _data, _ctx), do: :ok
end

defmodule BezgelorWorld.Script.SpawnSummonerTest.Boss do
  @moduledoc false
  use BezgelorWorld.Script

  @impl true
  def on_add_to_map(_ctx),
    do: [
      {:spawn, 1, {20.0, 0.0, 0.0}, tag: :adds},
      {:spawn, 1, {-20.0, 0.0, 0.0}, tag: :special, loot: true}
    ]
end

defmodule BezgelorWorld.Script.SpawnSummonerTest do
  @moduledoc """
  A creature script's spawns are its owner's adds: their spawn def names the owner (`add_of`), so `Zone.Loot` drops
  nothing for them. A spawn with `loot: true` and a map script's spawn name no owner. None of them is a `summon`:
  that key changes how a unit fights (`Zone.CreatureCombat`), and a script's props and hazards fight as before.
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorWorld.Script.SpawnSummonerTest.{Boss, Spawner}

  @boss 26_732

  test "a creature script's spawn names its owner; loot: true and a map script's spawn do not" do
    zone = start_zone(scripts: [{:map, :all, Spawner, nil}, {:creature, [@boss], Boss, nil}])
    Instance.scripts(zone, {:signal_maps, :spawn, {@boss, {0.0, 0.0, 0.0}}})

    boss =
      eventually(fn -> List.first(creatures_of(zone, @boss, {0.0, 0.0, 0.0}, 5.0)) end, 3_000)

    assert boss, "the boss"
    add = eventually(fn -> List.first(creatures_of(zone, 1, {20.0, 0.0, 0.0}, 5.0)) end, 3_000)

    special =
      eventually(fn -> List.first(creatures_of(zone, 1, {-20.0, 0.0, 0.0}, 5.0)) end, 3_000)

    assert Map.get(boss.spawn_def, :add_of) == nil
    assert add.spawn_def.add_of == boss.entity.guid
    assert Map.get(special.spawn_def, :add_of) == nil
    for c <- [boss, add, special], do: refute(Map.has_key?(c.spawn_def, :summon))
    assert script_errors(zone) == []
  end
end
