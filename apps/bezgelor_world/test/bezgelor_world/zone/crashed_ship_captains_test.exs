defmodule BezgelorWorld.Zone.CrashedShipCaptainsTest do
  @moduledoc """
  "Saving Commander Vaxul" (Exile 8823) and "Saving Captain Sabes" (Dominion 8539): the captain talked to on the upper deck
  stands up and runs to the rail, for that player alone (`BezgelorWorld.Scripts.CrashedShipCaptains`).
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorWorld.Quest.MemoryStore
  alias BezgelorWorld.Scripts.CrashedShipCaptains

  for {quest, c} <- CrashedShipCaptains.captains() do
    test "#{quest}: he stands up at the talk, runs to the rail, and stays hidden where he cowered" do
      quest = unquote(quest)
      c = unquote(Macro.escape(c))
      {zone, guid} = aboard(quest, [0, 0, 0, 0], c.at)
      [waiting] = Enum.filter(creatures_of(zone, c.waits, c.at, 5.0), &(&1.entity.creature_id == c.waits))
      refute MapSet.member?(Instance.hidden_units(zone, guid), waiting.entity.guid)

      {:ok, _} = Instance.quest_command(zone, guid, {:step, quest, 1})
      assert [copy] = eventually(fn -> some(creatures_of(zone, c.stands, c.at, 5.0)) end, 5_000)
      assert copy.spawn_def.only_for == guid
      assert MapSet.member?(Instance.hidden_units(zone, guid), waiting.entity.guid)

      rail = List.last(c.upper)
      assert eventually(fn -> creatures_of(zone, c.stands, rail, 1.5) != [] end, 25_000)
    end

    test "#{quest}: on the lower deck he runs off, and is gone" do
      quest = unquote(quest)
      c = unquote(Macro.escape(c))
      {zone, guid} = aboard(quest, [1, 1, 1, 0], c.lower_at)
      {:ok, _} = Instance.quest_command(zone, guid, {:complete, quest})
      mine = fn -> for u <- creatures_of(zone, c.runs, c.lower_at, 100.0), u.spawn_def[:only_for] == guid, do: u end
      assert eventually(fn -> mine.() != [] end, 5_000)
      assert eventually(fn -> mine.() == [] end, 30_000)
    end
  end

  defp some([]), do: nil
  defp some(list), do: list

  defp aboard(quest, objectives, at) do
    id = 77_700 + System.unique_integer([:positive])
    MemoryStore.reset(id)
    on_exit(fn -> MemoryStore.reset(id) end)
    MemoryStore.save_quest(id, %{id: quest, state: 1, flags: 2, objectives: objectives, reset: nil})

    zone =
      start_zone(
        world_id: 1061,
        instance_id: 868_000 + System.unique_integer([:positive]),
        scripts: [{:map, 1061, CrashedShipCaptains, nil}]
      )

    guid =
      enter(zone, connection(),
        id: id,
        position: at,
        character: [level: 48, faction_id: if(quest == 8823, do: 167, else: 166), race: 1],
        health: 5_000_000
      )

    collect_packets(300)
    {zone, guid}
  end
end
