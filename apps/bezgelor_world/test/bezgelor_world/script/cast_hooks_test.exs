defmodule BezgelorWorld.Script.CastHooksTest.Spawner do
  @moduledoc false
  use BezgelorWorld.Script

  @impl true
  def on_signal(:spawn, {id, at}, _ctx), do: [{:spawn, id, at, tag: :boss}]
  def on_signal(_name, _data, _ctx), do: :ok
end

defmodule BezgelorWorld.Script.CastHooksTest.Recorder do
  @moduledoc false
  use BezgelorWorld.Script

  @impl true
  def on_load(_ctx), do: {[], %{events: []}}

  @impl true
  def on_signal(:cast, spell, _ctx), do: [{:cast, :self, spell, :self}]
  def on_signal(:armor, n, _ctx), do: [{:set_interrupt_armor, :self, n}]
  def on_signal(_name, _data, _ctx), do: :ok

  @impl true
  def on_spell_hit(spell, hit, ctx), do: note(ctx, {:hit, spell, hit})

  @impl true
  def on_cast_completed(spell, hit, ctx), do: note(ctx, {:completed, spell, hit})

  @impl true
  def on_interrupted(spells, ctx), do: note(ctx, {:interrupted, spells})

  defp note(ctx, event), do: {[], %{state(ctx) | events: state(ctx).events ++ [event]}}
end

defmodule BezgelorWorld.Script.CastHooksTest do
  @moduledoc """
  The creature cast hooks in a real zone: `on_spell_hit` for every execution of a cast
  (every phase of a Multiphase spell, the first at 0 ms), `on_cast_completed` once, when the
  cast ran to its end, and `on_interrupted` instead of it when crowd control got through
  (#287: a script that read the first hit as "completed" could never be interrupted).
  """
  use BezgelorWorld.ScriptCase, async: false

  import BezgelorWorld.CombatCase, only: [cast: 4, ahead: 3]

  alias BezgelorWorld.Script.CastHooksTest.{Recorder, Spawner}

  # A level 3 Yeti (Famished Boreal Snowstalker), as in the runtime tests.
  @yeti 11_441
  @kick 38_017
  # Power Surge: Multiphase, seven phases 0.5 s apart, the first at 0 ms.
  @power_surge 43_011
  @phases 7

  defp boss_zone do
    zone = start_zone(scripts: [{:map, :all, Spawner, nil}, {:creature, [@yeti], Recorder, nil}])
    player = enter(zone, connection(), position: {0.0, 0.0, 0.0}, health: 10_000_000)
    :ok = trigger(zone, "Spawner", :on_signal, [:spawn, {@yeti, {5.0, 0.0, 5.0}}])
    [yeti | _] = eventually(fn -> creatures_of(zone, @yeti, {5.0, 0.0, 5.0}) end, 2_000)
    guid = yeti.entity.guid
    assert eventually(fn -> Enum.any?(script_list(zone), &(&1.name == "Recorder" and &1.owner == guid)) end, 1_000)
    {zone, player, guid}
  end

  defp events(zone, guid) do
    %{id: id} = Enum.find(script_list(zone), &(&1.name == "Recorder" and &1.owner == guid))
    {:ok, %{events: events}} = Instance.scripts(zone, {:state, id})
    events
  end

  defp recorder(zone, guid, name, data) do
    %{id: id} = Enum.find(script_list(zone), &(&1.name == "Recorder" and &1.owner == guid))
    Instance.scripts(zone, {:trigger, id, :on_signal, [name, data]})
  end

  defp hits(events), do: Enum.count(events, &match?({:hit, @power_surge, _}, &1))
  defp completions(events), do: Enum.count(events, &match?({:completed, @power_surge, _}, &1))

  test "a Multiphase cast: on_spell_hit in every phase, the first at once; on_cast_completed once, at the end" do
    {zone, _player, guid} = boss_zone()
    recorder(zone, guid, :cast, @power_surge)

    # Phase 0 runs the moment the cast starts; a second one has run by the time the bar is
    # half way. Nothing has completed.
    assert eventually(fn -> hits(events(zone, guid)) >= 1 end, 1_000)
    Process.sleep(1_200)
    mid = events(zone, guid)
    assert hits(mid) in 2..5
    assert completions(mid) == 0
    refute Enum.any?(mid, &match?({:interrupted, _}, &1))

    # The seventh phase, 3.0 s in, completes it, after its hit.
    assert eventually(fn -> completions(events(zone, guid)) == 1 end, 4_000)
    done = events(zone, guid)
    assert hits(done) == @phases
    # No targets: a creature's self-cast with no telegraph takes AoE targets round it only
    # for the spells Spell.Caster opts in (Blade-Wind's Shock); the rule for every such
    # spell waits for a survey (1.1.6).
    assert List.last(done) == {:completed, @power_surge, []}
    assert Enum.count(done, &match?({:interrupted, _}, &1)) == 0

    # And no second completion later.
    Process.sleep(600)
    assert completions(events(zone, guid)) == 1
    assert script_errors(zone) == []
  end

  test "an interrupt that gets through mid-cast: on_interrupted, no more hits, never on_cast_completed" do
    {zone, player, guid} = boss_zone()
    recorder(zone, guid, :armor, 0)
    recorder(zone, guid, :cast, @power_surge)
    assert eventually(fn -> hits(events(zone, guid)) >= 1 end, 1_000)

    # The player two metres from it, facing it, Kicks it (Knockdown) with no armor left.
    {bx, by, bz} = Instance.get_creature(zone, guid).entity.position
    {dx, _, dz} = ahead({0.0, 0.0, 0.0}, 0.0, 2.0)
    Instance.player_moved(zone, player, {bx - dx, by, bz - dz}, {0.0, 0.0, 0.0})
    Process.sleep(700)
    cast(zone, player, @kick, guid)

    assert eventually(fn -> Enum.any?(events(zone, guid), &match?({:interrupted, [@power_surge]}, &1)) end, 2_000)
    hits_at_interrupt = hits(events(zone, guid))
    assert hits_at_interrupt < @phases

    # Past the end of the bar: no further phase, no completion.
    Process.sleep(3_200)
    events = events(zone, guid)
    assert completions(events) == 0
    assert hits(events) == hits_at_interrupt
    assert script_errors(zone) == []
  end
end
