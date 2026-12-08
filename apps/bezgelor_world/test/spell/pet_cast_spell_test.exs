defmodule BezgelorWorld.Spell.PetCastSpellTest do
  @moduledoc """
  PetCastSpell (Spell4Effects 111, 191 rows) did nothing, so the Engineer's bot commands only
  went as far as the player: "Engineer - Artillery Bot - Player Cast - Barrage" (35123) has the
  Artillerybot of the summon spell 42814 (dataBits00) cast its target finder 49502 (dataBits01).
  The zone now has the owner's pets of that summon cast it; with no such pet nothing happens.
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorProtocol.PacketReader

  @summon 42_814
  @barrage 35_123
  @target_finder 49_502

  defp pets({world_id, instance_id}, guid) do
    state = GenServer.call(Instance.via_tuple(world_id, instance_id), :get_state)
    state.player_info[guid] |> Map.get(:pets, %{}) |> Map.keys()
  end

  defp cast(zone, guid, spell4_id),
    do: Instance.cast_spell(zone, guid, %{spell4_id: spell4_id, target_id: guid, user_initiated: false})

  # ServerSpellStart: cast id (32), Spell4 (18), root (18), parent (18), then the caster's unit id.
  defp caster_of(data) do
    r = PacketReader.new(data)
    {:ok, _cast, r} = PacketReader.read_uint32(r)
    {:ok, _spell, r} = PacketReader.read_bits(r, 18)
    {:ok, _root, r} = PacketReader.read_bits(r, 18)
    {:ok, _parent, r} = PacketReader.read_bits(r, 18)
    {:ok, caster, _} = PacketReader.read_uint32(r)
    caster
  end

  test "Barrage has the owner's Artillerybot cast its target finder" do
    zone = start_zone()
    guid = enter(zone, connection(), position: {0.0, 0.0, 0.0}, character: [class: 2])

    cast(zone, guid, @summon)
    assert eventually(fn -> pets(zone, guid) != [] end, 3_000)
    [bot] = pets(zone, guid)

    cast(zone, guid, @barrage)
    data = await_spell_start(@target_finder, 3_000)
    assert caster_of(data) == bot
  end

  test "without the bot, Barrage has no one to command" do
    zone = start_zone()
    guid = enter(zone, connection(), position: {0.0, 0.0, 0.0}, character: [class: 2])

    cast(zone, guid, @barrage)
    packets = collect_packets(1_500)

    refute Enum.any?(packets, fn {op, data} ->
             op == :server_spell_start and match?({:ok, @target_finder, _}, spell_id(data))
           end)
  end

  defp spell_id(data) do
    {:ok, _cast, r} = PacketReader.read_uint32(PacketReader.new(data))
    PacketReader.read_bits(r, 18)
  end
end
