defmodule BezgelorWorld.Spell.FactionSetTest do
  @moduledoc """
  FactionSet (Spell4Effects 9, 186 rows) did nothing, so a quest disguise left the player of its
  own faction: "Q893 - Item - Crowe Bandit Disguise" (spell 890) makes the player of the bandits'
  faction (276) for 3 minutes. While the aura lasts the player is of that faction (as creature
  combat and spells see it) and everyone is told (ServerEntityFaction); when it goes, the
  character's own faction comes back.
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorWorld.Zone.PlayerAuras

  @disguise 890
  @bandits 276

  defp faction_packet?(data, guid, faction),
    do: match?(<<^guid::little-32, _::binary>>, data) and decode_faction(data) == faction

  # unit id u32, then the faction (Faction2 id, 14 bits)
  defp decode_faction(<<_guid::little-32, rest::binary>>) do
    <<word::little-16, _::binary>> = rest <> <<0, 0>>
    Bitwise.band(word, 0x3FFF)
  end

  test "the Crowe Bandit Disguise makes the player a bandit while it lasts" do
    zone = start_zone()
    guid = enter(zone, connection(), position: {0.0, 0.0, 0.0}, character: [faction_id: 167])

    Instance.cast_spell(zone, guid, %{spell4_id: @disguise, target_id: guid, user_initiated: false})

    data = await_packet(:server_entity_faction, 5_000)
    assert faction_packet?(data, guid, @bandits)

    assert PlayerAuras.faction(player_info(zone, guid)) == @bandits

    # The disguise ends: the Exile is an Exile again.
    assert {:ok, _} = Instance.clear_auras(zone, guid)
    data = await_packet(:server_entity_faction, 5_000)
    assert faction_packet?(data, guid, 167)
    assert PlayerAuras.faction(player_info(zone, guid)) == nil
  end

  defp player_info({world_id, instance_id}, guid) do
    state = GenServer.call(Instance.via_tuple(world_id, instance_id), :get_state)
    state.player_info[guid]
  end
end
