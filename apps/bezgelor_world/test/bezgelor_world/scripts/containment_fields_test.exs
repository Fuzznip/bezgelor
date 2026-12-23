defmodule BezgelorWorld.Scripts.ContainmentFieldsTest do
  @moduledoc """
  GitHub #3228 (player report 3654): the Eldan Circuits of "Power Corrupts" (8600) did not lower the containment
  fields round Megawatt and Gigawatt, and what stood behind a field could be pulled through it. The fields (entity
  type 4 on a map prop) were never spawned, and no script heard the circuits (`BezgelorWorld.Scripts.ContainmentFields`).
  """
  use BezgelorWorld.ScriptCase, async: false

  import Bitwise

  alias BezgelorProtocol.PacketReader
  alias BezgelorWorld.CreatureViewers
  alias BezgelorWorld.Quest.MemoryStore
  alias BezgelorWorld.Scripts.ContainmentFields
  alias BezgelorWorld.Scripts.ContainmentFields.Lines

  @script "ContainmentFields"
  @npc_say 20

  # {field, its middle, its map prop, who it holds, {switch, where}}
  @captured [
    {51_768, {-943.8, -831.51, -4016.41}, 712_968_998_740, {51_559, {-943.69, -829.64, -4016.43}},
     {51_758, {-990.19, -831.16, -4062.56}}},
    {51_770, {-1102.68, -831.51, -4175.23}, 588_414_947_156, {51_771, {-1103.0, -829.68, -4176.07}},
     {51_765, {-1056.77, -831.16, -4129.12}}}
  ]

  defp visit({x, y, z}) do
    id = 73_600 + System.unique_integer([:positive])
    MemoryStore.reset(id)
    on_exit(fn -> MemoryStore.reset(id) end)

    zone =
      start_zone(
        world_id: 1061,
        instance_id: 873_600 + System.unique_integer([:positive]),
        scripts: [{:map, :all, ContainmentFields, nil}, {:creature, [51_559, 51_771], Lines, nil}],
        load_timeout: 240_000
      )

    # The script's own clocks stand still: the tests fire them.
    hold_timers(zone, script(zone, @script).id)
    conn = connection()
    guid = enter(zone, conn, id: id, position: {x + 1.0, y, z}, health: 1_000_000, character: [level: 50])
    collect_packets(200)
    {zone, guid, conn}
  end

  defp unit(zone, creature_id, at) do
    assert [%{entity: %{guid: guid}}] = creatures_of(zone, creature_id, at, 1.0)
    guid
  end

  defp open?(zone, field), do: Instance.get_creature(zone, field)[:door_open] == true
  defp held?(zone, creature), do: Instance.get_creature(zone, creature)[:script_flags][:untargetable] == true
  defp health(zone, creature), do: Instance.get_creature(zone, creature).entity.health
  defp in_combat?(zone, creature), do: Instance.get_creature(zone, creature).ai.state == :combat

  defp use_switch(zone, player, switch, field) do
    Instance.activate_unit(zone, player, switch)
    assert eventually(fn -> open?(zone, field) end, 8_000)
  end

  # Wait for the packet of `opcode` that gives `unit` this value (its second field, `bits` wide). The packets are read
  # until it comes, not for a set time: the client's parser may look at each of them first.
  defp await_unit(opcode, unit, value, bits) do
    {:ok, got, reader} = PacketReader.read_uint32(PacketReader.new(await_packet(opcode, 15_000)))
    {:ok, field, _} = PacketReader.read_bits(reader, bits)
    if {got, field} == {unit, value}, do: :ok, else: await_unit(opcode, unit, value, bits)
  end

  # The next line a unit speaks in a bubble; none of them is a line in the chat.
  defp await_line do
    receive do
      {:sent, :server_story_text_unit, data, :ok} ->
        {:ok, text_id, _} = PacketReader.read_uint32(PacketReader.new(data))
        text_id

      {:sent, opcode, data, verdict} ->
        assert verdict == :ok
        # (ServerChat starts with its channel, 14 bits)
        if opcode == :server_chat, do: refute(match?({:ok, @npc_say, _}, PacketReader.read_bits(PacketReader.new(data), 14)))
        await_line()
    after
      15_000 -> flunk("no line was spoken")
    end
  end

  for {{field, middle, prop, {held, held_at}, {switch, switch_at}}, n} <- Enum.with_index(@captured) do
    test "switch #{switch} lowers field #{field} for the fight with #{held}, and the field comes back" do
      {field_id, middle, held_id, held_at, switch_id, switch_at} =
        unquote(Macro.escape({field, middle, held, held_at, switch, switch_at}))

      {zone, player, conn} = visit(switch_at)
      field = unit(zone, field_id, middle)
      held = unit(zone, held_id, held_at)
      switch = unit(zone, switch_id, switch_at)
      {other_id, other_middle, _, {other_held_id, other_held_at}, _} = Enum.at(@captured, 1 - unquote(n))
      other_field = unit(zone, other_id, other_middle)
      other_held = unit(zone, other_held_id, other_held_at)

      # What a client in view of both is sent.
      for unit <- [field, switch] do
        CreatureViewers.add(unit, conn)
        on_exit(fn -> CreatureViewers.remove(unit, conn) end)
      end

      # Shut on its map prop, and what it holds takes no damage and fights nobody.
      assert Instance.get_creature(zone, field).spawn_def[:active_prop_id] == unquote(prop)
      refute open?(zone, field)
      assert held?(zone, held)
      full = health(zone, held)
      assert {:error, :invulnerable} = damage(zone, held, player, 500)
      assert health(zone, held) == full
      refute in_combat?(zone, held)

      use_switch(zone, player, switch, field)
      # The field drops, the lamps turn (State1 both) and the switch is not offered.
      await_unit(:server_entity_stand_state, field, 4, 4)
      await_unit(:server_entity_stand_state, switch, 4, 4)
      await_unit(:server_unit_in_use, switch, 1, 1)

      # An ordinary creature now; the other field still stands.
      refute Map.has_key?(Instance.get_creature(zone, held), :script_flags)
      refute open?(zone, other_field)
      assert held?(zone, other_held)

      trigger(zone, @script, :on_timer, [{:rearm, switch_id}, {1, switch, switch_at}])
      await_unit(:server_entity_stand_state, switch, 3, 4)
      await_unit(:server_unit_in_use, switch, 0, 1)
      assert open?(zone, field)

      trigger(zone, @script, :on_timer, [{:raise, switch_id}, 1])
      assert eventually(fn -> not open?(zone, field) and held?(zone, held) end, 3_000)
      assert {:error, :invulnerable} = damage(zone, held, player, 500)
    end
  end

  test "a field does not come back on a fight, on a player beside it or before the last use's time" do
    [{field_id, middle, _, {held_id, held_at}, {switch_id, switch_at}} | _] = @captured
    {zone, player, _conn} = visit(switch_at)
    field = unit(zone, field_id, middle)
    held = unit(zone, held_id, held_at)
    switch = unit(zone, switch_id, switch_at)
    raise_field = fn uses -> trigger(zone, @script, :on_timer, [{:raise, switch_id}, uses]) end

    use_switch(zone, player, switch, field)
    Instance.activate_unit(zone, player, switch)
    assert eventually(fn -> script_state(zone, @script).uses[switch_id] == 2 end, 8_000)
    raise_field.(1)
    assert open?(zone, field)

    # Beside the field.
    {x, y, z} = middle
    Instance.player_moved(zone, player, {x + ContainmentFields.clearance() - 1.0, y, z}, {0.0, 0.0, 0.0})
    raise_field.(2)
    assert open?(zone, field)

    # Away from it, but in the fight.
    assert {:ok, :damaged, _} = damage(zone, held, player, 10)
    assert eventually(fn -> in_combat?(zone, held) end, 3_000)
    Instance.player_moved(zone, player, {x + ContainmentFields.clearance() + 4.0, y, z}, {0.0, 0.0, 0.0})
    raise_field.(2)
    assert open?(zone, field)
    refute held?(zone, held)

    # Dead: the field comes back over its body, and holds its next incarnation.
    assert {:ok, :killed, _} = damage(zone, held, player, 100_000_000)
    raise_field.(2)
    refute open?(zone, field)
    assert held?(zone, held)
  end

  test "Megawatt and Gigawatt speak as the fight starts and as they die, in a bubble only" do
    for {field_id, middle, _, {held_id, held_at}, {switch_id, switch_at}} <- @captured do
      {zone, player, _conn} = visit(switch_at)
      held = unit(zone, held_id, held_at)
      use_switch(zone, player, unit(zone, switch_id, switch_at), unit(zone, field_id, middle))
      {x, y, z} = held_at
      Instance.player_moved(zone, player, {x + 3.0, y, z}, {0.0, 0.0, 0.0})
      collect_packets(200)

      assert {:ok, :damaged, _} = damage(zone, held, player, 10)
      assert await_line() in Lines.lines()[held_id].fight

      assert {:ok, :killed, _} = damage(zone, held, player, 100_000_000)
      death = Lines.lines()[held_id].death
      assert Enum.any?(actions(zone), &match?({"Lines", {:say, :self, {:line, ^death}}}, &1)), inspect(script_errors(zone))
      assert await_line() == death
    end
  end

  test "the lines are those of the creatures' Creature2ActionText rows" do
    for {id, %{fight: fight, death: death}} <- Lines.lines(), text <- [death | fight] do
      assert {:ok, line} = BezgelorData.get_text(text)
      assert byte_size(line) > 0, "#{id}: text #{text}"
    end
  end

  test "each switch's spell signals the units round it, and a circuit itself after its rearm time" do
    for %{switch: switch, rearm_ms: rearm} <- ContainmentFields.fields() do
      {:ok, %{spell4IdActivate00: spell}} = BezgelorData.Store.get_creature_full(switch)

      signals =
        for %{effectType: 81} = e <- BezgelorData.Store.get_spell4_effects(spell),
            do: {e.targetFlags &&& 3, Map.get(e, :delayTime) || 0}

      assert {1, 0} in signals
      if rearm, do: assert({2, rearm} in signals), else: refute(Enum.any?(signals, &(elem(&1, 1) > 0)))
    end
  end
end
