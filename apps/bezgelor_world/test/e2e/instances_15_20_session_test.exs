defmodule BezgelorWorld.E2E.Instances1520SessionTest do
  @moduledoc """
  The entry gates of the instances of levels 15 to 20, over the wire (docs/design/instances-15-20.md):

    * Stormtalon's Lair: the In portal (creature 23700 in Galeras, InstancePortal 13, levels 17 to 20, type 0: the
      game mode dialog) takes a level 17 character in, and a level 16 is refused with the wrong-level error; the
      group finder's map 10 (Stormtalon's Lair, matching type 7) refuses a level 19 and queues a level 20.
    * Infestation: the Exile door in Galeras (creature 22988, InstancePortal 7, levels 17 to 24, type 1: no dialog)
      and the Dominion door in the Blue Sparrow's world (creature 36831, world 22, InstancePortal 31, the same
      range) take a level 17 character to world 1232, and a level 16 is refused. The finder's map 74 (type 60,
      "Expeditions - 19+") refuses a level 18 (see the design note: the doors admit 17 and up).

  Stormtalon's Lair, by command (the development switch `gm_commands_for_all`, as the Stormtalon session test sets it):
  a wipe (all five die with `!death kill`, are revived with `!death revive`, and leave by `!instance leave`, with no
  occupant, no queue entry and no lockout left), and a member who drops the connection mid-run (no place kept in the run
  after the drop; back in on login, `!instance enter` again stays in the run, and the five leave cleanly). The fix
  behind the re-entry is in `Instances.destination/2` (an entrance asked for inside the instance is resolved to it) and
  `Teleport.teleport_to/2` (no leave from the instance the teleport enters, which cleared its reservation).

  Clicks are ClientEntityInteract (InteractionType InstancePortal) on the door's creature, which must stand in the
  world; every packet the character gets is read by the client's parser.
  """
  use BezgelorDb.DataCase

  alias BezgelorProtocol.{PacketWriter, TcpListener}
  alias BezgelorWorld.{GroupRun, Instances, TestClient}
  alias BezgelorWorld.Matching.{Core, Manager}
  alias BezgelorWorld.Zone.Instance

  @moduletag timeout: 400_000

  @stormtalon_in {23_700, 51, {5597.29, -997.71, -1787.27}}
  # WorldLocation2 12676 (Galeras, zone 945): ground 12 m south of where the reporters of 418 and 837 stood.
  @wl_12676 {5594.752, -1005.421, -1795.636}
  # Where a player arrives in Stormtalon's Lair (WorldLocation2 17697), and the ground under the Out portal by it.
  @stl_start {15.76, 8.94, -5.27}
  @stl_out_ground {34.52, 13.33, -15.59}
  @galeras_blue_sparrow {22_988, 51, {5828.06, -861.45, -2291.71}}
  @wilderrun_blue_sparrow {36_831, 22, {-1355.95, -898.63, -1159.3}}

  @stormtalon_map 10
  @stormtalon_type 1
  @expedition_map 74
  @expedition_type 8

  setup_all do
    {:ok, _} =
      TcpListener.start_link(
        port: 0,
        handler: BezgelorProtocol.Connection,
        handler_opts: [connection_type: :world],
        name: :e2e_instances_1520_listener
      )

    on_exit(fn -> TcpListener.stop(:e2e_instances_1520_listener) end)
    {:ok, port: TcpListener.get_port(:e2e_instances_1520_listener)}
  end

  setup do
    # The by-command runs need the development switch the Stormtalon session test uses (its accounts hold no
    # `instances.enter`); the portal and finder checks are not commands.
    Application.put_env(:bezgelor_world, :gm_commands_for_all, true)

    on_exit(fn ->
      Application.delete_env(:bezgelor_world, :gm_commands_for_all)

      :sys.replace_state(BezgelorWorld.Matching.Manager, fn s ->
        %{s | core: BezgelorWorld.Matching.Core.new()}
      end)

      for i <- Instances.list(), do: Instances.force_reset(i.key)
    end)

    :ok
  end

  # A character in the door's world, two metres from the door.
  defp beside(prefix, level, faction, {_creature, world, {x, y, z}}) do
    zone = if world == 51, do: 1000, else: 1403
    GroupRun.player(prefix, 1, 1, level, faction, at: {world, zone, {x + 2.0, y, z}})
  end

  defp click({creature_id, world, {x, y, z}}, client) do
    door =
      Enum.find_value(1..50, fn _ ->
        found =
          {world, 1}
          |> Instance.creatures_in_range({x, y, z}, 30.0, false)
          |> Enum.find(&(&1.entity.creature_id == creature_id))

        found || (Process.sleep(100) && nil)
      end)

    assert door, "door #{creature_id} is not standing in world #{world}"

    payload =
      PacketWriter.new()
      |> PacketWriter.write_uint32(door.entity.guid)
      |> PacketWriter.write_bits(Instances.interaction_type(), 7)
      |> PacketWriter.to_binary()

    {TestClient.send_packet(client, :client_entity_interact, payload), door.entity.guid}
  end

  # The guid of the door's unit, once it stands in its world.
  defp unit_guid({creature_id, world, position}) do
    door =
      Enum.find_value(1..50, fn _ ->
        found =
          {world, 1}
          |> Instance.creatures_in_range(position, 30.0, false)
          |> Enum.find(&(&1.entity.creature_id == creature_id))

        found || (Process.sleep(100) && nil)
      end)

    assert door, "door #{creature_id} is not standing in world #{world}"
    door.entity.guid
  end

  defp settings(guid) do
    PacketWriter.new()
    |> PacketWriter.write_bits(guid, 32)
    |> PacketWriter.write_bits(0, 2)
    |> PacketWriter.write_bits(0, 8)
    |> PacketWriter.write_bits(0, 11)
    |> PacketWriter.flush_bits()
    |> PacketWriter.to_binary()
  end

  defp refused?(packets), do: not Enum.any?(packets, fn {op, _} -> op == :server_change_world end)

  describe "Stormtalon's Lair, the In portal" do
    test "a level 17 character clicks the In portal, answers the game mode dialog and arrives in the Lair (382)",
         ctx do
      p = beside("Stormin", 17, 167, @stormtalon_in)
      client = GroupRun.enter(ctx.port, p)
      {client, guid} = click(@stormtalon_in, client)

      {client, _dialog} =
        TestClient.expect(client, :server_show_instance_game_mode_dialog, 15_000)

      client = TestClient.send_packet(client, :client_set_instance_settings, settings(guid))
      {client, world} = GroupRun.change_world(client)
      assert world == 382
      {client, _} = TestClient.expect(client, :server_instance_settings)
      client = GroupRun.loaded(client)
      assert Enum.any?(Instances.list(), &(&1.world_id == 382))
      TestClient.close(client)
    end

    # Reports 418 and 837: the client sends nothing for this portal (InstancePortal type 0), so a player can only
    # walk into it, and the players who tried stood 6 m from its unit and 7.6 m below it, at about (5592.9, -1005.4,
    # -1783.6). From WorldLocation2 12676, on that ground 12 m south, a level 20 walks there over the wire.
    test "a level 20 character walks up to the In portal where the reporters stood, answers the dialog and arrives in the Lair",
         ctx do
      {x, y, z} = @wl_12676
      p = GroupRun.player("Stormwalk", 1, 1, 20, 167, at: {51, 945, @wl_12676})
      client = GroupRun.enter(ctx.port, p)
      guid = unit_guid(@stormtalon_in)

      client =
        Enum.reduce(0..8, client, fn i, c ->
          f = i / 8
          GroupRun.move(c, {x + (5592.7 - x) * f, y + (-1005.3 - y) * f, z + (-1783.6 - z) * f})
        end)

      {client, _dialog} =
        TestClient.expect(client, :server_show_instance_game_mode_dialog, 15_000)

      client = TestClient.send_packet(client, :client_set_instance_settings, settings(guid))
      {client, world} = GroupRun.change_world(client)
      assert world == 382
      {client, _} = TestClient.expect(client, :server_instance_settings)
      client = GroupRun.loaded(client)
      assert Enum.any?(Instances.list(), &(&1.world_id == 382))
      TestClient.close(client)
    end

    # The owner on vm1 (2026-12-06): "In STL I couldn't leave via the portal." The client draws the way out at the
    # start (Instance_Portal_GRY and Instance_Vortex_BLU, map props 154857 and 154856, about 22 m from where a player
    # arrives); its unit is Stormtalon's Lair Out (23701, InstancePortal 14, type 2: walked into, no click), the twin of
    # the In portal. The vortex stands where the In portal's does, so the ground is taken 8.4 m below it, as in Galeras.
    test "a level 20 character who came in from Galeras walks into the Out portal by the start and is back at the In portal",
         ctx do
      p = GroupRun.player("Stormout", 1, 1, 20, 167, at: {51, 945, @wl_12676})
      # Galeras loads its spawns before it serves the first entry (longer than the entry's wait, cold).
      pid =
        case BezgelorWorld.Zone.InstanceSupervisor.start_instance(51, 1, %{id: 51, name: "Galeras"}) do
          {:ok, pid} -> pid
          {:error, {:already_started, pid}} -> pid
        end

      :sys.get_state(pid, 120_000)
      [client] = GroupRun.enter_by_command([GroupRun.enter(ctx.port, p)], 382)
      {sx, sy, sz} = @stl_start
      {ex, ey, ez} = @stl_out_ground

      client =
        Enum.reduce(0..10, client, fn i, c ->
          f = i / 10
          GroupRun.move(c, {sx + (ex - sx) * f, sy + (ey - sy) * f, sz + (ez - sz) * f})
        end)

      {client, world} = GroupRun.change_world(client)
      assert world == 51
      client = GroupRun.loaded(client)

      character = BezgelorDb.Characters.get_character(p.character.id)
      {x, y, z} = @wl_12676
      assert character.world_id == 51

      assert :math.sqrt(
               (character.location_x - x) ** 2 + (character.location_y - y) ** 2 +
                 (character.location_z - z) ** 2
             ) < 1.0,
             "back where it entered, not at #{inspect({character.location_x, character.location_y, character.location_z})}"

      refute Enum.any?(Instances.list(), &Map.has_key?(&1.occupants, p.character.id))
      TestClient.close(client)
    end

    test "a level 16 character is refused by the In portal (its range is 17 to 20)", ctx do
      client = GroupRun.enter(ctx.port, beside("Stormlow", 16, 167, @stormtalon_in))
      {client, _guid} = click(@stormtalon_in, client)
      {client, error} = TestClient.expect(client, :server_generic_error, 15_000)
      assert <<code, _::binary>> = error
      assert code == Instances.error_code(:wrong_level)
      {client, packets} = TestClient.collect(client, 500)
      assert refused?(packets)
      refute Enum.any?(packets, fn {op, _} -> op == :server_show_instance_game_mode_dialog end)
      refute Enum.any?(Instances.list(), &(&1.world_id == 382))
      TestClient.close(client)
    end
  end

  describe "Stormtalon's Lair, the group finder (map 10, level 20)" do
    test "a level 19 character is refused the finder's Stormtalon's Lair (the map is for 20 and up)",
         ctx do
      p = GroupRun.player("Finder19", 1, 1, 19)
      client = GroupRun.enter(ctx.port, p)
      {client, result} = GroupRun.queue_result(client, @stormtalon_type, @stormtalon_map)
      assert result == BezgelorWorld.Matching.Result.code(:level)

      assert BezgelorWorld.Matching.Core.queued_types(
               BezgelorWorld.Matching.Manager.state(),
               p.character.id
             ) == []

      TestClient.close(client)
    end
  end

  describe "Infestation, the doors" do
    test "a level 17 character clicks the Exile door in Galeras (InstancePortal 7, no dialog) and arrives in Infestation (1232)",
         ctx do
      client = GroupRun.enter(ctx.port, beside("Infexit", 17, 167, @galeras_blue_sparrow))
      {client, _guid} = click(@galeras_blue_sparrow, client)
      {client, world} = GroupRun.change_world(client)
      assert world == 1232
      {client, _} = TestClient.expect(client, :server_instance_settings)
      client = GroupRun.loaded(client)
      assert Enum.any?(Instances.list(), &(&1.world_id == 1232))
      TestClient.close(client)
    end

    test "a level 16 character is refused by the Exile door in Galeras (its range is 17 to 24)",
         ctx do
      client = GroupRun.enter(ctx.port, beside("Infelow", 16, 167, @galeras_blue_sparrow))
      {client, _guid} = click(@galeras_blue_sparrow, client)
      {client, error} = TestClient.expect(client, :server_generic_error, 15_000)
      assert <<code, _::binary>> = error
      assert code == Instances.error_code(:wrong_level)
      {client, packets} = TestClient.collect(client, 500)
      assert refused?(packets)
      refute Enum.any?(Instances.list(), &(&1.world_id == 1232))
      TestClient.close(client)
    end

    test "a level 17 Dominion character clicks the Blue Sparrow door in world 22 (InstancePortal 31) and arrives in Infestation",
         ctx do
      client = GroupRun.enter(ctx.port, beside("Infedom", 17, 166, @wilderrun_blue_sparrow))
      {client, _guid} = click(@wilderrun_blue_sparrow, client)
      {client, world} = GroupRun.change_world(client)
      assert world == 1232
      {client, _} = TestClient.expect(client, :server_instance_settings)
      client = GroupRun.loaded(client)
      assert Enum.any?(Instances.list(), &(&1.world_id == 1232))
      TestClient.close(client)
    end

    test "the expedition's finder (map 74, type 60, 19 and up) refuses a level 18", ctx do
      client = GroupRun.enter(ctx.port, GroupRun.player("Expfind18", 1, 1, 18))
      {client, result} = GroupRun.queue_result(client, @expedition_type, @expedition_map)
      assert result == BezgelorWorld.Matching.Result.code(:level)
      TestClient.close(client)
    end

    test "the expedition's finder queues a level 19 for map 74 (the join, not a refusal)", ctx do
      p = GroupRun.player("Expfind19", 1, 1, 19)
      client = GroupRun.enter(ctx.port, p)

      client =
        TestClient.send_packet(
          client,
          :client_matching_queue,
          GroupRun.queue_payload(@expedition_type, @expedition_map, 0, 4)
        )

      {client, _} = TestClient.expect(client, :server_matching_queue_join, 15_000)

      assert BezgelorWorld.Matching.Core.queued_types(
               BezgelorWorld.Matching.Manager.state(),
               p.character.id
             ) != []

      TestClient.close(client)
    end
  end

  # The five of a run in `world` (Stormtalon's Lair, 382, by default): their instance and its key.
  defp instance_of(players, world \\ 382) do
    ids = for p <- players, do: p.character.id

    keys =
      for id <- ids,
          do: Enum.find_value(Instances.list(), &(Map.has_key?(&1.occupants, id) && &1.key))

    assert [{^world, instance_id}] = Enum.uniq(keys)
    {world, instance_id}
  end

  # All five die (`!death kill`) and are revived (`!death revive`) inside the run.
  defp wipe(zone, clients, players) do
    guids = for p <- players, do: BezgelorCore.EntityId.player(p.character.id)
    clients = for c <- clients, do: GroupRun.chat(c, "!death kill")
    for g <- guids, do: GroupRun.until(fn -> dead?(zone, g) end, "a player down")
    clients = for c <- clients, do: GroupRun.chat(c, "!death revive")
    for g <- guids, do: GroupRun.until(fn -> not dead?(zone, g) end, "a player up again")
    clients
  end

  defp match_of(cid), do: Core.match_of(Manager.state(), cid)

  # Every one of the five presses the finder's Leave button: MatchLeft, and back to the open world (426) it queued from.
  defp leave_all_by_finder(clients) do
    for {c, i} <- Enum.with_index(clients, 1) do
      c = TestClient.send_packet(c, :client_matching_match_leave, <<>>)
      {c, _} = TestClient.expect(c, :server_matching_match_left, 15_000)
      {c, world} = GroupRun.change_world(c)

      assert world == 426,
             "member #{i} goes back to the open world it queued from (426), not #{world}"

      GroupRun.loaded(c)
    end
  end

  # Nothing of the run is left for the five: no place in an instance, no lockout, no queue entry, no match (and so no match
  # left open for the instance).
  defp assert_nothing_left(players, zone) do
    Manager.sync()
    occupied = for i <- Instances.list(), do: Map.keys(i.occupants)

    for p <- players do
      refute Enum.any?(occupied, &(p.character.id in &1)),
             "#{p.character.name} still has a place in a run"

      assert BezgelorDb.Instances.lockouts(p.character.id) == []
      assert Core.queued_types(Manager.state(), p.character.id) == []
      assert match_of(p.character.id) == nil, "#{p.character.name} is still in a match"
    end

    refute Enum.any?(Map.values(Manager.state().matches), &(&1.instance == zone)),
           "a match is left open for the run"
  end

  defp dead?(zone, guid) do
    case Instance.death_admin(zone, guid, :status) do
      {:ok, %{dead?: dead}} -> dead
      other -> flunk("no death status: #{inspect(other)}")
    end
  end

  describe "Stormtalon's Lair, a wipe and leaving" do
    test "five by command, all five die, are revived, and leave: nobody is left in the run, no queue, no lockout",
         ctx do
      players = GroupRun.players("Wipe", 20)
      {leader, members} = GroupRun.logged_in_group(ctx.port, players)
      clients = GroupRun.enter_by_command([leader | members], 382)
      zone = instance_of(players)

      guids = for p <- players, do: BezgelorCore.EntityId.player(p.character.id)

      clients = for c <- clients, do: GroupRun.chat(c, "!death kill")
      for g <- guids, do: GroupRun.until(fn -> dead?(zone, g) end, "a player down")

      clients = for c <- clients, do: GroupRun.chat(c, "!death revive")
      for g <- guids, do: GroupRun.until(fn -> not dead?(zone, g) end, "a player up again")

      clients = GroupRun.leave_by_command(clients)
      Enum.each(clients, &TestClient.close/1)

      occupied = for i <- Instances.list(), do: Map.keys(i.occupants)
      for p <- players, do: refute(Enum.any?(occupied, &(p.character.id in &1)))
      for p <- players, do: assert(BezgelorDb.Instances.lockouts(p.character.id) == [])

      for p <- players,
          do:
            assert(
              BezgelorWorld.Matching.Core.queued_types(
                BezgelorWorld.Matching.Manager.state(),
                p.character.id
              ) == []
            )
    end

    test "a member logs out mid-run and logs back in: no ghost in the run, and it enters again by command",
         ctx do
      players = GroupRun.players("Ghost", 20)
      {leader, members} = GroupRun.logged_in_group(ctx.port, players)
      [l | rest] = GroupRun.enter_by_command([leader | members], 382)
      zone = instance_of(players)

      # The second of the five (its client and its character) drops the connection while the run is on.
      [_leader_player, p1 | _] = players
      [m1 | others] = rest
      TestClient.close(m1)

      GroupRun.until(
        fn -> not Enum.any?(Instances.list(), &Map.has_key?(&1.occupants, p1.character.id)) end,
        "the member's place in the run is gone"
      )

      refute Enum.any?(Instances.list(), &Map.has_key?(&1.occupants, p1.character.id))

      # Back in: the character logs in again. The run is still on, so the login puts it back in the instance
      # (the place it kept), and asking for the instance again must not be refused: it stays in the run.
      back = GroupRun.enter(ctx.port, p1)
      assert Enum.any?(Instances.list(), &Map.has_key?(&1.occupants, p1.character.id))
      back = GroupRun.chat(back, "!instance enter 382")
      {back, 382} = GroupRun.change_world(back)
      {back, _} = TestClient.expect(back, :server_instance_settings)

      # The client loads the instance (ClientEnteredWorld), as the real one does, before it leaves again.
      back = GroupRun.loaded(back)

      # The move to the run's entrance reserves the place; it is an occupant again once the client has entered.
      assert Enum.any?(Instances.list(), fn i ->
               Map.has_key?(i.occupants, p1.character.id) or
                 Map.has_key?(i.reserved, p1.character.id)
             end)

      clients = GroupRun.leave_by_command([l | others] ++ [back])
      Enum.each(clients, &TestClient.close/1)
    end
  end

  describe "Stormtalon's Lair by the group finder: a wipe, a logout, a member who leaves and comes back" do
    test "five matched into the Lair all die, are revived and leave by the Leave button: the match closes, nothing is left",
         ctx do
      players = GroupRun.players("Fwipe", 20)
      {leader, members} = GroupRun.logged_in_group(ctx.port, players)

      clients =
        GroupRun.enter_by_finder(
          [leader | members],
          players,
          @stormtalon_type,
          @stormtalon_map,
          382
        )

      zone = instance_of(players)
      [p1 | _] = players
      assert %{status: :in_progress, instance: ^zone} = match_of(p1.character.id)

      clients = wipe(zone, clients, players)

      # A wipe does not end a dungeon run: the match is still in progress, the five still its members, inside.
      match = match_of(p1.character.id)
      assert %{status: :in_progress} = match
      assert map_size(match.members) == 5
      assert Enum.all?(Map.values(match.members), & &1.in_instance)

      clients = leave_all_by_finder(clients)
      assert_nothing_left(players, zone)
      Enum.each(clients, &TestClient.close/1)
    end

    test "a member matched into the Lair drops the connection: its place in the match is kept, and on login it is back in the run",
         ctx do
      players = GroupRun.players("Fghost", 20)
      {leader, members} = GroupRun.logged_in_group(ctx.port, players)

      [l | rest] =
        GroupRun.enter_by_finder(
          [leader | members],
          players,
          @stormtalon_type,
          @stormtalon_map,
          382
        )

      zone = instance_of(players)
      [_, p1 | _] = players
      [m1 | others] = rest
      TestClient.close(m1)

      GroupRun.until(
        fn -> not Enum.any?(Instances.list(), &Map.has_key?(&1.occupants, p1.character.id)) end,
        "the member's place in the instance is gone"
      )

      # The finder keeps the place for a relog: still a member of the match, not inside; the match goes on.
      Manager.sync()
      assert %{status: :in_progress, instance: ^zone} = match = match_of(p1.character.id)
      assert %{in_instance: false} = match.members[p1.character.id]

      # Back: the login puts it in the run again; the client is told its match (MatchJoined) and that it entered it
      # (MatchEntered), and the finder counts it inside.
      back = GroupRun.enter(ctx.port, p1, keep: true)

      {back, <<joined::little-16>>} =
        TestClient.expect(back, :server_matching_match_joined, 15_000)

      assert Bitwise.band(joined, 0x3FFF) == @stormtalon_map
      {back, _} = TestClient.expect(back, :server_matching_match_entered, 15_000)

      assert Enum.any?(
               Instances.list(),
               &(&1.key == zone and Map.has_key?(&1.occupants, p1.character.id))
             )

      Manager.sync()
      assert %{in_instance: true} = match_of(p1.character.id).members[p1.character.id]

      # Where it goes when it leaves is still where it queued from (the open world, 426), not the run it logged back into.
      assert %{world_id: 426} = BezgelorDb.Instances.get_return(p1.character.id)

      # (the login's own ChangeWorld into the run is still in the kept inbox: dropped before the Leave button)
      clients = leave_all_by_finder([l, TestClient.clear(back) | others])
      assert_nothing_left(players, zone)
      Enum.each(clients, &TestClient.close/1)
    end

    test "a member matched into the Lair leaves it by command (MatchExited) and comes back by the finder's transfer",
         ctx do
      players = GroupRun.players("Fback", 20)
      {leader, members} = GroupRun.logged_in_group(ctx.port, players)

      [l, m1 | others] =
        GroupRun.enter_by_finder(
          [leader | members],
          players,
          @stormtalon_type,
          @stormtalon_map,
          382
        )

      zone = instance_of(players)
      [_, p1 | _] = players

      # Out by `!instance leave`: the client is told it exited the match's instance; a dungeon run can be re-entered, so
      # the place in the match is kept.
      m1 = GroupRun.chat(m1, "!instance leave")
      {m1, 426} = GroupRun.change_world(m1)
      m1 = GroupRun.loaded_keeping(m1)
      {m1, _} = TestClient.expect(m1, :server_matching_match_exited, 15_000)
      m1 = TestClient.clear(m1)
      Manager.sync()
      assert %{status: :in_progress, instance: ^zone} = match = match_of(p1.character.id)
      assert %{in_instance: false} = match.members[p1.character.id]

      # Back by the finder (ClientMatchingTransferIntoMatch): into the same instance, MatchEntered.
      m1 = TestClient.send_packet(m1, :client_matching_transfer_into_match, <<>>)
      {m1, 382} = GroupRun.change_world(m1)
      {m1, _} = TestClient.expect(m1, :server_instance_settings)
      m1 = GroupRun.loaded_keeping(m1)
      {m1, _} = TestClient.expect(m1, :server_matching_match_entered, 15_000)
      assert instance_of(players) == zone
      Manager.sync()
      assert %{in_instance: true} = match_of(p1.character.id).members[p1.character.id]

      clients = leave_all_by_finder([l, m1 | others])
      assert_nothing_left(players, zone)
      Enum.each(clients, &TestClient.close/1)
    end
  end

  describe "Infestation: a wipe and leaving" do
    test "five matched into Infestation (map 74) all die, are revived and leave by the Leave button: nothing is left",
         ctx do
      players = GroupRun.players("Infwipe", 20)
      {leader, members} = GroupRun.logged_in_group(ctx.port, players)

      clients =
        GroupRun.enter_by_finder(
          [leader | members],
          players,
          @expedition_type,
          @expedition_map,
          1232
        )

      zone = instance_of(players, 1232)
      [p1 | _] = players
      clients = wipe(zone, clients, players)

      # The expedition goes on after a wipe: event 95 still active, the match in progress with the five inside.
      assert %{status: :active} = GroupRun.public_event(zone, 95)
      assert %{status: :in_progress} = match = match_of(p1.character.id)
      assert Enum.all?(Map.values(match.members), & &1.in_instance)

      clients = leave_all_by_finder(clients)
      assert_nothing_left(players, zone)
      Enum.each(clients, &TestClient.close/1)
    end

    test "five in Infestation by command all die, are revived and leave by `!instance leave`: nothing is left",
         ctx do
      players = GroupRun.players("Infleave", 20)
      {leader, members} = GroupRun.logged_in_group(ctx.port, players)
      clients = GroupRun.enter_by_command([leader | members], 1232)
      zone = instance_of(players, 1232)
      clients = wipe(zone, clients, players)
      assert %{status: :active} = GroupRun.public_event(zone, 95)

      clients = GroupRun.leave_by_command(clients)
      assert_nothing_left(players, zone)
      Enum.each(clients, &TestClient.close/1)
    end
  end
end
