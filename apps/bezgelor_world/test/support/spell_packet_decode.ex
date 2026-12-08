defmodule BezgelorWorld.Test.SpellPacketDecode do
  @moduledoc """
  Reads back the cast packets the server writes (ServerSpellStart, ServerSpellConfirmCast,
  ServerSpellGo), for tests that check where a cast was placed. Layouts as the writers in
  `BezgelorProtocol.Packets.World` (`ServerSpellStart`, `ServerSpellConfirmCast`, `ServerSpellGo`,
  `SpellPositions`, `SpellTargetInfo`).
  """

  alias BezgelorProtocol.PacketReader

  @doc """
  ServerSpellStart: `%{server_unique_id, spell4_id, caster_id, primary_target_id, field_position,
  initial_positions, telegraphs}` (`initial_positions`: `%{unit_id, flags, position}`).
  """
  def start(bin) do
    r = PacketReader.new(bin)
    {:ok, id, r} = PacketReader.read_uint32(r)
    {:ok, spell4_id, r} = PacketReader.read_bits(r, 18)
    {:ok, _root, r} = PacketReader.read_bits(r, 18)
    {:ok, _parent, r} = PacketReader.read_bits(r, 18)
    {:ok, caster, r} = PacketReader.read_uint32(r)
    {:ok, _unused, r} = PacketReader.read_uint16(r)
    {:ok, primary, r} = PacketReader.read_uint32(r)
    {position, r} = position(r)
    {:ok, _yaw, r} = PacketReader.read_float32(r)
    {initial, r} = initial_positions(r)
    {telegraphs, _r} = telegraph_positions(r)

    %{
      server_unique_id: id,
      spell4_id: spell4_id,
      caster_id: caster,
      primary_target_id: primary,
      field_position: position,
      initial_positions: initial,
      telegraphs: telegraphs
    }
  end

  @doc """
  ServerSpellConfirmCast: `%{client_cast_id, server_unique_id, primary_target_id, position,
  initial_positions, telegraphs}`.
  """
  def confirm(bin) do
    r = PacketReader.new(bin)
    {:ok, client_id, r} = PacketReader.read_uint32(r)
    {:ok, id, r} = PacketReader.read_uint32(r)
    {:ok, primary, r} = PacketReader.read_uint32(r)
    {position, r} = position(r)
    {:ok, _yaw, r} = PacketReader.read_float32(r)
    {initial, r} = initial_positions(r)
    {telegraphs, _r} = telegraph_positions(r)

    %{
      client_cast_id: client_id,
      server_unique_id: id,
      primary_target_id: primary,
      position: position,
      initial_positions: initial,
      telegraphs: telegraphs
    }
  end

  @doc """
  ServerSpellGo: `%{server_unique_id, primary_destination, target_ids, targets, initial_positions,
  telegraphs}` (`targets`: `%{unit_id, flags, effects}` in order; `effects`:
  `%{spell4_effect_id, delay_time}`).
  """
  def go(bin) do
    r = PacketReader.new(bin)
    {:ok, id, r} = PacketReader.read_uint32(r)
    {:ok, _ignore_cooldown, r} = PacketReader.read_bits(r, 1)
    {destination, r} = position(r)
    {:ok, count, r} = PacketReader.read_bits(r, 8)

    {targets, r} =
      Enum.reduce(List.duplicate(nil, count), {[], r}, fn _, {acc, r} ->
        {target, r} = target_info(r)
        {acc ++ [target], r}
      end)

    {initial, r} = initial_positions(r)
    {telegraphs, _r} = telegraph_positions(r)

    %{
      server_unique_id: id,
      primary_destination: destination,
      target_ids: Enum.map(targets, & &1.unit_id),
      targets: targets,
      initial_positions: initial,
      telegraphs: telegraphs
    }
  end

  @doc """
  ServerEntityCreate of a unit spawned through the creature pipeline (a NonPlayer-model entity
  type): `%{guid, entity_type, creature_id}`.
  """
  def entity_create(bin) do
    r = PacketReader.new(bin)
    {:ok, guid, r} = PacketReader.read_uint32(r)
    {:ok, entity_type, r} = PacketReader.read_bits(r, 6)
    {:ok, creature_id, _r} = PacketReader.read_bits(r, 18)
    %{guid: guid, entity_type: entity_type, creature_id: creature_id}
  end

  @doc """
  ServerEntityCommand: `%{guid, commands}`, the commands in order as `{:set_rotation, yaw}`,
  `{:face_unit, unit_id}`, `{:set_position, position}` or the command id of any other (the reading
  stops at the first command it does not know the size of). With `blend: true` a face-unit
  command keeps its blend bit, `{:face_unit, unit_id, blend}` (0 or 1), and the map has the
  header's command `count`.
  """
  def entity_command(bin, opts \\ []) do
    blend? = Keyword.get(opts, :blend, false)
    r = PacketReader.new(bin)
    {:ok, guid, r} = PacketReader.read_uint32(r)
    {:ok, _time, r} = PacketReader.read_uint32(r)
    {:ok, _reset, r} = PacketReader.read_bits(r, 1)
    {:ok, _server_controlled, r} = PacketReader.read_bits(r, 1)
    {:ok, count, r} = PacketReader.read_bits(r, 5)
    commands = commands(r, count, blend?)

    if blend?,
      do: %{guid: guid, count: count, commands: commands},
      else: %{guid: guid, commands: commands}
  end

  defp commands(_r, 0, _blend?), do: []

  defp commands(r, n, blend?) do
    {:ok, id, r} = PacketReader.read_bits(r, 5)

    case id do
      14 ->
        {{yaw, _, _}, r} = position(r)
        {:ok, _blend, r} = PacketReader.read_bits(r, 1)
        [{:set_rotation, yaw} | commands(r, n - 1, blend?)]

      18 ->
        {:ok, unit, r} = PacketReader.read_uint32(r)
        {:ok, blend, r} = PacketReader.read_bits(r, 1)
        face = if blend?, do: {:face_unit, unit, blend}, else: {:face_unit, unit}
        [face | commands(r, n - 1, blend?)]

      2 ->
        {at, r} = position(r)
        {:ok, _blend, r} = PacketReader.read_bits(r, 1)
        [{:set_position, at} | commands(r, n - 1, blend?)]

      id when id in [13, 26, 10, 29, 21] ->
        {:ok, _flag, r} = PacketReader.read_bits(r, 1)
        [id | commands(r, n - 1, blend?)]

      other ->
        [other]
    end
  end

  defp target_info(r) do
    {:ok, unit_id, r} = PacketReader.read_uint32(r)
    {:ok, _ndx, r} = PacketReader.read_bits(r, 8)
    {:ok, flags, r} = PacketReader.read_bits(r, 8)
    {:ok, _instances, r} = PacketReader.read_bits(r, 16)
    {:ok, _result, r} = PacketReader.read_bits(r, 4)
    {:ok, count, r} = PacketReader.read_bits(r, 8)

    {effects, r} =
      Enum.reduce(List.duplicate(nil, count), {[], r}, fn _, {acc, r} ->
        {effect, r} = effect_info(r)
        {acc ++ [effect], r}
      end)

    {%{unit_id: unit_id, flags: flags, effects: effects}, r}
  end

  defp effect_info(r) do
    {:ok, effect_id, r} = PacketReader.read_bits(r, 19)
    {:ok, _unique, r} = PacketReader.read_uint32(r)
    {:ok, delay, r} = PacketReader.read_uint32(r)
    {:ok, _remaining, r} = PacketReader.read_uint32(r)
    {:ok, kind, r} = PacketReader.read_bits(r, 2)
    effect = %{spell4_effect_id: effect_id, delay_time: delay}

    if kind == 1 do
      r = Enum.reduce(1..7, r, fn _, r -> elem(PacketReader.read_uint32(r), 2) end)
      {:ok, _killed, r} = PacketReader.read_bits(r, 1)
      {:ok, _result, r} = PacketReader.read_bits(r, 4)
      {:ok, _type, r} = PacketReader.read_bits(r, 3)
      {:ok, 0, r} = PacketReader.read_bits(r, 8)
      {effect, r}
    else
      {:ok, _, r} = PacketReader.read_bits(r, 1)
      {effect, r}
    end
  end

  defp initial_positions(r) do
    {:ok, count, r} = PacketReader.read_bits(r, 8)

    Enum.reduce(List.duplicate(nil, count), {[], r}, fn _, {acc, r} ->
      {:ok, unit, r} = PacketReader.read_uint32(r)
      {:ok, flags, r} = PacketReader.read_bits(r, 8)
      {position, r} = position(r)
      {:ok, _yaw, r} = PacketReader.read_float32(r)
      {:ok, _pitch, r} = PacketReader.read_float32(r)
      {acc ++ [%{unit_id: unit, flags: flags, position: position}], r}
    end)
  end

  defp telegraph_positions(r) do
    {:ok, count, r} = PacketReader.read_bits(r, 8)

    Enum.reduce(List.duplicate(nil, count), {[], r}, fn _, {acc, r} ->
      {:ok, telegraph, r} = PacketReader.read_uint16(r)
      {:ok, attached, r} = PacketReader.read_uint32(r)
      {:ok, _flags, r} = PacketReader.read_bits(r, 8)
      {position, r} = position(r)
      {:ok, yaw, r} = PacketReader.read_float32(r)
      {:ok, _pitch, r} = PacketReader.read_float32(r)

      {acc ++
         [%{telegraph_id: telegraph, attached_unit_id: attached, position: position, yaw: yaw}],
       r}
    end)
  end

  defp position(r) do
    {:ok, x, r} = PacketReader.read_float32(r)
    {:ok, y, r} = PacketReader.read_float32(r)
    {:ok, z, r} = PacketReader.read_float32(r)
    {{x, y, z}, r}
  end
end
