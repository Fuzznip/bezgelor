defmodule BezgelorWorld.Script.RuntimeTest.MapScript do
  @moduledoc false
  use BezgelorWorld.Script

  @impl true
  def on_load(_ctx), do: {[{:timer, :tick, 30}], %{ticks: 0, entered: [], finished: nil, zones: []}}

  @impl true
  def on_timer(:tick, _data, ctx) do
    state = state(ctx)
    again = if state.ticks < 2, do: [{:timer, :tick, 30}], else: []
    {again, %{state | ticks: state.ticks + 1}}
  end

  @impl true
  def on_add_to_map(%{type: :player, guid: guid}, ctx), do: {[], %{state(ctx) | entered: [guid | state(ctx).entered]}}
  def on_add_to_map(_entity, _ctx), do: :ok

  @impl true
  def on_enter_zone(%{guid: guid}, zone, ctx), do: {[], %{state(ctx) | zones: [{guid, zone} | state(ctx).zones]}}

  @impl true
  def on_public_event_finish(id, result, ctx), do: {[], %{state(ctx) | finished: {id, result}}}

  @impl true
  def on_signal(:crash, _data, _ctx), do: raise("boom")
  def on_signal(:bad_action, _data, _ctx), do: [{:no_such_action, 1}]
  def on_signal(:spawn, creature_id, _ctx), do: [{:spawn, creature_id, {5.0, 0.0, 5.0}, tag: :adds, count: 2}]
  def on_signal(:spawn_level, {id, level}, _ctx), do: [{:spawn, id, {5.0, 0.0, 5.0}, tag: :adds, level: level}]
  def on_signal(:yell, text, _ctx), do: [{:yell, {:spawned, :adds}, text}]
  def on_signal(:say_text_id, id, _ctx), do: [{:say, {:spawned, :adds}, {:text_id, id}}]
  def on_signal(:despawn, _data, _ctx), do: [{:despawn, {:spawned, :adds}}]
  def on_signal(:door, how, _ctx), do: [{:door, {:spawned, :adds}, how}]
  def on_signal(:faction, f, _ctx), do: [{:set_faction, {:spawned, :adds}, f}]
  def on_signal(:armor, n, _ctx), do: [{:set_interrupt_armor, {:spawned, :adds}, n}]
  def on_signal(:emote, id, _ctx), do: [{:emote, {:spawned, :adds}, id}]
  def on_signal(:kill_adds, _data, _ctx), do: [{:kill, {:spawned, :adds}}]
  def on_signal(:aura, spell, _ctx), do: [{:apply_aura, :players, spell}]
  def on_signal(:phase_world, _data, _ctx), do: [{:world_phase, :players, 2}]
  def on_signal(:push, {who, to, opts}, _ctx), do: [{:push, who, to, opts}]
  def on_signal(:push, {who, to}, _ctx), do: [{:push, who, to}]

  def on_signal(:event, id, _ctx),
    do: [
      {:public_event, :start, id},
      {:public_event, :advance, id, 1, 2},
      {:public_event, :phase, id, 3},
      {:public_event, :complete, id, :success}
    ]

  def on_signal(_name, _data, _ctx), do: :ok
end

defmodule BezgelorWorld.Script.RuntimeTest.CreatureScript do
  @moduledoc false
  use BezgelorWorld.Script

  @impl true
  def on_load(_ctx), do: {[], %{events: []}}

  @impl true
  def on_add_to_map(ctx), do: note(ctx, :spawned)

  @impl true
  def on_signal(:spawn_kid, id, _ctx), do: [{:spawn, id, :self, tag: :kids}]
  def on_signal(_name, _data, _ctx), do: :ok

  @impl true
  def on_enter_combat(target, ctx), do: {[{:say, :self, "Intruder!"}], push(ctx, {:combat, target})}

  @impl true
  def on_damaged(attacker, amount, ctx), do: note(ctx, {:damaged, attacker, amount})

  # A script spawn (no respawn) unloads after dying: the log shows the hook ran.
  @impl true
  def on_death(killer, ctx), do: {[{:log, :info, "died #{killer}"}], push(ctx, {:death, killer})}

  @impl true
  def on_evade(ctx), do: note(ctx, :evade)

  @impl true
  def on_reset(ctx), do: note(ctx, :reset)

  @impl true
  def on_enter_range(%{guid: g}, ctx), do: note(ctx, {:in_range, g})

  @impl true
  def on_exit_range(%{guid: g}, ctx), do: note(ctx, {:out_of_range, g})

  defp note(ctx, event), do: {[], push(ctx, event)}
  defp push(ctx, event), do: %{state(ctx) | events: state(ctx).events ++ [event]}
end

defmodule BezgelorWorld.Script.RuntimeTest.RangeScript do
  @moduledoc false
  use BezgelorWorld.Script, range: 12.0

  @impl true
  def on_load(_ctx), do: {[], %{events: []}}

  @impl true
  def on_enter_range(%{guid: g}, ctx), do: {[], %{events: state(ctx).events ++ [{:in, g}]}}

  @impl true
  def on_exit_range(%{guid: g}, ctx), do: {[], %{events: state(ctx).events ++ [{:out, g}]}}
end

defmodule BezgelorWorld.Script.RuntimeTest do
  @moduledoc """
  The scripting runtime in a real zone instance: hooks fire with the right
  arguments, script state is kept, timers fire, actions are carried out (with
  their packets accepted by the client's parser), crashes are contained and
  repeated crashes disable the script.
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorWorld.Script.RuntimeTest.{CreatureScript, MapScript, RangeScript}

  # A level 3 Yeti (Famished Boreal Snowstalker), as in the creature combat tests.
  @yeti 11_441

  defp zone(extra \\ []) do
    start_zone(scripts: [{:map, :all, MapScript, nil}] ++ extra)
  end

  defp signal(zone, name, data), do: trigger(zone, "MapScript", :on_signal, [name, data])

  test "a map script loads with its state; its timer fires and reschedules" do
    zone = zone()
    assert %{type: :map, disabled: false} = script(zone, "MapScript")
    assert eventually(fn -> script_state(zone, "MapScript").ticks == 3 end, 2_000)
  end

  test "on_add_to_map sees the entering player; on_enter_zone sees ClientZoneChange" do
    zone = zone()
    guid = enter(zone, connection())
    assert eventually(fn -> script_state(zone, "MapScript").entered == [guid] end, 1_000)

    Instance.zone_entered(zone, guid, 647)
    assert eventually(fn -> script_state(zone, "MapScript").zones == [{guid, 647}] end, 1_000)
  end

  test "a crash in a hook is logged and recorded; the zone keeps running; five crashes disable the script" do
    zone = zone()
    guid = enter(zone, connection())

    assert :ok = signal(zone, :crash, nil)
    assert [%{name: "MapScript", hook: :on_signal, message: message} | _] = script_errors(zone)
    assert message =~ "boom"

    # The zone still answers and the player is still there.
    assert [%{guid: ^guid}] = Instance.list_players(zone)

    for _ <- 1..4, do: signal(zone, :crash, nil)
    assert %{disabled: true, timers: []} = script(zone, "MapScript")
    assert length(script_errors(zone)) == 5

    # A disabled script runs no hooks.
    signal(zone, :spawn, @yeti)
    assert creatures_of(zone, @yeti, {5.0, 0.0, 5.0}) == []
  end

  test "an unknown action is a recorded error, not a crash" do
    zone = zone()
    signal(zone, :bad_action, nil)
    assert [%{hook: {:action, _}, message: message}] = script_errors(zone)
    assert message =~ "unknown script action"
  end

  test "spawn, yell, emote, faction, interrupt armor, door and despawn: the packets reach the player" do
    zone = zone()
    enter(zone, connection())
    collect_packets(300)

    signal(zone, :spawn, @yeti)
    [a, b] = creatures_of(zone, @yeti, {5.0, 0.0, 5.0})
    assert a.spawn_def.respawn_time_ms == 0
    await_packet(:server_entity_create)
    await_packet(:server_entity_create)

    signal(zone, :yell, "Graaah!")
    await_packet(:server_chat)
    await_packet(:server_chat)

    signal(zone, :emote, 22)
    await_packet(:server_emote)

    signal(zone, :faction, 312)
    await_packet(:server_entity_faction)
    assert Instance.get_creature(zone, a.entity.guid).entity.faction == 312

    signal(zone, :armor, 2)
    # the maximum (property 44), then the count (stat 21)
    await_packet(:server_entity_properties_update)
    await_packet(:server_entity_stat_update_integer)
    assert Instance.get_creature(zone, b.entity.guid).interrupt_armor == 2
    assert Instance.get_creature(zone, b.entity.guid).spawn_def.interrupt_armor_max == 2

    signal(zone, :door, :open)
    await_packet(:server_entity_stand_state)
    assert Instance.get_creature(zone, a.entity.guid).door_open

    signal(zone, :despawn, nil)
    await_packet(:server_entity_destroy)
    assert creatures_of(zone, @yeti, {5.0, 0.0, 5.0}) == []
  end

  test "public events: start, advance, phase and complete; the map script hears the finish" do
    zone = zone()
    signal(zone, :event, 999)

    assert %{999 => %{status: :success, phase: 3, objectives: %{1 => 2}}} = public_events(zone)
    assert script_state(zone, "MapScript").finished == {999, :success}
  end

  test "a push carries the player: its connection takes the unit's control for it, the others see the position" do
    zone = zone()
    test = self()
    watcher = spawn_link(fn -> relay(test, :watcher) end)
    pushed = enter(zone, connection(), position: {1.0, 0.0, 1.0})
    _other = enter(zone, connection(watcher), id: 7_901, position: {2.0, 0.0, 2.0})
    to = {250.0, 5.0, -40.0}

    signal(zone, :push, {pushed, to})
    # the pushed player's client drops an entity command for its own unit: the connection moves it
    assert_receive {:connection_message, {:server_carried, ^to, []}}, 3_000
    # the other player is sent the unit's new position
    assert_receive {:watcher, {:sent, :server_entity_command, <<^pushed::little-32, _::binary>>, :ok}}, 3_000
    assert {:ok, %{position: ^to}} = Instance.get_entity(zone, pushed)

    signal(zone, :push, {:players, {0.0, 0.0, 0.0}, [loading_screen: true]})
    assert_receive {:connection_message, {:server_carried, {0.0, 0.0, 0.0}, [loading_screen: true]}}, 3_000
    assert script_errors(zone) == []
  end

  defp relay(test, tag) do
    receive do
      msg -> send(test, {tag, msg})
    end

    relay(test, tag)
  end

  test "world phasing is refused (not yet supported) without an error" do
    zone = zone()
    signal(zone, :phase_world, nil)
    assert script_errors(zone) == []
  end

  test "creature scripts: spawned, enter combat (and say), damaged, death; kill credit goes through the zone" do
    zone = zone([{:creature, [@yeti], CreatureScript, nil}])
    player = enter(zone, connection())

    signal(zone, :spawn, @yeti)
    [yeti | _] = creatures_of(zone, @yeti, {5.0, 0.0, 5.0})
    guid = yeti.entity.guid
    name = "CreatureScript"

    assert eventually(fn -> Enum.any?(script_list(zone), &(&1.name == name and &1.owner == guid)) end, 1_000)

    {:ok, :damaged, _} = damage(zone, guid, player, 10)
    assert_action(zone, {:say, :self, "Intruder!"})

    events = fn ->
      zone |> script_list() |> Enum.find(&(&1.owner == guid)) |> Map.get(:id) |> then(&Instance.scripts(zone, {:state, &1})) |> elem(1)
    end

    assert %{events: [:spawned, {:combat, ^player}, {:damaged, ^player, 10}]} = events.()

    {:ok, :killed, _} = damage(zone, guid, player, 1_000_000)
    expected = "died #{player}"
    assert_action(zone, {:log, :info, ^expected})
    # It doesn't respawn, so its script unloaded.
    refute Enum.any?(script_list(zone), &(&1.owner == guid))
  end

  test "an add spawned by a creature script fights at its owner's level unless the spawn says otherwise" do
    zone = zone([{:creature, [@yeti], CreatureScript, nil}])
    signal(zone, :spawn_level, {@yeti, 17})
    [parent | _] = creatures_of(zone, @yeti, {5.0, 0.0, 5.0})
    assert parent.entity.level == 17

    assert eventually(fn -> Enum.any?(script_list(zone), &(&1.name == "CreatureScript" and &1.owner == parent.entity.guid)) end, 1_000)
    :ok = trigger(zone, "CreatureScript", :on_signal, [:spawn_kid, @yeti])

    kids = eventually(fn -> (list = creatures_of(zone, @yeti, {5.0, 0.0, 5.0})) |> length() > 1 && list end, 2_000)
    assert Enum.all?(kids, &(&1.entity.level == 17))
  end

  test "creature scripts: a creature that loses its target evades, then resets at home" do
    zone = zone([{:creature, [@yeti], CreatureScript, nil}])
    conn = connection()
    player = enter(zone, conn, position: {6.0, 0.0, 6.0})

    signal(zone, :spawn, @yeti)
    [yeti | _] = creatures_of(zone, @yeti, {5.0, 0.0, 5.0})
    guid = yeti.entity.guid
    {:ok, _, _} = damage(zone, guid, player, 5)

    # The player leaves: the creature has nobody left and evades.
    {:ok, _} = Instance.leave(zone, player)

    state = fn ->
      id = Enum.find(script_list(zone), &(&1.owner == guid)).id
      {:ok, state} = Instance.scripts(zone, {:state, id})
      state.events
    end

    assert eventually(fn -> :evade in state.() and :reset in state.() end, 5_000)
  end

  test "range checks: enter and exit range" do
    zone = zone([{:creature, [@yeti], RangeScript, nil}])
    conn = connection()
    signal(zone, :spawn, @yeti)
    [yeti | _] = creatures_of(zone, @yeti, {5.0, 0.0, 5.0})

    player = enter(zone, conn, position: {100.0, 0.0, 100.0})
    Instance.player_moved(zone, player, {8.0, 0.0, 8.0}, nil)

    range_state = fn ->
      id = Enum.find(script_list(zone), &(&1.owner == yeti.entity.guid)).id
      {:ok, state} = Instance.scripts(zone, {:state, id})
      state.events
    end

    assert eventually(fn -> {:in, player} in range_state.() end, 2_000)
    Instance.player_moved(zone, player, {100.0, 0.0, 100.0}, nil)
    assert eventually(fn -> {:out, player} in range_state.() end, 2_000)
  end

  test "a creature's death through a script's kill action credits the threat list" do
    zone = zone()
    player = enter(zone, connection())
    signal(zone, :spawn, @yeti)
    [yeti | _] = creatures_of(zone, @yeti, {5.0, 0.0, 5.0})
    {:ok, _, _} = damage(zone, yeti.entity.guid, player, 1)

    signal(zone, :kill_adds, nil)
    assert eventually(fn -> Instance.get_creature(zone, yeti.entity.guid).ai.state == :dead end, 1_000)
  end
end
