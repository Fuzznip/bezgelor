defmodule BezgelorWorld.Combat.HeldFacingTest do
  @moduledoc """
  A creature that cannot act does not turn. Its viewers' clients keep turning it to the unit it was
  told to face (SetRotationFaceUnit), so under a crowd control that stops it acting (a stun, a
  knockdown, a Moment of Opportunity) it is sent the facing it has (SetRotation), and it is told to
  face its target again when the crowd control ends (`CreatureCombat`, `freeze_facing/3`). A unit
  whose script says `turns_while_held` is left alone.
  """
  use BezgelorDb.DataCase

  import BezgelorWorld.CombatCase

  alias BezgelorWorld.Test.SpellPacketDecode
  alias BezgelorWorld.Zone.Instance

  # Kick: a knockdown.
  @kick 38017
  @pos {1000.0, 10.0, 1000.0}

  setup do
    packet_log()
    {zone, world_id} = start_zone()
    {:ok, zone: zone, world_id: world_id}
  end

  defp turns(packets, guid) do
    for {:server_entity_command, data} <- packets,
        %{guid: ^guid, commands: commands} = SpellPacketDecode.entity_command(data),
        {kind, _} = command <- commands,
        kind in [:set_rotation, :face_unit],
        do: command
  end

  defp fight(ctx, flags) do
    player = enter_player(ctx.zone, 1, position: @pos, yaw: 0.0, health: 1_000_000)
    at = ahead(@pos, 0.0, 3.0)
    creature = spawn_creature(ctx.world_id, at, health: 100_000)
    view(creature, zone_state(ctx.zone).player_info[player].connection)
    if flags, do: :ok = Instance.update_creature(ctx.zone, creature, &Map.put(&1, :script_flags, flags))
    Instance.creature_enter_combat(ctx.zone, creature, player)

    eventually(fn -> {:face_unit, player} in turns(collect(200, 1), creature) end, 8_000, "the creature never faced the player")
    {player, creature, at}
  end

  defp held?(zone, creature), do: BezgelorWorld.Spell.Auras.cc_states(Map.get(creature(zone, creature), :auras, %{})) != []

  test "a knocked-down creature holds the facing it has, and faces its target again after", ctx do
    {player, creature, {x, _, z}} = fight(ctx, nil)
    {px, _, pz} = @pos
    toward = :math.atan2(-(px - x), -(pz - z))

    flush_sent()
    cast(ctx.zone, player, @kick, creature)
    eventually(fn -> held?(ctx.zone, creature) end, 3_000, "the Kick did not hold the creature")

    held = eventually(fn -> (t = turns(collect(200, 1), creature)) != [] && t end, 3_000, "no turn command while held")
    assert [{:set_rotation, yaw}] = held
    assert_in_delta yaw, toward, 0.01
    assert_in_delta creature(ctx.zone, creature).cc_facing, toward, 0.01

    # While it lasts nothing turns it: the player walks round it and no command follows.
    Instance.player_moved(ctx.zone, player, {x + 3.0, 10.0, z}, {0.0, 0.0, 0.0})
    later = collect(600, 1)
    if held?(ctx.zone, creature), do: assert(turns(later, creature) == [])

    # Free again: it faces its target.
    eventually(fn -> not held?(ctx.zone, creature) end, 8_000)
    eventually(fn -> {:face_unit, player} in turns(collect(200, 1), creature) end, 3_000, "it did not face its target again")
    refute Map.has_key?(creature(ctx.zone, creature), :cc_facing)
    assert_consistent(ctx.zone)
  end

  test "a unit whose script says turns_while_held is not sent a facing", ctx do
    {player, creature, _at} = fight(ctx, %{turns_while_held: true})

    flush_sent()
    cast(ctx.zone, player, @kick, creature)
    eventually(fn -> held?(ctx.zone, creature) end, 3_000, "the Kick did not hold the creature")

    assert turns(collect(1_000, 1), creature) == []
    refute Map.has_key?(creature(ctx.zone, creature), :cc_facing)
  end
end
