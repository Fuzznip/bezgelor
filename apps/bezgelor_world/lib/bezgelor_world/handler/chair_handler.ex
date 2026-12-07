defmodule BezgelorWorld.Handler.ChairHandler do
  @moduledoc """
  Sitting on chairs (ClientEntityInteractChair 0x014E; NexusForever `ClientEntityInteractChairHandler`,
  `Player.Sit` / `Player.Unsit`).

  A chair is a unit whose Creature2 `activationFlags` has 0x200000 (benches, stools and seats in towns).
  The player clicks one; the server checks the unit is a chair in the player's zone and tells everyone
  there that the chair is in use (ServerUnitInUse) and the player sits on it (ServerUnitSetChair); the
  client seats the unit (0x1403dc1e0). Sitting on another chair stands up from the first. The player
  stands up with a ClientEmote of id 0 (`BezgelorProtocol.Handler.EmoteHandler` calls `stand_up/1`, as
  NexusForever's `ClientEmoteHandler` calls `Unsit`) or a ClientEntityInteractChair with `remove` set
  (the client was not seen sending one). The chair sat on is kept in the session (`:chair`).
  """
  @behaviour BezgelorProtocol.Handler

  import Bitwise

  alias BezgelorProtocol.PacketReader

  alias BezgelorProtocol.Packets.World.{
    ClientEntityInteractChair,
    ServerUnitInUse,
    ServerUnitSetChair
  }

  alias BezgelorWorld.Interaction
  alias BezgelorWorld.Zone.Instance, as: ZoneInstance

  require Logger

  # Creature2 activationFlags: the unit can be sat on.
  @chair_flag 0x200000

  @impl true
  def handle(payload, state) do
    case ClientEntityInteractChair.read(PacketReader.new(payload)) do
      {:ok, packet, _reader} ->
        {:ok, interact(state, packet)}

      {:error, reason} ->
        Logger.warning("[Chair] Could not parse ClientEntityInteractChair: #{inspect(reason)}")
        {:ok, state}
    end
  end

  @doc "Sit on the chair the packet names, or stand up (`remove`)."
  @spec interact(map(), ClientEntityInteractChair.t()) :: map()
  def interact(state, %ClientEntityInteractChair{remove: true}), do: stand_up(state)

  def interact(state, %ClientEntityInteractChair{chair_unit_id: chair}) do
    session = state.session_data

    with guid when is_integer(guid) <- session[:entity_guid],
         {:ok, %{creature_id: creature_id}} <- Interaction.unit(session, chair),
         true <- chair?(creature_id) do
      state = stand_up(state)

      broadcast(session, [
        %ServerUnitInUse{unit_id: chair, in_use: true},
        %ServerUnitSetChair{unit_id: guid, chair_unit_id: chair}
      ])

      put_in(state.session_data[:chair], chair)
    else
      _ ->
        Logger.debug("[Chair] #{inspect(session[:entity_guid])} cannot sit on unit #{chair}")
        state
    end
  end

  @doc "Stand up from the chair the player sits on, if any."
  @spec stand_up(map()) :: map()
  def stand_up(state) do
    session = state.session_data

    case {session[:chair], session[:entity_guid]} do
      {chair, guid} when is_integer(chair) and is_integer(guid) ->
        broadcast(session, [
          %ServerUnitInUse{unit_id: chair, in_use: false},
          %ServerUnitSetChair{unit_id: guid, chair_unit_id: 0}
        ])

        %{state | session_data: Map.delete(session, :chair)}

      _ ->
        state
    end
  end

  @doc "Can Creature2 `creature_id` be sat on (activationFlags 0x200000)?"
  @spec chair?(non_neg_integer() | nil) :: boolean()
  def chair?(creature_id) when is_integer(creature_id) do
    case BezgelorData.Store.get_creature_full(creature_id) do
      {:ok, %{activationFlags: flags}} when is_integer(flags) -> (flags &&& @chair_flag) != 0
      _ -> false
    end
  end

  def chair?(_creature_id), do: false

  defp broadcast(session, packets) do
    zone = {session[:world_id], session[:instance_id] || 1}
    Enum.each(packets, &ZoneInstance.broadcast_packet(zone, &1))
  end
end
