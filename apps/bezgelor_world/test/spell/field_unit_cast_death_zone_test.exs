defmodule BezgelorWorld.Spell.FieldUnitCastDeathZoneTest do
  @moduledoc """
  A player dies (or is interrupted) with a ground cast under way whose field unit (Spell.FieldUnit)
  is still in the world. `Caster.interrupt/3` ends the cast and takes the field unit away with
  `{:despawn_field_unit, guid}`, a zone state action. The death path (`cancel_casts_on_death/2`)
  and the interrupt paths handed every action to `perform_spell_action/4`, which has no clause for
  a state action: the zone process raised FunctionClauseError and went down with everyone in it
  (production, 2 December, zone 51 instance 1, on a player's death).
  """
  use BezgelorDb.DataCase

  import BezgelorWorld.CombatCase

  alias BezgelorProtocol.PacketReader
  alias BezgelorWorld.Zone.Instance

  @moduletag timeout: 60_000

  @pos {1000.0, 10.0, 1000.0}
  # Gather Focus: a 3 s cast (as in Combat.ScenariosTest).
  @gather_focus 39_330
  @field_unit_guid 0x4000_0099

  setup do
    packet_log()
    {zone, world_id} = start_zone()
    {:ok, zone: zone, world_id: world_id}
  end

  defp conn(zone, guid), do: zone_state(zone).player_info[guid].connection

  defp spell_start(data) do
    r = PacketReader.new(data)
    {:ok, id, r} = PacketReader.read_uint32(r)
    {:ok, spell4, _} = PacketReader.read_bits(r, 18)
    {id, spell4}
  end

  test "the caster dies with a field unit's cast under way: the zone stays up", ctx do
    {world, instance} = ctx.zone
    pid = GenServer.whereis(Instance.via_tuple(world, instance))

    player = enter_player(ctx.zone, 4, class: 7, level: 15, position: @pos, health: 1_000_000)
    creature = spawn_creature(ctx.world_id, ahead(@pos, 0.0, 3.0), health: 1_000_000, level: 15)
    view(creature, conn(ctx.zone, player))
    Instance.creature_enter_combat(ctx.zone, creature, player)
    eventually(fn -> player(ctx.zone, player).health < 1_000_000 end, 6_000, "never hit")

    flush_sent()
    cast(ctx.zone, player, {:spell4, @gather_focus}, 0, 9)

    cast_id =
      eventually(
        fn ->
          Enum.find_value(collect(100, 4), fn
            {:server_spell_start, data} ->
              (s = spell_start(data)) && elem(s, 1) == @gather_focus && elem(s, 0)

            _ ->
              nil
          end)
        end,
        2_000,
        "Gather Focus never started"
      )

    # The cast is aimed at a field unit, as a ground cast is (Caster.field_unit_gone/1).
    :sys.replace_state(pid, fn s ->
      update_in(
        s.player_info[player].caster.pending[cast_id],
        &Map.put(&1, :field_unit, @field_unit_guid)
      )
    end)

    set_player_health(ctx.zone, player, 1)

    eventually(
      fn -> not Process.alive?(pid) or zone_state(ctx.zone).player_info[player].ghost != nil end,
      6_000,
      "the player never died"
    )

    assert Process.alive?(pid), "the zone process went down at the player's death"

    assert GenServer.whereis(Instance.via_tuple(world, instance)) == pid,
           "the zone process was restarted"

    assert zone_state(ctx.zone).player_info[player].caster.pending == %{}
  end
end
