defmodule BezgelorWorld.Zone.FinalShowdownTest do
  @moduledoc """
  The Final Showdown (3930, First Strike Mine, Algoroc), player reports 160, 534, 924, 1092, 1309: the Strange
  Lever (Creature2 17463) opened nothing, and the chamber's and the lair's steps (6570, 6571) completed at the
  quest's marker in the mine instead, so nobody reached Morek Throg.

  Now the Explorer Door (17462, captured on map prop 884629) stands shut and either lever opens it
  (`BezgelorWorld.Scripts.ExplorerDoor`); Morek Throg's Lair In (14032) and Out (17855) are portals a player
  walks into; and the two steps count in the chamber and in the lair.
  """
  use BezgelorWorld.ScriptCase, async: false

  require Logger

  alias BezgelorWorld.{Instances, TransportShips}
  alias BezgelorWorld.Quest.{Info, MemoryStore, ObjectiveRules}
  alias BezgelorWorld.Scripts.ExplorerDoor
  alias BezgelorWorld.Zone.{Instance, PortalPads}

  @quest 3930
  @door 17_462
  @lever_out_side 17_463
  @lever_in_side 20_371
  @lair_in 14_032
  @lair_out 17_855

  @door_at {3928.715, -1030.101, -3845.225}
  @lever_at {3939.661, -1043.147, -3836.998}
  @far_lever_at {3917.497, -1042.901, -3851.123}
  # WorldLocation2 27102 (the way into the lair, in the chamber) and 28425 (the way out, in the lair).
  @lair_in_at {3766.905, -1080.987, -3971.733}
  @lair_out_at {3777.5, -1130.8, -4176.0}
  # Where each portal puts a player: WorldLocation2 28399 (lair) and 13038 (chamber).
  @in_lair {3729.3, -1130.2, -4177.6}
  @in_chamber {3776.3, -1080.8, -3957.5}
  # Case F1 step 6: `/c teleport coordinates 3765.5 -1130.8 -4176 51`, 12 m from the way out.
  @step6 {3765.5, -1130.8, -4176.0}
  # WorldLocation2 27095 (the chamber) and 19618 (the quest's marker in the mine).
  @chamber {3781.11, -1080.738, -3929.22}
  @mine_marker {3981.5, -1044.8, -3882.4}

  setup do
    id = 75_000 + System.unique_integer([:positive])
    MemoryStore.reset(id)
    on_exit(fn -> MemoryStore.reset(id) end)
    {:ok, id: id}
  end

  defp accepted(id, objectives) do
    MemoryStore.save_quest(id, %{
      id: @quest,
      state: 1,
      flags: 2,
      objectives: objectives,
      reset: nil
    })
  end

  defp mine(id, at) do
    zone =
      start_zone(
        world_id: 51,
        instance_id: 850_000 + System.unique_integer([:positive]),
        scripts: [{:map, :all, ExplorerDoor, nil}]
      )

    guid =
      enter(zone, connection(), id: id, position: at, character: [level: 12], health: 1_000_000)

    collect_packets(200)
    {zone, guid}
  end

  defp unit(zone, creature_id, at) do
    assert [%{entity: %{guid: guid}}] = creatures_of(zone, creature_id, at, 3.0)
    guid
  end

  defp open?(zone, door), do: Instance.get_creature(zone, door)[:door_open] == true

  test "the Explorer Door stands shut on its map prop, and the lever opens it", %{id: id} do
    accepted(id, [0, 0, 0, 0])
    {zone, guid} = mine(id, {3937.5, -1044.9, -3840.0})

    door = unit(zone, @door, @door_at)
    assert Instance.get_creature(zone, door).spawn_def[:active_prop_id] == 884_629
    refute open?(zone, door)

    Instance.activate_unit(zone, guid, unit(zone, @lever_out_side, @lever_at))
    assert eventually(fn -> open?(zone, door) end, 8_000)
    # a real door: nobody is moved
    refute_receive {:teleport_to, _}, 500
    progressed = fn -> hd(get_in(MemoryStore.dump(id), [:quests, @quest, :objectives])) == 1 end
    assert eventually(progressed, 4_000)
  end

  test "the lever on the chamber side opens it too", %{id: id} do
    accepted(id, [1, 1, 1, 1])
    {zone, guid} = mine(id, {3915.0, -1044.0, -3852.0})
    door = unit(zone, @door, @door_at)

    Instance.activate_unit(zone, guid, unit(zone, @lever_in_side, @far_lever_at))
    assert eventually(fn -> open?(zone, door) end, 8_000)
  end

  test "the script is bound to Algoroc" do
    assert {ExplorerDoor, nil} in BezgelorWorld.Script.Registry.lookup(:map, 51)

    assert ExplorerDoor.open_ms() == 60_000
  end

  # Owner's decision (2026-12-06): the door shuts about a minute after the player passes it (retail probably shut
  # it behind the player; its delay is not known, so 60 s is our choice), not 10 minutes after the last lever use.
  test "a lever use starts the door's close timer at 60 seconds", %{id: id} do
    accepted(id, [0, 0, 0, 0])
    {zone, guid} = mine(id, {3937.5, -1044.9, -3840.0})
    door = unit(zone, @door, @door_at)

    Instance.activate_unit(zone, guid, unit(zone, @lever_out_side, @lever_at))
    assert eventually(fn -> open?(zone, door) end, 8_000)

    left = close_timer_left(zone)

    assert is_integer(left) and left > 50_000 and left <= 60_000,
           "close timer: #{inspect(left)} ms left"
  end

  test "with no other lever use the door shuts when its timer fires", %{id: id} do
    accepted(id, [0, 0, 0, 0])
    {zone, guid} = mine(id, {3937.5, -1044.9, -3840.0})
    door = unit(zone, @door, @door_at)
    hold_timers(zone, script(zone, "ExplorerDoor").id)

    Instance.activate_unit(zone, guid, unit(zone, @lever_out_side, @lever_at))
    assert eventually(fn -> open?(zone, door) end, 8_000)

    trigger(zone, "ExplorerDoor", :on_timer, [:close, 1])
    assert eventually(fn -> not open?(zone, door) end, 3_000)
  end

  # A player who comes back up from the chamber after the hand-in finds the door shut: the lever on the chamber
  # side opens it again, with the quest done, for another 60 s (an earlier use's timer no longer shuts it).
  test "after it has shut, the chamber-side lever opens it again for another 60 seconds", %{
    id: id
  } do
    MemoryStore.complete_quest(id, %{
      id: @quest,
      state: 3,
      flags: 0,
      objectives: [1, 1, 1, 1],
      reset: nil
    })

    {zone, guid} = mine(id, {3915.0, -1044.0, -3852.0})
    door = unit(zone, @door, @door_at)
    lever = unit(zone, @lever_in_side, @far_lever_at)

    Instance.activate_unit(zone, guid, lever)
    assert eventually(fn -> open?(zone, door) end, 8_000)
    trigger(zone, "ExplorerDoor", :on_timer, [:close, 1])
    assert eventually(fn -> not open?(zone, door) end, 3_000)

    Instance.activate_unit(zone, guid, lever)
    assert eventually(fn -> open?(zone, door) end, 8_000)
    left = close_timer_left(zone)

    assert is_integer(left) and left > 50_000 and left <= 60_000,
           "close timer: #{inspect(left)} ms left"

    trigger(zone, "ExplorerDoor", :on_timer, [:close, 1])
    Process.sleep(300)
    assert open?(zone, door)

    trigger(zone, "ExplorerDoor", :on_timer, [:close, 2])
    assert eventually(fn -> not open?(zone, door) end, 3_000)
  end

  test "the lair's two portals are walked into and travel between the chamber and the lair" do
    for portal <- [@lair_in, @lair_out], do: assert(PortalPads.walk_in?(portal), "#{portal}")

    assert {:ok, %{direction: :travel, to: lair}} = Instances.portal(@lair_in)
    assert {:ok, %{direction: :travel, to: chamber}} = Instances.portal(@lair_out)
    assert lair.world_id == 51 and chamber.world_id == 51
    assert dist(lair.position, @in_lair) < 0.1
    assert dist(chamber.position, @in_chamber) < 0.1

    # not in the ships' table: those are clicked
    refute Map.has_key?(TransportShips.all(), @lair_in)
    refute Map.has_key?(TransportShips.all(), @lair_out)
    # arriving does not set off the portal one came out by
    assert dist(lair.position, @lair_out_at) > 10.0
    assert dist(chamber.position, @lair_in_at) > 10.0
  end

  test "walking into the way in takes a player on the quest into the lair", %{id: id} do
    accepted(id, [1, 1, 0, 0])
    {x, y, z} = @lair_in_at
    {zone, guid} = mine(id, {x, y, z + 12.0})
    portal = unit(zone, @lair_in, @lair_in_at)

    Instance.player_moved(zone, guid, {x, y, z + 6.0}, nil)
    refute_receive {:connection_message, {:use_portal, _}}, 300
    Instance.player_moved(zone, guid, @lair_in_at, nil)
    assert_receive {:connection_message, {:use_portal, ^portal}}, 3_000
  end

  # Retest A19 step 3 (build 707cff5a): "portal does nothing". The trigger is 0.5 m round the portal's centre
  # and a walking client reports its position a step at a time, so a player who walks through the portal
  # seldom reports a position inside it: the step from one report to the next crosses it.
  test "walking through the way in fires though no reported position is inside it", %{id: id} do
    accepted(id, [1, 1, 0, 0])
    {x, y, z} = @lair_in_at
    {zone, guid} = mine(id, {x, y, z + 12.0})
    portal = unit(zone, @lair_in, @lair_in_at)

    Instance.player_moved(zone, guid, {x, y, z + 6.0}, nil)
    Instance.player_moved(zone, guid, {x + 0.2, y, z + 1.5}, nil)
    refute_receive {:connection_message, {:use_portal, _}}, 300
    Instance.player_moved(zone, guid, {x - 0.2, y, z - 1.5}, nil)
    assert_receive {:connection_message, {:use_portal, ^portal}}, 3_000
  end

  # Retest F1, round 2 (build 3a0eb616, 12-06 14:35-14:37): "step 5 & 7: Portal doesn't work". Both steps came
  # after an in-world teleport (`/c teleport location 13038`, `/c teleport coordinates ...`), and no `[Portal]`
  # line was logged at either; in round 1 the way in fired after a full world change (13:35:35). The in-world
  # teleport is not the cause: walked through the middle after one, the way in fires.
  test "after an in-world teleport to the chamber, walking through the way in fires", %{id: id} do
    accepted(id, [1, 1, 0, 0])
    {zone, guid} = mine(id, {3937.5, -1044.9, -3840.0})
    portal = unit(zone, @lair_in, @lair_in_at)
    Instance.player_relocated(zone, guid, @in_chamber, {0.0, 0.0, 0.0})

    walk(zone, guid, @in_chamber, @lair_in_at, 0.0)
    assert_receive {:connection_message, {:use_portal, ^portal}}, 3_000
  end

  # The trigger was 0.5 m round the centre (half the hit radius of model 3160): a player who walks through the
  # portal he sees 1 m to one side of its centre passed it by, at step 5 as at step 7. Walked 1 m off centre,
  # each now fires (case F1 steps 4-5 and 6-7, from the case's own arrival points).
  test "walking through the way in 1 m off its centre, from where the case puts you, fires", %{
    id: id
  } do
    accepted(id, [1, 1, 0, 0])
    {zone, guid} = mine(id, {3937.5, -1044.9, -3840.0})
    portal = unit(zone, @lair_in, @lair_in_at)
    Instance.player_relocated(zone, guid, @in_chamber, {0.0, 0.0, 0.0})

    walk(zone, guid, @in_chamber, @lair_in_at, 1.0)
    assert_receive {:connection_message, {:use_portal, ^portal}}, 3_000
  end

  test "walking through the way out 1 m off its centre, from the case's step 6, fires", %{id: id} do
    {zone, guid} = mine(id, {3937.5, -1044.9, -3840.0})
    portal = unit(zone, @lair_out, @lair_out_at)
    Instance.player_relocated(zone, guid, @step6, {0.0, 0.0, 0.0})

    walk(zone, guid, @step6, @lair_out_at, 1.0)
    assert_receive {:connection_message, {:use_portal, ^portal}}, 3_000
  end

  test "the two lair portals take a trigger as wide as the portal drawn, 1.5 m round its centre" do
    assert PortalPads.radius_of(@lair_in) == 1.5
    assert PortalPads.radius_of(@lair_out) == 1.5
  end

  test "a step that passes near a walk-in portal without using it is logged with its distance", %{
    id: id
  } do
    {x, y, z} = @lair_out_at
    {zone, guid} = mine(id, {x - 12.0, y, z + 2.5})
    previous = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: previous) end)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        Instance.player_moved(zone, guid, {x - 1.0, y, z + 2.5}, nil)
        Instance.player_moved(zone, guid, {x + 1.0, y, z + 2.5}, nil)
        _ = Instance.info(zone)
      end)

    refute_receive {:connection_message, {:use_portal, _}}, 300
    assert log =~ "passes portal 17855"
    assert log =~ "2.5 m from its centre (trigger 1.5 m)"
  end

  test "walking past the way in, outside its trigger, does nothing", %{id: id} do
    accepted(id, [1, 1, 0, 0])
    {x, y, z} = @lair_in_at
    {zone, guid} = mine(id, {x + 2.0, y, z + 12.0})

    Instance.player_moved(zone, guid, {x + 2.0, y, z + 6.0}, nil)
    Instance.player_moved(zone, guid, {x + 2.0, y, z + 1.5}, nil)
    Instance.player_moved(zone, guid, {x + 2.0, y, z - 1.5}, nil)
    refute_receive {:connection_message, {:use_portal, _}}, 500
  end

  test "walking out of the portal one arrived in does not fire it", %{id: id} do
    accepted(id, [1, 1, 0, 0])
    {x, y, z} = @lair_in_at
    {zone, guid} = mine(id, {x, y, z})

    Instance.player_moved(zone, guid, {x, y, z + 0.1}, nil)
    Instance.player_moved(zone, guid, {x, y, z - 3.0}, nil)
    Instance.player_moved(zone, guid, {x, y, z - 6.0}, nil)
    refute_receive {:connection_message, {:use_portal, _}}, 500
  end

  test "without the quest the way in is not in view and does nothing", %{id: id} do
    {x, y, z} = @lair_in_at
    {zone, guid} = mine(id, {x, y, z + 12.0})

    Instance.player_moved(zone, guid, {x, y, z + 6.0}, nil)
    Instance.player_moved(zone, guid, @lair_in_at, nil)
    refute_receive {:connection_message, {:use_portal, _}}, 500
  end

  test "walking into the way out takes anyone back to the chamber", %{id: id} do
    {x, y, z} = @lair_out_at
    {zone, guid} = mine(id, {x - 12.0, y, z})
    portal = unit(zone, @lair_out, @lair_out_at)

    Instance.player_moved(zone, guid, {x - 6.0, y, z}, nil)
    Instance.player_moved(zone, guid, @lair_out_at, nil)
    assert_receive {:connection_message, {:use_portal, ^portal}}, 3_000
  end

  test "meeting Judge Kain counts in the chamber and entering the lair counts in the lair, not in the mine" do
    {:ok, info} = Info.get(@quest)
    [meet, enter] = for want <- [6570, 6571], do: Enum.find(info.objectives, &(&1.id == want))

    assert ObjectiveRules.at_location?(meet, 51, @chamber)
    refute ObjectiveRules.at_location?(meet, 51, @mine_marker)
    assert ObjectiveRules.at_location?(enter, 51, @in_lair)
    refute ObjectiveRules.at_location?(enter, 51, @mine_marker)
    refute ObjectiveRules.at_location?(enter, 51, @lair_in_at)
  end

  # Walks from `from` to `to` in 1.5 m steps (a running client's report interval, about), `off` metres to the
  # side of the straight line, and on 3 m beyond.
  defp walk(zone, guid, {fx, fy, fz} = from, {tx, ty, tz} = to, off) do
    d = dist(from, to)
    {ux, uz} = {(tx - fx) / d, (tz - fz) / d}
    {sx, sz} = {-uz * off, ux * off}

    for i <- 1..trunc((d + 3.0) / 1.5) do
      f = i * 1.5 / d

      Instance.player_moved(
        zone,
        guid,
        {fx + (tx - fx) * f + sx, fy + (ty - fy) * f, fz + (tz - fz) * f + sz},
        nil
      )
    end
  end

  # The milliseconds left on the door script's running close timer (nil: none running).
  defp close_timer_left({world_id, instance_id} = zone) do
    %{id: sid} = script(zone, "ExplorerDoor")
    state = :sys.get_state(Instance.via_tuple(world_id, instance_id))
    scripts = BezgelorWorld.Zone.ScriptHooks.scripts(state)

    with key when key != nil <- BezgelorWorld.Zone.Scripts.key_from_id(scripts, sid),
         {ref, _token} <- BezgelorWorld.Zone.Scripts.get(scripts, key).timers[:close],
         left when is_integer(left) <- Process.read_timer(ref),
         do: left,
         else: (_ -> nil)
  end

  defp dist({ax, ay, az}, {bx, by, bz}),
    do: :math.sqrt((ax - bx) ** 2 + (ay - by) ** 2 + (az - bz) ** 2)
end
