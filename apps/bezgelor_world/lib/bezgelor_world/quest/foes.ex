defmodule BezgelorWorld.Quest.Foes do
  @moduledoc """
  Quest foes: creatures a quest asks the player to kill whose own faction keeps the player from
  fighting them. Retail turned them with a script; the server turns them when the quest needs it.

  "The Face of Justice" (6591, Dominion, level 7) asks the player to confront Pyrius Octavian and then
  to kill him (QuestObjective 16170, ActivateEntity of TargetGroup 6299; then 10256, KillCreature
  51440, sequential). Creature2 51440 is "Pyrius Octavian - Q6591 Combat Evil Guy - Script Spawned":
  a copy of the quest giver 30256 made for the fight, still of Faction2 170 "Dominion NPC", which a
  Dominion player sees as Beloved (the player's own row 166 -> 170 is level 10). The client will not
  let the player attack a friendly unit and the server refuses the hit (`Faction.units_hostile?/2`),
  so the kill never happened (report bot6, all six Dominion lanes).

  The rule (designed, docs/design/designed-values.md, Quests): while a player has a quest of one
  side (Quest2 `questPlayerFactionEnum` 0 Exile or 1 Dominion) whose kill objective (KillCreature 2
  and 46, KillTargetGroup(s) 8 and 16, kill named 15) is active (`QuestLog.objective_active?/3`: the
  quest is Accepted, the objective unfinished and not waiting on a sequential step), each live unit of
  a creature that objective counts and that the player cannot fight (`turn?/2`) turns to Faction2 218
  "Hates Player" (`turned_faction/0`): the player sees it as neutral (no row of the player factions
  names 218 or its parent 164), so it can be targeted and fought, and its own rows (218 -> 165 Player,
  level 0) make it attack (`Zone.QuestFoes`). A quest for both sides is left alone: a unit friendly to
  one side is the other side's foe there, not a turncoat.

  Faction 218 is the hostile faction Creature2 itself uses for "Hates Player" units, and the
  captures show retail spawning units on a faction other than their Creature2 row (the Air
  Bursterbot 53057, Creature2 218, captured on 170); which faction 6591's script set is not known.
  """

  alias BezgelorData.Paths
  alias BezgelorWorld.Faction
  alias BezgelorWorld.Quest.{Info, ObjectiveRules, QuestLog, Relations}

  # QuestObjectiveType: KillCreature, KillTargetGroups, kill named, KillTargetGroup, KillCreature2.
  @kill_types [2, 8, 15, 16, 46]
  # Quest2 questPlayerFactionEnum of a quest for one side: 0 Exile, 1 Dominion.
  @one_side [0, 1]
  # Faction2 "Hates Player" (parent 164 NPC).
  @turned_faction 218

  @doc "The faction a quest foe turns to: Faction2 218 \"Hates Player\"."
  @spec turned_faction() :: non_neg_integer()
  def turned_faction, do: @turned_faction

  @doc """
  The creature ids the active kill objectives of the log's one-side quests count: the units the
  player may need turned (`turn?/2` decides for each unit).
  """
  @spec wanted(QuestLog.t() | nil) :: MapSet.t(non_neg_integer())
  def wanted(%QuestLog{quests: quests} = log) do
    for {quest_id, %{state: state}} <- quests,
        state == QuestLog.state(:accepted),
        {:ok, info} <- [Info.get(quest_id)],
        Info.field(info, :questPlayerFactionEnum) in @one_side,
        {objective, index} <- Enum.with_index(info.objectives),
        objective.type in @kill_types,
        QuestLog.objective_active?(log, quest_id, index),
        id <- targets(objective),
        into: MapSet.new(),
        do: id
  end

  def wanted(_log), do: MapSet.new()

  @doc """
  The creatures a kill of which advances `objective` (a `Quest.Info` objective of a kill type):
  `data` and the members of `data` and of its TargetGroup, as `ObjectiveRules.matches?/3` counts a
  kill.
  """
  @spec targets(map()) :: [non_neg_integer()]
  def targets(%{type: type} = objective) when type in @kill_types do
    data = Map.get(objective, :data, 0) || 0
    tg = Map.get(objective, :target_group, 0) || 0

    ([data | Paths.target_group_creatures(data)] ++
       Paths.target_group_creatures(tg) ++ faction_group_creatures(objective, data))
    |> Enum.uniq()
    |> Enum.filter(&(is_integer(&1) and &1 > 0))
    |> Enum.filter(&ObjectiveRules.matches?(objective, {:kill, &1}, Relations.target_groups(&1)))
  end

  def targets(_objective), do: []

  # A KillTargetGroup(s) objective whose `data` is a FactionIdGroup counts the creatures of those
  # factions ("Unfortunate Force" 6577: group 3513 = the Stormseeker Pell faction 1018).
  defp faction_group_creatures(%{type: type}, data) when type in [8, 16] and data != 0,
    do: Relations.faction_group_creatures(data)

  defp faction_group_creatures(_objective, _data), do: []

  @doc """
  Does creature unit `creature` (a spell unit: `:faction`, `:creature_id`, `:vendor?`) need turning
  for player unit `player` (`:faction`, `:reputation`)? When the player can't fight it
  (`Faction.units_hostile?/2`), unless it is a service NPC (a quest giver or receiver, a vendor):
  turning one would take it from everyone else's quests. Nor a captive or object the player frees
  or uses (`Faction.freed_by_use?/1`): a kill objective that names one, which is then no kill target,
  reaches it by a stray group ("Securing the Area", 3797, and the Captive Exile Soldier 12537). Nor a
  unit a Soldier holdout asks the player to protect (`Faction.protected_defender?/1`): Northern
  Wilds' Injured Survivors are named by a kill-or-use objective of 3928.
  """
  @spec turn?(map(), map()) :: boolean()
  def turn?(player, creature) do
    not Faction.units_hostile?(
      Map.put(player, :type, :player),
      Map.put(creature, :type, :creature)
    ) and
      not Faction.service_npc?(creature) and
      not Faction.protected_defender?(creature) and
      not Faction.freed_by_use?(Map.get(creature, :creature_id))
  end
end
