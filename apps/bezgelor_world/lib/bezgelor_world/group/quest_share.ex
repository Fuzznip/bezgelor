defmodule BezgelorWorld.Group.QuestShare do
  @moduledoc """
  Quest sharing (ClientQuestShare / ClientQuestShareResult), run by the zone
  instance that owns the quest logs. NexusForever's QuestManager.QuestShare
  checks the quest (`Quest.CanShare`: Quest2 `questShareEnum` non-zero, state
  Accepted, Achieved or Completed) and stops at a TODO; the rest is designed:

    * Recipients: the sharer's group members in the same zone instance; not
      grouped, the sharer's target if it is a player (NexusForever looks at the
      target). Players who already have the quest active or completed are
      skipped.
    * Each recipient gets ServerQuestShared (sharer unit, quest), which opens
      the client's "X wants to share Y" dialog (QuestLog `Dialog_QuestShare`).
    * The offer is remembered (5 minutes); ClientQuestShareResult accepting it
      accepts the quest like a quest giver would, except that no quest giver
      needs to be in sight (`:shared` in the accept checks). Prerequisites
      (level, faction, earlier quests) still apply.

  Offers live in the zone state under `:quest_shares`
  (`%{recipient_guid => %{quest_id => {sharer_guid, expires_ms}}}`).
  """

  alias BezgelorCore.EntityId
  alias BezgelorProtocol.Packets.World.ServerQuestShared
  alias BezgelorWorld.Group.Manager
  alias BezgelorWorld.Quest.{Info, QuestLog}

  @offer_ms 5 * 60 * 1000

  @doc """
  A player shares `quest_id`. Returns the new zone state and the
  `{recipient_guid, packet}` list to send.
  """
  def share(state, guid, quest_id, now_ms) do
    with %{quests: %QuestLog{} = log} = info <- state.player_info[guid],
         true <- can_share?(log, quest_id) do
      recipients = recipients(state, guid, info) |> Enum.filter(&wants?(state, &1, quest_id))

      shares =
        Enum.reduce(recipients, Map.get(state, :quest_shares, %{}), fn recipient, shares ->
          Map.update(
            shares,
            recipient,
            %{quest_id => {guid, now_ms + @offer_ms}},
            &Map.put(&1, quest_id, {guid, now_ms + @offer_ms})
          )
        end)

      packet = %ServerQuestShared{sharer_unit_id: guid, quest_id: quest_id}
      {Map.put(state, :quest_shares, shares), Enum.map(recipients, &{&1, packet})}
    else
      _ -> {state, []}
    end
  end

  @doc """
  A player answered a share. `{:accept, quest_id, state}` when it accepted a
  standing offer (the zone then accepts that quest), otherwise
  `{:ignore, state}`.

  The real client sends QuestId 0 in ClientQuestShareResult (captured
  2026-12-06: accept `0080`, decline `0000`, after a ServerQuestShared for
  quest 4847), so quest 0 answers the player's latest offer.
  """
  def answer(state, guid, quest_id, accept?, now_ms) do
    shares = Map.get(state, :quest_shares, %{})
    offers = Map.get(shares, guid, %{})

    quest_id =
      if quest_id == 0 and offers != %{},
        do: offers |> Enum.max_by(fn {_id, {_sharer, expires}} -> expires end) |> elem(0),
        else: quest_id

    case offers[quest_id] do
      {_sharer, expires} ->
        offers = Map.delete(offers, quest_id)

        shares =
          if offers == %{}, do: Map.delete(shares, guid), else: Map.put(shares, guid, offers)

        state = Map.put(state, :quest_shares, shares)
        if accept? and expires > now_ms, do: {:accept, quest_id, state}, else: {:ignore, state}

      nil ->
        {:ignore, state}
    end
  end

  @doc "Quest.CanShare: shareable quest (questShareEnum) the player has accepted, achieved or completed."
  def can_share?(log, quest_id) do
    with state when state in [1, 2, 3] <- QuestLog.quest_state(log, quest_id),
         {:ok, info} <- Info.get(quest_id) do
      Info.field(info, :questShareEnum) != 0
    else
      _ -> false
    end
  end

  defp recipients(state, guid, info) do
    case info.character do
      %{id: cid} when is_integer(cid) ->
        case Manager.members(cid) do
          [] ->
            target = info[:target]

            if is_integer(target) and target != guid and Map.has_key?(state.player_info, target),
              do: [target],
              else: []

          members ->
            for member <- members,
                member != cid,
                member_guid = EntityId.player(member),
                Map.has_key?(state.player_info, member_guid),
                do: member_guid
        end

      _ ->
        []
    end
  end

  # Not for players who have it active or have completed it.
  defp wants?(state, guid, quest_id) do
    case state.player_info[guid] do
      %{quests: %QuestLog{} = log} -> QuestLog.quest_state(log, quest_id) not in [1, 2, 3]
      _ -> false
    end
  end
end
