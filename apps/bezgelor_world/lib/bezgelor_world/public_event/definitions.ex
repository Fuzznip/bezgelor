defmodule BezgelorWorld.PublicEvent.Definitions do
  @moduledoc """
  How each open-world public event runs on this server: what starts it, where
  its area is, which creatures are its units, which objectives follow which,
  and the extra credit rules. The client tables say what an event's
  objectives are but not how it is driven (the retail server knew; NexusForever
  drives only instanced events, from scripts), so these are **designed** and
  labelled in `priv/data/public_event_definitions.json` (bezgelor_data), one
  entry per event with its basis.

  Fields (all optional except `id`):

    * `start` - `%{kind: :proximity | :timer | :zone | :script, ...}`:
      * `:proximity` - starts when a player comes within `radius` of the anchor
        and the event's static units are alive (a boss standing in its camp);
      * `:timer` - starts every `interval_ms` (+ up to `jitter_ms`), first after
        `initial_delay_ms`, while players are in the world;
      * `:zone` - starts when a player enters `zone_id` (or a sub-zone);
      * `:script` (default) - only scripts, GM commands and the portal start it.
    * `anchor` - `{x, y, z}`; default the event's WorldLocation2, else its
      first objective's.
    * `radius` - the event area: players inside are members (default the
      location's radius x 2, at least #{100}).
    * `units` - `[%{objective: id | nil, creature_ids: [...]}]`: static spawns
      near the anchor that are the event's (objective) units.
    * `spawns`, `objective_spawns` (`%{objective_id => [spec]}`),
      `phase_spawns` - creatures the event spawns when it starts, when an
      objective activates, or on a phase: `%{creature_id, count, radius,
      offset, aggro, if_missing}` (offset from the anchor; `if_missing`: only when no unit of the objective stands, so
      an objective spawn is the replacement of a static unit that was killed early).
    * `sequence` - `[[objective ids], ...]`: each step activates when the
      previous one has succeeded (the first with the initial objectives).
    * `script_activates` - objectives of the sequence that do not activate by themselves when the step before
      them is done: a script activates them (`{:public_event, :activate, ...}`) when their moment comes (a
      gather objective that waits for the group to be carried to its room). The sequence goes on from them.
    * `credit` - `%{objective_id => %{kill: [ids], activate: [ids],
      interact: [ids], collect: [item ids]}}`: what else counts.
    * `may_fail` - Main objectives whose failure doesn't fail the event.
    * `not_required` - Main objectives that do not hold up an event with no completes-flag objective (the engine ends
      it when every Main objective without the table's NotRequired flag succeeded): a countdown that runs beside the
      steps, the failure branch of a scripted chain.
    * `scope` - `"instance"`: every player in the zone instance is a member
      (an expedition's event), not only those near the anchor; `"zone"`: every
      player in the WorldZone `start.zone_id` (or a sub-zone of it) is a member
      wherever they stand (a cave or a lab the event is named after, started by
      entering it);
    * `no_complete` - objectives with the completes-the-event flag (0x10) whose success does not end the event (a map or event
      script plays the event as a chain of steps and ends it itself: the Crimelords of Whitevale sub-events);
    * `bonus` - objectives active from the start whatever the sequence (medal
      objectives: the timer, the crew logs);
    * `medal` - `"bonus"`: the medal is earned from the bonus objectives;
      `"points"`: from the medal points of every objective the group passed,
      against `thresholds` (a dungeon; see `PublicEvent.medal_tier/2`);
      `hold_unless_failed` - optional
      objectives that succeed at the end unless a script failed them;
    * `counts` - `%{objective_id => n}`: how many a count-less objective needs
      (its dynamic maximum: "kill the marauders" with the number we spawn);
    * `enter` - script objectives completed by a member being in their
      WorldLocation2 area (\"Enter the Crew Quarters\");
    * `phase_on` - `[%{"phase" => n, "on" => "start" | "active:<objective>" |
      "succeeded:<objective>"}]`: phases that begin at those moments (the
      script of the event spawns that phase's creatures);
    * `thresholds` - bronze, silver, gold contribution (default 25, 50, 100).
    * `points` - `%{objective_id => medal points}`: the points of objectives whose client row has none
      (Ultimate Protogames scores every objective itself; designed, see `public_event_dungeons.json`).
    * `locations` - `%{objective_id => WorldLocation2 id}`: the area of an objective the client table leaves
      without one (a gather objective: the Hycrest Insurrection's "Go into the Basement");
    * `radii` - `%{objective_id => metres}`: the radius of a gather or `enter` objective's area where it is not its
      WorldLocation2's (the area is marked on the ground by a ring that is smaller than the location's radius);
    * `faction_teams` - `%{faction id => public event team}`: which team a
      member joins by its faction (a battleground's temporary team factions,
      391 Red -> team 6 and 392 Blue -> team 7);
    * `no_reward` - the event pays no public event reward (a battleground's
      reward comes from the group finder, `Pvp.Rewards`).
    * `cooldown_ms` - before a proximity or zone event can start again
      (default #{60_000}).
    * `idle_reset_ms` - an event nobody is in ends quietly after this
      (default #{180_000}).
  """

  require Logger

  @file_name "public_event_definitions.json"
  # The open-world events generated from the client tables (tools/research/open_world_events.py).
  @open_world_file "public_event_open_world.json"
  # The expeditions' events (instanced, group finder): written by tools/research/expedition_definitions.py.
  @expeditions_file "public_event_expeditions.json"
  # The battlegrounds' events (matching, instanced, two teams by faction).
  @pvp_file "public_event_pvp.json"
  # The dungeons' events (instanced, one per run; medals by the group's medal points).
  @dungeons_file "public_event_dungeons.json"
  @default_radius 100.0

  @doc "Every definition, by event id."
  @spec all() :: %{non_neg_integer() => map()}
  def all do
    case :persistent_term.get({__MODULE__, :all}, nil) do
      nil ->
        defs = load()
        :persistent_term.put({__MODULE__, :all}, defs)
        defs

      defs ->
        defs
    end
  end

  @doc "The definition of an event (an empty one when none is written)."
  @spec get(non_neg_integer()) :: map()
  def get(id), do: Map.get(all(), id, %{id: id})

  @doc "Definitions of a world's events (by the client table's worldId)."
  @spec for_world(non_neg_integer()) :: [map()]
  def for_world(world_id) do
    all()
    |> Map.values()
    |> Enum.filter(fn d ->
      case BezgelorData.PublicEvents.template(d.id) do
        %{world_id: ^world_id} -> true
        _ -> false
      end
    end)
  end

  @doc "Read the file again (the portal's reload, tests)."
  def reload do
    :persistent_term.erase({__MODULE__, :all})
    all()
  end

  @doc "The default area radius."
  def default_radius, do: @default_radius

  @doc "Parse definitions from decoded JSON (string keys), for tests."
  def parse(%{"events" => events}), do: Map.new(events, &{&1["id"], parse_event(&1)})

  defp load do
    Enum.reduce([@file_name, @open_world_file, @expeditions_file, @pvp_file, @dungeons_file], %{}, fn file, acc ->
      path = Path.join(:code.priv_dir(:bezgelor_data), "data/" <> file)

      with {:ok, body} <- File.read(path),
           {:ok, json} <- Jason.decode(body) do
        Map.merge(acc, parse(json))
      else
        error ->
          Logger.warning("[PublicEvent] No event definitions (#{path}): #{inspect(error)}")
          acc
      end
    end)
  end

  defp parse_event(e) do
    %{
      id: e["id"],
      name: e["name"],
      label: e["basis"],
      start: parse_start(e["start"] || %{"kind" => "script"}),
      anchor: vec(e["anchor"]),
      radius: num(e["radius"]),
      units: Enum.map(e["units"] || [], &%{objective: &1["objective"], creature_ids: &1["creature_ids"] || []}),
      spawns: Enum.map(e["spawns"] || [], &spec/1),
      objective_spawns: int_map(e["objective_spawns"], fn specs -> Enum.map(specs, &spec/1) end),
      phase_spawns: int_map(e["phase_spawns"], fn specs -> Enum.map(specs, &spec/1) end),
      sequence: e["sequence"] || [],
      credit:
        int_map(e["credit"], fn c ->
          %{
            kill: c["kill"] || [],
            activate: c["activate"] || [],
            interact: c["interact"] || [],
            collect: c["collect"] || [],
            amount: c["amount"] || 1
          }
        end),
      may_fail: e["may_fail"] || [],
      not_required: e["not_required"] || [],
      no_complete: e["no_complete"] || [],
      script_activates: e["script_activates"] || [],
      scope: Map.get(%{"instance" => :instance, "zone" => :zone}, e["scope"], :area),
      medal: Map.get(%{"bonus" => :bonus, "points" => :points}, e["medal"], :contribution),
      bonus: e["bonus"] || [],
      hold_unless_failed: e["hold_unless_failed"] || [],
      enter: e["enter"] || [],
      counts: int_map(e["counts"], & &1),
      phase_on: Enum.map(e["phase_on"] || [], &phase_on/1),
      thresholds: e["thresholds"] || [25, 50, 100],
      points: int_map(e["points"], & &1),
      radii: int_map(e["radii"], &num/1),
      locations: int_map(e["locations"], & &1),
      faction_teams: int_map(e["faction_teams"], & &1),
      no_reward: e["no_reward"] == true,
      cooldown_ms: e["cooldown_ms"] || 60_000,
      idle_reset_ms: e["idle_reset_ms"] || 180_000
    }
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end

  # %{"phase" => 2, "on" => "start" | "active:4908" | "succeeded:4908"}
  defp phase_on(%{"phase" => phase, "on" => on}) do
    trigger =
      case String.split(to_string(on), ":") do
        ["start"] -> :start
        ["active", id] -> {:active, String.to_integer(id)}
        ["succeeded", id] -> {:succeeded, String.to_integer(id)}
      end

    %{phase: phase, on: trigger}
  end

  defp parse_start(s) do
    %{
      kind: Map.get(%{"proximity" => :proximity, "timer" => :timer, "zone" => :zone}, s["kind"], :script),
      interval_ms: s["interval_ms"] || 1_800_000,
      jitter_ms: s["jitter_ms"] || 0,
      initial_delay_ms: s["initial_delay_ms"] || 300_000,
      zone_id: s["zone_id"]
    }
  end

  defp spec(s) do
    %{
      creature_id: s["creature_id"],
      count: s["count"] || 1,
      radius: num(s["radius"]) || 10.0,
      offset: vec(s["offset"]) || {0.0, 0.0, 0.0},
      aggro: s["aggro"] || false,
      if_missing: s["if_missing"] || false
    }
  end

  defp int_map(nil, _fun), do: %{}
  defp int_map(map, fun), do: Map.new(map, fn {k, v} -> {String.to_integer(k), fun.(v)} end)

  defp vec([x, y, z]), do: {x / 1, y / 1, z / 1}
  defp vec(_), do: nil

  defp num(nil), do: nil
  defp num(n), do: n / 1
end
