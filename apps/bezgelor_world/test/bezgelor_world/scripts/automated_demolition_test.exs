defmodule BezgelorWorld.Scripts.AutomatedDemolitionTest do
  @moduledoc """
  Automated Demolition (4771, First Strike Mine, Algoroc), player reports 1118, 1302, 1304, 1318:
  the Demolition Bot (Item2 12452, Spell4 26699, a RavelSignal only) did nothing and "Use the
  Demolition Bot ... to destroy Loftite Formations" (6603) stayed at 0/3.
  `BezgelorWorld.Scripts.AutomatedDemolition` now brings the bot to the nearest Loftite Formation
  (Creature2 17581) and counts it.
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorWorld.Quest.MemoryStore
  alias BezgelorWorld.Script.Registry
  alias BezgelorWorld.Scripts.AutomatedDemolition
  alias BezgelorWorld.Zone.Instance

  @quest 4771
  @bot 17_573
  @formation 17_581
  # The formation at the mine's first chamber (spawn at 4032.0 -1089.3 -3694.8), and where the player
  # of report 1318 stood by it, 3.5 m away.
  @formation_at {4032.011, -1089.253, -3694.844}
  @by_it {4029.5, -1089.9, -3692.4}
  # The mine's entrance hall, 60 m from any formation.
  @far {3978.5, -1044.5, -3880.0}

  setup do
    id = 74_000 + System.unique_integer([:positive])
    MemoryStore.reset(id)
    on_exit(fn -> MemoryStore.reset(id) end)
    MemoryStore.save_quest(id, %{id: @quest, state: 1, flags: 2, objectives: [0], reset: nil})
    {:ok, id: id}
  end

  defp progress(id), do: get_in(MemoryStore.dump(id), [:quests, @quest, :objectives]) |> hd()

  defp in_mine(id, at) do
    zone =
      start_zone(
        world_id: 51,
        instance_id: 840_000 + System.unique_integer([:positive]),
        scripts: [{:spell, [26_699], AutomatedDemolition, nil}]
      )

    guid =
      enter(zone, connection(), id: id, position: at, character: [level: 12], health: 100_000)

    collect_packets(200)
    {zone, guid}
  end

  # The item's use: its ItemSpecial's spell cast through the zone's normal path.
  defp use_bot(zone, guid, at) do
    request = %{spell4_id: 26_699, tier: 1, target_id: 0, client_cast_id: 0, position: at}
    assert :started = Instance.use_item(zone, guid, request, 0, %{})
  end

  test "the bot comes to the Loftite Formation beside the player and the formation counts", %{
    id: id
  } do
    {zone, guid} = in_mine(id, @by_it)
    use_bot(zone, guid, @by_it)

    # The bot appears between the formation and the player.
    assert eventually(fn -> creatures_of(zone, @bot, @formation_at, 5.0) != [] end, 4_000)
    assert eventually(fn -> progress(id) == 1 end, 6_000)
    # And goes once it has done its work.
    assert eventually(fn -> creatures_of(zone, @bot, @formation_at, 5.0) == [] end, 6_000)
  end

  test "the same formation counts once", %{id: id} do
    {zone, guid} = in_mine(id, @by_it)
    use_bot(zone, guid, @by_it)
    assert eventually(fn -> progress(id) == 1 end, 6_000)

    # After the spell's 5 s cooldown, at the same spot: no other formation is in reach.
    Process.sleep(3_500)
    use_bot(zone, guid, @by_it)
    Process.sleep(4_500)
    assert progress(id) == 1
  end

  test "with no formation in reach nothing comes and nothing counts", %{id: id} do
    {zone, guid} = in_mine(id, @far)
    use_bot(zone, guid, @far)

    Process.sleep(4_500)
    assert creatures_of(zone, @bot, @far, 30.0) == []
    assert progress(id) == 0
  end

  test "the script is bound to the Demolition Bot's spell" do
    assert Enum.any?(Registry.lookup(:spell, 26_699), &match?({AutomatedDemolition, _}, &1))
  end

  test "three formations complete the step" do
    {:ok, info} = BezgelorWorld.Quest.Info.get(@quest)
    assert [%{id: 6603} = objective] = info.objectives
    assert BezgelorWorld.Quest.Info.max_progress(objective) == 3
  end
end
