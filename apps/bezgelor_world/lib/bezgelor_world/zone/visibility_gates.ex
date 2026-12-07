defmodule BezgelorWorld.Zone.VisibilityGates do
  @moduledoc """
  Creature2 `prerequisiteIdVisibility`: a unit that only players in a quest state see.

  Quest NPCs come in copies, one for each step of a story, at the same place: Artemis Zin
  of the Levian Bay Exo-Lab is 26072 until "The Elder Cube" (8826), and 50949 ("Post
  Q8826") from then on, whose visibility prerequisite 19189 is 8826 achieved, completed, or
  its objective done. Report 52: the owner, with 8826 not yet taken, saw both (and three
  more copies, `tools/designed_spawns/generate.py`), so the client does not hide such a
  unit by itself; the server does not send it to a player who does not meet the gate.

  Only gates the server reads from the quest log alone are applied: every condition is
  QuestState (6), QuestObjective (68), IsObjectiveActive (43), the objective progress
  types (22, 23, 33-36), or another prerequisite (11) made of those
  (`BezgelorWorld.Spell.Prerequisite`). A gate with any other condition (a level, a
  faction, a public event) is not applied and the unit stays in view, as before. Derived
  (docs/design/designed-values.md, Quests: "Quest-state copies of an NPC").

  The zone indexes its creatures' gates when it loads (`index/1`, the creature ids that
  have one) and works out, for a player's quest log, which of its units that player does
  not see (`hidden/3`). A gated unit the player needs now, whose copy for the player's step
  the zone does not have, stays in view (`stand_ins/3`).

  A few units have no visibility prerequisite in their Creature2 row but are shown only past a
  quest step all the same (`@designed`): the unit stands for a state of the world the player has
  brought about. Each names a Prerequisite.tbl entry of quest conditions, applied as above.

    * 26859, the Levian Bay gate in front of the Exile transport ship (`BezgelorWorld.Zone.Creatures`,
      `@open_state_props`: the unit is the gate open). Prerequisite 19516 (any of): "A Daring Escape"
      (5866) completed, its objective 1 ("Use the Navigation Controls") active, or 5866 achieved:
      the player has destroyed the Exile Warbot (objective 0). No client table names 19516, so it
      is a condition of retail's server; that it gated this gate is our reading (the controls behind
      the gate are the step it opens on). Production reports 304, 532 and 739: the gate stayed shut.
  """

  alias BezgelorData.Store
  alias BezgelorWorld.Quest.{Info, ObjectiveRules, QuestLog, Relations}
  alias BezgelorWorld.Spell.Prerequisite

  @accepted 1
  @achieved 2
  @quest_types [6, 68, 43, 22, 23, 33, 34, 35, 36]
  @nested 11
  @max_depth 4
  @designed %{26_859 => 19_516}

  @doc """
  Is `creature_id` a unit with a designed gate (`@designed` in the moduledoc)? Each is a prop whose
  unit is its open look, so `/c why` says it stays shut (`BezgelorWorld.Why.Hidden`).
  """
  @spec designed?(non_neg_integer() | nil) :: boolean()
  def designed?(creature_id), do: Map.has_key?(@designed, creature_id)

  @doc "The gate of each creature id of `zone_creatures` that has one the server applies: `%{creature_id => prerequisite_id}`."
  @spec index(map()) :: %{non_neg_integer() => non_neg_integer()}
  def index(%{creatures: creatures}) do
    creatures
    |> Map.values()
    |> Enum.map(&creature_id/1)
    |> Enum.uniq()
    |> Enum.flat_map(fn id ->
      case gate(id) do
        nil -> []
        prerequisite -> [{id, prerequisite}]
      end
    end)
    |> Map.new()
  end

  def index(_zone_creatures), do: %{}

  @doc "The visibility prerequisite of Creature2 `creature_id` when the server applies it (see the moduledoc), else nil."
  @spec gate(non_neg_integer() | nil) :: non_neg_integer() | nil
  def gate(creature_id) when is_map_key(@designed, creature_id),
    do: Map.fetch!(@designed, creature_id)

  def gate(creature_id) when is_integer(creature_id) do
    with {:ok, row} <- Store.get_creature_full(creature_id),
         id when is_integer(id) and id > 0 <- Map.get(row, :prerequisiteIdVisibility),
         true <- quest_only?(id, @max_depth) do
      id
    else
      _ -> nil
    end
  rescue
    ArgumentError -> nil
  end

  def gate(_creature_id), do: nil

  @doc """
  Can the server read prerequisite `id` from a quest log alone (the condition types above,
  nested up to #{@max_depth} deep)? `Zone.PortalPads` reads a pad's look by the same test.
  """
  @spec quest_gate?(non_neg_integer()) :: boolean()
  def quest_gate?(id) when is_integer(id) and id > 0, do: quest_only?(id, @max_depth)
  def quest_gate?(_id), do: false

  @doc "Does a player with quest log `log` see units of a creature whose gate is `prerequisite`?"
  @spec shown?(non_neg_integer(), struct()) :: boolean()
  def shown?(prerequisite, log), do: Prerequisite.met?(prerequisite, %{quests: log})

  @doc """
  The units of `zone_creatures` a player with quest log `log` does not see: those of a
  creature in `gates` (`index/1`) whose gate the log does not meet, unless the creature
  stands in for a copy the zone does not have (`stand_ins/3`).
  """
  @spec hidden(map(), map(), struct()) :: MapSet.t()
  def hidden(_zone_creatures, gates, _log) when map_size(gates) == 0, do: MapSet.new()

  def hidden(%{creatures: creatures}, gates, log) do
    gated_out =
      for {id, prerequisite} <- gates, not shown?(prerequisite, log), into: MapSet.new(), do: id

    if MapSet.size(gated_out) == 0 do
      MapSet.new()
    else
      present =
        for {_unit_id, creature} <- creatures,
            id = creature_id(creature),
            id != nil,
            into: MapSet.new(),
            do: id

      out =
        MapSet.difference(
          gated_out,
          stand_ins(gated_out, MapSet.difference(present, gated_out), log)
        )

      for {unit_id, creature} <- creatures,
          MapSet.member?(out, creature_id(creature)),
          into: MapSet.new(),
          do: unit_id
    end
  end

  @doc """
  The creatures of `hidden_ids` (gated out for quest log `log`) that the player needs now and
  that no creature of `shown_ids` (the zone's others) can serve: a receiver of a quest the
  player has achieved (unless the communicator takes it in), or a creature an open objective of
  an accepted quest names (`Quest.ObjectiveRules.matches?/3`, as a kill, a use or a talk).

  A gate shows the copy of an NPC for one step of a story, and the next step's copy takes over
  (Sergeant Kormak of Tremor Ridge is 16664 until "He's the Brains" 3765 is achieved, then 21263,
  who takes it in). Where the zone does not have the copy for the player's step (the captured
  world has no spawn of 21263, nor of 53295, Rogum's escort copy for "Touring Woodhaven" 9087),
  the copy it has stands in for it, as it did before the gates were applied, so the step can
  still be done. Designed (docs/design/designed-values.md, Quests:
  "Quest-state copies of an NPC").
  """
  @spec stand_ins(MapSet.t(), MapSet.t(), struct()) :: MapSet.t()
  def stand_ins(hidden_ids, shown_ids, log) do
    active = QuestLog.active(log)

    receivers =
      for %{id: quest_id, state: @achieved} <- active,
          {:ok, info} <- [Info.get(quest_id)],
          not Info.communicator_received?(info),
          ids = Relations.receivers(quest_id),
          not Enum.any?(ids, &MapSet.member?(shown_ids, &1)),
          id <- ids,
          MapSet.member?(hidden_ids, id),
          do: id

    targets =
      for %{id: quest_id, state: @accepted} <- active,
          {:ok, info} <- [Info.get(quest_id)],
          {objective, index} <- Enum.with_index(info.objectives),
          QuestLog.objective_active?(log, quest_id, index),
          needed = Enum.filter(hidden_ids, &names?(objective, &1)),
          needed != [],
          not Enum.any?(shown_ids, &names?(objective, &1)),
          id <- needed,
          do: id

    MapSet.new(receivers ++ targets)
  end

  defp names?(objective, creature_id) do
    groups = Relations.target_groups(creature_id)

    Enum.any?(
      [:kill, :activate, :interact],
      &ObjectiveRules.matches?(objective, {&1, creature_id}, groups)
    )
  end

  defp quest_only?(_id, 0), do: false

  defp quest_only?(id, depth) do
    case Store.get_prerequisite(id) do
      {:ok, entry} ->
        conditions =
          for i <- 0..2,
              type = Map.get(entry, :"prerequisiteTypeId#{i}", 0),
              type != 0,
              do: {type, Map.get(entry, :"objectId#{i}", 0)}

        conditions != [] and
          Enum.all?(conditions, fn
            {type, _object} when type in @quest_types -> true
            {@nested, nested} -> quest_only?(nested, depth - 1)
            _ -> false
          end)

      :error ->
        false
    end
  end

  @doc """
  The units of `zone_creatures` limited to one faction, `%{unit_id => faction_id}`: the derived
  returns of the one-way ships (`BezgelorWorld.TransportShips` entries with a faction). The zone
  indexes them when it loads.
  """
  @spec faction_limited(map()) :: %{non_neg_integer() => non_neg_integer()}
  def faction_limited(%{creatures: creatures}) do
    for {unit_id, creature} <- creatures,
        id = creature_id(creature),
        id != nil,
        %{faction: faction} <- [BezgelorWorld.TransportShips.get(id)],
        into: %{},
        do: {unit_id, faction}
  end

  def faction_limited(_zone_creatures), do: %{}

  @doc """
  The units of `limited` (`faction_limited/1`) a player of `faction_id` does not see: those of
  the other faction. The client draws some of them for both factions (44777 has no prerequisite
  at all; 70780 and 70781 are drawn for both, dim for one), so the server does not send them.
  A player of no known faction is shown everything, as before.
  """
  @spec faction_hidden(map(), non_neg_integer() | nil) :: MapSet.t()
  def faction_hidden(limited, faction_id) when is_integer(faction_id) do
    for {unit_id, faction} <- limited, faction != faction_id, into: MapSet.new(), do: unit_id
  end

  def faction_hidden(_limited, _faction_id), do: MapSet.new()

  defp creature_id(%{entity: %{creature_id: id}}) when is_integer(id), do: id
  defp creature_id(_creature), do: nil
end
