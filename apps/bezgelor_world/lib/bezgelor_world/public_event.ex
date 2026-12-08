defmodule BezgelorWorld.PublicEvent do
  @moduledoc """
  One running public event: its objectives, members, stats, units and vote.
  Pure: every function takes the event (and the time, monotonic ms) and returns
  `{event, out}`, where `out` is what the zone must do
  (`BezgelorWorld.Zone.PublicEvents` carries it out):

    * `{:send, guid, packet}` - to one player
    * `{:members, packet}` - to every member (encoded once)
    * `{:transition, t}` - for the scripts and logs: `{:started}`,
      `{:objective, id, status, count}`, `{:phase, n}`, `{:finished, result}`
    * `{:spawn, objective_id | nil, spec}` - spawn event units (`spec` from the
      definition: creature id, count, position, radius)
    * `{:despawn_units, guids}` - remove the event's spawned units
    * `{:reward, guid, character_id, tier, contribution}` - the end-of-event reward
    * `{:vote_finished, vote_id, winner}`

  The design follows NexusForever's `PublicEvent`, `PublicEventTeam`,
  `PublicEventObjective` and `PublicEventVote` (teams, objectives activated by
  flag or script, failure timers, votes with a default choice, stats by mask),
  with what open-world events need and NF lacks (NF only runs instanced events
  from scripts):

    * objectives progress from kills, activations, interactions, collection
      and presence (`credit/5`, `unit_killed/6`, `tick/3`), matching the
      objective types the way quest objectives match theirs (TargetGroups via
      `BezgelorWorld.Quest.Relations`);
    * NF's `UpdateObjective(type, objectId, count)` tests `type != t && objectId
      != id` (so any objective of the type, or with the id, advances); here
      both must match;
    * an objective with flag 0x10 completes the event when it succeeds; failing
      a Main objective fails the event; TimedWin (13) succeeds when its timer
      runs out; the definition's `sequence` activates the next objectives
      (designed: docs/design/designed-values.md, "Public events");
    * contribution (medal points) and a reward tier per member at the end.

  Statuses: `:inactive | :active | :succeeded | :failed` (PublicEventStatus).
  """

  import Bitwise

  alias BezgelorProtocol.Packets.World

  # PublicEventRemoveReason
  @reason_logout 0
  @reason_success 1
  @reason_failure 2
  @reason_left_area 3

  # PublicEventOperationType
  @op_add_event 0
  @op_add_objective 2

  @flag_completes 0x10
  @flag_optional_progress 0x04
  @type_flag_health_bar 0x02

  # Reward type Individual (contribution medals); PublicEventRewardTier 0-3.
  @reward_type_individual 1

  # Contribution (designed): per objective credit (unless the objective has
  # medal points), per event unit killed, and per percent of an event unit's
  # health dealt.
  @credit_points 10
  @kill_points 10
  @default_thresholds [25, 50, 100]

  @kill_types [:kill_target_group, :kill_cluster_target_group]
  @health_bar_types [
    :kill_event_unit,
    :kill_event_objective_unit,
    :defend_objective_unit,
    :kill_cluster_event_unit,
    :kill_cluster_event_objective_unit,
    :exterminate
  ]

  defstruct id: 0,
            template: nil,
            definition: %{},
            status: :active,
            phase: 0,
            started_at: 0,
            finished_at: nil,
            busy: false,
            objectives: %{},
            members: %{},
            participants: %{},
            units: %{},
            vote: nil,
            thresholds: @default_thresholds,
            reward_type: @reward_type_individual,
            dirty: MapSet.new(),
            log: []

  @type t :: %__MODULE__{}
  @type out :: [tuple()]

  # -- lifecycle ---------------------------------------------------------------------

  @doc """
  A new event from its template (`BezgelorData.PublicEvents.template/1`) and
  definition (`BezgelorWorld.PublicEvent.Definitions`): initial objectives
  active (flag 0x01), the definition's event spawns and the initial
  objectives' spawns requested.
  """
  @spec new(map(), map(), integer()) :: {t(), out()}
  def new(template, definition, now) do
    objectives =
      Map.new(template.objectives, fn o ->
        {o.id,
         %{
           id: o.id,
           def: o |> with_points(definition) |> with_location(definition),
           status: :inactive,
           count: 0,
           dynamic_max: 0,
           ratio: 0.0,
           activated_at: nil,
           finished_at: nil,
           busy: false,
           mode: 0,
           health: nil,
           owner: nil
         }}
      end)

    event = %__MODULE__{
      id: template.id,
      template: template,
      definition: definition || %{},
      started_at: now,
      objectives: objectives,
      thresholds: Map.get(definition || %{}, :thresholds, @default_thresholds)
    }

    initial =
      for o <- template.objectives, o.initial?, do: o.id

    initial = initial ++ List.first(Map.get(event.definition, :sequence, []), []) ++ Map.get(event.definition, :bonus, [])

    event_spawns = for spec <- Map.get(event.definition, :spawns, []), do: {:spawn, nil, spec}

    {event, out} =
      Enum.reduce(Enum.uniq(initial), {event, [{:transition, {:started}} | event_spawns]}, fn id, acc ->
        then_activate(acc, id, now)
      end)

    # Phases that begin with the event (the expeditions' first rooms).
    event_phases(event, out, :start)
  end

  # A dungeon whose client objectives carry no medal points (Ultimate Protogames: every `medalPointValue` is 0)
  # scores them from the definition's `points` map (`objective id => points`, designed).
  defp with_points(o, definition) do
    case definition && Map.get(definition, :points, %{}) do
      %{} = points when map_size(points) > 0 -> if Map.has_key?(points, o.id), do: %{o | medal_points: points[o.id]}, else: o
      _ -> o
    end
  end

  # An objective the client table leaves without a WorldLocation2 gets the definition's (`locations`: objective id => WorldLocation2
  # id): the Hycrest Insurrection's "Go into the Basement" is a gather objective with no anchor of its own.
  defp with_location(o, definition) do
    case definition && Map.get(definition, :locations, %{}) do
      %{} = locations when map_size(locations) > 0 -> if Map.has_key?(locations, o.id), do: %{o | location: locations[o.id]}, else: o
      _ -> o
    end
  end

  # The definition's `phase_on` list: a phase begins when the event starts,
  # when an objective becomes active or when it succeeds (the instanced
  # expeditions spawn their rooms this way; NexusForever's retail scripts
  # called SetPhase from the same moments).
  defp event_phases(e, out, trigger) do
    phases =
      for %{phase: phase, on: on} <- Map.get(e.definition, :phase_on, []), on == trigger, do: phase

    Enum.reduce(phases, {e, out}, fn phase, {e, out} ->
      {e, more} = set_phase(e, phase)
      {e, out ++ more}
    end)
  end

  @doc """
  A stand-in template for an event the client tables don't have (a script's
  test event): no objectives until a script advances one, no location.
  """
  def synthetic_template(id) do
    %{
      id: id,
      world_id: 0,
      world_zone_id: 0,
      type: 0,
      name_text_id: 0,
      failure_ms: 0,
      location: 0,
      parent: 0,
      min_level: 0,
      flags: 0,
      objectives: [],
      teams: [1],
      custom_stats: [],
      synthetic: true
    }
  end

  defp synthetic?(e), do: Map.get(e.template, :synthetic, false)

  defp ad_hoc_objective(e, id) do
    def = %{
      id: id,
      event_id: e.id,
      type: :script,
      type_id: 5,
      category: :main,
      flags: 0,
      type_flags: 0,
      team: 1,
      count: 0,
      object_id: 0,
      failure_ms: 0,
      location: 0,
      parent: 0,
      medal_points: 0,
      display_order: id,
      text_id: 0,
      other_team_text_id: 0,
      start_text_id: 0,
      initial?: false,
      dynamic_max?: false
    }

    o = %{id: id, def: def, status: :active, count: 0, dynamic_max: 0, ratio: 0.0, activated_at: e.started_at, finished_at: nil, busy: false, mode: 0, health: nil}
    %{e | objectives: Map.put(e.objectives, id, o)}
  end

  @doc "Elapsed time of the event."
  def elapsed(%__MODULE__{started_at: s, finished_at: nil}, now), do: max(now - s, 0)
  def elapsed(%__MODULE__{started_at: s, finished_at: f}, _now), do: max(f - s, 0)

  @doc "Is the event still running?"
  def active?(%__MODULE__{status: s}), do: s == :active

  # -- members ----------------------------------------------------------------------

  @doc """
  A player joins (NF `JoinEvent`): ServerPublicEventStart with the team's
  objectives (and the other team's shared ones), then the event units' markers.
  `player`: `%{guid, character_id, name, class, path, level}`; team 1
  (PublicTeam) unless the definition maps factions to teams.
  """
  @spec join(t(), map(), integer()) :: {t(), out()}
  def join(%__MODULE__{} = e, player, now) do
    cond do
      e.status != :active ->
        {e, []}

      Map.has_key?(e.members, player.guid) ->
        {e, []}

      true ->
        team = team_for(e, player)

        participant =
          Map.get(e.participants, player.character_id, %{
            character_id: player.character_id,
            name: Map.get(player, :name),
            class: Map.get(player, :class, 0),
            path: Map.get(player, :path, 0),
            level: Map.get(player, :level, 1),
            team: team,
            stats: %{},
            unit_id: player.guid,
            joined_at: now
          })

        participant = %{participant | unit_id: player.guid, team: team}

        e = %{
          e
          | members: Map.put(e.members, player.guid, player.character_id),
            participants: Map.put(e.participants, player.character_id, participant)
        }

        {e, [{:send, player.guid, start_packet(e, team, now)} | unit_markers(e, player.guid)]}
    end
  end

  @doc "A member leaves (NF `LeaveEvent`): ServerPublicEventLeave with the reason (`:left_area`, `:logout`)."
  @spec leave(t(), non_neg_integer(), atom()) :: {t(), out()}
  def leave(%__MODULE__{} = e, guid, reason) do
    case Map.pop(e.members, guid) do
      {nil, _} ->
        {e, []}

      {_character_id, members} ->
        code = if reason == :logout, do: @reason_logout, else: @reason_left_area
        {%{e | members: members}, [{:send, guid, %World.ServerPublicEventLeave{event_id: e.id, reason: code}}]}
    end
  end

  @doc "Is `guid` a member?"
  def member?(%__MODULE__{members: m}, guid), do: Map.has_key?(m, guid)

  @doc "The team member `guid` joined (sent in its ServerPublicEventStart), nil for a non-member."
  @spec team_of(t(), non_neg_integer()) :: non_neg_integer() | nil
  def team_of(%__MODULE__{members: m, participants: p}, guid) do
    with cid when not is_nil(cid) <- Map.get(m, guid),
         %{team: team} <- Map.get(p, cid),
         do: team,
         else: (_ -> nil)
  end

  defp team_for(e, player) do
    teams = e.template.teams

    case Map.get(e.definition, :faction_teams) do
      %{} = map -> Map.get(map, Map.get(player, :faction), hd(teams))
      _ -> hd(teams)
    end
  end

  # -- units ------------------------------------------------------------------------

  @doc """
  Register an event unit (a spawned creature, or a static one the definition
  names) for `objective_id` (nil: the event itself), with its health for a
  health bar. Members see a marker (ServerPublicEventUnitUpdate).
  """
  @spec add_unit(t(), non_neg_integer(), non_neg_integer() | nil, map()) :: {t(), out()}
  def add_unit(%__MODULE__{} = e, guid, objective_id, unit \\ %{}) do
    e = %{e | units: Map.put(e.units, guid, %{objective: objective_id, creature_id: unit[:creature_id], spawned: unit[:spawned] || false})}

    e =
      case objective_id && e.objectives[objective_id] do
        %{def: %{type: type, type_flags: tf}} = o when type in @health_bar_types ->
          o = %{o | dynamic_max: dynamic_units(e, objective_id, o)}

          # Only an objective whose type flag says "health bar" shows a unit's health (as in `damaged/5`): without
          # the flag the client's counter is the kills (The Last Resistance read 594/594, a Contractor's health,
          # where it should read 0/5).
          o =
            if unit[:max_health] && (tf &&& @type_flag_health_bar) != 0,
              do: %{o | health: {unit[:health] || unit[:max_health], unit[:max_health]}},
              else: o

          mark(%{e | objectives: Map.put(e.objectives, objective_id, o)}, objective_id)

        _ ->
          e
      end

    ops =
      [{:members, %World.ServerPublicEventUnitUpdate{unit_id: guid, object_id: e.id, operation: @op_add_event}}] ++
        if objective_id,
          do: [{:members, %World.ServerPublicEventUnitUpdate{unit_id: guid, object_id: objective_id, operation: @op_add_objective}}],
          else: []

    {e, ops}
  end

  # Exterminate and the event-unit kill objectives without a table count count
  # their units: the dynamic max.
  defp dynamic_units(e, objective_id, o) do
    if o.def.count == 0 do
      killed = Map.get(o, :killed, 0)
      alive = Enum.count(e.units, fn {_g, u} -> u.objective == objective_id end)
      alive + killed
    else
      o.dynamic_max
    end
  end

  defp unit_markers(e, guid) do
    case Enum.to_list(e.units) do
      [] ->
        []

      units ->
        for {unit, u} <- units do
          ops = [{e.id, @op_add_event}] ++ if(u.objective, do: [{u.objective, @op_add_objective}], else: [])
          {:send, guid, %World.ServerPublicEventUnitAdd{unit_id: unit, operations: ops}}
        end
    end
  end

  @doc "The event's units (guid => %{objective, creature_id, spawned})."
  def units(%__MODULE__{units: u}), do: u

  # -- credit -----------------------------------------------------------------------

  @doc """
  A creature died: event units of unit-kill objectives count (and leave the
  event), TargetGroup kill objectives count the creature's groups. `killer`
  (a member's guid or nil) gets the contribution. `groups`: the creature's
  TargetGroups.
  """
  @spec unit_killed(t(), non_neg_integer(), non_neg_integer(), [non_neg_integer()], non_neg_integer() | nil, integer()) ::
          {t(), out()}
  def unit_killed(%__MODULE__{status: :active} = e, unit_guid, creature_id, groups, killer, now) do
    {unit, units} = Map.pop(e.units, unit_guid)
    e = %{e | units: units}

    e = if unit, do: add_stat(e, killer, :kills, 1) |> add_contribution(killer, @kill_points), else: e
    group_set = MapSet.new(groups)

    matches =
      for {id, o} <- e.objectives, o.status == :active, kill_matches?(e, o, unit, creature_id, group_set) do
        if creature_id in definition_credit(e, id, :kill), do: {id, credit_multiplier(e, id)}, else: {id, 1}
      end

    e =
      if unit && unit.objective do
        update_objective(e, unit.objective, &Map.update(&1, :killed, 1, fn k -> k + 1 end))
      else
        e
      end

    {e, out} = Enum.reduce(matches, {e, []}, fn {id, n}, acc -> then_progress(acc, id, n, killer, now) end)

    # A defend objective loses a unit.
    {e, out} =
      if unit && unit.objective && e.objectives[unit.objective].def.type == :defend_objective_unit do
        defend_lost(e, out, unit.objective, now)
      else
        {e, out}
      end

    {e, out}
  end

  def unit_killed(e, _unit_guid, _creature_id, _groups, _killer, _now), do: {e, []}

  defp kill_matches?(e, o, unit, creature_id, groups) do
    d = o.def
    extra = definition_credit(e, d.id, :kill)

    cond do
      creature_id in extra ->
        true

      d.type in @kill_types ->
        d.object_id != 0 and MapSet.member?(groups, d.object_id)

      d.type in [:kill_event_objective_unit, :kill_cluster_event_objective_unit] ->
        unit != nil and unit.objective == d.id

      d.type in [:kill_event_unit, :kill_cluster_event_unit, :exterminate] ->
        unit != nil and (unit.objective == d.id or (unit.objective == nil and (d.object_id == 0 or MapSet.member?(groups, d.object_id))))

      true ->
        false
    end
  end

  # Extra credit rules from the definition: `credit: %{objective_id => %{kill: [ids], activate: [ids], interact: [ids]}}`.
  defp definition_credit(e, objective_id, kind) do
    e.definition |> Map.get(:credit, %{}) |> Map.get(objective_id, %{}) |> Map.get(kind, [])
  end

  defp credit_multiplier(e, objective_id),
    do: e.definition |> Map.get(:credit, %{}) |> Map.get(objective_id, %{}) |> Map.get(:amount, 1)

  @doc """
  A member did something that may count: `{:activate, creature_id, groups}`
  (activated a unit), `{:interact, creature_id, groups}` (talked to or
  interacted with it), `{:collect, item_id, count}` (looted an item),
  `{:depot, creature_id}` (used a depot). The objectives in `except` are left
  alone (a unit that already counted for them, `Zone.Instance`).
  """
  @spec credit(t(), non_neg_integer() | nil, tuple(), integer(), [non_neg_integer()]) :: {t(), out()}
  def credit(e, guid, what, now, except \\ [])

  def credit(%__MODULE__{status: :active} = e, guid, what, now, except) do
    matches =
      for {id, o} <- e.objectives,
          o.status == :active,
          id not in except,
          n = credit_amount(e, o.def, what),
          n > 0,
          do: {id, n}

    Enum.reduce(matches, {e, []}, fn {id, n}, acc -> then_progress(acc, id, n, guid, now) end)
  end

  def credit(e, _guid, _what, _now, _except), do: {e, []}

  @doc "The ids of the active objectives that `what` (as for `credit/5`) would advance."
  @spec crediting(t(), tuple()) :: [non_neg_integer()]
  def crediting(%__MODULE__{status: :active} = e, what),
    do: for({id, o} <- e.objectives, o.status == :active, credit_amount(e, o.def, what) > 0, do: id)

  def crediting(_e, _what), do: []

  defp credit_amount(e, d, {:activate, creature_id, groups}) do
    cond do
      creature_id in definition_credit(e, d.id, :activate) -> 1
      d.type in [:activate_target_group, :activate_target_group_checklist] and d.object_id in groups -> 1
      true -> 0
    end
  end

  defp credit_amount(e, d, {:interact, creature_id, groups}) do
    cond do
      creature_id in definition_credit(e, d.id, :interact) -> 1
      d.type in [:talk_to, :talk_to_checklist] and (d.object_id in groups or d.object_id == creature_id) -> 1
      true -> 0
    end
  end

  defp credit_amount(_e, %{type: :collect_item, object_id: item}, {:collect, item, count}), do: count
  defp credit_amount(e, d, {:collect, item, count}), do: if(item in definition_credit(e, d.id, :collect), do: count, else: 0)

  defp credit_amount(_e, %{type: :interact_depot} = d, {:depot, depot_id}) when depot_id == d.object_id, do: 1
  defp credit_amount(_e, _d, _what), do: 0

  @doc "A script, GM or the portal advances an objective (NF `UpdateObjective(id, count)`)."
  @spec advance(t(), non_neg_integer(), integer(), integer(), non_neg_integer() | nil) :: {t(), out()}
  def advance(event, objective_id, amount, now, guid \\ nil)

  def advance(%__MODULE__{status: :active} = e, objective_id, amount, now, guid) do
    e = if e.objectives[objective_id] == nil and synthetic?(e), do: ad_hoc_objective(e, objective_id), else: e

    case e.objectives[objective_id] do
      %{status: :active} -> then_progress({e, []}, objective_id, amount, guid, now)
      %{status: :inactive} ->
        {e, out} = then_activate({e, []}, objective_id, now)
        then_progress({e, out}, objective_id, amount, guid, now)

      _ -> {e, []}
    end
  end

  def advance(e, _objective_id, _amount, _now, _guid), do: {e, []}

  @doc """
  A script sets an active objective's count (a battleground's victory points,
  which start again every round) without the success check `advance/5` makes:
  the objective stays active at or past its required count.
  """
  @spec set_count(t(), non_neg_integer(), non_neg_integer(), integer()) :: {t(), out()}
  def set_count(%__MODULE__{status: :active} = e, objective_id, count, _now) do
    case e.objectives[objective_id] do
      %{status: :active} = o when o.count != count ->
        e = update_objective(e, objective_id, &%{&1 | count: count, ratio: ratio(&1, count)})
        {mark(e, objective_id), []}

      _ ->
        {e, []}
    end
  end

  def set_count(e, _objective_id, _count, _now), do: {e, []}

  @doc """
  A script names the team that owns an active objective (the client's
  `GetOwningTeam`: a round's winner, a captured point). `team` is a public
  event team (6 Red, 7 Blue), or 0 for nobody. Capture point objectives send it
  as their status data.
  """
  @spec set_owner(t(), non_neg_integer(), non_neg_integer(), integer()) :: {t(), out()}
  def set_owner(%__MODULE__{status: :active} = e, objective_id, team, _now) do
    case e.objectives[objective_id] do
      %{status: :active} = o ->
        if Map.get(o, :owner) == team do
          {e, []}
        else
          e = update_objective(e, objective_id, &Map.put(&1, :owner, team))
          {mark(e, objective_id), []}
        end

      _ ->
        {e, []}
    end
  end

  def set_owner(e, _objective_id, _team, _now), do: {e, []}

  @doc "Activate an objective (NF `ActivateObjective`), with a dynamic max (0: the table's count)."
  @spec activate(t(), non_neg_integer(), integer(), non_neg_integer()) :: {t(), out()}
  def activate(event, objective_id, now, max \\ 0)

  def activate(%__MODULE__{status: :active} = e, objective_id, now, max) do
    e = if max > 0, do: update_objective(e, objective_id, &%{&1 | dynamic_max: max}), else: e
    then_activate({e, []}, objective_id, now)
  end

  def activate(e, _objective_id, _now, _max), do: {e, []}

  @doc """
  An objective succeeds whatever it counts (a tester starting an instance at a later boss,
  `BezgelorWorld.Instances.BossStart`): from active or inactive, without being activated first, so
  the units an objective brings when it opens do not appear. What follows a success follows: the
  event's phases, the next step of the sequence, the event's end.
  """
  @spec succeed(t(), non_neg_integer(), integer()) :: {t(), out()}
  def succeed(%__MODULE__{status: :active} = e, objective_id, now) do
    case e.objectives[objective_id] do
      %{status: status} when status in [:active, :inactive] -> then_status({e, []}, objective_id, :succeeded, now)
      _ -> {e, []}
    end
  end

  def succeed(e, _objective_id, _now), do: {e, []}

  @doc "A script fails an objective (\"don't get hit\": an optional medal lost)."
  @spec fail(t(), non_neg_integer(), integer()) :: {t(), out()}
  def fail(%__MODULE__{status: :active} = e, objective_id, now) do
    case e.objectives[objective_id] do
      %{status: status} when status in [:active, :inactive] -> then_status({e, []}, objective_id, :failed, now)
      _ -> {e, []}
    end
  end

  def fail(e, _objective_id, _now), do: {e, []}

  @doc "Set the event's phase (NF `SetPhase`): the definition's phase spawns."
  def set_phase(%__MODULE__{} = e, phase) do
    spawns = for spec <- e.definition |> Map.get(:phase_spawns, %{}) |> Map.get(phase, []), do: {:spawn, nil, spec}
    {%{e | phase: phase}, [{:transition, {:phase, phase}} | spawns]}
  end

  # -- damage, stats ----------------------------------------------------------------

  @doc """
  A member hit a creature: damage stat, contribution for event units (1 point
  per percent of the unit's health), and the health of health-bar objectives.
  """
  @spec damaged(t(), non_neg_integer() | nil, non_neg_integer(), non_neg_integer(), {integer(), integer()} | nil) :: t()
  def damaged(%__MODULE__{status: :active} = e, attacker, unit_guid, amount, health) do
    e = if member?(e, attacker), do: add_stat(e, attacker, :damage, amount), else: e

    case Map.get(e.units, unit_guid) do
      nil ->
        e

      unit ->
        e =
          case health do
            {_hp, max} when max > 0 -> add_contribution(e, attacker, amount * 100 / max)
            _ -> e
          end

        with id when is_integer(id) <- unit.objective,
             %{def: %{type: t, type_flags: tf}} when t in @health_bar_types <- e.objectives[id],
             true <- (tf &&& @type_flag_health_bar) != 0,
             {hp, max} <- health do
          e |> update_objective(id, &%{&1 | health: {max(hp, 0), max}}) |> mark(id)
        else
          _ -> e
        end
    end
  end

  def damaged(e, _attacker, _unit, _amount, _health), do: e

  @doc "A member died: the deaths stat."
  def died(%__MODULE__{} = e, guid), do: add_stat(e, guid, :deaths, 1)

  @doc "A member healed: the healed stat."
  def healed(%__MODULE__{} = e, guid, amount), do: add_stat(e, guid, :healed, amount)

  @doc "Add `amount` to a member's stat (a battleground's kills, assists, masks placed)."
  def stat(%__MODULE__{} = e, guid, stat, amount), do: add_stat(e, guid, stat, amount)

  defp add_stat(e, guid, stat, amount) when is_integer(guid) do
    case Map.get(e.members, guid) do
      nil ->
        e

      cid ->
        update_participant(e, cid, fn p -> %{p | stats: Map.update(p.stats, stat, amount, &(&1 + amount))} end)
    end
  end

  defp add_stat(e, _guid, _stat, _amount), do: e

  defp add_contribution(e, guid, points) when is_integer(guid) and points > 0 do
    e
    |> add_stat(guid, :contributions, points)
    |> add_stat(guid, :medal_points, points)
  end

  defp add_contribution(e, _guid, _points), do: e

  defp update_participant(e, cid, fun) do
    case e.participants[cid] do
      nil -> e
      p -> %{e | participants: Map.put(e.participants, cid, fun.(p))}
    end
  end

  @doc "A member's contribution so far."
  def contribution(%__MODULE__{} = e, character_id) do
    case e.participants[character_id] do
      nil -> 0
      p -> trunc(Map.get(p.stats, :contributions, 0))
    end
  end

  @doc """
  The medal a member earns on success. By default their contribution; for an
  expedition (`medal: :bonus` in the definition) the medal objectives: bronze
  for finishing, silver for at least half of the bonus objectives, gold for
  all of them (designed: the client's "dungeon medals" window lists the
  Optional and Challenge objectives as passed or failed; the tier itself is
  the server's). For a dungeon (`medal: :points`) the group's medal points
  (`medal_points/1`) against the definition's thresholds.
  """
  def medal_tier(%__MODULE__{} = e, contribution) do
    case Map.get(e.definition, :medal) do
      :points -> tier(e, medal_points(e))
      :bonus -> bonus_tier(e)
      _ -> tier(e, contribution)
    end
  end

  @doc """
  The group's medal points: the `medalPointValue` of every objective that
  succeeded (a dungeon's medal, `medal: :points`; the 2014-17 client tables
  score every objective, the bronze/silver/gold thresholds are designed).
  """
  def medal_points(%__MODULE__{objectives: objectives}) do
    objectives
    |> Map.values()
    |> Enum.filter(&(&1.status == :succeeded))
    |> Enum.map(&(&1.def.medal_points || 0))
    |> Enum.sum()
  end

  defp bonus_tier(e) do
    bonus = Enum.filter(Map.values(e.objectives), &(&1.def.category in [:optional, :challenge] and &1.status != :inactive))
    passed = Enum.count(bonus, &(&1.status == :succeeded))

    cond do
      bonus != [] and passed == length(bonus) -> 3
      bonus != [] and passed * 2 >= length(bonus) -> 2
      true -> 1
    end
  end

  @doc "The reward tier for a contribution: 0 none, 1 bronze, 2 silver, 3 gold."
  def tier(%__MODULE__{thresholds: [b, s, g]}, contribution) do
    cond do
      contribution >= g -> 3
      contribution >= s -> 2
      contribution >= b -> 1
      true -> 0
    end
  end

  # -- tick -------------------------------------------------------------------------

  @doc """
  Once a second: objective failure timers and timed wins, the event's own
  failure timer, presence objectives (`presence`: objective id => members in
  its area), health bars and changed counts.
  """
  @spec tick(t(), integer(), map()) :: {t(), out()}
  def tick(event, now, presence \\ %{})

  def tick(%__MODULE__{status: :active} = e, now, presence) do
    {e, out} =
      Enum.reduce(Map.values(e.objectives), {e, []}, fn o, {e, out} ->
        o = e.objectives[o.id]

        cond do
          o.status != :active or o.busy or e.status != :active ->
            {e, out}

          o.def.type == :timed_win and o.def.failure_ms > 0 and now - o.activated_at >= o.def.failure_ms ->
            then_status({e, out}, o.id, :succeeded, now)

          o.def.failure_ms > 0 and o.def.type != :timed_win and now - o.activated_at >= o.def.failure_ms ->
            then_status({e, out}, o.id, :failed, now)

          o.def.type == :participants_in_trigger_volume ->
            n = Map.get(presence, o.id, 0)
            # A gather objective without a count wants every member in its area
            # (the client shows it as a percent bar: flag 0x80, dynamic max).
            need = gather_required(e, o)

            e =
              if o.dynamic_max != need,
                do: update_objective(e, o.id, &%{&1 | dynamic_max: need}) |> mark(o.id),
                else: e

            if n != o.count or o.dynamic_max != need do
              e = update_objective(e, o.id, &%{&1 | count: n, ratio: if(need > 0, do: min(n / need, 1.0), else: 0.0)}) |> mark(o.id)

              if need > 0 and n >= need,
                do: then_status({e, out}, o.id, :succeeded, now),
                else: {e, out}
            else
              {e, out}
            end

          # A script objective completed by being somewhere (`enter` in the
          # definition: "Enter the Crew Quarters"): any member in its area counts.
          o.id in Map.get(e.definition, :enter, []) and Map.get(presence, o.id, 0) > 0 ->
            then_progress({e, out}, o.id, max(required(o) - o.count, 1), nil, now)

          true ->
            {e, out}
        end
      end)

    {e, out} =
      if e.status == :active and e.template.failure_ms > 0 and now - e.started_at >= e.template.failure_ms,
        do: finish_out({e, out}, :failure, now),
        else: {e, out}

    flush({e, out})
  end

  def tick(e, _now, _presence), do: {e, []}

  defp gather_required(e, o) do
    cond do
      o.def.count > 0 -> o.def.count
      map_size(e.members) > 0 -> map_size(e.members)
      true -> 0
    end
  end

  # Changed objectives (counts, health bars): one ServerPublicEventObjectiveUpdate each.
  defp flush({e, out}) do
    updates =
      for id <- e.dirty, o = e.objectives[id], o.status == :active do
        {:members, %World.ServerPublicEventObjectiveUpdate{objective: objective_view(e, o, nil)}}
      end

    {%{e | dirty: MapSet.new()}, out ++ updates}
  end

  defp mark(e, id), do: %{e | dirty: MapSet.put(e.dirty, id)}

  # -- objective state machine ----------------------------------------------------------

  defp update_objective(e, id, fun) do
    case e.objectives[id] do
      nil -> e
      o -> %{e | objectives: Map.put(e.objectives, id, fun.(o))}
    end
  end

  @doc "The count at which an objective succeeds (dynamic max when set, else the table's)."
  def required(%{dynamic_max: d}) when d > 0, do: d
  def required(%{def: %{count: c}}), do: c

  defp then_activate({e, out}, id, now) do
    case e.objectives[id] do
      %{status: :inactive} = o ->
        o = %{o | status: :active, activated_at: now}
        o = %{o | dynamic_max: if(o.dynamic_max == 0, do: dynamic_units(e, id, o), else: o.dynamic_max)}
        o = case Map.get(Map.get(e.definition, :counts, %{}), id) do
          n when is_integer(n) -> %{o | dynamic_max: n}
          _ -> o
        end
        e = %{e | objectives: Map.put(e.objectives, id, o)}

        # A spec with `if_missing` spawns only when no unit of the objective is standing (the final boss a player
        # already killed while the earlier steps ran, which would leave the step unwinnable).
        spawns =
          for spec <- e.definition |> Map.get(:objective_spawns, %{}) |> Map.get(id, []),
              not (Map.get(spec, :if_missing, false) and Enum.any?(e.units, fn {_g, u} -> u.objective == id end)),
              do: {:spawn, id, spec}

        # The client shows the start message only when the objective has one.
        start =
          if Map.get(o.def, :start_text_id, 0) != 0,
            do: [{:members, %World.ServerPublicEventObjectiveStart{objective_id: id}}],
            else: []

        event_phases(
          e,
          out ++
            [
              {:members, %World.ServerPublicEventObjectiveUpdate{objective: objective_view(e, o, now)}}
              | start
            ] ++ spawns ++ [{:transition, {:objective, id, :active, o.count}}],
          {:active, id}
        )

      _ ->
        {e, out}
    end
  end

  defp then_progress({e, out}, id, amount, guid, now) do
    case e.objectives[id] do
      %{status: :active, busy: false} = o ->
        count = max(o.count + amount, 0)
        o = %{o | count: count, ratio: ratio(o, count)}
        e = %{e | objectives: Map.put(e.objectives, id, o)}

        e =
          if amount > 0,
            do: add_contribution(e, guid, if(o.def.medal_points > 0, do: o.def.medal_points * amount, else: @credit_points * amount)),
            else: e

        e = mark(e, id)
        out = out ++ [{:transition, {:objective, id, :active, count}}]
        req = required(o)

        if req > 0 and count >= req,
          do: then_status({e, out}, id, :succeeded, now),
          else: {e, out}

      _ ->
        {e, out}
    end
  end

  defp ratio(o, count) do
    case required(o) do
      0 -> 0.0
      req -> min(count / req, 1.0)
    end
  end

  defp then_status({e, out}, id, status, now) do
    o = %{e.objectives[id] | status: status, finished_at: now}
    o = if status == :succeeded, do: %{o | ratio: 1.0}, else: o
    e = %{e | objectives: Map.put(e.objectives, id, o), dirty: MapSet.delete(e.dirty, id)}

    out =
      out ++
        [
          {:members, %World.ServerPublicEventObjectiveStatusUpdate{objective_id: id, status: status_view(o)}},
          {:transition, {:objective, id, status, o.count}}
        ]

    after_status({e, out}, o, status, now)
  end

  defp after_status({e, out}, o, :succeeded, now) do
    {e, out} = event_phases(e, out, {:succeeded, o.id})

    cond do
      e.status != :active ->
        {e, out}

      completes?(e, o) ->
        finish_out({e, out}, :success, now)

      true ->
        {e, out} = next_step({e, out}, now)
        if all_required_done?(e), do: finish_out({e, out}, :success, now), else: {e, out}
    end
  end

  defp after_status({e, out}, o, :failed, now) do
    if e.status == :active and o.def.category == :main and o.id not in Map.get(e.definition, :may_fail, []),
      do: finish_out({e, out}, :failure, now),
      else: {e, out}
  end

  # The definition's sequence: when every objective of a step has succeeded,
  # the next step's objectives activate.
  defp next_step({e, out}, now) do
    sequence = Map.get(e.definition, :sequence, [])

    case Enum.find(sequence, fn step -> Enum.any?(step, &(e.objectives[&1] && e.objectives[&1].status == :inactive)) end) do
      nil ->
        {e, out}

      step ->
        index = Enum.find_index(sequence, &(&1 == step))
        previous = if index > 0, do: Enum.at(sequence, index - 1), else: []

        # (an objective a script activates, `script_activates`, waits for it)
        held = Map.get(e.definition, :script_activates, [])

        if Enum.all?(previous, &(e.objectives[&1] && e.objectives[&1].status == :succeeded)),
          do: Enum.reduce(step -- held, {e, out}, &then_activate(&2, &1, now)),
          else: {e, out}
    end
  end

  # Without an 0x10 objective: every Main objective without the 0x04 flag
  # succeeded (NF `RequiredObjectivesCompleted`, which counts every Main one).
  defp all_required_done?(e) do
    objectives = Map.values(e.objectives)

    # (an event whose script plays it as a chain of steps, `no_complete`, ends it when its chain does: the steps' objectives that the client marks
    # as optional progress would otherwise let the first steps' success end it, as the Bay of Betrayal's Trial of Will showed)
    if Enum.any?(objectives, &completes?(e, &1)) or Map.get(e.definition, :no_complete, []) != [] do
      false
    else
      skipped = Map.get(e.definition, :not_required, [])

      required =
        Enum.filter(
          objectives,
          &(&1.def.category == :main and (&1.def.flags &&& @flag_optional_progress) == 0 and &1.id not in skipped)
        )

      required != [] and Enum.all?(required, &(&1.status == :succeeded))
    end
  end

  # An objective with the flag 0x10 wins the event when it succeeds, unless the definition's `no_complete` lists it (a script that
  # plays the event as a chain of steps ends it when the chain does: the Crimelords of Whitevale sub-events).
  defp completes?(e, o),
    do: (o.def.flags &&& @flag_completes) != 0 and o.def.category == :main and o.id not in Map.get(e.definition, :no_complete, [])

  defp defend_lost(e, out, id, now) do
    o = e.objectives[id]
    alive = Enum.count(e.units, fn {_g, u} -> u.objective == id end)
    e = e |> update_objective(id, &%{&1 | count: alive}) |> mark(id)

    if alive == 0 and o.status == :active, do: then_status({e, out}, id, :failed, now), else: {e, out}
  end

  # -- finishing ----------------------------------------------------------------------

  @doc """
  Finish the event (NF `Finish`): `:success` or `:failure`. Each member gets
  ServerPublicEventEnd with its own stats, every participant's stats and the
  objectives, and (on success) a reward by its contribution tier; spawned
  units are removed.
  """
  @spec finish(t(), :success | :failure, integer()) :: {t(), out()}
  def finish(%__MODULE__{status: :active} = e, result, now), do: finish_out({e, []}, result, now)
  def finish(e, _result, _now), do: {e, []}

  defp finish_out({%__MODULE__{status: :active} = e, out}, result, now) do
    # Bonus "complete within N minutes" objectives succeed with the event.
    {e, out} =
      if result == :success do
        Enum.reduce(Map.values(e.objectives), {e, out}, fn o, acc ->
          cond do
            # (timed bonus: "complete within N minutes")
            o.status == :active and o.def.category != :main and
              o.def.type in [:script, :script_without_count, :script_without_max] and
              o.def.failure_ms > 0 and o.count == 0 ->
              bonus_succeeded(acc, o.id, now)

            # "Don't ..." / "defend ..." medals (an expedition's optionals, a
            # dungeon's challenges) hold unless a script failed them.
            o.status == :active and o.id in Map.get(e.definition, :hold_unless_failed, []) ->
              bonus_succeeded(acc, o.id, now)

            true ->
              acc
          end
        end)
      else
        {e, out}
      end

    e = %{e | status: result, finished_at: now}
    reason = if result == :success, do: @reason_success, else: @reason_failure
    team_stats = team_stats(e)
    participants = participant_stats(e)
    statuses = for {id, o} <- Enum.sort(e.objectives), o.status != :inactive, do: {id, o.status}

    ends =
      for {guid, cid} <- e.members do
        p = e.participants[cid]
        contribution = trunc(Map.get(p.stats, :contributions, 0))
        tier = if result == :success, do: medal_tier(e, contribution), else: 0

        end_packet = %World.ServerPublicEventEnd{
          event_id: e.id,
          reason: reason,
          elapsed_ms: elapsed(e, now),
          personal_stats: int_stats(p.stats),
          team_stats: team_stats,
          participants: participants,
          objective_statuses: statuses,
          reward_tier: tier,
          reward_type: e.reward_type,
          reward_thresholds: e.thresholds
        }

        [{:send, guid, end_packet}] ++
          if(result == :success, do: [{:reward, guid, cid, tier, contribution}], else: [])
      end

    spawned = for {guid, %{spawned: true}} <- e.units, do: guid

    {%{e | units: %{}},
     out ++ List.flatten(ends) ++ [{:despawn_units, spawned}, {:transition, {:finished, result}}]}
  end

  defp finish_out({e, out}, _result, _now), do: {e, out}

  defp bonus_succeeded({e, out}, id, now) do
    o = %{e.objectives[id] | status: :succeeded, finished_at: now, ratio: 1.0}
    e = %{e | objectives: Map.put(e.objectives, id, o)}

    {e,
     out ++
       [
         {:members, %World.ServerPublicEventObjectiveStatusUpdate{objective_id: id, status: status_view(o)}},
         {:transition, {:objective, id, :succeeded, o.count}}
       ]}
  end

  defp int_stats(stats), do: Map.new(stats, fn {k, v} -> {k, trunc(v)} end)

  defp team_stats(e) do
    e.participants
    |> Map.values()
    |> Enum.group_by(& &1.team)
    |> Enum.map(fn {team, ps} ->
      stats = Enum.reduce(ps, %{}, fn p, acc -> Map.merge(acc, int_stats(p.stats), fn _k, a, b -> a + b end) end)
      %{team: team, stats: stats}
    end)
  end

  @doc "Team stats now (ServerPublicEventStatsUpdate, the scoreboard)."
  def summary_team_stats(e), do: team_stats(e)

  @doc "Every member's stats now (ServerPublicEventStatsUpdate, the scoreboard)."
  def summary_participants(e), do: participant_stats(e)

  defp participant_stats(e) do
    for {_guid, cid} <- e.members, p = e.participants[cid] do
      %{
        team: p.team,
        unit_id: p.unit_id,
        character_id: cid,
        class: p.class,
        path: p.path,
        stats: int_stats(p.stats)
      }
    end
  end

  @doc "End without packets or rewards (the zone stops, or nobody stayed): units go."
  def reset(%__MODULE__{} = e, now) do
    spawned = for {guid, %{spawned: true}} <- e.units, do: guid
    leaves = for {guid, _} <- e.members, do: {:send, guid, %World.ServerPublicEventLeave{event_id: e.id, reason: @reason_left_area}}
    {%{e | status: :failure, finished_at: now, members: %{}, units: %{}}, leaves ++ [{:despawn_units, spawned}, {:transition, {:finished, :reset}}]}
  end

  # -- votes ---------------------------------------------------------------------------

  @doc """
  Start a vote (NF `PublicEventVote`): `vote` = `BezgelorData.PublicEvents.vote/1`
  (duration, options); the default choice wins when nobody votes.
  """
  def start_vote(%__MODULE__{vote: nil} = e, vote, default_choice, now) do
    v = %{id: vote.id, options: vote.options, duration_ms: vote.duration_ms, started_at: now, default: default_choice, choices: %{}}
    e = %{e | vote: v}
    team = hd(e.template.teams)

    {e,
     [{:members, %World.ServerPublicEventDetailedVoteInitiate{event_id: e.id, vote_id: v.id, team: team, tallies: [], can_vote: true, elapsed_ms: 0}}]}
  end

  def start_vote(e, _vote, _default, _now), do: {e, []}

  @doc "A member votes (ClientPublicEventVote): one ServerPublicEventVoteTally per vote; all voted ends it."
  def vote(%__MODULE__{vote: %{} = v} = e, guid, vote_id, choice, now) do
    cond do
      vote_id != v.id or not member?(e, guid) or choice not in v.options or Map.has_key?(v.choices, guid) ->
        {e, []}

      true ->
        v = %{v | choices: Map.put(v.choices, guid, choice)}
        e = %{e | vote: v}
        out = [{:members, %World.ServerPublicEventVoteTally{event_id: e.id, vote_id: v.id, choice: choice}}]

        if map_size(v.choices) >= map_size(e.members) do
          {e, more} = end_vote(e, now)
          {e, out ++ more}
        else
          {e, out}
        end
    end
  end

  def vote(e, _guid, _vote_id, _choice, _now), do: {e, []}

  @doc "Expire the vote when its time is up."
  def vote_tick(%__MODULE__{vote: %{} = v} = e, now) do
    if now - v.started_at >= v.duration_ms, do: end_vote(e, now), else: {e, []}
  end

  def vote_tick(e, _now), do: {e, []}

  defp end_vote(%__MODULE__{vote: v} = e, _now) do
    tally = v.choices |> Map.values() |> Enum.frequencies()

    winner =
      case Enum.max_by(tally, fn {_c, n} -> n end, fn -> nil end) do
        nil -> v.default
        {choice, _} -> choice
      end

    {%{e | vote: nil},
     [
       {:members, %World.ServerPublicEventVoteEnd{event_id: e.id, vote_id: v.id, winner: winner}},
       {:vote_finished, v.id, winner}
     ]}
  end

  @doc "A vote in progress, for a member who joins late (DetailedVoteInitiate with the tallies)."
  def vote_packet(%__MODULE__{vote: nil}, _guid, _now), do: nil

  def vote_packet(%__MODULE__{vote: v} = e, guid, now) do
    tallies = v.choices |> Map.values() |> Enum.frequencies() |> Enum.sort()

    %World.ServerPublicEventDetailedVoteInitiate{
      event_id: e.id,
      vote_id: v.id,
      team: hd(e.template.teams),
      tallies: tallies,
      can_vote: not Map.has_key?(v.choices, guid),
      elapsed_ms: max(now - v.started_at, 0)
    }
  end

  # -- views ---------------------------------------------------------------------------

  @doc "ServerPublicEventStart for a member of `team`."
  def start_packet(%__MODULE__{} = e, team, now) do
    objectives =
      for o <- Map.values(e.objectives),
          o.def.team == team or o.def.other_team_text_id != 0 do
        objective_view(e, o, now)
      end
      |> Enum.sort_by(& &1.id)

    %World.ServerPublicEventStart{
      event_id: e.id,
      team: team,
      elapsed_ms: elapsed(e, now),
      busy: e.busy,
      objectives: objectives,
      locations: if(e.template.location > 0, do: [e.template.location], else: []),
      reward_type: e.reward_type,
      reward_thresholds: e.thresholds,
      world_socket_id: 0
    }
  end

  @doc "The client view of an objective (Struct_14007b490)."
  def objective_view(_e, o, now) do
    elapsed =
      case {o.activated_at, o.finished_at, now} do
        {nil, _, _} -> 0
        {a, f, _} when is_integer(f) -> max(f - a, 0)
        {a, nil, n} when is_integer(n) -> max(n - a, 0)
        {_a, nil, nil} -> 0
      end

    %{
      id: o.id,
      status: status_view(o),
      busy: o.busy,
      elapsed_ms: elapsed,
      notification_mode: o.mode,
      locations: if(o.def.location > 0, do: [o.def.location], else: []),
      map_regions: []
    }
  end

  # The client's objective status: a health bar shows Count / DynamicMax as
  # the unit's health; otherwise the count, the dynamic max and the ratio.
  defp status_view(%{health: {hp, max}} = o) when max > 0,
    do: %{status: o.status, count: hp, dynamic_max: max, ratio: hp / max}

  # A capture point objective carries its owning team as status data (type 2,
  # `PublicEventData`): 0 nobody, 6 Red, 7 Blue (Warplots.lua, MatchTracker.lua).
  defp status_view(%{def: %{type: type}} = o) when type in [:capture_point, :capture_point_defend],
    do: %{
      status: o.status,
      count: o.count,
      dynamic_max: o.dynamic_max,
      ratio: o.ratio,
      data_type: if(type == :capture_point, do: 2, else: 1),
      team: Map.get(o, :owner) || 0
    }

  # A checklist objective (types 4 and 18) carries a bitmask of the entries done: the
  # client's GetCount counts its set bits (WildStar64.exe 1.7.8.16042, objective vtable
  # +0x98 = 0x1405F76F0, for types 4 and 18 only). The engine counts the entries done, so
  # send that many low bits; a plain count of 3 would read as 2 entries, 4 as 1.
  defp status_view(%{def: %{type: type}} = o) when type in [:activate_target_group_checklist, :talk_to_checklist],
    do: %{status: o.status, count: checklist_mask(o.count), dynamic_max: o.dynamic_max, ratio: o.ratio}

  defp status_view(o), do: %{status: o.status, count: o.count, dynamic_max: o.dynamic_max, ratio: o.ratio}

  # `n` entries done as a bitmask (at most 32 bits: the status field is a u32).
  @doc false
  def checklist_mask(n) when n <= 0, do: 0
  def checklist_mask(n), do: (1 <<< min(n, 32)) - 1

  @doc "A summary for the portal and tests."
  def summary(%__MODULE__{} = e, now) do
    %{
      id: e.id,
      status: e.status,
      phase: e.phase,
      elapsed_ms: elapsed(e, now),
      members: map_size(e.members),
      participants: map_size(e.participants),
      units: map_size(e.units),
      objectives: Map.new(e.objectives, fn {id, o} -> {id, o.count} end),
      objective_states:
        e.objectives
        |> Map.values()
        |> Enum.sort_by(&{&1.def.display_order, &1.id})
        |> Enum.map(&%{id: &1.id, status: &1.status, count: &1.count, required: required(&1), owner: Map.get(&1, :owner), type: &1.def.type, category: &1.def.category}),
      contributions: Map.new(e.participants, fn {cid, p} -> {cid, trunc(Map.get(p.stats, :contributions, 0))} end),
      medals: if(e.status == :success, do: Map.new(e.participants, fn {cid, p} -> {cid, medal_tier(e, trunc(Map.get(p.stats, :contributions, 0)))} end), else: %{}),
      bonus:
        e.objectives
        |> Map.values()
        |> Enum.filter(&(&1.def.category in [:optional, :challenge]))
        |> Map.new(&{&1.id, &1.status}),
      vote: e.vote && %{id: e.vote.id, votes: map_size(e.vote.choices)}
    }
  end
end
