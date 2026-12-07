defmodule BezgelorWorld.Zone.PortalPads do
  @moduledoc """
  Instance portals a player walks into: the zone's side of the portals the client offers no
  click for.

  The client gives a unit the "InstancePortal" activation (entry 0x24 of its activation table
  at 0x140c48150, cursor "Instance", range 6) only when the unit's Creature2
  `instancePortalId` names an InstancePortal.tbl row of `instancePortalTypeEnum` 1 or 3
  (WildStar64.exe 1.7.8.16042, 0x140479d06: `FUN_1402092a0`, the InstancePortal table, then
  `type - 1 & ~2 == 0`). A portal of type 0 (an entrance: Stormtalon's Lair In 23700, the
  Ruins of Kel Voreth, the four Combat Training Room teleporters 71103, 71122, 71123, 71124)
  or 2 (an exit: Stormtalon's Lair Out 23701) has none, so right-click and F send nothing, and
  neither does a portal object with no row (the Combat Training Room's way out, 70970). Those
  are used by stepping into them, as the Eldan Teleporters are (`BezgelorWorld.Teleporters`):
  the server sees the player arrive on the portal and takes it through
  (`BezgelorWorld.Instances.portal_interact/2`, sent to the player's connection as
  `{:use_portal, unit_id}`): in, out, or the game mode dialog.

  ## The rule

  A walk-in portal (`walk_in?/1`) is an InstancePortal object (Creature2 CreationTypeEnum 14)
  with no activate spell and no clickable portal row, whose destination the server knows
  (`Instances.portal/1`). It fires when the player steps within `radius_of/1` of it (half its
  unit's hit radius, the centre of the pad), or into one of its further triggers (`triggers_of/1`),
  under the
  Eldan Teleporters' rule (`Teleporters.step/4`): never for a player first seen inside it
  (arrival, login), armed again once the player has left it by the re-arm margin. A portal the
  player does not see (a quest-state gate, `Zone.VisibilityGates`: the Dominion Tanking
  teleporter 71103 shows only with 10037 or 10069 accepted) never fires, and one that appears
  under the player waits until it steps off and on again.

  ## Lit and dim

  A pad whose look depends on the player's quests is used only while the client shows it lit.
  Creature2 gives a unit up to five animation priorities, `modelSequenceIdAnimationPriority00`
  to `04`, each under `prerequisiteIdPriority00` to `04` (0: none); the client copies both lists
  from the Creature2 row into the unit's creation data (WildStar64.exe 1.7.8.16042,
  0x140485490: +0x274 and +0x288 of the row, five entries each) and the unit plays the first
  sequence whose prerequisite holds (the reading `Scripts.CallOfTheGuardian` and
  `Zone.PlayerQuests.checklist_shown?/3` rest on: the Flingatron's wreck, the Signal Flare's
  light). The four Combat Training Room teleporters play AP_State0_Idle (ModelSequence 1118)
  under their quests' prerequisite and AP_State2_Idle (1122) otherwise: Exile Healing 71123
  under 38064 (10043 or 10072 accepted), Exile Tanking 71124 under 38063 (10070 or 10071),
  Dominion Healing 71122 under 38062 (10073 or 10074), Dominion Tanking 71103 under 38061
  (10037 or 10069). So the lit pad is the one of the player's quest, as the owner saw
  (2026-10-22: with 10043 turned in, the dim Tanking pad still took an Exile Medic in).

  The rule (`lit_rule/1`, `lit?/2`): a pad with a conditional animation priority is lit when the
  first priority whose prerequisite holds is a conditional one, and fires only then. Derived:
  it reads the client's own condition from the client's own data, for every walk-in pad that
  has one. Applied only when every such prerequisite is one the server reads from the quest log
  alone (`Zone.VisibilityGates.quest_gate?/1`); another pad keeps firing as before.

  Designed (docs/design/designed-values.md, "Instanced maps"): the fraction of the hit radius,
  and that a portal of these types is used by walking into it. Logs `[Portal]`; telemetry
  `[:bezgelor, :portal_pad, :use]` with `creature_id` and `world_id`. Switch:
  `config :bezgelor_world, :portal_pads, false`.
  """

  require Logger

  alias BezgelorData.Store
  alias BezgelorWorld.{Instances, Interaction, Teleporters}
  alias BezgelorWorld.Quest.QuestLog
  alias BezgelorWorld.Spell.Unit
  alias BezgelorWorld.Zone.{Creatures, VisibilityGates}

  @instance_portal 14
  # InstancePortal.tbl instancePortalTypeEnum the client offers a click for (0x140479d06).
  @clickable [1, 3]
  # The trigger is the pad's centre: half its unit's hit radius (`BezgelorWorld.Spell.Unit.hit_radius/1`).
  # No trigger volume is in the client data (the master plan: "Trigger volumes and navmesh files
  # (neither exists in the client)"), so the hit radius is the only size the data gives.
  @radius_fraction 0.5

  @type pad :: %{
          id: non_neg_integer(),
          guid: non_neg_integer(),
          creature_id: non_neg_integer(),
          position: {float(), float(), float()},
          radius: float(),
          lit: lit_rule()
        }

  @typedoc "A unit's animation priorities, `[{model_sequence_id, prerequisite_id}]` in order, or nil (no conditional look)."
  @type lit_rule :: [{non_neg_integer(), non_neg_integer()}] | nil

  @doc "Is the feature on? `config :bezgelor_world, :portal_pads, false` turns it off."
  @spec enabled?() :: boolean()
  def enabled?, do: Application.get_env(:bezgelor_world, :portal_pads, true)

  @doc """
  The trigger radius of walk-in portal `creature_id`: its fraction (`@radius_fraction`, 0.5) of
  its unit's hit radius. The client gives no trigger volume, so the centre of the pad is the
  part of the unit's own size the data gives. A portal whose entry in transport_ships.json names a
  `trigger_radius` takes that instead: a portal drawn wider than its unit's hit radius (Morek
  Throg's Lair In and Out, 14032 and 17855: retest F1 round 2, walked through and not used); so does
  an instance portal whose entrance in the instance data names one (Stormtalon's Lair In, 23700, the
  same portal model).
  """
  @spec radius_of(non_neg_integer()) :: float()
  def radius_of(creature_id) do
    case BezgelorWorld.TransportShips.walk_in(creature_id) ||
           BezgelorData.Instances.portals()[creature_id] do
      %{trigger_radius: radius} -> radius
      _ -> @radius_fraction * Unit.hit_radius(creature_id)
    end
  end

  @doc """
  The further triggers of walk-in portal `creature_id`, `[%{position, radius}]`: places away from its
  unit's centre where players stand to walk into it, from its entrance in the instance data
  (`triggers`). Stormtalon's Lair In (23700, reports 418 and 837): its unit stands 7.6 m above and 6 m
  to one side of the ground where the players who tried to walk in stood.
  """
  @spec triggers_of(non_neg_integer()) :: [
          %{position: {float(), float(), float()}, radius: float()}
        ]
  def triggers_of(creature_id) do
    case BezgelorData.Instances.portals()[creature_id] do
      %{triggers: triggers} -> triggers
      _ -> []
    end
  end

  @doc """
  Is Creature2 `creature_id` an instance portal a player uses by walking into it: an
  InstancePortal object with no activate spell, whose portal row (if any) is not one the
  client offers a click for, and whose destination the server knows.
  """
  @spec walk_in?(non_neg_integer()) :: boolean()
  def walk_in?(creature_id) do
    with {:ok, creature} <- Store.get_creature_full(creature_id),
         @instance_portal <- Map.get(creature, :CreationTypeEnum),
         true <- no_activate_spell?(creature),
         false <- clickable?(Map.get(creature, :instancePortalId) || 0),
         {:ok, _portal} <- Instances.portal(creature_id) do
      true
    else
      _ -> false
    end
  end

  defp no_activate_spell?(creature),
    do:
      Enum.all?(0..3, &((Map.get(creature, String.to_atom("spell4IdActivate0#{&1}")) || 0) == 0))

  @doc """
  Does the client offer a click for Creature2 `creature_id`: its InstancePortal row is of type
  1 or 3 (see the moduledoc), or it is a quest object with an activate spell that the instance
  data names as a door (`quest_door?/1`). Such a unit is used by clicking it, not by walking
  into it.
  """
  @spec clickable_portal?(non_neg_integer()) :: boolean()
  def clickable_portal?(creature_id) do
    case Store.get_creature_full(creature_id) do
      {:ok, creature} ->
        clickable?(Map.get(creature, :instancePortalId) || 0) or
          quest_door?(creature_id, creature)

      _ ->
        false
    end
  end

  # A quest object that is a door into or out of an instanced map: an object with an activate
  # spell (the instant 1817 of "The Dust Stalker's Access Panel", 16670) and no InstancePortal
  # row, which the instance data lists as an entrance (`open_world_portal`) or exit
  # (`exit_portal`). The press of the activate spell is the click; the spell succeeding takes the
  # player through (`activated/6`), as it does for a portal with a row. Designed
  # (docs/design/designed-values.md, "Instanced maps"): the client's data has no link from such an
  # object to its map, the quest text and markers are the evidence.
  defp quest_door?(creature_id, creature) do
    (Map.get(creature, :instancePortalId) || 0) == 0 and
      Map.get(creature, :CreationTypeEnum) != @instance_portal and
      not no_activate_spell?(creature) and
      Map.has_key?(BezgelorData.Instances.portals(), creature_id)
  end

  defp clickable?(0), do: false

  defp clickable?(portal_id) do
    case Store.get_instance_portal(portal_id) do
      {:ok, %{instancePortalTypeEnum: type}} -> type in @clickable
      _ -> false
    end
  end

  @doc """
  Player `guid` activated unit `unit_id` (Creature2 `creature_id`, at `unit_position`; the
  player at `player_position`) by a click: with the unit's activate spell (ClientActivateUnitCast,
  from the spell's Activate effect) or without one (ClientActivateUnit). A portal the client
  offers a click for (`clickable_portal?/1`) that is within reach takes the player through,
  the way a ClientEntityInteract 0x24 on it does: the player's connection is sent
  `{:use_portal, unit_id}` and runs `BezgelorWorld.Instances.portal_interact/2`, which makes the
  reach, level and dialog checks again. Out of reach, nothing happens, as for any other unit.
  Any other unit: `state` unchanged.
  """
  @spec activated(
          map(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          tuple(),
          tuple()
        ) ::
          map()
  def activated(state, guid, unit_id, creature_id, unit_position, player_position) do
    with true <- clickable_portal?(creature_id),
         true <- Interaction.within_reach?(player_position, unit_position),
         %{connection: connection} = info when is_pid(connection) <- state.player_info[guid],
         # A portal row with an exit unit of objective_teleports.json moves the player through the exit
         # unit, not "instance not found".
         nil <- BezgelorWorld.ObjectiveTeleports.exit_unit(creature_id, info[:quests]) do
      name = Map.get(Map.get(info, :character) || %{}, :name) || guid

      Logger.info(
        "[Portal] #{name} uses portal #{creature_id} (unit #{unit_id}) in world #{state.zone_id}"
      )

      send(connection, {:use_portal, unit_id})
      state
    else
      _ -> state
    end
  end

  @doc "The walk-in portals among a zone's creatures (empty when the feature is off)."
  @spec index(Creatures.t() | term()) :: [pad()]
  def index(%Creatures{} = creatures) do
    if enabled?() do
      walk_in =
        creatures
        |> Creatures.list()
        |> Enum.map(& &1.entity.creature_id)
        |> Enum.uniq()
        |> Enum.filter(&walk_in?/1)
        |> Map.new(&{&1, lit_rule(&1)})

      # A portal with further triggers (`triggers_of/1`) is a pad at each; they share the unit's id, so
      # using one disarms all of them.
      for creature <- Creatures.list(creatures),
          Map.has_key?(walk_in, creature.entity.creature_id),
          pad = %{
            id: creature.entity.guid,
            guid: creature.entity.guid,
            creature_id: creature.entity.creature_id,
            position: Map.get(creature, :spawn_position) || creature.entity.position,
            radius: radius_of(creature.entity.creature_id),
            lit: walk_in[creature.entity.creature_id]
          },
          trigger <- [nil | triggers_of(creature.entity.creature_id)] do
        if trigger, do: %{pad | position: trigger.position, radius: trigger.radius}, else: pad
      end
    else
      []
    end
  end

  def index(_creatures), do: []

  @doc """
  The look rule of Creature2 `creature_id` (see "Lit and dim"): its animation priorities
  `[{model_sequence_id, prerequisite_id}]` in order, when at least one has a prerequisite and
  every prerequisite is one the server reads from the quest log; else nil.
  """
  @spec lit_rule(non_neg_integer()) :: lit_rule()
  def lit_rule(creature_id) do
    with {:ok, row} <- Store.get_creature_full(creature_id),
         [_ | _] = priorities <- priorities(row),
         [_ | _] = conditions <- for({_sequence, p} <- priorities, p != 0, do: p),
         true <- Enum.all?(conditions, &VisibilityGates.quest_gate?/1) do
      priorities
    else
      _ -> nil
    end
  end

  defp priorities(row) do
    for i <- 0..4,
        sequence = Map.get(row, :"modelSequenceIdAnimationPriority0#{i}") || 0,
        sequence != 0,
        do: {sequence, Map.get(row, :"prerequisiteIdPriority0#{i}") || 0}
  end

  @doc """
  Is a pad of look rule `rule` lit for a player with quest log `log`: is the first animation
  priority whose prerequisite holds a conditional one? Always for a rule of nil.
  """
  @spec lit?(lit_rule(), QuestLog.t() | nil) :: boolean()
  def lit?(nil, _log), do: true

  def lit?(rule, log) do
    log = log || QuestLog.new()

    case Enum.find(rule, fn {_sequence, p} -> p == 0 or VisibilityGates.shown?(p, log) end) do
      {_sequence, prerequisite} -> prerequisite != 0
      nil -> false
    end
  end

  @doc """
  Player `guid` moved to `position`: a walk-in portal it stepped into (and sees) is used, by
  its connection (`{:use_portal, unit_id}`). The per-player state is `:portal_pads` in its
  player info (`Teleporters.state()`).
  """
  @spec moved(map(), non_neg_integer(), {float(), float(), float()}) :: map()
  def moved(state, guid, position), do: moved(state, guid, nil, position)

  @doc """
  Player `guid` moved from `from` to `position`: as `moved/3`, and a walk-in portal the step
  from one to the other passes through also counts (`crossed?/3`). A walking client reports
  its position a step at a time, so a player who walks through a portal whose trigger is
  0.5 m round its centre (Morek Throg's Lair In and Out, Stormtalon's Lair In and Out) seldom
  reports a position inside it (retest A19 step 3: "portal does nothing"). A pad the player
  is still disarmed for (arrived on it, or just used it) is not crossed, and neither is one on
  the first step after an arrival.
  """
  @spec moved(
          map(),
          non_neg_integer(),
          {float(), float(), float()} | nil,
          {float(), float(), float()}
        ) ::
          map()
  def moved(state, guid, from, position) do
    with [_ | _] = pads <- Map.get(state, :portal_pads, []),
         %{} = info <- state.player_info[guid] do
      prior = Map.get(info, :portal_pads)

      {fired, disarmed} =
        Teleporters.step(pads, position, prior) |> crossing(pads, prior, from, position)

      state = put_in(state.player_info[guid], Map.put(info, :portal_pads, disarmed))

      cond do
        fired == nil -> near_miss(state, info, pads, from, position)
        hidden?(info, fired.guid) -> state
        lit?(Map.get(fired, :lit), Map.get(info, :quests)) -> use_pad(state, guid, info, fired)
        true -> dim_pad(state, info, fired)
      end
    else
      _ -> state
    end
  end

  # No pad fired where the player now stands: one the step from `from` passed through, unless the
  # player was disarmed for it (or this is the first step after an arrival: `prior` nil).
  defp crossing({nil, disarmed}, pads, %MapSet{} = prior, {_, _, _} = from, to) do
    case Enum.find(pads, &(not MapSet.member?(prior, &1.id) and crossed?(&1, from, to))) do
      nil -> {nil, disarmed}
      pad -> {pad, MapSet.put(disarmed, pad.id)}
    end
  end

  defp crossing(result, _pads, _prior, _from, _to), do: result

  # A step longer than this is not a walk (a fall through the map, a missed arrival): never a crossing.
  @max_step 20.0
  # As `Teleporters.step/4`: the player stands within this height of the pad's centre.
  @standing_band 8.0

  @doc """
  Does the step from `from` to `to` pass through `pad`: within its radius sideways, with the
  closest point within #{@standing_band} m of its height, the step no longer than #{@max_step} m.
  """
  @spec crossed?(pad(), {number(), number(), number()}, {number(), number(), number()}) ::
          boolean()
  def crossed?(%{position: {px, py, pz}, radius: radius}, {fx, fy, fz}, {tx, ty, tz}) do
    {dx, dy, dz} = {tx - fx, ty - fy, tz - fz}
    flat2 = dx * dx + dz * dz

    t = if flat2 > 0, do: min(max(((px - fx) * dx + (pz - fz) * dz) / flat2, 0.0), 1.0), else: 0.0
    {cx, cy, cz} = {fx + t * dx, fy + t * dy, fz + t * dz}

    flat2 + dy * dy <= @max_step * @max_step and abs(cy - py) <= @standing_band and
      (cx - px) * (cx - px) + (cz - pz) * (cz - pz) <= radius * radius
  end

  # A step that passes within this of a walk-in portal's centre without using it is logged with its distance, so
  # a "walked through it, nothing happened" report gives the numbers (retest F1 round 2 logged nothing at all).
  @near_miss 4.0

  defp near_miss(state, info, pads, {_, _, _} = from, to) do
    near =
      for pad <- pads,
          {flat, rise, t} = closest(pad, from, to),
          # once a pass: the step that goes by the centre, not each step near it
          t > 0.0 and t < 1.0 and rise <= @standing_band and flat <= @near_miss,
          do: {flat, pad}

    case near do
      [] ->
        state

      near ->
        {flat, pad} = Enum.min_by(near, &elem(&1, 0))
        name = Map.get(Map.get(info, :character) || %{}, :name) || "player"

        Logger.info(
          "[Portal] #{name} passes portal #{pad.creature_id} (unit #{pad.guid}) in world #{state.zone_id} " <>
            "#{:erlang.float_to_binary(flat / 1, decimals: 1)} m from its centre (trigger " <>
            "#{:erlang.float_to_binary(pad.radius / 1, decimals: 1)} m): not used; step #{fmt(from)} -> #{fmt(to)}, " <>
            "portal at #{fmt(pad.position)}"
        )

        state
    end
  end

  defp near_miss(state, _info, _pads, _from, _to), do: state

  defp fmt({x, y, z}),
    do: "{#{Float.round(x / 1, 1)}, #{Float.round(y / 1, 1)}, #{Float.round(z / 1, 1)}}"

  # The closest the step from `from` to `to` comes to `pad`'s centre: {sideways distance, height difference,
  # where along the step (0 to 1)}.
  defp closest(%{position: {px, py, pz}}, {fx, fy, fz}, {tx, ty, tz}) do
    {dx, dy, dz} = {tx - fx, ty - fy, tz - fz}
    flat2 = dx * dx + dz * dz
    t = if flat2 > 0, do: min(max(((px - fx) * dx + (pz - fz) * dz) / flat2, 0.0), 1.0), else: 0.0
    {cx, cy, cz} = {fx + t * dx, fy + t * dy, fz + t * dz}
    {:math.sqrt((cx - px) * (cx - px) + (cz - pz) * (cz - pz)), abs(cy - py), t}
  end

  @doc """
  Player `guid` was carried within the zone (an in-world teleport): the next move disarms the
  portals it stands in instead of using them, as at a world entry.
  """
  @spec arrived(map(), non_neg_integer()) :: map()
  def arrived(state, guid) do
    case state.player_info[guid] do
      %{} = info -> put_in(state.player_info[guid], Map.delete(info, :portal_pads))
      _ -> state
    end
  end

  # A unit the player's quest state does not show (Zone.VisibilityGates), or one it used up.
  defp hidden?(info, unit_id) do
    MapSet.member?(Map.get(info, :gated_units) || MapSet.new(), unit_id) or
      MapSet.member?(Map.get(info, :hidden_units) || MapSet.new(), unit_id)
  end

  # A pad the client shows dim for this player: not used (logged, so a report can tell).
  defp dim_pad(state, info, pad) do
    name = Map.get(Map.get(info, :character) || %{}, :name) || "player"

    Logger.info(
      "[Portal] #{name} steps onto portal #{pad.creature_id} (unit #{pad.guid}) in world #{state.zone_id}: dim (its quest prerequisite is not met), not used"
    )

    state
  end

  defp use_pad(state, guid, info, pad) do
    case info do
      %{connection: connection} when is_pid(connection) ->
        name = Map.get(info.character || %{}, :name) || guid

        Logger.info(
          "[Portal] #{name} steps into portal #{pad.creature_id} (unit #{pad.guid}) in world #{state.zone_id}"
        )

        :telemetry.execute([:bezgelor, :portal_pad, :use], %{count: 1}, %{
          creature_id: pad.creature_id,
          world_id: state.zone_id
        })

        send(connection, {:use_portal, pad.guid})
        state

      _ ->
        state
    end
  end
end
