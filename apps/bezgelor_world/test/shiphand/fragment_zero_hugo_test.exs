defmodule BezgelorWorld.Shiphand.FragmentZeroHugoTest do
  @moduledoc """
  They Came from Fragment Zero!: "Search inside the Life-Overseer's Creche for Captain Hugo" (objective 4443) is done by
  being inside the Creche, so that the Life-Overseer's defeat (4444) counts and Captain Hugo (4445) can be freed.

  Report 2912 (GitHub #2439): the Life-Overseer was dead, the player stood 7 m from Hugo, and nothing could be done with him.
  4443 counted only within 5 m of its WorldLocation2 48680, a 1 m marker 36 m before the Life-Overseer. A group that passed it
  by killed him with 4444 closed, and 4445 never opened.
  """
  use BezgelorWorld.ScriptCase, async: false
  import BezgelorWorld.ShiphandHelpers

  alias BezgelorWorld.Scripts.FragmentZero

  @event 680
  @life_overseer 67_522
  @hugo 67_961
  # WorldZone 4623 "Life-Overseer's Creche", the parent of its rooms 4632-4635.
  @creche 4623
  @search_marker 48_680
  @report_position {9_596.3, -817.0, -6_518.2}

  # The run up to the Creche's airlock (4418 done at 48657), the earlier steps advanced (not what is tested here).
  defp to_the_creche do
    zone = shiphand_zone(FragmentZero, FragmentZero.Event, @event)
    player = enter_sturdy(zone, connection(), position: wl(48_725), character: [level: 8])
    flush()
    assert eventually(fn -> event(zone, @event) end, 3_000)

    for id <- [4397, 4422, 4425], do: advance(zone, @event, id, 8)
    await_status(zone, @event, 4426, :active)
    move(zone, player, wl(48_711))
    await_status(zone, @event, 4426, :succeeded)

    for wing <- [[4421, 4423, 4449, 4450, 4424, 4427], [4429, 4420, 4417, 4432]] do
      for id <- wing, do: advance(zone, @event, id)
      await_status(zone, @event, List.last(wing), :succeeded)
    end

    move(zone, player, wl(48_657))
    await_status(zone, @event, 4418, :succeeded)
    await_status(zone, @event, 4430, :active)
    assert eventually(fn -> alive_of(zone, @life_overseer) == 1 end, 10_000)
    {zone, player}
  end

  # Through the Creche's rooms to the Life-Overseer as the client reports them, by the client's own markers in them, never
  # within the 5 m of the search's marker.
  defp past_the_marker(zone, player) do
    for {room, marker} <- [
          {4633, 48_713},
          {4633, 48_530},
          {4634, 48_664},
          {4634, 48_531},
          {4635, 48_663}
        ] do
      assert distance(wl(marker), wl(@search_marker)) > 15.0
      Instance.zone_entered(zone, player, room)
      move(zone, player, wl(marker))
      Process.sleep(1_200)
    end
  end

  test "a group that passes the marker by defeats the Life-Overseer and frees Captain Hugo" do
    {zone, player} = to_the_creche()
    past_the_marker(zone, player)
    await_status(zone, @event, 4443, :succeeded, 5_000)
    assert %{status: :active} = objective(zone, @event, 4444)

    kill_all(zone, [@life_overseer])
    await_status(zone, @event, 4444, :succeeded, 5_000)
    await_status(zone, @event, 4445, :active, 5_000)

    # From where the player of the report stood, over to Hugo and the use of him.
    move(zone, player, @report_position)
    [hugo] = creatures_of(zone, @hugo, @report_position, 20.0)
    move(zone, player, hugo.entity.position)
    Process.sleep(200)
    flush()
    Instance.activate_unit(zone, player, hugo.entity.guid, :cast, 1)
    await_status(zone, @event, 4445, :succeeded, 6_000)
    await_status(zone, @event, 4446, :active, 5_000)
  end

  test "the search counts in any room of the Creche: they are all WorldZone 4623's" do
    assert BezgelorWorld.PublicEvent.Definitions.get(@event).enter_zones[4443] == @creche

    for room <- 4632..4635 do
      assert {:ok, %{parent_zone_id: @creche}} = BezgelorData.get_zone(room)
    end
  end

  test "control: before its step opens, being inside the Creche does nothing" do
    {zone, player} = to_the_creche()
    Instance.zone_entered(zone, player, 4635)
    move(zone, player, @report_position)
    Process.sleep(1_500)
    assert %{status: :inactive} = objective(zone, @event, 4443)
    assert %{status: :inactive} = objective(zone, @event, 4445)
  end

  defp distance({ax, ay, az}, {bx, by, bz}),
    do: :math.sqrt((ax - bx) ** 2 + (ay - by) ** 2 + (az - bz) ** 2)
end
