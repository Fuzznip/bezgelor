defmodule BezgelorWorld.Zone.CreatureTurnSweepTest do
  @moduledoc """
  The blend bit of the SetRotationFaceUnit (entity command 18) a creature is sent when it turns to a
  player, set by `config :bezgelor_world, :creature_face_blend` and switched on one server with
  `/c creature turn sweep|snap` (`BezgelorWorld.Zone.CreatureTurn`).

  What the bit does, from the client (WildStar64.exe 1.7.8.16042, decompile read):
  the command handler (0x14057a830 -> 0x1405b4ab0 case 18 -> 0x140715730) queues a face-unit command
  that keeps the bit at +0xc. Each frame the rotation channel (0x140715a90 -> 0x140715c00) takes the
  heading to the unit (0x140782cd0, no rate limit). When a command with the bit clear takes over, the
  heading jumps to the new one in that frame; with the bit set, the old heading's offset (the short
  way round) fades out over 0.5 s (a weight of 1 less 0.001 x 2.0 per millisecond), so the unit
  sweeps through every heading between. Our creatures are sent the bit clear: a 180-degree turn is
  one frame.

  Owner's decision (2026-12-07): try the bit, with no extra commands and no extra work per tick.
  """
  # Application env, and the shared viewer registry.
  use ExUnit.Case, async: false

  alias BezgelorCore.{AI, Entity}
  alias BezgelorProtocol.{ClientOracle, CreatureMovement}
  alias BezgelorWorld.{CommandPermissions, CreatureViewers}
  alias BezgelorWorld.Test.SpellPacketDecode
  alias BezgelorWorld.Zone.{CreatureCombat, CreatureTurn, Creatures}

  @target 10
  @origin {0.0, 0.0, 0.0}
  # Famished Boreal Snowstalker (a level 3 yeti), as in CreatureCombatTest.
  @snowstalker 11_441
  # CCState Knockdown (a Warrior's Kick).
  @knockdown 8

  setup do
    previous = Application.fetch_env(:bezgelor_world, :creature_face_blend)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:bezgelor_world, :creature_face_blend, value)
        :error -> Application.delete_env(:bezgelor_world, :creature_face_blend)
      end
    end)
  end

  defp yeti do
    guid = 0x4000_0000 + System.unique_integer([:positive])
    CreatureViewers.add(guid, self())
    on_exit(fn -> CreatureViewers.remove(guid, self()) end)

    c =
      %{
        entity: %Entity{
          guid: guid,
          type: :creature,
          creature_id: @snowstalker,
          level: 3,
          health: 100_000,
          max_health: 100_000,
          position: @origin,
          rotation: {0.0, 0.0, 0.0}
        },
        ai: AI.enter_combat(AI.new(@origin, wander_enabled: false), @target),
        spawn_def: %{faction1: 171, faction2: 171, entity_type: 0},
        spawn_position: @origin
      }
      |> CreatureCombat.entered_combat(@origin)

    sent(guid)
    {guid, %Creatures{creatures: %{guid => c}, world_id: 0}}
  end

  defp target_at(position),
    do: %{
      @target => %{
        position: position,
        hit_radius: 1.0,
        faction: 166,
        alive?: true,
        level: 3,
        connection: nil,
        unseen: MapSet.new()
      }
    }

  defp knockdown,
    do: %{
      effect_unique_id: System.unique_integer([:positive]),
      effect_id: 1,
      spell4_id: 58_591,
      type: 17,
      cc_state: @knockdown,
      caster_guid: @target,
      cast_id: System.unique_integer([:positive]),
      duration: 3_000
    }

  defp tick(cs, guid, players, now) do
    {c, _casts} = CreatureCombat.tick(cs.creatures[guid], players, now)
    %{cs | creatures: Map.put(cs.creatures, guid, c)}
  end

  # The ServerEntityCommand payloads sent for `guid` so far, in order.
  defp sent(guid) do
    receive do
      {:"$gen_cast", {:send_packet, :server_entity_command, data}} ->
        case SpellPacketDecode.entity_command(data, blend: true) do
          %{guid: ^guid} -> [data | sent(guid)]
          _ -> sent(guid)
        end

      {:"$gen_cast", {:send_packet, _op, _data}} ->
        sent(guid)
    after
      0 -> []
    end
  end

  defp faces(payloads) do
    for data <- payloads,
        {:face_unit, _, _} = face <- SpellPacketDecode.entity_command(data, blend: true).commands,
        do: face
  end

  # A fight with every turn a creature is sent toward its target: it takes the player on in reach
  # (`announce_target`), the player walks round it, Kick knocks it down (held: one SetRotation), it
  # gets up and faces the player again (`resume_facing`), the player runs off and it chases, the
  # player stops and it stops beside them (`stop` -> `turn_commands`). The ServerEntityCommand
  # payloads sent, in order.
  defp fight do
    now = System.monotonic_time(:millisecond)
    {guid, cs} = yeti()

    cs = tick(cs, guid, target_at({2.0, 0.0, 0.0}), now)
    cs = tick(cs, guid, target_at({0.0, 0.0, 2.0}), now + 250)
    cs = tick(cs, guid, target_at({-2.0, 0.0, 0.0}), now + 500)
    cs = Creatures.apply_aura(cs, guid, knockdown(), now + 600)
    cs = tick(cs, guid, target_at({0.0, 0.0, -2.0}), now + 900)
    cs = Creatures.expire_auras(cs, now + 3_700)
    cs = tick(cs, guid, target_at({2.0, 0.0, 0.0}), now + 3_700)
    cs = tick(cs, guid, target_at({0.0, 0.0, 14.0}), now + 3_950)
    assert Map.get(cs.creatures[guid], :move) != nil, "not chasing"
    cs = tick(cs, guid, target_at({0.0, 0.0, 3.0}), now + 4_200)
    cs = tick(cs, guid, target_at({0.0, 0.0, 3.0}), now + 4_450)
    cs = tick(cs, guid, target_at({0.0, 0.0, 3.0}), now + 4_700)
    assert Map.get(cs.creatures[guid], :move) == nil, "did not stop"

    sent(guid)
  end

  defp shape(payloads) do
    for data <- payloads do
      %{count: count, commands: commands} = SpellPacketDecode.entity_command(data, blend: true)
      {count, Enum.map(commands, &kind/1)}
    end
  end

  defp kind({:face_unit, unit, _blend}), do: {:face_unit, unit}
  defp kind({name, _}), do: name
  defp kind(id), do: id

  describe "the blend bit on the wire (the client's layout: unit id, 32 bits, then 1 bit)" do
    test "SetRotationFaceUnit carries the blend it is given" do
      for blend <- [false, true] do
        data =
          CreatureMovement.encode(7, [
            %{type: :set_rotation_face_unit, unit_id: @target, blend: blend}
          ])

        assert %{count: 1, commands: [{:face_unit, @target, bit}]} =
                 SpellPacketDecode.entity_command(data, blend: true)

        assert bit == if(blend, do: 1, else: 0)
      end
    end

    @tag :client_oracle
    test "the client's parser takes it with the bit set" do
      if ClientOracle.available?() do
        data =
          CreatureMovement.encode(7, [
            %{type: :set_rotation_face_unit, unit_id: @target, blend: true}
          ])

        assert ClientOracle.accepts?(:server_entity_command, data) == :ok
      end
    end
  end

  describe "a creature's turns to its target" do
    test "are sent with the bit clear by default (what 1.1.4 sends: the client snaps the turn)" do
      Application.delete_env(:bezgelor_world, :creature_face_blend)
      faces = faces(fight())

      assert length(faces) >= 3,
             "expected the turns of taking on, getting up and stopping: #{inspect(faces)}"

      assert Enum.all?(faces, &match?({:face_unit, @target, 0}, &1)), inspect(faces)
    end

    test "carry the bit set when :creature_face_blend is on (the client sweeps the turn over 0.5 s)" do
      Application.put_env(:bezgelor_world, :creature_face_blend, true)
      faces = faces(fight())

      assert length(faces) >= 3,
             "expected the turns of taking on, getting up and stopping: #{inspect(faces)}"

      assert Enum.all?(faces, &match?({:face_unit, @target, 1}, &1)), inspect(faces)
    end

    test "the setting changes no packet and no command: the same ones are sent either way" do
      Application.put_env(:bezgelor_world, :creature_face_blend, false)
      snap = shape(fight())
      Application.put_env(:bezgelor_world, :creature_face_blend, true)
      sweep = shape(fight())

      assert snap != []
      assert sweep == snap
    end

    test "a held cast's SetRotation and the CC hold are not changed by it" do
      Application.put_env(:bezgelor_world, :creature_face_blend, true)
      now = System.monotonic_time(:millisecond)
      {guid, cs} = yeti()
      cs = tick(cs, guid, target_at({2.0, 0.0, 0.0}), now)
      sent(guid)

      _ = Creatures.apply_aura(cs, guid, knockdown(), now + 250)
      [data] = sent(guid)
      # SetRotation (14): yaw, pitch, roll (32 bits each), then its blend bit, still clear.
      assert %{commands: [{:set_rotation, _}]} = SpellPacketDecode.entity_command(data)
      <<_guid::32, _time::32, rest::bitstring>> = data
      assert blend_bit_of_first_set_rotation(rest) == 0
    end
  end

  # The header after guid and time: reset (1), server controlled (1), count (5); then the command id
  # (5) and SetRotation's three floats (96 bits), then its blend bit. The writer packs bits from each
  # byte's low end.
  defp blend_bit_of_first_set_rotation(rest) do
    r = BezgelorProtocol.PacketReader.new(rest)
    {:ok, _, r} = BezgelorProtocol.PacketReader.read_bits(r, 7)
    {:ok, 14, r} = BezgelorProtocol.PacketReader.read_bits(r, 5)
    {:ok, _, r} = BezgelorProtocol.PacketReader.read_bits(r, 96)
    {:ok, bit, _r} = BezgelorProtocol.PacketReader.read_bits(r, 1)
    bit
  end

  describe "/c creature turn (staff: world.creatures, the key of /c creature attack)" do
    test "shows the setting and switches it on this server until it restarts" do
      Application.put_env(:bezgelor_world, :creature_face_blend, false)
      session = %{character_name: "Staff"}

      assert [line] = CreatureTurn.run([], session)
      assert line =~ "snap"
      refute CreatureTurn.blend?()

      assert [line] = CreatureTurn.run(["sweep"], session)
      assert line =~ "sweep"
      assert CreatureTurn.blend?()
      assert Application.get_env(:bezgelor_world, :creature_face_blend) == true

      assert [_] = CreatureTurn.run(["snap"], session)
      refute CreatureTurn.blend?()

      assert [usage] = CreatureTurn.run(["fast"], session)
      assert usage =~ "Usage: /c creature turn"
      refute CreatureTurn.blend?()
    end

    test "needs the key /c creature already needs; no new permission" do
      assert CommandPermissions.required(~w(creature turn)) == "world.creatures"
      assert CommandPermissions.required(~w(creature turn sweep)) == "world.creatures"
      assert CommandPermissions.required(~w(creature attack 0)) == "world.creatures"
    end
  end
end
