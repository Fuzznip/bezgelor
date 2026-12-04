defmodule BezgelorWorld.Travel.TrustChecksTest do
  @moduledoc """
  The server's checks on what the client claims, through the real handlers
  (the test process is the player's connection): movement speed and distance
  (`BezgelorProtocol.MovementCheck`) and the WorldZone worked out from the
  position (`BezgelorProtocol.WorldZone`), on a small world with a zone map the
  test writes.
  """
  use BezgelorDb.DataCase

  import ExUnit.CaptureLog

  alias BezgelorDb.{Accounts, Characters, Realms}
  alias BezgelorWorld.ZoneMapFixture, as: Fixture
  alias BezgelorProtocol.{Connection, MovementCheck, Teleport}
  alias BezgelorProtocol.Handler.{CharacterSelectHandler, EntityCommandHandler}
  alias BezgelorProtocol.Handler.{MovementControlAckHandler, WorldEntryHandler, ZoneChangeHandler}
  alias BezgelorWorld.DayOne.Wire
  alias BezgelorWorld.Zone.{Instance, InstanceSupervisor}

  # QuestTestIsland: a small real world with no creature spawns.
  @world 625
  @start {10.0, 20.0, 30.0}

  # WorldZones: 29 (top level) and its child 121; 647 elsewhere, a child of 596; 1234 unrelated.
  @west 29
  @subzone 121
  @east 647
  @east_parent 596
  @unrelated 1234

  @tmp Path.join(System.tmp_dir!(), "bezgelor_trust_checks_#{System.unique_integer([:positive])}")

  setup do
    # The zone map: grid 64, 64 (x and z 0..512); cell 0 (x 0..32) zone 29, cell 1
    # (x 32..64) zone 647.
    Fixture.write(@tmp, "QuestTestIsland", %{{64, 64} => %{0 => @west, 1 => @east}})
    previous_dir = Application.get_env(:bezgelor_data, :terrain_dir)
    previous_trust = Application.get_env(:bezgelor_protocol, :trust_checks)
    Application.put_env(:bezgelor_data, :terrain_dir, @tmp)

    {:ok, account} =
      Accounts.create_account(
        "trust#{System.unique_integer([:positive])}@test.com",
        "password123"
      )

    realm =
      List.first(Realms.list_realms()) ||
        elem(
          Realms.create_realm(%{
            name: "TrustRealm",
            address: "127.0.0.1",
            port: 24000,
            type: :pve
          }),
          1
        )

    {x, y, z} = @start

    {:ok, character} =
      Characters.create_character(account.id, %{
        realm_id: realm.id,
        name: "Trusttester#{System.unique_integer([:positive])}",
        sex: 0,
        race: 1,
        class: 1,
        faction_id: 167,
        world_id: @world,
        world_zone_id: 0,
        location_x: x,
        location_y: y,
        location_z: z
      })

    on_exit(fn ->
      InstanceSupervisor.stop_instance(@world, 1)
      restore(:bezgelor_data, :terrain_dir, previous_dir)
      restore(:bezgelor_protocol, :trust_checks, previous_trust)
      File.rm_rf!(@tmp)
    end)

    state = %Connection{
      connection_type: :world,
      state: :authenticated,
      buffer: <<>>,
      session_data: %{account_id: account.id}
    }

    {:ok, state: log_in(state, character)}
  end

  defp restore(app, key, nil), do: Application.delete_env(app, key)
  defp restore(app, key, value), do: Application.put_env(app, key, value)

  defp trust(opts), do: Application.put_env(:bezgelor_protocol, :trust_checks, opts)

  defp log_in(state, character) do
    {:reply_multi_world_encrypted, _packets, state} =
      CharacterSelectHandler.handle(<<character.id::little-64>>, state)

    {:reply_multi_world_encrypted, entry, state} = WorldEntryHandler.handle(<<>>, state)
    assert {:server_player_entered_world, _} = List.last(entry)
    state
  end

  defp move(state, position) do
    case EntityCommandHandler.handle(Wire.move(1, position), state) do
      {:ok, state} -> {:ok, state}
      {:reply_multi_world_encrypted, packets, state} -> {:rejected, packets, state}
    end
  end

  # Walk to `to` in steps of `step` m (each well inside the distance budget).
  defp walk(state, to, step \\ 1.0) do
    {fx, fy, fz} = state.session_data.entity.position
    {tx, ty, tz} = to
    d = :math.sqrt((tx - fx) ** 2 + (tz - fz) ** 2)
    n = max(ceil(d / step), 1)

    Enum.reduce(1..n, state, fn i, state ->
      f = i / n
      {:ok, state} = move(state, {fx + (tx - fx) * f, fy + (ty - fy) * f, fz + (tz - fz) * f})
      state
    end)
  end

  defp zone_position(state), do: Instance.get_entity({@world, 1}, state.session_data.entity_guid)

  defp position(state), do: state.session_data.entity.position

  describe "movement" do
    test "a normal walk passes", %{state: state} do
      log = capture_log(fn -> state |> walk({20.0, 20.0, 30.0}) |> walk({15.0, 20.0, 35.0}) end)
      refute log =~ "[MoveCheck]"
    end

    test "a speed hack is logged and allowed in :log mode", %{state: state} do
      trust(movement: [mode: :log])

      log =
        capture_log(fn ->
          assert {:ok, state} = move(state, {400.0, 20.0, 30.0})
          assert position(state) == {400.0, 20.0, 30.0}
          assert MovementCheck.totals(state.session_data).violations == 1
        end)

      assert log =~ "[MoveCheck]"
      assert log =~ "moved 390.0 m"
      assert log =~ "allowed (log mode)"
    end

    test "a speed hack is put back in :reject mode, with the correction", %{state: state} do
      trust(movement: [mode: :reject])
      guid = state.session_data.entity_guid

      log =
        capture_log(fn ->
          assert {:rejected, packets, state} = move(state, {400.0, 20.0, 30.0})

          assert Enum.map(packets, &elem(&1, 0)) ==
                   [
                     :server_movement_control_remove,
                     :server_entity_command,
                     :server_movement_control
                   ]

          # The entity command puts the player's own unit back where it was.
          {:server_entity_command, command} = Enum.at(packets, 1)
          assert <<^guid::little-32, _::binary>> = command
          assert position(state) == @start
          assert {:ok, %{position: @start}} = zone_position(state)

          # Until the client acknowledges the control, what it sends is ignored.
          assert {:ok, held} = move(state, {401.0, 20.0, 30.0})
          assert position(held) == @start
          {:ok, state} = MovementControlAckHandler.handle(<<1::little-32>>, held)
          assert {:ok, state} = move(state, {11.0, 20.0, 30.0})
          assert position(state) == {11.0, 20.0, 30.0}
        end)

      assert log =~ "put back"
    end

    test "a teleport the server makes passes", %{state: state} do
      trust(movement: [mode: :reject])

      log =
        capture_log(fn ->
          {:ok, _packets, state} =
            Teleport.teleport_to(state, %{world_id: @world, position: {300.0, 20.0, 300.0}})

          {:ok, state} = MovementControlAckHandler.handle(<<1::little-32>>, state)
          assert {:ok, state} = move(state, {301.0, 20.0, 300.0})
          assert position(state) == {301.0, 20.0, 300.0}

          # A move the zone makes itself (a ForcedMove: Gate's blink, a knockback).
          {:noreply, state} = Connection.handle_info({:server_moved, {320.0, 20.0, 300.0}}, state)
          assert {:ok, state} = move(state, {321.0, 20.0, 300.0})
          assert position(state) == {321.0, 20.0, 300.0}
        end)

      refute log =~ "[MoveCheck]"
    end

    test "a carry by the zone (a script's push) moves the player's own client: control taken, the position, control back",
         %{state: state} do
      trust(movement: [mode: :reject])
      guid = state.session_data.entity_guid
      to = {900.0, 20.0, 900.0}

      log =
        capture_log(fn ->
          {packets, carried} = Teleport.carried(state, to)

          # The client drops an entity command for a unit it controls: the server holds the control for it.
          assert Enum.map(packets, &elem(&1, 0)) ==
                   [
                     :server_movement_control_remove,
                     :server_entity_command,
                     :server_movement_control
                   ]

          {:server_entity_command, command} = Enum.at(packets, 1)
          assert <<^guid::little-32, _::binary>> = command
          assert position(carried) == to

          # What the client still sends from where it stood is ignored until it acknowledges the control.
          assert {:ok, held} = move(carried, {11.0, 20.0, 30.0})
          assert position(held) == to
          {:ok, acked} = MovementControlAckHandler.handle(<<1::little-32>>, held)
          assert {:ok, moved} = move(acked, {901.0, 20.0, 900.0})
          assert position(moved) == {901.0, 20.0, 900.0}

          # A far carry shows the client's loading screen before the control comes back.
          {far, _} = Teleport.carried(state, to, loading_screen: true)

          assert Enum.map(far, &elem(&1, 0)) ==
                   [
                     :server_movement_control_remove,
                     :server_entity_command,
                     :server_loading_screen,
                     :server_movement_control
                   ]
        end)

      refute log =~ "[MoveCheck]"
    end

    test "a carry that flies: control taken and a path along an arc; the landing gives the control back",
         %{state: state} do
      trust(movement: [mode: :reject])
      guid = state.session_data.entity_guid
      to = {190.0, 20.0, 30.0}

      log =
        capture_log(fn ->
          {packets, flying} = Teleport.carried(state, to, flight: %{ms: 3_000, height: 40.0})

          # No control back yet: the server flies the unit.
          assert [
                   {:server_movement_control_remove, _},
                   {:server_entity_command, <<^guid::little-32, _::binary>>}
                 ] =
                   packets

          assert position(flying) == to
          assert %{ms: 3_000, position: ^to} = flying.session_data.carry_flight

          # What the client sends on the way is ignored.
          assert {:ok, held} = move(flying, {11.0, 20.0, 30.0})
          assert position(held) == to

          {landing, landed} = Teleport.landed(held)

          assert [
                   {:server_entity_command, <<^guid::little-32, _::binary>>},
                   {:server_movement_control, _}
                 ] =
                   landing

          refute Map.has_key?(landed.session_data, :carry_flight)
          {:ok, acked} = MovementControlAckHandler.handle(<<1::little-32>>, landed)
          assert {:ok, moved} = move(acked, {191.0, 20.0, 30.0})
          assert position(moved) == {191.0, 20.0, 30.0}

          # Nothing to land when no flight is under way.
          assert {[], ^moved} = Teleport.landed(moved)
        end)

      refute log =~ "[MoveCheck]"

      # The throw (NexusForever's forced movement): a key every 100 ms from the start to the end, 40 m above the
      # straight line at its middle, in 3 s, with the velocity of that parabola; falling, then nothing.
      commands = Teleport.flight_commands(@start, to, %{ms: 3_000, height: 40.0})
      assert Enum.map(commands, & &1.type) == [:set_position_keys, :set_velocity_keys, :set_state_keys]
      assert %{keys: keys} = Enum.find(commands, &(&1.type == :set_position_keys))
      assert length(keys) == 31
      assert List.first(keys) == {0, @start}
      assert {3_000, {ex, ey, ez}} = List.last(keys)
      assert_in_delta ex, 190.0, 0.001
      assert_in_delta ey, 20.0, 0.001
      assert_in_delta ez, 30.0, 0.001
      assert {1_500, {_, top, _}} = Enum.at(keys, 15)
      assert_in_delta top, 60.0, 0.001
      assert %{keys: [{0, {vx, up, vz}} | _] = velocities} = Enum.find(commands, &(&1.type == :set_velocity_keys))
      assert length(velocities) == 31
      assert_in_delta vx, 60.0, 0.001
      assert_in_delta up, 160 / 3, 0.001
      assert_in_delta vz, 0.0, 0.001
      assert {1_500, {_, level, _}} = Enum.at(velocities, 15)
      assert_in_delta level, 0.0, 0.001
      # (it stops where it lands)
      assert List.last(velocities) == {3_000, {0.0, 0.0, 0.0}}
      # (Velocity | Fall for the flight; it does not spin, so no rotation keys: it keeps its facing)
      assert %{keys: [{0, 0x09}, {3_000, 0}]} = Enum.find(commands, &(&1.type == :set_state_keys))

      # The keys' times count from the clock the caller gives (the entity clock of the command).
      clocked = Teleport.flight_commands(@start, to, %{ms: 3_000, height: 40.0, clock: 50_000})
      assert %{keys: [{50_000, @start} | _] = on_clock} = Enum.find(clocked, &(&1.type == :set_position_keys))
      assert {53_000, _} = List.last(on_clock)
      assert %{keys: [{50_000, _}, {53_000, 0}]} = Enum.find(clocked, &(&1.type == :set_state_keys))

      # Two turns about the vertical at one speed, ending the way the unit faced. A sidestep: one more key just
      # after the first key 37.5 m along, the same point 2 m to the right of the way (here +X, so +Z).
      thrown = Teleport.flight_commands(@start, to, %{ms: 3_000, height: 40.0, spins: 2, facing: 1.0, hitch: %{after_m: 37.5, right_m: 2.0}})
      assert Enum.map(thrown, & &1.type) == [:set_position_keys, :set_velocity_keys, :set_rotation_keys, :set_state_keys]
      assert %{keys: turns} = Enum.find(thrown, &(&1.type == :set_rotation_keys))
      assert length(turns) == 31
      assert {0, {first, +0.0, +0.0}} = List.first(turns)
      assert_in_delta first, 1.0, 0.001
      assert {3_000, {last, _, _}} = List.last(turns)
      assert_in_delta last, 1.0, 0.001
      assert Enum.all?(turns, fn {_, {y, p, r}} -> y > -:math.pi() - 0.001 and y <= :math.pi() + 0.001 and p == 0.0 and r == 0.0 end)
      # (24 degrees every 100 ms, always the same way)
      {_, {second, _, _}} = Enum.at(turns, 1)
      assert_in_delta second - first, 2 * :math.pi() / 15, 0.001
      assert %{keys: [{0, 0x04_0009}, {3_000, 0}]} = Enum.find(thrown, &(&1.type == :set_state_keys))

      assert %{keys: stepped} = Enum.find(thrown, &(&1.type == :set_position_keys))
      assert length(stepped) == length(keys) + 1
      i = Enum.find_index(stepped, fn {_, {x, _, _}} -> x - 10.0 >= 37.5 end)
      {at, {x, y, z}} = Enum.at(stepped, i)
      {side_at, {sx, sy, sz}} = Enum.at(stepped, i + 1)
      assert side_at > at and side_at < elem(Enum.at(stepped, i + 2), 0)
      assert_in_delta sx, x, 0.001
      assert_in_delta sy, y, 0.001
      assert_in_delta sz - z, 2.0, 0.001
    end

    test "the speed the zone reports and a dash widen the budget", %{state: state} do
      session = state.session_data
      assert MovementCheck.allowed_speed(session) == 10.0
      {:noreply, state} = Connection.handle_info({:speed_property, 100, 1.5}, state)
      assert MovementCheck.allowed_speed(state.session_data) == 15.0
      {:noreply, mounted} = Connection.handle_info({:control_unit, 0x6000_0001, :mount}, state)
      {:noreply, mounted} = Connection.handle_info({:speed_property, 191, 1.5}, mounted)
      assert MovementCheck.allowed_speed(mounted.session_data) == 45.0
    end
  end

  describe "zone" do
    # The walks here take no time; the movement check has its own tests above.
    setup do
      trust(movement: [mode: :off])
      :ok
    end

    test "the zone at world entry is the map's, and walking over a border changes it", %{
      state: state
    } do
      # The character was stored with no zone (0): the map puts it in the west zone.
      assert state.session_data.zone_id == @west

      assert state.session_data.zone_triggers ==
               BezgelorWorld.TriggerManager.load_zone_triggers(@west)

      state = walk(state, {40.0, 20.0, 30.0})
      assert state.session_data.zone_id == @east
      assert state.session_data.previous_zone_id == @west

      assert state.session_data.zone_triggers ==
               BezgelorWorld.TriggerManager.load_zone_triggers(@east)

      state = walk(state, {20.0, 20.0, 30.0})
      assert state.session_data.zone_id == @west
    end

    test "a lying client report doesn't change it; a subzone or parent report is taken", %{
      state: state
    } do
      log =
        capture_log(fn ->
          {:ok, state} = ZoneChangeHandler.handle(Wire.zone_change(@west, @unrelated), state)
          assert state.session_data.zone_id == @west

          # A child of the map's zone (an interior the terrain doesn't show).
          {:ok, state} = ZoneChangeHandler.handle(Wire.zone_change(@west, @subzone), state)
          assert state.session_data.zone_id == @subzone
          # Moving within the parent zone keeps the subzone; leaving it doesn't.
          state = walk(state, {25.0, 20.0, 30.0})
          assert state.session_data.zone_id == @subzone
          state = walk(state, {40.0, 20.0, 30.0})
          assert state.session_data.zone_id == @east

          # A report that agrees changes nothing; one that claims the west zone from the east is ignored.
          {:ok, state} = ZoneChangeHandler.handle(Wire.zone_change(@subzone, @east), state)
          assert state.session_data.zone_id == @east
          {:ok, state} = ZoneChangeHandler.handle(Wire.zone_change(@east, @west), state)
          assert state.session_data.zone_id == @east

          # A parent of the map's zone (the player is in it too) is taken, until the map's
          # zone comes back at the next lookup.
          {:ok, state} = ZoneChangeHandler.handle(Wire.zone_change(@east, @east_parent), state)
          assert state.session_data.zone_id == @east_parent
          state = walk(state, {45.0, 20.0, 30.0})
          assert state.session_data.zone_id == @east
        end)

      assert log =~ "client reports zone #{@unrelated}, the server has #{@west}"
      assert log =~ "ignored"
    end

    # A teleport whose location names its zone (a recall to a bind point, `/c tp`, `/stuck`) set the session's
    # zone to it before the position was applied: where that is the map's zone the move read as no change,
    # and the player was never entered into it (no EnterZone credit; the zone instance kept the zone it came
    # from). "Helping Hamhorn" (7118): its call reaches players in Belabog Containment Camp (1756), and
    # `/c tp quest 7118` names Mayor Hamhorn's spawn zone, District Falls (1805), which the map gives there.
    test "a teleport within the world to a location that names the map's zone enters that zone", %{
      state: state
    } do
      assert state.session_data.zone_id == @west
      guid = state.session_data.entity_guid

      capture_log(fn ->
        {:ok, _packets, state} =
          Teleport.teleport_to(state, %{
            world_id: @world,
            zone_id: @east,
            position: {40.0, 20.0, 30.0}
          })

        assert state.session_data.zone_id == @east
        assert state.session_data.previous_zone_id == @west

        assert state.session_data.zone_triggers ==
                 BezgelorWorld.TriggerManager.load_zone_triggers(@east)

        # The zone instance was told: the player's entity is in the east zone there too.
        BezgelorWorld.TestHelpers.wait_until(fn ->
          match?({:ok, %{zone_id: @east}}, Instance.get_entity({@world, 1}, guid)) or
            match?(%{zone_id: @east}, Instance.get_entity({@world, 1}, guid))
        end)

        # The client's report of the zone it arrived in agrees and changes nothing.
        {:ok, state} = MovementControlAckHandler.handle(<<1::little-32>>, state)
        {:ok, state} = ZoneChangeHandler.handle(Wire.zone_change(@west, @east), state)
        assert state.session_data.zone_id == @east
      end)
    end

    # A destination's zone given as information (`world_zone`: an objective teleport, an Eldan teleporter) is the
    # arrival zone only in a world without a zone map (the Transit to Palaver Point, test/travel/teleport_test.exs).
    # Here the map works it out, and a spawn zone equal to the map's would read the arrival as no change.
    test "a teleport from another world names its destination's zone: the map's zone is still entered", %{
      state: state
    } do
      on_exit(fn -> InstanceSupervisor.stop_instance(170, 1) end)

      capture_log(fn ->
        {:ok, _packets, state} =
          Teleport.teleport_to(state, %{world_id: 170, position: {1.0, 2.0, 3.0}})

        {:reply_multi_world_encrypted, _, state} = WorldEntryHandler.handle(<<>>, state)

        {:ok, _packets, state} =
          Teleport.teleport_to(state, %{
            world_id: @world,
            position: {40.0, 20.0, 30.0},
            world_zone: @east
          })

        # The spawn names no zone: the entry's move finds it on the map and enters it.
        assert state.session_data.pending_teleport.location.zone_id == 0

        {:reply_multi_world_encrypted, _, state} = WorldEntryHandler.handle(<<>>, state)
        assert state.session_data.zone_id == @east
        assert state.session_data.previous_zone_id == 0
      end)
    end

    test "source :client trusts the report, as before", %{state: state} do
      trust(movement: [mode: :off], zone: [source: :client])

      capture_log(fn ->
        {:ok, state} = ZoneChangeHandler.handle(Wire.zone_change(@west, @unrelated), state)
        assert state.session_data.zone_id == @unrelated
      end)
    end
  end
end
