defmodule BezgelorWorld.Zone.SubdueHooks do
  @moduledoc """
  Subdue (CCState 24) on a player: the weapon drops, and the player gets it back by walking to it.

  ## Evidence

    * **What Subdue is.** The client's tooltip for the Esper's Incapacitate (text 246916): "Subdue:
      Prevents ability usage for $(eff=75512.durationMS)s, or until after your weapon has been
      recovered." So every Subdue, whatever spell lands it, ends early when the weapon is recovered.
    * **The weapon is a unit the server spawns.** Creature2 60075 is "Disarmed Weapon - CC State
      Master Creature" (an attached visual group, 18391), and GameFormula 608 names it (`dataint0`).
      The client never reads GameFormula 608 (WildStar64.exe 1.7.8.16042: of the 964 calls to its
      GameFormula getter 0x140200220, none passes 608), and it has no message besides
      ServerEntityCCStateSet / Remove / TetherUnit for crowd control (its message table: no
      0x0882-0x0884). So the formula is the server's, and the weapon reaches the client as a creature.
    * **The player's weapon is the server's to hide.** The client's CC handler (0x45de60) runs one case
      for Disarm (3) and Subdue (24) that changes a unit's weapon visual itself, and skips Player (20)
      and Ghost (23) units (the test at 0x45df29). For a player, the server sends the change:
      ServerEntityVisualUpdate without the weapon slot (ItemSlot 20), and with it again on recovery.

  ## What the server does (designed)

    * When the first Subdue lands on a player, a Disarmed Weapon is spawned (passive, stationary,
      invulnerable, owned by the player, showing the player's weapon) at the point the cast chose
      (`subdue_at`, a script's), else `@away_m` from the player, away from the caster within
      `@arc_deg` (`placement/3`); the player's weapon is hidden.
    * Walking to within `@reach_m` of it removes every Subdue on the player.
    * When the last Subdue goes (recovered, expired, dispelled, death), the weapon unit goes and the
      player's weapon shows again. A player who leaves the zone takes it away too.

  The distance, arc and reach are guesses (docs/design/designed-values.md, "Subdue drops the weapon").
  """

  alias BezgelorData.Store
  alias BezgelorProtocol.{Connection, CreatureMovement, PacketWriter, Teleport}
  alias BezgelorProtocol.Packets.World.{ServerEntityCreate, ServerEntityTargetUnit, ServerEntityVisualUpdate}
  alias BezgelorWorld.EquipmentRefresh
  alias BezgelorWorld.Zone.Creatures

  require Logger

  @cc_subdue 24
  @weapon_formula 608
  @default_weapon_creature 60_075
  @weapon_slot 20
  @away_m 10.0
  @arc_deg 90.0
  @reach_m 2.0
  # The weapon's flight from the player to where it lands (guess: reference footage shows it fly out).
  @fly_ms 1_000
  @fly_height_m 3.0

  @doc "The Subdue CCState."
  def cc_state, do: @cc_subdue

  @doc "How near the weapon a player must come to recover it."
  def reach_m, do: @reach_m

  @doc """
  The player's aura `events` changed: a first Subdue drops the weapon, the last one gone gives it back.
  `ops`: `introduce.(state, guid)`, `despawn.(state, guid)`, `position.(state, guid)` (a unit's
  position or nil).
  """
  def aura_events(state, guid, events, ops) do
    info = state.player_info[guid]
    subdued? = subdued?(info)

    cond do
      info == nil ->
        state

      subdued? and not Map.has_key?(info, :subdue) ->
        case Enum.find(events, &match?({:added, %{cc_state: @cc_subdue}}, &1)) do
          {:added, aura} -> drop(state, guid, aura, ops)
          nil -> state
        end

      not subdued? and Map.has_key?(info, :subdue) ->
        recovered(state, guid, ops)

      true ->
        state
    end
  end

  @doc "The player moved to `position`: at their weapon, they pick it up (`remove.(state, guid)` ends the Subdues)."
  def moved(state, guid, position, remove) do
    with %{subdue: %{at: at}} <- state.player_info[guid],
         true <- distance(position, at) <= @reach_m do
      remove.(state, guid)
    else
      _ -> state
    end
  end

  @doc "The player leaves the zone: their weapon unit goes with them."
  def left(state, guid, ops) do
    case state.player_info[guid] do
      %{subdue: %{weapon: weapon}} -> ops.despawn.(state, weapon)
      _ -> state
    end
  end

  @doc """
  Where the weapon drops when the cast did not say: `@away_m` from the player at `{x, y, z}`, in a
  direction within `@arc_deg` of the one away from the caster at `from` (any direction without one).
  """
  def placement({x, y, z}, from, rand \\ &:rand.uniform/0) do
    base =
      case from do
        {fx, _, fz} when abs(x - fx) + abs(z - fz) > 0.01 -> :math.atan2(z - fz, x - fx)
        _ -> rand.() * 2 * :math.pi()
      end

    angle = base + (rand.() - 0.5) * @arc_deg * :math.pi() / 180
    {x + :math.cos(angle) * @away_m, y, z + :math.sin(angle) * @away_m}
  end

  @doc "The Disarmed Weapon's Creature2: GameFormula 608's `dataint0`."
  def weapon_creature do
    case Store.get_game_formula(@weapon_formula) do
      {:ok, %{dataint0: id}} when is_integer(id) and id > 0 -> id
      _ -> @default_weapon_creature
    end
  end

  defp subdued?(nil), do: false

  defp subdued?(info),
    do: Enum.any?(Map.get(info, :auras) || %{}, fn {_, a} -> Map.get(a, :cc_state) == @cc_subdue end)

  defp drop(state, guid, aura, ops) do
    info = state.player_info[guid]
    player_at = ops.position.(state, guid)

    at =
      case Map.get(aura, :subdue_at) do
        {_, _, _} = at -> at
        _ when player_at != nil -> placement(player_at, ops.position.(state, Map.get(aura, :caster_guid)))
        _ -> nil
      end

    weapon_visual = weapon_visual(info)

    spawn_def = %{
      creature_id: weapon_creature(),
      position: Tuple.to_list(at || {0.0, 0.0, 0.0}),
      rotation: {0.0, 0.0, 0.0},
      owner: guid,
      visible_items: List.wrap(weapon_visual)
    }

    with {_, _, _} <- at,
         {{:ok, weapon}, cs} <- Creatures.spawn_dynamic(state.zone_creatures, spawn_def) do
      cs =
        Creatures.update(cs, weapon, fn c ->
          c
          |> Map.update(:script_flags, %{passive: true, stationary: true, invulnerable: true}, &Map.merge(&1, %{passive: true, stationary: true, invulnerable: true}))
          |> Map.put(:auto_attack, false)
        end)

      state = %{state | zone_creatures: cs}
      state = put_in(state.player_info[guid], Map.put(info, :subdue, %{weapon: weapon, at: at}))
      Logger.debug("[Subdue] #{guid} dropped their weapon at #{inspect(at)} (#{weapon})")
      broadcast_visuals(state, guid, info.character, false)
      state = ops.introduce.(state, weapon)
      fly_out(state, weapon, player_at, at)
      target_link(state, weapon, guid)
      state
    else
      other ->
        Logger.warning("[Subdue] no weapon unit for #{guid}: #{inspect(other)}")
        state
    end
  end

  defp recovered(state, guid, ops) do
    {%{weapon: weapon}, info} = Map.pop(state.player_info[guid], :subdue)
    state = put_in(state.player_info[guid], info)
    Logger.debug("[Subdue] #{guid} has their weapon again")
    state = ops.despawn.(state, weapon)
    EquipmentRefresh.refresh_visuals(state, guid)
  end

  # The weapon flies from the player to where it lands (the keys of a thrown unit, Teleport.flight_commands/3).
  defp fly_out(_state, _weapon, nil, _at), do: :ok
  defp fly_out(_state, _weapon, from, at) when from == at, do: :ok

  defp fly_out(state, weapon, from, at) do
    commands =
      Teleport.flight_commands(from, at, %{
        ms: @fly_ms,
        height: @fly_height_m,
        clock: BezgelorCore.EntityClock.now(),
        facing: 0.0
      })

    broadcast(state, :server_entity_command, CreatureMovement.encode(weapon, commands))
  end

  @doc """
  ServerEntityTargetUnit to the zone: `unit` targets `player`. A unit a crowd control links to its player
  (a dropped weapon, a tether's anchor) is shown with the player as its target, so what its model draws
  to its target reaches the player (a guess: the client draws the line itself, and neither the CC states
  nor the spells carry a visual for it).
  """
  def target_link(state, unit, player) do
    {:ok, writer} =
      ServerEntityTargetUnit.write(%ServerEntityTargetUnit{unit_id: unit, new_target_id: player}, PacketWriter.new())

    broadcast(state, :server_entity_target_unit, PacketWriter.to_binary(writer))
  end

  defp broadcast(state, opcode, data),
    do: Enum.each(state.player_info, fn {_guid, info} -> Connection.send_packet(info.connection, opcode, data) end)

  # The player's weapon visual (ItemSlot 20), or nil.
  defp weapon_visual(%{character: character}) do
    character
    |> ServerEntityCreate.player_visuals(default_gear: false)
    |> Enum.find(&match?({@weapon_slot, display, _, _} when display > 0, &1))
  rescue
    _ -> nil
  end

  defp weapon_visual(_info), do: nil

  # The player's visuals to the zone, without the weapon while subdued.
  defp broadcast_visuals(state, guid, character, with_weapon?) do
    update = EquipmentRefresh.visual_update(guid, character)

    update =
      if with_weapon?,
        do: update,
        else: %{update | item_visuals: Enum.reject(update.item_visuals, &match?({@weapon_slot, _, _, _}, &1))}

    {:ok, writer} = ServerEntityVisualUpdate.write(update, PacketWriter.new())
    payload = PacketWriter.to_binary(writer)

    Enum.each(state.player_info, fn {_guid, other} ->
      Connection.send_packet(other.connection, :server_entity_visual_update, payload)
    end)
  rescue
    error -> Logger.warning("[Subdue] could not send the visuals of #{guid}: #{Exception.message(error)}")
  end

  defp distance({ax, _, az}, {bx, _, bz}), do: :math.sqrt((ax - bx) * (ax - bx) + (az - bz) * (az - bz))
end
