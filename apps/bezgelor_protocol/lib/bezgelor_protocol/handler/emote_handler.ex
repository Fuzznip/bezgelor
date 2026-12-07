defmodule BezgelorProtocol.Handler.EmoteHandler do
  @moduledoc """
  Handles ClientEmote (0x037E): the player played an emote; everyone else in
  the zone sees it (NexusForever `ClientEmoteHandler` -> ServerEmote to the
  visible players). Layout: EmoteId 14 bits, Seed uint32, TargetUnitId uint32,
  Targeted 1 bit, Silent 1 bit.
  """

  @behaviour BezgelorProtocol.Handler
  @compile {:no_warn_undefined,
            [
              BezgelorWorld.Zone.Instance,
              BezgelorWorld.Progress,
              BezgelorWorld.Handler.ChairHandler
            ]}

  alias BezgelorProtocol.PacketReader
  alias BezgelorProtocol.Packets.World.ServerEmote
  alias BezgelorWorld.Handler.ChairHandler
  alias BezgelorWorld.Zone.Instance, as: ZoneInstance

  require Logger

  @impl true
  def handle(payload, state) do
    session = state.session_data

    state =
      with {:ok, emote} <- read(payload),
           world_id when not is_nil(world_id) <- session[:world_id],
           guid when not is_nil(guid) <- session[:entity_guid] do
        # Emote 0 stands a seated player up (NexusForever ClientEmoteHandler: Unsit).
        state = if emote.emote_id == 0, do: ChairHandler.stand_up(state), else: state

        ZoneInstance.broadcast_packet(
          {world_id, session[:instance_id] || 1},
          %ServerEmote{
            emotes_id: emote.emote_id,
            seed: emote.seed,
            source_unit_id: guid,
            target_unit_id: emote.target_unit_id,
            targeted: emote.targeted,
            silent: emote.silent
          },
          guid
        )

        publish_emote(state, emote)
        credit_quests(state, emote)
        state
      else
        {:error, reason} ->
          Logger.warning("Failed to parse ClientEmote: #{inspect(reason)}")
          state

        _ ->
          state
      end

    {:ok, state}
  end

  # Achievements: an emote aimed at a creature ("You found X and flexed at him").
  defp publish_emote(state, %{targeted: true, target_unit_id: target} = emote) when target != 0 do
    session = state.session_data

    with character_id when is_integer(character_id) <- session[:character_id],
         %{entity: %{creature_id: creature_id}} when is_integer(creature_id) <-
           ZoneInstance.get_creature({session[:world_id], session[:instance_id] || 1}, target) do
      Bezgelor.Events.emit(:social_emote, %{character_id: character_id, creature_id: creature_id, emote_id: emote.emote_id})
    else
      _ -> :ok
    end
  catch
    :exit, _ -> :ok
  end

  defp publish_emote(_state, _emote), do: :ok

  # Quests: "Shout at the citizens", "Perform a /kneel before the shrine". The zone finds the unit
  # (the one aimed at, or with no target the nearest one the emote would count for) and the
  # objectives that name this emote (`BezgelorWorld.Quest.ObjectiveRules.emote_matches?/4`).
  defp credit_quests(state, emote) do
    session = state.session_data
    target = if emote.targeted, do: emote.target_unit_id, else: 0

    ZoneInstance.entity_emote({session[:world_id], session[:instance_id] || 1}, session[:entity_guid], target, emote.emote_id)
  catch
    :exit, _ -> :ok
  end

  @doc "Parse ClientEmote."
  @spec read(binary()) :: {:ok, map()} | {:error, term()}
  def read(payload) do
    r = PacketReader.new(payload)

    with {:ok, emote_id, r} <- PacketReader.read_bits(r, 14),
         {:ok, seed, r} <- PacketReader.read_uint32(r),
         {:ok, target, r} <- PacketReader.read_uint32(r),
         {:ok, targeted, r} <- PacketReader.read_bit(r),
         {:ok, silent, _r} <- PacketReader.read_bit(r) do
      {:ok, %{emote_id: emote_id, seed: seed, target_unit_id: target, targeted: targeted == 1, silent: silent == 1}}
    end
  end
end
