defmodule BezgelorWorld.Handler.ItemUseHandler do
  @moduledoc """
  ClientItemUse (0x0943), NexusForever `ClientItemUseHandler`: the player uses an
  item. Quest items, path items, mount items and consumables all go through the
  same steps:

    1. the item at the packet's location (any container the player may reach)
       and its ItemSpecial (`BezgelorData.Store.get_item_special/1`, Item2's
       itemSpecialId00); an item or special that isn't there, a special that
       casts nothing on use, or an item with nothing left is answered with a
       refused cast (ServerSpellCastResult, "spell unknown", carrying the client's
       CastingId so it drops the cast it made);
    2. the special's prerequisite (`BezgelorWorld.Spell.Prerequisite`), checked in
       the player's zone; not met is NexusForever's GenericError UnlockItemFailed
       plus the refused cast;
    3. the Spell4IdOnActivate is cast through the zone's normal cast path
       (`Zone.Instance.use_item/5`) at the packet's target. A cast the caster refuses
       (still on cooldown, global cooldown, costs) is answered by the caster with
       ServerSpellCastResult; a second press while a cast of the same item is going
       is refused the same way (it would cancel and restart the cast).
    4. the item is used up (`BezgelorWorld.ItemUse`, NexusForever `Inventory.ItemUse`:
       a charge or one of the stack; an item with neither, a quest clicky, costs
       nothing) when the cast executes, not when it starts: a cast that is
       cancelled or interrupted (the player moves) first costs nothing.

  An item that starts a quest (Item2 `quest2IdActivation`; "Use to start quest" in its tooltip)
  has no special: the client builds the offer from its own tables (there is no quest-offer
  message; `DialogSys.IsItemQuestGiver` marks the dialog) and accepting it sends ClientQuestAccept
  with the item's location (`BezgelorWorld.Zone.PlayerQuests.accept/5`). A ClientItemUse for it
  is ignored, not refused, so the client has no cast to cancel.

  The cooldown is the cast spell's own (Spell4.cooldown); ItemSpecial has no cooldown
  or charge columns.
  """
  @behaviour BezgelorProtocol.Handler

  alias BezgelorProtocol.PacketReader
  alias BezgelorProtocol.Packets.World.{ClientItemUse, ServerGenericError, ServerSpellCastResult}
  alias BezgelorWorld.Bank.Access
  alias BezgelorWorld.Handler.InventoryHandler
  alias BezgelorWorld.Inventory
  alias BezgelorWorld.Spell.Caster
  alias BezgelorWorld.Zone.Instance, as: ZoneInstance

  require Logger

  # NexusForever GenericError.UnlockItemFailed (its handler's "confirm right error message" TODO).
  @unlock_item_failed 0x51

  @impl true
  def handle(payload, state) do
    case ClientItemUse.read(PacketReader.new(payload)) do
      {:ok, %ClientItemUse{} = use, _reader} ->
        session = state.session_data
        gate = Access.check(session, [use.location])

        InventoryHandler.run(state, "ClientItemUse", fn model ->
          with :ok <- gate,
               {:ok, item, special} <- find(model, use),
               :ok <- check_usable(model, item) do
            cast(model, item, special, use, session)
          else
            {:error, reason} when reason in [:no_special, :nothing_left] ->
              {:error, cast_result(use, 0, :spell_unknown)}

            {:error, reason} ->
              {:ignore, reason}
          end
        end)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp find(model, use) do
    case Inventory.get_item(model, use.location.location, use.location.bag_index) do
      %{item_id: item_id} = item ->
        case BezgelorData.Store.get_item_special(item_id) do
          %{spell4IdOnActivate: spell} = special when spell > 0 ->
            {:ok, item, special}

          # An item that starts a quest (Item2 quest2IdActivation) casts nothing: the client opens the
          # quest dialog itself and answers with ClientQuestAccept (an item location).
          _ ->
            if BezgelorData.Store.item_quest_activation(item_id) > 0,
              do: {:error, :quest_item},
              else: {:error, :no_special}
        end

      _ ->
        {:error, :no_special}
    end
  end

  # NexusForever Inventory.ItemUse returns false when nothing is left; nothing is cast then.
  defp check_usable(model, item) do
    case Inventory.use_item(model, item) do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  # A gathering tool used on something: whether and how the client does this for a node has not
  # been seen (`BezgelorWorld.Harvest.Tools`), so each one is logged.
  defp log_tool_use(item, use) do
    case BezgelorData.Store.get(:items, item.item_id) do
      {:ok, %{type_id: type}} ->
        if BezgelorWorld.Harvest.Tools.tool_type?(type),
          do: Logger.info("[Harvest] tool #{item.item_id} used on unit #{use.target_unit_id}")

      _ ->
        :ok
    end
  end

  defp cast(model, item, special, use, session) do
    log_tool_use(item, use)

    request = %{
      spell4_id: special.spell4IdOnActivate,
      tier: 1,
      target_id: use.target_unit_id,
      client_cast_id: use.casting_id,
      # The ground point (+0x6D10, 0x140399131): aims a ground-targeted spell.
      ground_position: use.position,
      item_use: %{
        guid: item.id,
        item_id: item.item_id,
        character_id: session[:character_id],
        zone: {session[:world_id], session[:instance_id] || 1},
        entity_guid: session[:entity_guid]
      }
    }

    zone = {session[:world_id], session[:instance_id] || 1}
    prerequisite = special.prerequisiteIdGeneric00

    result =
      if unrecorded_use_gate?(prerequisite),
        do: :prerequisite,
        else: ZoneInstance.use_item(zone, session[:entity_guid], request, prerequisite, %{})

    case result do
      # Used up when the cast executes (BezgelorWorld.ItemUse).
      :started ->
        {:ok, model}

      :prerequisite ->
        {:error,
         [
           %ServerGenericError{error: @unlock_item_failed},
           cast_result(use, special.spell4IdOnActivate, :spell_unknown)
         ]}

      # A cast of this item is going on: the same answer as a spell still on cooldown.
      :in_flight ->
        {:error, cast_result(use, special.spell4IdOnActivate, :spell_cooldown)}

      # The caster has told the client why (ServerSpellCastResult).
      :refused ->
        {:ignore, :cast_refused}

      :not_found ->
        {:error, cast_result(use, special.spell4IdOnActivate, :spell_unknown)}
    end
  end

  # A once-per-character item the server cannot hold to once. The AMP Power Upgrade and Ability
  # Tier Point Unlock items (28 ItemSpecial gates, sold by the renown and prestige vendors) are
  # gated "achievement N == 0", where N (Achievement type 79, objectId the item) records the use.
  # Read as the client reads it (Spell.Prerequisite, 0x14049f770) the gate passes until N is
  # earned, but the server awards no type-79 achievement, so every copy would pass and each
  # Ability Tier Point Unlock would add a point. Such an item stays refused, as it was before
  # type 7 read `value`, until the server records the use: a gate with an "== 0" condition on an
  # achievement whose type `BezgelorData.AchievementTypes` does not implement. (The two
  # "!= 1" item gates, on type 80, read the same before and after and are left alone.)
  defp unrecorded_use_gate?(id, depth \\ 0)
  defp unrecorded_use_gate?(id, depth) when id in [0, nil] or depth > 4, do: false

  defp unrecorded_use_gate?(id, depth) do
    case BezgelorData.Store.get_prerequisite(id) do
      {:ok, entry} ->
        Enum.any?(0..2, fn i ->
          case {Map.get(entry, :"prerequisiteTypeId#{i}", 0),
                Map.get(entry, :"prerequisiteComparisonId#{i}", 0),
                Map.get(entry, :"objectId#{i}", 0), Map.get(entry, :"value#{i}", 0)} do
            {7, 1, achievement_id, 0} -> not awardable?(achievement_id)
            {11, _comparison, other, _value} -> unrecorded_use_gate?(other, depth + 1)
            _ -> false
          end
        end)

      :error ->
        false
    end
  end

  defp awardable?(achievement_id) do
    case BezgelorData.Store.get_achievement(achievement_id) do
      {:ok, %{achievementTypeId: type}} -> BezgelorData.AchievementTypes.implemented?(type)
      _ -> false
    end
  end

  defp cast_result(use, spell4_id, result) do
    %ServerSpellCastResult{
      client_spell_cast_unique_id: use.casting_id,
      spell4_id: spell4_id,
      cast_result: Map.fetch!(Caster.cast_results(), result)
    }
  end
end
