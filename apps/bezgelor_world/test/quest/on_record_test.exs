defmodule BezgelorWorld.Quest.OnRecordTest do
  @moduledoc """
  On Record (7419, Malgrave; GitHub #3419, player reports 3787 and 3855): a click on a Protostar Formbot counted, and
  nothing asked the quiz. `Scripts.OnRecord` opens one of the client's yes/no windows at each talk, and the answer counts.
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorData.Store
  alias BezgelorProtocol.PacketReader
  alias BezgelorWorld.Quest.MemoryStore
  alias BezgelorWorld.Scripts.OnRecord

  @moduletag timeout: 300_000

  @formbot 35_876
  @at {1690.143, -819.499, 2904.679}
  @started 3
  @cancelled 2
  @yes 1
  @no 0

  setup do
    id = 74_190 + System.unique_integer([:positive])
    MemoryStore.reset(id)
    on_exit(fn -> MemoryStore.reset(id) end)

    zone =
      start_zone(
        world_id: 1061,
        instance_id: 864_000 + System.unique_integer([:positive]),
        scripts: [{:map, :all, OnRecord, nil}],
        load_timeout: 240_000
      )

    MemoryStore.save_quest(id, %{id: 7419, state: 1, flags: 2, objectives: [0, 0], reset: nil})
    {x, y, z} = @at
    player = enter(zone, connection(), id: id, position: {x + 1.5, y, z}, character: [level: 44])
    [formbot] = creatures_of(zone, @formbot, @at, 60.0)
    {:ok, id: id, zone: zone, player: player, formbot: formbot.entity.guid}
  end

  defp quest(id), do: get_in(MemoryStore.dump(id), [:quests, 7419])

  defp talk(%{zone: zone, player: player, formbot: formbot}),
    do: Instance.entity_interact(zone, player, formbot)

  defp window(spell4_id) do
    {:ok, cast_id, _} =
      spell4_id |> await_spell_start(5_000) |> PacketReader.new() |> PacketReader.read_uint32()

    cast_id
  end

  defp answer(%{zone: zone, player: player}, cast_id, answer) do
    Instance.client_side_interaction(zone, player, cast_id, @started)
    Instance.client_side_interaction(zone, player, cast_id, answer)
  end

  defp said(zone), do: for({_, {:say, _, {:text_id, id}}} <- actions(zone), do: id)
  defp calls(zone), do: for({_, {:talking_head, _, id}} <- actions(zone), do: id)

  test "the questions are the client's yes/no windows" do
    for {{spell4_id, _, _}, csi} <- Enum.zip(OnRecord.questions(), 477..480) do
      {:ok, spell4} = Store.get(:spells, spell4_id)

      assert %{id: ^csi, interactionType: 4} =
               BezgelorWorld.Zone.ClientSideInteractions.row(spell4)
    end
  end

  test "one Formbot asks four questions, one a talk, and every answer counts",
       %{zone: zone, id: id} = c do
    for {{{spell4_id, _, _}, answer}, n} <-
          Enum.with_index(Enum.zip(OnRecord.questions(), [@yes, @no, @yes, @no])) do
      talk(c)
      cast_id = window(spell4_id)
      assert %{state: 1, objectives: [_, ^n]} = quest(id)
      answer(c, cast_id, answer)
      assert eventually(fn -> match?(%{objectives: [_, m]} when m == n + 1, quest(id)) end, 3_000)
    end

    assert said(zone) == [326_881, 326_903, 326_908, 326_995]
    assert calls(zone) == [3562]
    assert %{state: 2} = quest(id)

    # Done: the Formbot asks nothing more.
    talk(c)
    refute_packet(:server_spell_start, 1_000)
    assert script_errors(zone) == []
  end

  test "a click, a cancelled window and an answer from far away do not count",
       %{zone: zone, id: id} = c do
    [{first, _, _} | _] = OnRecord.questions()

    Instance.activate_unit(zone, c.player, c.formbot, :plain)
    Instance.client_side_interaction(zone, c.player, window(first), @cancelled)
    _ = Instance.info(zone)
    assert %{objectives: [_, 0]} = quest(id)

    talk(c)
    cast_id = window(first)
    # A second press leaves the open window alone.
    talk(c)
    refute_packet(:server_spell_start, 1_000)
    {x, y, z} = @at
    Instance.player_moved(zone, c.player, {x + 20.0, y, z}, nil)
    answer(c, cast_id, @no)
    _ = Instance.info(zone)
    assert %{objectives: [_, 0]} = quest(id)
    assert said(zone) == []
    assert script_errors(zone) == []
  end
end
