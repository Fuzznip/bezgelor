defmodule BezgelorWorld.Shiphand.LeftBehindTest do
  @moduledoc """
  An expedition that moves its group from place to place does it once, as a phase begins, and no way leads on foot
  from one place to the next. A player who enters the map at a place the group has left (woken at the Holo-Crypt,
  which is the instance's start; `/c stuck`; a late join) is taken after them, or the next step that gathers the
  group waits for ever: The Gauntlet's shuttle after the flight to the Proving Ground (issue 2720).
  """
  use BezgelorWorld.ScriptCase, async: false
  import BezgelorWorld.ShiphandHelpers

  alias BezgelorWorld.HoloCrypt
  alias BezgelorWorld.Scripts.{DeepSpaceExploration, RageLogic, TheGauntlet}

  # Longer than the wait before a player is taken along (2 s).
  @no_move_ms 3_500

  defp start_of(world) do
    %{position: position} = BezgelorData.Instances.start(BezgelorData.Instances.for_world(world))
    position
  end

  defp near?(%{position: at}, wl),
    do: assert(BezgelorWorld.Script.Context.distance(at, wl(wl)) < 2.0)

  defp gauntlet do
    zone = shiphand_zone(TheGauntlet, TheGauntlet.Event, 446)
    player = enter_sturdy(zone, connection(), position: start_of(2183), id: 7_701)
    assert eventually(fn -> event(zone, 446) end, 3_000)
    {zone, player}
  end

  # The flight has taken the group to the Proving Ground.
  defp flown do
    {zone, player} = gauntlet()
    advance(zone, 446, 1821)
    await_status(zone, 446, 1818, :active)
    move(zone, player, wl(38_909))
    await_status(zone, 446, 1818, :succeeded)
    there = await_teleport()
    near?(there, 38_910)
    move(zone, player, there.position)
    await_status(zone, 446, 1819, :succeeded)
    {zone, player}
  end

  # The zone sees a world change into the same instance as the player leaving and entering again.
  defp again(zone, player, position) do
    assert {:ok, _entity, _spells} = Instance.transfer_out(zone, player, true)
    assert ^player = enter_sturdy(zone, connection(), position: position, id: 7_701)
  end

  test "The Gauntlet: a player who dies after the flight wakes at the shuttle and is taken to the Proving Ground" do
    {zone, player} = flown()

    # Every objective done or none: the Holo-Crypt of this place is its start, the shuttle.
    shuttle = start_of(2183)
    dead = %{world_id: 2183, position: wl(38_910)}
    assert {:ok, %{position: ^shuttle}, _} = HoloCrypt.instance(dead, fn _ -> true end)

    assert {:ok, :killed} = Instance.death_admin(zone, player, :kill)
    assert {:ok, :revived} = Instance.death_admin(zone, player, :revive)
    again(zone, player, shuttle)
    near?(await_teleport(5_000), 38_910)
    assert script_errors(zone) == []
  end

  test "The Gauntlet: a player who joins after the flight is taken to the Proving Ground" do
    {zone, _player} = flown()
    enter_sturdy(zone, connection(), position: start_of(2183), id: 7_702)
    near?(await_teleport(5_000), 38_910)
    assert script_errors(zone) == []
  end

  test "The Gauntlet: nobody is moved before the flight, nor from the arena after it" do
    {zone, _player} = gauntlet()
    enter_sturdy(zone, connection(), position: start_of(2183), id: 7_702)
    refute_receive {:teleport_to, _}, @no_move_ms

    {zone, player} = flown()
    # The Main Event, 307 m from the Proving Ground's arrival: they can walk from there.
    again(zone, player, wl(39_109))
    refute_receive {:teleport_to, _}, @no_move_ms
  end

  test "Rage Logic: a player who wakes on the Positron is taken to the asteroid" do
    zone = shiphand_zone(RageLogic, RageLogic.Event, 214)
    player = enter_sturdy(zone, connection(), position: start_of(1627), id: 7_701)
    assert eventually(fn -> event(zone, 213) end, 3_000)
    refute_receive {:teleport_to, _}, @no_move_ms

    advance(zone, 213, 781)
    near?(await_teleport(10_000), 24_756)
    again(zone, player, start_of(1627))
    near?(await_teleport(5_000), 24_756)
    assert script_errors(zone) == []
  end

  # The phase alone, without its steps.
  defp in_phase(zone, event, phase) do
    pid = GenServer.whereis({:via, Registry, {BezgelorWorld.ZoneRegistry, zone}})

    :sys.replace_state(pid, fn state ->
      pe = BezgelorWorld.Zone.PublicEvents.get(state)

      events = Map.update!(pe.events, event, &%{&1 | phase: phase})
      Map.put(state, :public_events, %{pe | events: events})
    end)
  end

  test "Deep Space Exploration: taken to where the group is; the end is where it began, so nobody is moved there" do
    zone = shiphand_zone(DeepSpaceExploration, DeepSpaceExploration.Event, 447)
    player = enter_sturdy(zone, connection(), position: start_of(2188), id: 7_701)
    assert eventually(fn -> event(zone, 447) end, 3_000)

    # Aboard the Steel Serpent: from the start and from the ship on end; not from its far side, 575 m off.
    in_phase(zone, 447, 6)
    again(zone, player, start_of(2188))
    near?(await_teleport(5_000), 39_172)
    again(zone, player, wl(39_183))
    near?(await_teleport(5_000), 39_172)
    again(zone, player, {-519.0, -88.0, -952.0})
    refute_receive {:teleport_to, _}, @no_move_ms

    in_phase(zone, 447, 11)
    again(zone, player, start_of(2188))
    refute_receive {:teleport_to, _}, @no_move_ms
    assert script_errors(zone) == []
  end
end
