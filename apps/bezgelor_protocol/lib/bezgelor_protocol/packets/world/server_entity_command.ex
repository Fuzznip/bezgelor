defmodule BezgelorProtocol.Packets.World.ServerEntityCommand do
  @moduledoc """
  Server-to-client entity command packet for movement and state updates.

  This packet tells the client how an entity should move or change state.
  Used for NPC/creature movement, following, and other server-controlled
  entity behaviors.

  ## Packet Structure

  - guid: uint32 - Entity GUID
  - time: uint32 - Server timestamp
  - time_reset: 1 bit - Whether to reset client time
  - server_controlled: 1 bit - Server controls entity movement
  - command_count: 5 bits - Number of commands (max 31)
  - commands: list of EntityCommand maps

  ## Command Types

  Commands are maps with a `:type` key. Supported types:

  - `:set_platform` - Stand on a unit (`unit_id`, 0 for none), e.g. a mount
  - `:set_position` - Instant position change
  - `:set_position_path` - Path following with waypoints
  - `:set_position_spline` - Follow a client Spline2 table spline by id
  - `:set_state` - State change (idle, moving, etc.)
  - `:set_state_default` - Let the client derive the state (includes ground snapping)
  - `:set_mode` / `:set_mode_default` - Movement mode (0 Walk, 1 Swim, 2 Slide, 3 Free)
  - `:set_velocity_defaults` - Reset velocity
  - `:set_rotation` - Rotation update
  - `:set_rotation_face_unit` - Keep facing a unit (`unit_id`)
  - `:set_rotation_spline` - Face as a client Spline2 table spline's node facings say, by id
  - `:set_move` - Movement direction
  - `:set_move_defaults` - Reset movement
  - `:set_scale` - The unit's drawn size (`scale`, a multiplier; `blend` to grow or shrink to it), as in
    ServerEntityCreate (NexusForever's SetScaleCommand: a packed float, then the blend bit)

  ## Example

      alias BezgelorProtocol.Packets.World.ServerEntityCommand

      # Make creature walk along a path
      path = [
        {100.0, 0.0, 100.0},
        {102.0, 0.0, 102.0},
        {104.0, 0.0, 104.0}
      ]

      commands = [
        %{type: :set_state, state: 0x01},
        %{type: :set_move_defaults, blend: false},
        %{
          type: :set_position_path,
          positions: path,
          speed: 4.0,
          spline_type: :linear,
          spline_mode: :one_shot,
          offset: 0,
          blend: true
        }
      ]

      packet = %ServerEntityCommand{
        guid: creature_guid,
        time: BezgelorCore.EntityClock.now(),
        time_reset: false,
        server_controlled: true,
        commands: commands
      }
  """

  @behaviour BezgelorProtocol.Packet.Writable

  alias BezgelorProtocol.PacketWriter

  # Entity command types (5 bits) - only defining those currently in use
  # SetPositionPath's point count is 10 bits.
  @max_path_points 1023

  @cmd_set_platform 1
  @cmd_set_position 2
  @cmd_set_position_keys 3
  @cmd_set_position_path 4
  @cmd_set_position_spline 5
  @cmd_set_velocity_keys 9
  @cmd_set_velocity_defaults 10
  @cmd_set_move 11
  @cmd_set_move_defaults 13
  @cmd_set_rotation 14
  @cmd_set_rotation_spline 16
  @cmd_set_rotation_keys 15
  @cmd_set_rotation_face_unit 18
  @cmd_set_rotation_defaults 21
  @cmd_set_scale 22
  @cmd_set_state 24
  @cmd_set_state_keys 25
  @cmd_set_state_default 26
  @cmd_set_mode 27
  @cmd_set_mode_default 29

  # Spline types (2 bits)
  @spline_type_linear 0
  @spline_type_catmull_rom 1

  # Spline modes (4 bits)
  @spline_mode_one_shot 0
  @spline_mode_back_and_forth 1
  @spline_mode_cyclic 2
  @spline_mode_one_shot_reverse 3
  @spline_mode_back_and_forth_reverse 4
  @spline_mode_cyclic_reverse 5

  @type position :: {float(), float(), float()}

  @type command ::
          %{type: :set_position, position: position(), blend: boolean()}
          | %{
              type: :set_position_path,
              positions: [position()],
              speed: float(),
              spline_type: :linear | :catmull_rom,
              spline_mode:
                :one_shot
                | :back_and_forth
                | :cyclic
                | :one_shot_reverse
                | :back_and_forth_reverse
                | :cyclic_reverse,
              offset: non_neg_integer(),
              blend: boolean()
            }
          | %{
              type: :set_position_spline,
              spline_id: non_neg_integer(),
              speed: float(),
              position: float(),
              mode: 0..10,
              offset: non_neg_integer(),
              blend: boolean(),
              is_continuing: boolean(),
              adjust_speed_to_length: boolean()
            }
          | %{type: :set_state, state: non_neg_integer()}
          | %{required(:type) => :set_state_default, optional(:strafe) => boolean()}
          | %{type: :set_mode, mode: non_neg_integer()}
          | %{type: :set_mode_default}
          | %{required(:type) => :set_scale, required(:scale) => float(), optional(:blend) => boolean()}
          | %{required(:type) => :set_velocity_defaults, optional(:blend) => boolean()}
          | %{type: :set_rotation, rotation: position(), blend: boolean()}
          | %{
              required(:type) => :set_position_keys | :set_rotation_keys | :set_velocity_keys,
              required(:keys) => [{non_neg_integer(), position()}],
              optional(:key_type) => 0..3,
              optional(:offset) => non_neg_integer(),
              optional(:blend) => boolean()
            }
          | %{type: :set_state_keys, keys: [{non_neg_integer(), non_neg_integer()}]}
          | %{type: :set_rotation_defaults, blend: boolean()}
          | %{
              type: :set_rotation_spline,
              spline_id: non_neg_integer(),
              speed: float(),
              position: float(),
              mode: 0..10,
              offset: non_neg_integer(),
              blend: boolean(),
              adjust_speed_to_length: boolean()
            }
          | %{type: :set_rotation_face_unit, unit_id: non_neg_integer(), blend: boolean()}
          | %{type: :set_move, move: position(), blend: boolean()}
          | %{type: :set_move_defaults, blend: boolean()}

  @type t :: %__MODULE__{
          guid: non_neg_integer(),
          time: non_neg_integer(),
          time_reset: boolean(),
          server_controlled: boolean(),
          commands: [command()]
        }

  defstruct guid: 0,
            time: 0,
            time_reset: false,
            server_controlled: true,
            commands: []

  @impl true
  def opcode, do: :server_entity_command

  @impl true
  def write(%__MODULE__{} = packet, writer) do
    writer =
      writer
      |> PacketWriter.write_uint32(packet.guid)
      |> PacketWriter.write_uint32(packet.time)
      |> PacketWriter.write_bits(bool_to_bit(packet.time_reset), 1)
      |> PacketWriter.write_bits(bool_to_bit(packet.server_controlled), 1)
      |> PacketWriter.write_bits(length(packet.commands), 5)

    writer = Enum.reduce(packet.commands, writer, &write_command/2)

    {:ok, PacketWriter.flush_bits(writer)}
  end

  defp bool_to_bit(true), do: 1
  defp bool_to_bit(false), do: 0

  # Write individual commands based on :type key

  # SetPlatform: the unit the entity stands on (a mount, a moving platform),
  # 0 for none; its positions are then relative to that unit.
  defp write_command(%{type: :set_platform} = cmd, writer) do
    writer
    |> PacketWriter.write_bits(@cmd_set_platform, 5)
    |> PacketWriter.write_uint32(Map.get(cmd, :unit_id, 0))
  end

  defp write_command(%{type: :set_position} = cmd, writer) do
    writer
    |> PacketWriter.write_bits(@cmd_set_position, 5)
    |> PacketWriter.write_vector3(cmd.position)
    |> PacketWriter.write_bits(bool_to_bit(Map.get(cmd, :blend, false)), 1)
  end

  defp write_command(%{type: :set_position_path} = cmd, writer) do
    positions = cmd |> Map.get(:positions, []) |> client_path()

    writer
    |> PacketWriter.write_bits(@cmd_set_position_path, 5)
    |> PacketWriter.write_bits(length(positions), 10)
    |> write_positions(positions)
    |> PacketWriter.write_packed_float(Map.get(cmd, :speed, 4.0))
    |> PacketWriter.write_bits(spline_type_to_int(Map.get(cmd, :spline_type, :linear)), 2)
    |> PacketWriter.write_bits(spline_mode_to_int(Map.get(cmd, :spline_mode, :one_shot)), 4)
    |> PacketWriter.write_uint32_bits(Map.get(cmd, :offset, 0))
    |> PacketWriter.write_bits(bool_to_bit(Map.get(cmd, :blend, true)), 1)
  end

  # NexusForever SetPositionKeysCommand, SetRotationKeysCommand and SetVelocityKeysCommand (the
  # same layout): the count (10 bits), a time per key (entity time, ms), a vector per key (a
  # position, a rotation as SetRotation has it, or a velocity as three packed floats), the key
  # type (2 bits), the offset and blend. The unit is at each key at its time.
  defp write_command(%{type: type, keys: keys} = cmd, writer)
       when type in [:set_position_keys, :set_rotation_keys, :set_velocity_keys] do
    {id, write} =
      case type do
        :set_position_keys -> {@cmd_set_position_keys, &PacketWriter.write_vector3/2}
        :set_rotation_keys -> {@cmd_set_rotation_keys, &PacketWriter.write_vector3/2}
        :set_velocity_keys -> {@cmd_set_velocity_keys, &PacketWriter.write_packed_vector3/2}
      end

    writer
    |> PacketWriter.write_bits(id, 5)
    |> PacketWriter.write_bits(length(keys), 10)
    |> then(fn w -> Enum.reduce(keys, w, fn {ms, _}, w -> PacketWriter.write_uint32_bits(w, ms) end) end)
    |> then(fn w -> Enum.reduce(keys, w, fn {_, v}, w -> write.(w, v) end) end)
    |> PacketWriter.write_bits(Map.get(cmd, :key_type, 0), 2)
    |> PacketWriter.write_uint32_bits(Map.get(cmd, :offset, 0))
    |> PacketWriter.write_bits(bool_to_bit(Map.get(cmd, :blend, false)), 1)
  end

  # NexusForever SetStateKeysCommand: the count (8 bits), a time per key, the state flags of
  # each key (32 bits), the offset. The state holds from its key to the next.
  defp write_command(%{type: :set_state_keys, keys: keys} = cmd, writer) do
    writer
    |> PacketWriter.write_bits(@cmd_set_state_keys, 5)
    |> PacketWriter.write_bits(length(keys), 8)
    |> then(fn w -> Enum.reduce(keys, w, fn {ms, _}, w -> PacketWriter.write_uint32_bits(w, ms) end) end)
    |> then(fn w -> Enum.reduce(keys, w, fn {_, state}, w -> PacketWriter.write_uint32_bits(w, state) end) end)
    |> PacketWriter.write_uint32_bits(Map.get(cmd, :offset, 0))
  end

  # NexusForever SetPositionSplineCommand; client unpack 0x1400adec0. `position`
  # is the spline time parameter to start from (0.0 = first travelled node).
  defp write_command(%{type: :set_position_spline} = cmd, writer) do
    writer
    |> PacketWriter.write_bits(@cmd_set_position_spline, 5)
    |> PacketWriter.write_uint32_bits(cmd.spline_id)
    |> PacketWriter.write_float32_bits(Map.get(cmd, :speed, 0.0) / 1)
    |> PacketWriter.write_float32_bits(Map.get(cmd, :position, 0.0) / 1)
    |> PacketWriter.write_packed_vector3(Map.get(cmd, :formation, {0.0, 0.0, 0.0}))
    |> PacketWriter.write_bits(Map.get(cmd, :mode, 0), 4)
    |> PacketWriter.write_uint32_bits(Map.get(cmd, :offset, 0))
    |> PacketWriter.write_bits(bool_to_bit(Map.get(cmd, :blend, false)), 1)
    |> PacketWriter.write_bits(bool_to_bit(Map.get(cmd, :is_continuing, false)), 1)
    |> PacketWriter.write_bits(bool_to_bit(Map.get(cmd, :adjust_speed_to_length, true)), 1)
  end

  # The *Default commands each carry one bit (NexusForever: Strafe / Unused / Blend).
  defp write_command(%{type: :set_state_default} = cmd, writer) do
    writer
    |> PacketWriter.write_bits(@cmd_set_state_default, 5)
    |> PacketWriter.write_bits(bool_to_bit(Map.get(cmd, :strafe, false)), 1)
  end

  defp write_command(%{type: :set_mode} = cmd, writer) do
    writer
    |> PacketWriter.write_bits(@cmd_set_mode, 5)
    |> PacketWriter.write_uint32_bits(Map.get(cmd, :mode, 0))
  end

  defp write_command(%{type: :set_mode_default}, writer) do
    writer
    |> PacketWriter.write_bits(@cmd_set_mode_default, 5)
    |> PacketWriter.write_bits(0, 1)
  end

  defp write_command(%{type: :set_scale} = cmd, writer) do
    writer
    |> PacketWriter.write_bits(@cmd_set_scale, 5)
    |> PacketWriter.write_packed_float(cmd.scale / 1)
    |> PacketWriter.write_bits(bool_to_bit(Map.get(cmd, :blend, false)), 1)
  end

  defp write_command(%{type: :set_velocity_defaults} = cmd, writer) do
    writer
    |> PacketWriter.write_bits(@cmd_set_velocity_defaults, 5)
    |> PacketWriter.write_bits(bool_to_bit(Map.get(cmd, :blend, false)), 1)
  end

  defp write_command(%{type: :set_state} = cmd, writer) do
    writer
    |> PacketWriter.write_bits(@cmd_set_state, 5)
    |> PacketWriter.write_uint32_bits(Map.get(cmd, :state, 0))
  end

  defp write_command(%{type: :set_rotation} = cmd, writer) do
    writer
    |> PacketWriter.write_bits(@cmd_set_rotation, 5)
    |> PacketWriter.write_vector3(Map.get(cmd, :rotation, {0.0, 0.0, 0.0}))
    |> PacketWriter.write_bits(bool_to_bit(Map.get(cmd, :blend, false)), 1)
  end

  # NexusForever SetRotationFaceUnitCommand: the client keeps the entity facing
  # the unit.
  defp write_command(%{type: :set_rotation_face_unit} = cmd, writer) do
    writer
    |> PacketWriter.write_bits(@cmd_set_rotation_face_unit, 5)
    |> PacketWriter.write_uint32(cmd.unit_id)
    |> PacketWriter.write_bits(bool_to_bit(Map.get(cmd, :blend, false)), 1)
  end

  # SetRotationSpline: the unit takes its facing from the nodes of a client Spline2 spline
  # (their facing quaternions), at the same time parameter as a SetPositionSpline. Client pack
  # 0x1400ae910, 118 bits; the speed is a packed float (16 bits, the helper 0x1400a8a90 that
  # also packs a SetPositionSpline's formation vector).
  defp write_command(%{type: :set_rotation_spline} = cmd, writer) do
    writer
    |> PacketWriter.write_bits(@cmd_set_rotation_spline, 5)
    |> PacketWriter.write_uint32_bits(cmd.spline_id)
    |> PacketWriter.write_packed_float(Map.get(cmd, :speed, 0.0) / 1)
    |> PacketWriter.write_float32_bits(Map.get(cmd, :position, 0.0) / 1)
    |> PacketWriter.write_bits(Map.get(cmd, :mode, 0), 4)
    |> PacketWriter.write_uint32_bits(Map.get(cmd, :offset, 0))
    |> PacketWriter.write_bits(bool_to_bit(Map.get(cmd, :blend, false)), 1)
    |> PacketWriter.write_bits(bool_to_bit(Map.get(cmd, :adjust_speed_to_length, true)), 1)
  end

  defp write_command(%{type: :set_rotation_defaults} = cmd, writer) do
    writer
    |> PacketWriter.write_bits(@cmd_set_rotation_defaults, 5)
    |> PacketWriter.write_bits(bool_to_bit(Map.get(cmd, :blend, false)), 1)
  end

  defp write_command(%{type: :set_move} = cmd, writer) do
    writer
    |> PacketWriter.write_bits(@cmd_set_move, 5)
    # NexusForever SetMoveCommand: WritePackedVector3 (3 x 16-bit floats)
    |> PacketWriter.write_packed_vector3(Map.get(cmd, :move, {0.0, 0.0, 0.0}))
    |> PacketWriter.write_bits(bool_to_bit(Map.get(cmd, :blend, false)), 1)
  end

  defp write_command(%{type: :set_move_defaults} = cmd, writer) do
    writer
    |> PacketWriter.write_bits(@cmd_set_move_defaults, 5)
    |> PacketWriter.write_bits(bool_to_bit(Map.get(cmd, :blend, false)), 1)
  end

  @doc """
  The points of a SetPositionPath as sent: its count has 10 bits, so at most #{@max_path_points}. A longer path
  (a creature's patrol lap: Thermock Hold's Plainswatch walked 1052 and 1713 points, every 2 m of 531 waypoints)
  was read as its count modulo 1024 and the rest as the speed, and the client failed the whole message (case
  A24, "Invalid or foreign Message Id #1592"). Points on a straight line between their neighbours are left out
  first (the client walks the same line); a path still too long keeps evenly spaced points, its ends included.
  """
  @spec client_path([{number(), number(), number()}]) :: [{number(), number(), number()}]
  def client_path(positions) when length(positions) <= @max_path_points, do: positions

  def client_path(positions) do
    corners = drop_straight(positions)

    if length(corners) <= @max_path_points do
      corners
    else
      points = List.to_tuple(corners)
      last = tuple_size(points) - 1
      for i <- 0..(@max_path_points - 1), do: elem(points, round(i * last / (@max_path_points - 1)))
    end
  end

  defp drop_straight([first | _] = positions) do
    inner =
      positions
      |> Enum.chunk_every(3, 1, :discard)
      |> Enum.reject(fn [a, b, c] -> distance(a, b) + distance(b, c) - distance(a, c) < 1.0e-3 end)
      |> Enum.map(fn [_, b, _] -> b end)

    [first | inner] ++ [List.last(positions)]
  end

  defp distance({ax, ay, az}, {bx, by, bz}),
    do: :math.sqrt((ax - bx) * (ax - bx) + (ay - by) * (ay - by) + (az - bz) * (az - bz))

  defp write_positions(writer, positions) do
    Enum.reduce(positions, writer, fn pos, w ->
      PacketWriter.write_vector3(w, pos)
    end)
  end

  defp spline_type_to_int(:linear), do: @spline_type_linear
  defp spline_type_to_int(:catmull_rom), do: @spline_type_catmull_rom
  defp spline_type_to_int(_), do: @spline_type_linear

  defp spline_mode_to_int(:one_shot), do: @spline_mode_one_shot
  defp spline_mode_to_int(:back_and_forth), do: @spline_mode_back_and_forth
  defp spline_mode_to_int(:cyclic), do: @spline_mode_cyclic
  defp spline_mode_to_int(:one_shot_reverse), do: @spline_mode_one_shot_reverse
  defp spline_mode_to_int(:back_and_forth_reverse), do: @spline_mode_back_and_forth_reverse
  defp spline_mode_to_int(:cyclic_reverse), do: @spline_mode_cyclic_reverse
  defp spline_mode_to_int(_), do: @spline_mode_one_shot
end
