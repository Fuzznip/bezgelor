defmodule BezgelorWorld.DeathZoneTest do
  @moduledoc """
  The death flow in real zone instances (`BezgelorWorld.Zone.DeathHooks`, GitHub #100):
  the dialog's countdown, Wake Here with its cost and cooldown under the gentle and the
  retail values, the token option while it cools down, Holo-Crypt, Exit Instance, another
  player's resurrection and the auto-release timer. Every packet the fake players receive
  is checked by the client oracle when it is available (`BezgelorWorld.ScriptCase`).
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorProtocol.PacketReader
  alias BezgelorWorld.Ability.Wallet
  alias BezgelorWorld.Death

  @northern_wilds 426
  @protogames_academy 3173
  @level 3

  setup do
    saved = for key <- [:death_penalty, :death_overrides, :ability_store, :death_ghost], do: {key, Application.get_env(:bezgelor_world, key)}
    Application.put_env(:bezgelor_world, :ability_store, :memory)

    on_exit(fn ->
      for {key, value} <- saved,
          do: if(value == nil, do: Application.delete_env(:bezgelor_world, key), else: Application.put_env(:bezgelor_world, key, value))
    end)

    :ok
  end

  # The rules of a mode, with the countdown shortened so the test need not wait 5 s.
  defp rules(mode, overrides \\ %{}) do
    Application.put_env(:bezgelor_world, :death_penalty, mode)
    Application.put_env(:bezgelor_world, :death_overrides, overrides)
  end

  defp open_world, do: start_zone(world_id: @northern_wilds, instance_id: 800_000 + System.unique_integer([:positive]))

  defp die(zone, guid) do
    assert {:ok, :killed} = Instance.death_admin(zone, guid, :kill)
    await_dead_show()
  end

  # The death window, skipping the "alive" show a previous wake left in the inbox.
  defp await_dead_show do
    case show(await_packet(:server_resurrection_show)) do
      %{dead: 1} = s -> s
      _alive -> await_dead_show()
    end
  end

  # ServerResurrectionShow's fields (client unpack 0x14008def0).
  defp show(payload) do
    {values, _} =
      Enum.map_reduce([32, 32, 32, 1, 8, 1, 32, 32], PacketReader.new(payload), fn bits, r ->
        {:ok, v, r} = PacketReader.read_bits(r, bits)
        {v, r}
      end)

    [ghost, cost, countdown, dead, flags, caster, wake_here, force] = values

    %{ghost: ghost, cost: cost, countdown: countdown, dead: dead, flags: flags, caster: caster, wake_here_ms: wake_here, force_ms: force}
  end

  # ServerMovementControl: ticket 32, immediate 1, unit 32 (client unpack 0x1400b09d0).
  defp control_unit(payload) do
    {:ok, _ticket, r} = PacketReader.read_bits(PacketReader.new(payload), 32)
    {:ok, _immediate, r} = PacketReader.read_bits(r, 1)
    {:ok, unit, _} = PacketReader.read_bits(r, 32)
    unit
  end

  # ServerEntityDestroy: unit 32 first.
  defp destroyed(payload) do
    {:ok, unit, _} = PacketReader.read_bits(PacketReader.new(payload), 32)
    unit
  end

  defp health(zone, guid) do
    {:ok, e} = Instance.get_entity(zone, guid)
    e.health
  end

  defp max_health(zone, guid) do
    {:ok, e} = Instance.get_entity(zone, guid)
    e.max_health
  end

  describe "gentle (the default)" do
    test "the dialog: a 5 s countdown, Wake Here for 10 copper a level, Holo-Crypt, a 10 min auto-release" do
      rules(:gentle)
      zone = open_world()
      guid = enter(zone, connection(), character: [level: @level])
      collect_packets(200)

      s = die(zone, guid)
      assert s.dead == 1
      assert s.countdown == 5_000
      assert s.cost == 10 * @level
      assert s.flags == Death.flag(:wake_here) + Death.flag(:holocrypt)
      assert s.wake_here_ms == 0
      assert s.force_ms == 600_000
      # It stays its corpse: no ghost unit (Zone.Instance `ghost_unit?/0`).
      assert s.ghost == 0

      # During the countdown every choice is refused, and the dialog comes back.
      Instance.resurrect(zone, guid, Death.flag(:wake_here))
      assert show(await_packet(:server_resurrection_show)).countdown in 4_000..5_000
      assert health(zone, guid) == 0
    end

    test "with a ghost unit (config :death_ghost): the dialog told the player is alive, control back to the body, then the ghost goes" do
      rules(:gentle, %{countdown_ms: 0})
      Application.put_env(:bezgelor_world, :death_ghost, true)
      zone = open_world()
      Wallet.set_memory(7_701, 1_000)
      guid = enter(zone, connection(), character: [level: @level])
      collect_packets(200)

      # Dying: the ghost appears and the player controls it.
      assert {:ok, :killed} = Instance.death_admin(zone, guid, :kill)
      died = collect_packets(300)
      ops = Enum.map(died, &elem(&1, 0))
      assert :server_entity_death_state in ops and :server_entity_create in ops
      {_, control} = Enum.find(died, &(elem(&1, 0) == :server_movement_control))
      {_, show_payload} = Enum.find(died, &(elem(&1, 0) == :server_resurrection_show))
      ghost = show(show_payload).ghost
      assert ghost != 0 and ghost != guid
      assert control_unit(control) == ghost

      Instance.resurrect(zone, guid, Death.flag(:wake_here))
      woke = collect_packets(300)
      ops = Enum.map(woke, &elem(&1, 0))
      order = fn op -> Enum.find_index(ops, &(&1 == op)) end

      {_, alive} = Enum.find(woke, &(elem(&1, 0) == :server_resurrection_show))
      assert show(alive).dead == 0
      {_, back} = Enum.find(woke, &(elem(&1, 0) == :server_movement_control))
      assert control_unit(back) == guid
      {_, destroy} = Enum.find(woke, &(elem(&1, 0) == :server_entity_destroy))
      assert destroyed(destroy) == ghost

      # The death state, then the alive dialog state, then control, and only then the destroy.
      assert order.(:server_entity_death_state) < order.(:server_resurrection_show)
      assert order.(:server_resurrection_show) < order.(:server_movement_control)
      assert order.(:server_movement_control) < order.(:server_entity_destroy)
    end

    test "a Holo-Crypt wake in the same world asks the connection for the full world change" do
      rules(:gentle, %{countdown_ms: 0})
      zone = open_world()
      guid = enter(zone, connection(), character: [level: @level])
      collect_packets(200)

      die(zone, guid)
      Instance.resurrect(zone, guid, Death.flag(:holocrypt))
      assert_receive {:teleport_to, %{source: :holocrypt, world_id: @northern_wilds, world_change: true} = location}, 2_000
      refute BezgelorProtocol.Teleport.in_world?(%{world_id: @northern_wilds, entity_guid: guid, instance_id: 1}, location)
    end

    test "Wake Here after the countdown: paid, half health, then a 2 min cooldown and the token option" do
      rules(:gentle, %{countdown_ms: 100})
      zone = open_world()
      character_id = 7_701
      Wallet.set_memory(character_id, 1_000)
      guid = enter(zone, connection(), character: [level: @level])
      collect_packets(200)

      die(zone, guid)
      Process.sleep(150)
      Instance.resurrect(zone, guid, Death.flag(:wake_here))
      await_packet(:server_entity_death_state)
      # Half of max health; a regeneration tick may land before the read.
      half = div(max_health(zone, guid), 2)
      assert health(zone, guid) in half..(half + div(max_health(zone, guid), 50))
      assert Wallet.credits(character_id) == 1_000 - 10 * @level

      # The next death: Wake Here shows its cooldown, the token button joins it.
      s = die(zone, guid)
      assert s.wake_here_ms in 110_000..120_000
      assert s.flags == Death.flag(:wake_here) + Death.flag(:holocrypt) + Death.flag(:wake_here_token)
      Process.sleep(150)

      Instance.resurrect(zone, guid, Death.flag(:wake_here))
      assert show(await_packet(:server_resurrection_show)).wake_here_ms > 100_000
      assert health(zone, guid) == 0

      # Holo-Crypt is free: full health, then the teleport to the nearest one.
      Instance.resurrect(zone, guid, Death.flag(:holocrypt))
      assert_receive {:teleport_to, %{source: :holocrypt, world_id: @northern_wilds}}, 2_000
      assert health(zone, guid) == max_health(zone, guid)
      assert Wallet.credits(character_id) == 1_000 - 10 * @level
    end

    test "Wake Here without the money is refused and the dialog comes back" do
      rules(:gentle, %{countdown_ms: 0})
      zone = open_world()
      Wallet.set_memory(7_701, 5)
      guid = enter(zone, connection(), character: [level: @level])
      collect_packets(200)

      die(zone, guid)
      Instance.resurrect(zone, guid, Death.flag(:wake_here))
      assert show(await_packet(:server_resurrection_show)).cost == 30
      assert health(zone, guid) == 0
    end

    # Manual test E6 (1.1.3): a level gained while dead (a GM grant here; kill XP from a
    # group kill or a damage-over-time finishing the creature the same way) left the corpse
    # at health 1, so every wake (GM revive, Wake Here, another player's) found no corpse to
    # stand up and the player stayed dead while the server logged the wake.
    test "a level gained while dead keeps the corpse dead, and it can still be woken" do
      rules(:gentle, %{countdown_ms: 0})
      zone = open_world()
      guid = enter(zone, connection(), character: [level: @level])
      collect_packets(200)

      die(zone, guid)
      Instance.grant_xp(zone, guid, 100_000, 1)
      {:ok, leveled} = Instance.get_entity(zone, guid)
      assert leveled.level > @level
      assert leveled.health == 0

      assert {:ok, :revived} = Instance.death_admin(zone, guid, :revive)
      await_packet(:server_entity_death_state)
      assert health(zone, guid) == max_health(zone, guid)
      assert show(await_packet(:server_resurrection_show)).dead == 0
    end

    test "the auto-release timer wakes the player at a Holo-Crypt" do
      rules(:gentle, %{force_rez_ms: 150})
      zone = open_world()
      guid = enter(zone, connection(), character: [level: @level])
      collect_packets(200)

      assert die(zone, guid).force_ms == 150
      assert_receive {:teleport_to, %{source: :holocrypt}}, 2_000
      assert health(zone, guid) == max_health(zone, guid)
    end
  end

  describe "retail" do
    test "a 10 s countdown, a level-squared cost and, once used, a one-hour cooldown for a free account" do
      rules(:retail, %{countdown_ms: 0})
      zone = open_world()
      Wallet.set_memory(7_701, 1_000)
      guid = enter(zone, connection(), character: [level: @level])
      collect_packets(200)

      s = die(zone, guid)
      assert s.cost == 4 * @level * @level
      assert s.force_ms == 1_800_000

      Instance.resurrect(zone, guid, Death.flag(:wake_here))
      await_packet(:server_entity_death_state)
      assert Wallet.credits(7_701) == 1_000 - 36

      assert die(zone, guid).wake_here_ms in 3_500_000..3_600_000
    end
  end

  describe "instances" do
    test "Holo-Crypt (the start) and Exit Instance, no Wake Here" do
      rules(:gentle, %{countdown_ms: 0})

      zone =
        start_zone(
          world_id: @protogames_academy,
          instance_id: 800_000 + System.unique_integer([:positive]),
          instance: %{kind: :dungeon, difficulty: 0, owner: {:solo, 1}}
        )

      guid = enter(zone, connection(), position: {-24_400.0, -974.0, -28_977.0}, character: [level: 10])
      collect_packets(300)

      s = die(zone, guid)
      assert s.flags == Death.flag(:holocrypt) + Death.flag(:exit_instance)
      assert s.cost == 0

      Instance.resurrect(zone, guid, Death.flag(:wake_here))
      assert show(await_packet(:server_resurrection_show)).flags == s.flags

      Instance.resurrect(zone, guid, Death.flag(:holocrypt))
      assert_receive {:teleport_to, %{source: :holocrypt, world_id: @protogames_academy}}, 2_000
    end

    test "the Holo-Crypt is refused while a member of the group fights in the instance, also to the auto-release" do
      alias BezgelorWorld.Group.Manager

      rules(:gentle, %{countdown_ms: 0, force_rez_ms: 300})
      start = {-24_400.0, -974.0, -28_977.0}

      zone =
        start_zone(
          world_id: @protogames_academy,
          instance_id: 800_000 + System.unique_integer([:positive]),
          instance: %{kind: :dungeon, difficulty: 0, owner: {:solo, 1}}
        )

      [dead_id, fighter_id] = [9_450_001, 9_450_002]
      dead = enter(zone, connection(), id: dead_id, position: start, character: [level: 10])
      fighter = enter(zone, connection(), id: fighter_id, position: start, character: [level: 10])
      Manager.sync()
      {:ok, group} = Manager.form_group([dead_id, fighter_id], dead_id)

      on_exit(fn ->
        for cid <- [dead_id, fighter_id] do
          Manager.leave_group(cid, group)
          Manager.player_offline(cid)
        end

        Manager.sync()
      end)

      # The other member fights a creature of the instance.
      {:ok, creature} = Instance.spawn_creature(zone, 1, {-24_410.0, -974.0, -28_977.0})
      damage(zone, creature, fighter, 1)
      collect_packets(300)

      die(zone, dead)
      Instance.resurrect(zone, dead, Death.flag(:holocrypt))
      assert await_dead_show().flags == Death.flag(:holocrypt) + Death.flag(:exit_instance)
      # The auto-release (300 ms) waits for the fight too.
      refute_receive {:teleport_to, _}, 600
      assert health(zone, dead) == 0

      # The fight over, the Holo-Crypt opens.
      damage(zone, creature, fighter, 10_000_000)
      collect_packets(300)
      Instance.resurrect(zone, dead, Death.flag(:holocrypt))
      assert_receive {:teleport_to, %{source: :holocrypt, world_id: @protogames_academy}}, 2_000
    end
  end

  describe "another player's resurrection" do
    test "a Medic's Resuscitate offers it (ServerResurrectRequest, ServerResurrectionUpdate); accepting brings the player back" do
      rules(:gentle, %{countdown_ms: 0})
      zone = open_world()
      dead = enter(zone, connection(), character: [level: @level])
      collect_packets(200)
      die(zone, dead)

      # A Medic five units away targets the body and resurrects it: Resuscitate (30330, 8 s cast),
      # whose Resurrect effect (0x10) offers 25% health.
      medic_conn = connection()
      medic = enter(zone, medic_conn, id: 7_702, position: {5.0, 0.0, 0.0}, character: [level: @level, class: 4])
      Instance.set_target(zone, medic, dead)
      Instance.resurrect_other(zone, medic)

      request = await_packet(:server_resurrect_request, 12_000)
      assert <<^medic::little-32, _::binary>> = request
      <<flags::8, second::8>> = await_packet(:server_resurrection_update)
      assert flags == Death.flag(:wake_here) + Death.flag(:holocrypt) + Death.flag(:caster)
      assert Bitwise.band(second, 1) == 1

      Instance.resurrect(zone, dead, Death.flag(:caster))
      await_packet(:server_entity_death_state)
      # A quarter of max health; a regeneration tick may land before the read.
      quarter = round(max_health(zone, dead) * 0.25)
      assert health(zone, dead) in quarter..(quarter + div(max_health(zone, dead), 50))
    end
  end
end
