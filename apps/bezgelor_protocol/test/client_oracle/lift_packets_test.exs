defmodule BezgelorProtocol.ClientOracle.LiftPacketsTest do
  @moduledoc """
  The Arboretum's pit lift (Creature2 36162, a Platform unit; `BezgelorWorld.Zone.Lifts`) as the
  client's own parsers take it: the unit's creation (EntityType 11, the NonPlayer layout of
  NexusForever's PlatformEntityModel), and a trip along Spline2 10881 up (mode 0) and down (mode 3).
  """
  use ExUnit.Case, async: true

  @moduletag :client_oracle

  alias BezgelorCore.Entity
  alias BezgelorProtocol.{ClientOracle, CreatureMovement, PacketReader}
  alias BezgelorProtocol.Packets.World.ServerEntityCreate

  @lift 0x4000_0F01

  defp cut(payload), do: binary_part(payload, 0, byte_size(payload) - 1)

  defp lift_state do
    %{
      entity: %Entity{
        guid: @lift,
        type: :creature,
        display_info: 25_111,
        position: {-191.3209, -1154.89, -3214.109},
        rotation: {-2.816263, 0.0, 0.0},
        creature_id: 36_162
      },
      template: %{id: 36_162, display_info: 25_111, max_health: 1, level: 1},
      spawn_def: %{entity_type: 11, keep_height: true, plain: true, faction1: 0, faction2: 0}
    }
  end

  defp trip(mode) do
    CreatureMovement.encode(@lift, [
      %{type: :set_state, state: 0x0002},
      %{type: :set_move_defaults, blend: false},
      %{
        type: :set_position_spline,
        spline_id: 10_881,
        speed: -1.0,
        position: 0.0,
        mode: mode,
        offset: 0,
        blend: false,
        is_continuing: false,
        adjust_speed_to_length: true
      }
    ])
  end

  test "the lift is created as EntityType 11 with the NonPlayer model, whole to the client's parser" do
    payload =
      ClientOracle.encode(ServerEntityCreate, ServerEntityCreate.from_creature(lift_state()))

    <<_guid::little-32, rest::bitstring>> = payload
    reader = PacketReader.new(rest)
    assert {:ok, 11, reader} = PacketReader.read_bits(reader, 6)
    assert {:ok, 36_162, reader} = PacketReader.read_bits(reader, 18)
    assert {:ok, 0, _} = PacketReader.read_bits(reader, 8)

    assert :ok = ClientOracle.accepts?(:server_entity_create, payload)
    assert {:error, _} = ClientOracle.accepts?(:server_entity_create, cut(payload))
    assert {:ok, %{consumed_bits: bits}} = ClientOracle.unpack(:server_entity_create, payload)
    assert bits > byte_size(payload) * 8 - 8
  end

  test "a moving platform's commands, its spline's facing with its path, are whole to the client's parser" do
    nodes =
      for {y, ft} <- [
            {-949.5, 0.0},
            {-949.5, 0.0},
            {-963.0, 8.75},
            {-973.0, 11.25},
            {-980.5, 13.14},
            {-980.5, 18.14}
          ],
          do: %{position: {2741.0, y, -1647.0}, delay: 0.0, frame_time: ft}

    {:ok, spline} = BezgelorCore.Spline.new(9_889, nodes, 0, 6, -1.0)
    commands = CreatureMovement.platform_commands(spline, 5_000)
    assert Enum.any?(commands, &(&1.type == :set_rotation_spline))

    payload = CreatureMovement.encode(@lift, commands)
    assert :ok = ClientOracle.accepts?(:server_entity_command, payload)
    assert {:error, _} = ClientOracle.accepts?(:server_entity_command, cut(payload))
    assert {:ok, %{consumed_bits: bits}} = ClientOracle.unpack(:server_entity_command, payload)
    assert bits > byte_size(payload) * 8 - 8
  end

  for {name, mode} <- [up: 0, down: 3] do
    test "a trip #{name} along the client's spline (mode #{mode}) is whole to the client's parser" do
      payload = trip(unquote(mode))
      assert :ok = ClientOracle.accepts?(:server_entity_command, payload)
      assert {:error, _} = ClientOracle.accepts?(:server_entity_command, cut(payload))
    end
  end
end
