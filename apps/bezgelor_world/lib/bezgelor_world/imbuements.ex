defmodule BezgelorWorld.Imbuements do
  @moduledoc """
  Item imbuements (Item2 `itemImbuementId`).

  An `ItemImbuement` row names up to fifteen imbuement quests (`quest2Id00`-`14`),
  done in order, each with the reward of the same index
  (`itemImbuementRewardId00`-`14`). The item keeps how many are done
  (`inventory_items.imbuement_progress`); while it is worn, the quest of the next
  one is in the quest log (`BezgelorWorld.Zone.PlayerQuests.imbuements_changed/1`)
  and the done ones add their bonus to its stats (`budgets/2`).

  Only imbuements whose quest asks for kills are offered. The others (collect,
  activate, enter, dungeon and PvP objectives) are not yet. Which items, quests
  and rewards: reference (client tables). When the quest is given and what
  counts: designed (docs/design/designed-values.md, "Imbuements").

  The client's own item tooltip lists an item's imbuements but, as far as its
  code shows, never marks one done: the count it reads is not filled from
  anything the server sends.
  """

  alias BezgelorData.Store
  alias BezgelorWorld.Quest.Info

  # QuestObjective types that are kills: KillCreature, KillTargetGroup and
  # KillTargetGroups (BezgelorWorld.Quest.ObjectiveRules).
  @kill_types [2, 8, 16]

  # ItemImbuementReward type 0: a property bonus.
  @reward_property 0

  # Quest2 questCategoryId: ItemImbuements.
  @quest_category 62

  @quest_columns for n <- 0..14, do: :"quest2Id#{String.pad_leading("#{n}", 2, "0")}"
  @reward_columns for n <- 0..14, do: :"itemImbuementRewardId#{String.pad_leading("#{n}", 2, "0")}"
  @columns Enum.zip(@quest_columns, @reward_columns)

  @doc "The `{quest_id, reward_id}` steps of an Item2 id's imbuement, in order."
  @spec steps(non_neg_integer()) :: [{pos_integer(), non_neg_integer()}]
  def steps(item_id) do
    with {:ok, %{itemImbuementId: id}} <- Store.get(:item_imbuement_links, item_id),
         {:ok, row} <- Store.get(:item_imbuements, id) do
      for {quest_column, reward_column} <- @columns,
          quest = Map.get(row, quest_column, 0),
          quest > 0,
          do: {quest, Map.get(row, reward_column, 0)}
    else
      _ -> []
    end
  end

  @doc "Whether `quest_id` is an imbuement quest."
  @spec quest?(non_neg_integer()) :: boolean()
  def quest?(quest_id) do
    case Info.get(quest_id) do
      {:ok, info} -> Info.field(info, :questCategoryId) == @quest_category
      _ -> false
    end
  end

  @doc "Whether the server offers this imbuement quest (every objective is a kill)."
  @spec supported?(non_neg_integer()) :: boolean()
  def supported?(quest_id) do
    case Info.get(quest_id) do
      {:ok, %{objectives: [_ | _] = objectives}} -> Enum.all?(objectives, &(&1.type in @kill_types))
      _ -> false
    end
  end

  @doc """
  The imbuement quests the worn items ask for now: `%{quest_id => [item]}`.
  A broken item asks for none.
  """
  @spec wanted([map()]) :: %{pos_integer() => [map()]}
  def wanted(equipped) do
    equipped
    |> Enum.reject(&BezgelorWorld.Durability.broken?/1)
    |> Enum.reduce(%{}, fn item, acc ->
      with {quest_id, _reward} <-
             Enum.at(steps(item.item_id), Map.get(item, :imbuement_progress) || 0),
           true <- supported?(quest_id) do
        Map.update(acc, quest_id, [item], &(&1 ++ [item]))
      else
        _ -> acc
      end
    end)
  end

  @doc """
  The stat budgets (`%{property_id => budget}`) of the first `progress`
  imbuements of an item. As the client does it, only property rewards of
  budgeted properties that fit the item's slot give stats.
  """
  @spec budgets(non_neg_integer(), non_neg_integer() | nil) :: %{non_neg_integer() => float()}
  def budgets(_item_id, progress) when progress in [nil, 0], do: %{}

  def budgets(item_id, progress) do
    slots =
      case Store.get(:items, item_id) do
        {:ok, item} -> Map.get(item, :equipped_slot_flags, 0)
        _ -> 0
      end

    item_id
    |> steps()
    |> Enum.take(progress)
    |> Enum.reduce(%{}, fn {_quest, reward_id}, acc ->
      with {:ok, %{itemImbuementRewardTypeEnum: @reward_property} = reward} <-
             Store.get(:item_imbuement_rewards, reward_id),
           {:ok, property} <- Store.get(:unit_properties, reward.rewardObjectId),
           true <- fits?(Map.get(property, :equippedSlotFlags, 0), slots) do
        value = reward.rewardValueFloat
        Map.update(acc, reward.rewardObjectId, value, &(&1 + value))
      else
        _ -> acc
      end
    end)
  end

  defp fits?(0, _slots), do: true
  defp fits?(wanted, slots), do: Bitwise.band(wanted, slots) != 0
end
