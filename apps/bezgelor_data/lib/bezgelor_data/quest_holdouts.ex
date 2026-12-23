defmodule BezgelorData.QuestHoldouts do
  @moduledoc """
  Quest steps that are a holdout: a QuestObjective of type 25 (CompleteEvent) whose `data` is a PathSoldierEvent, the
  wave defence the Soldier path's holdouts use. "Defend the Gate" (4954, objective 7260) names event 85 and
  "Ravenous Dusk" (6900, 12928) event 334.

  That `data` is a PathSoldierEvent and not a PublicEvent rests on the client's tables and on recordings: of the 141
  events the type 25 steps name, 138 are PathSoldierEvent rows (467, 471 and 474 are not) and 97 are PublicEvent rows;
  the attackers' Creature2 rows are described "Q4954 Holdout", "Q6900 Holdout", "Q4023 Holdout", "Q4853 - Holdout"; and
  the recordings show those events' waves and times in the holdout window.

  From the client: the event's kind and times (PathSoldierEvent), the world and the place (the objective's first
  marker, a WorldLocation2, unless the record has a place of its own). From `priv/data/designed_quest_holdouts.json`,
  per step, with its provenance: what starts it, the attackers of each wave, the pause after a wave is dead, the ring on
  the ground and the lines said. A quest without a record here keeps what it had
  (`BezgelorWorld.Quest.ObjectiveRules.event_stand_in?/1`).

  In a record:

    * `place` (`[x, y, z]`) is where it is fought when that is not at the marker: the two of "Last One In, Shut the Door"
      (4853) are fought round the consoles they start with, the marker is the building's entrance;
    * a wave is a list of `[creature, count]` or `[creature, count, point]`: from one of the record's `points` (`[x, z]`,
      on the ground, or `[x, y, z]` where the terrain is not the floor), else close together at the place; or
      `{"delay_ms", "spawns"}` when its attackers come that long after the wave is announced;
    * `start` is what starts it: the quest accepted (`accept`), a unit used (`use`) or talked to (`talk`);
    * a line is said `at_ms` after what its `on` names: the `start` (the default), a player's `approach` before it, a
      `wave` (the first is 1), or the victory (`won`); a line on a wave `cleared` (its `wave`, the first is 1) is said
      at once, its `at_ms` not read, when that wave has all come and every attacker come so far is dead, before a later
      wave comes (a timed holdout says none); `bubble` keeps it out of the chat;
    * `poses` lists the people who cower, weep or kneel from the first wave to the end, `[creature, spell, ms]`: the
      Spell4 is a pose ("Cower Pose" 38184, "Cry Pose" 38181, "Cry Kneeling Pose" 38182, "Kneel Pose" 38185), and each
      stands up again `ms` after the end; a fourth number is how long after the start they take it, where that is not
      with the first wave;
    * `walks` lists who goes to a place of their own when it starts (`creature_id`, `at_ms`, `to` `[x, y, z]`, `speed`,
      and `look`, the point they turn to there): they go back to where they stood `back_ms` after the end, and turn as
      they stood there;
    * `leavers` lists who appears at the victory, for each player of it alone, and goes off (`creature_id`, `at`
      `[x, y, z]`, turned to `look` where it is given, after `leave_ms` along `path` at `speed`): a quest's "Personal"
      copy of somebody who goes from the player's view as the quest is achieved (a visibility gate the server applies);
    * `look` is the StandState of the unit it starts with (an animated prop has a look per state), `[idle, running]`: the
      screen of an Exo-Lab console is red (4, State1), and green while its defence runs (3, State0);
    * `chatter` lists who mutters while a player whose step is not done is near, before the holdout and during it: one of
      `text_ids`, picked at random, every `every_ms` (`[least, most]`), as a bubble.

  `BezgelorWorld.Scripts.QuestHoldouts` starts them, `BezgelorWorld.Scripts.PathHoldout` runs them.
  """

  alias BezgelorData.Store

  @file_name "designed_quest_holdouts.json"

  @typedoc """
  A holdout's plan, in the shape of a Soldier holdout's (`BezgelorData.Paths.holdout/1`) with what a quest adds. `start`
  is `:accept` (the quest accepted), `{:use, creature2_id}` (the unit used) or `{:talk, creature2_id}` (talked to). A
  wave's `from` has, for each of its attackers in the order of `spawns`, the point it comes from, `{x, z}` (on the
  ground) or `{x, y, z}`, or nil (at the place). `at_marker?`: is the place the one the step marks on the map?
  """
  @type t :: %{
          objective_id: pos_integer(),
          quest_id: pos_integer(),
          name: String.t(),
          event: pos_integer(),
          type: non_neg_integer(),
          initial_spawn_time: non_neg_integer(),
          max_time_between_waves: non_neg_integer(),
          max_event_time: non_neg_integer(),
          world: pos_integer(),
          position: {float(), float(), float()},
          at_marker?: boolean(),
          start: :accept | {:use | :talk, pos_integer()},
          ring: pos_integer() | nil,
          clear_pause_ms: non_neg_integer(),
          waves: [
            %{
              wave: non_neg_integer(),
              boss: boolean(),
              spawns: [{pos_integer(), pos_integer()}],
              from: [{float(), float()} | {float(), float(), float()} | nil],
              delay_ms: non_neg_integer()
            }
          ],
          defend: [],
          lines: [
            %{
              on: :start | :approach | {:wave | :cleared, non_neg_integer()} | :won,
              creature_id: pos_integer(),
              text_id: pos_integer(),
              at_ms: non_neg_integer(),
              bubble: boolean()
            }
          ],
          poses: [
            %{
              creature_id: pos_integer(),
              spell: pos_integer(),
              rise_ms: non_neg_integer(),
              at_ms: non_neg_integer() | nil
            }
          ],
          walks: [
            %{
              creature_id: pos_integer(),
              at_ms: non_neg_integer(),
              to: {float(), float(), float()},
              look: {float(), float(), float()} | nil,
              speed: float(),
              back_ms: non_neg_integer()
            }
          ],
          leavers: [
            %{
              creature_id: pos_integer(),
              at: {float(), float(), float()},
              leave_ms: non_neg_integer(),
              path: [{float(), float(), float()}],
              speed: float(),
              look: {float(), float(), float()} | nil
            }
          ],
          look: %{idle: non_neg_integer(), running: non_neg_integer()} | nil,
          chatter: [
            %{
              creature_id: pos_integer(),
              text_ids: [pos_integer()],
              every_ms: {pos_integer(), pos_integer()}
            }
          ],
          provenance: String.t(),
          basis: String.t()
        }

  @doc "Every quest holdout, by objective id."
  @spec all() :: [t()]
  def all, do: index().all

  @doc "The holdout of a QuestObjective, or nil."
  @spec get(term()) :: t() | nil
  def get(objective_id), do: Map.get(index().by_objective, objective_id)

  @doc "The unit a holdout starts with, used or talked to, or nil (it starts when the quest is accepted)."
  @spec starter(t()) :: pos_integer() | nil
  def starter(%{start: {how, creature_id}}) when how in [:use, :talk], do: creature_id
  def starter(_holdout), do: nil

  @doc "Is this QuestObjective a holdout the server runs?"
  @spec holdout?(term()) :: boolean()
  def holdout?(objective_id), do: Map.has_key?(index().by_objective, objective_id)

  @doc "The holdouts in a world."
  @spec in_world(non_neg_integer()) :: [t()]
  def in_world(world_id), do: for(h <- all(), h.world == world_id, do: h)

  @doc "Every creature a quest holdout sends at the player."
  @spec attackers() :: MapSet.t(pos_integer())
  def attackers,
    do:
      for(
        h <- all(),
        %{spawns: spawns} <- h.waves,
        {creature, _n} <- spawns,
        into: MapSet.new(),
        do: creature
      )

  defp index do
    case :persistent_term.get({__MODULE__, :index}, nil) do
      nil ->
        all = load()
        index = %{all: all, by_objective: Map.new(all, &{&1.objective_id, &1})}
        # (nothing is kept while the client's tables are not loaded)
        if all != [], do: :persistent_term.put({__MODULE__, :index}, index)
        index

      index ->
        index
    end
  end

  defp load do
    path = Path.join(:code.priv_dir(:bezgelor_data), "data/" <> @file_name)

    with {:ok, body} <- File.read(path),
         {:ok, %{"holdouts" => records}} <- Jason.decode(body) do
      records |> Enum.map(&holdout/1) |> Enum.reject(&is_nil/1) |> Enum.sort_by(& &1.objective_id)
    else
      _ -> []
    end
  end

  # nil when the client's tables lack the step, its event or its marker.
  defp holdout(%{"objective_id" => objective_id} = r) do
    with {:ok, objective} <- Store.get(:quest_objectives, objective_id),
         {:ok, event} <- Store.get(:path_soldier_events, objective.data),
         {:ok, marker} <- Store.get_world_location(objective.worldLocationsIdIndicator00) do
      [x, y, z] = r["place"] || [marker.position0, marker.position1, marker.position2]

      %{
        objective_id: objective_id,
        quest_id: r["quest_id"],
        name: r["name"],
        event: objective.data,
        type: event.pathSoldierEventType,
        initial_spawn_time: event.initialSpawnTime,
        max_time_between_waves: event.maxTimeBetweenWaves,
        max_event_time: event.maxEventTime,
        world: marker.worldId,
        position: {x / 1, y / 1, z / 1},
        at_marker?: r["place"] == nil,
        start: start(r["start"]),
        ring: r["ring"],
        clear_pause_ms: r["clear_pause_ms"],
        waves: for({wave, i} <- Enum.with_index(r["waves"]), do: wave(wave, i, r["points"])),
        defend: [],
        lines: Enum.map(r["lines"] || [], &line/1),
        poses: Enum.map(r["poses"] || [], &pose/1),
        walks: Enum.map(r["walks"] || [], &walk/1),
        leavers: Enum.map(r["leavers"] || [], &leaver/1),
        look: look(r["look"]),
        chatter: Enum.map(r["chatter"] || [], &chatter/1),
        provenance: r["provenance"],
        basis: r["basis"]
      }
    else
      _ -> nil
    end
  end

  defp wave(spawns, i, points) when is_list(spawns), do: wave(%{"spawns" => spawns}, i, points)

  defp wave(%{"spawns" => spawns} = wave, i, points) do
    %{
      wave: i,
      boss: false,
      spawns: for([creature, count | _] <- spawns, do: {creature, count}),
      from: for([_creature, count | point] <- spawns, _ <- 1..count//1, do: point(point, points)),
      delay_ms: wave["delay_ms"] || 0
    }
  end

  defp point([], _points), do: nil

  defp point([name], points) do
    case Map.fetch!(points, name) do
      [x, z] -> {x / 1, z / 1}
      [x, y, z] -> {x / 1, y / 1, z / 1}
    end
  end

  defp pose([creature, spell, rise_ms | at]),
    do: %{creature_id: creature, spell: spell, rise_ms: rise_ms, at_ms: List.first(at)}

  defp walk(w) do
    %{
      creature_id: w["creature_id"],
      at_ms: w["at_ms"],
      to: place(w["to"]),
      look: w["look"] && place(w["look"]),
      speed: w["speed"] / 1,
      back_ms: w["back_ms"]
    }
  end

  defp leaver(l) do
    %{
      creature_id: l["creature_id"],
      at: place(l["at"]),
      leave_ms: l["leave_ms"],
      path: Enum.map(l["path"], &place/1),
      speed: l["speed"] / 1,
      look: l["look"] && place(l["look"])
    }
  end

  defp place([x, y, z]), do: {x / 1, y / 1, z / 1}

  defp look([idle, running]), do: %{idle: idle, running: running}
  defp look(nil), do: nil

  defp chatter(%{"creature_id" => creature_id, "text_ids" => texts, "every_ms" => [least, most]}),
    do: %{creature_id: creature_id, text_ids: texts, every_ms: {least, most}}

  defp line(l) do
    %{
      on: on(l),
      creature_id: l["creature_id"],
      text_id: l["text_id"],
      at_ms: l["at_ms"],
      bubble: l["bubble"] == true
    }
  end

  defp on(%{"on" => "approach"}), do: :approach
  defp on(%{"on" => "won"}), do: :won
  defp on(%{"on" => "wave", "wave" => wave}), do: {:wave, wave - 1}
  defp on(%{"on" => "cleared", "wave" => wave}), do: {:cleared, wave - 1}
  defp on(l) when not is_map_key(l, "on"), do: :start

  defp start(%{"on" => "accept"}), do: :accept
  defp start(%{"on" => "use", "creature_id" => creature_id}), do: {:use, creature_id}
  defp start(%{"on" => "talk", "creature_id" => creature_id}), do: {:talk, creature_id}
end
