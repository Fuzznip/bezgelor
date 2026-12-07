defmodule BezgelorWorld.Escorts do
  @moduledoc """
  The escort and tour objectives of the 1-15 quests (bez-yvb): "Escort Calidor as he explores the
  excavation site" (6878), "Escort the Exile Tank to its post" (5101), "Wait for a Crimson Siege Tank
  to detonate antitank mines" (4762), "Take the first tour of Thayd" (9898). No client table says how
  they are done; `tools/escort_routes/generate.py` finds them and their routes
  (`priv/data/escort_routes.json`, docs/research/2026-10-22-escort-routes.md):

    * a **ride** is done when the ride on its quest vehicle ends (`rides/1`, credited by the zone when
      `BezgelorWorld.VehicleRoutes`' flight sets its rider down);
    * an **escort** or a **watch** has a unit that walks a route, a client Spline2 (derived) or a designed
      line (a guess), and is done when the unit arrives (`BezgelorWorld.Scripts.Escorts` walks it).

  Nothing else credits them (`on_arrival?/1`, `BezgelorWorld.Quest.ObjectiveRules`): talking to
  Calidor, killing the siege tank or using one of a tour's sights no longer counts.

  The designed choices are in docs/design/designed-values.md ("Escorts and tours"): when an escort starts
  (`start_range/0`), how far behind the player may fall before it waits (`wait_range/0`) and before it
  fails (`fail_range/0`), how long the unit stays at the end (`park_ms/0`), one unit per player.
  """

  alias BezgelorData.Store
  alias BezgelorWorld.Quest.{Info, QuestLog}
  alias BezgelorWorld.Zone.VisibilityGates

  @type route :: %{
          quest_id: non_neg_integer(),
          objective_id: non_neg_integer(),
          index: non_neg_integer(),
          kind: :escort | :watch,
          world_id: non_neg_integer(),
          creature_id: non_neg_integer(),
          copies: [non_neg_integer()],
          points: [{float(), float(), float()}],
          destination_yaw: float(),
          speed: float(),
          events: %{non_neg_integer() => map()},
          jumps: %{nodes: [non_neg_integer()], spells: [non_neg_integer()]} | nil,
          provenance: String.t()
        }

  # Designed (docs/design/designed-values.md, "Escorts and tours").
  @start_range 40.0
  @wait_range 25.0
  @fail_range 100.0
  @watch_range 250.0
  @event_range 10.0
  @park_ms 3_000
  @jump_range 15.0
  @jump_again_ms 5_000

  @doc "An escort starts when its player is this close to the route's start (sideways)."
  def start_range, do: Application.get_env(:bezgelor_world, :escort_start_range, @start_range)

  @doc "An escort's unit waits at its next point while its player is farther than this from it."
  def wait_range, do: Application.get_env(:bezgelor_world, :escort_wait_range, @wait_range)

  @doc "An escort fails when its player is farther than this from its unit."
  def fail_range, do: Application.get_env(:bezgelor_world, :escort_fail_range, @fail_range)

  @doc "A watch starts when its player is this close to the route's end, and fails beyond it."
  def watch_range, do: Application.get_env(:bezgelor_world, :escort_watch_range, @watch_range)

  @doc "A node event uses the nearest unit of its creature this close to where the data saw it."
  def event_range, do: @event_range

  @doc "How long the unit stays where it arrived before it goes."
  def park_ms, do: Application.get_env(:bezgelor_world, :escort_park_ms, @park_ms)

  @doc "A follower this close (sideways) to the foot of a rise (`route.jumps`) is given its jump spells."
  def jump_range, do: @jump_range

  @doc "...and given them again this long after, while still there (the buffs last 10 s)."
  def jump_again_ms, do: @jump_again_ms

  @doc """
  How fast a route's unit walks, units/s: the route's `speed` (its model's walkLand times its
  MoveSpeedMultiplier). `config :bezgelor_world, escort_speed: n` overrides it (tests).
  """
  def speed(route), do: Application.get_env(:bezgelor_world, :escort_speed, route.speed) / 1

  @doc "Is QuestObjective `objective_id` an escort or a watch (done only when its unit arrives)?"
  @spec escort?(non_neg_integer()) :: boolean()
  def escort?(objective_id) when is_integer(objective_id) do
    case Store.get_escort_route(objective_id) do
      {:ok, %{kind: kind}} -> kind in ["escort", "watch"]
      _ -> false
    end
  end

  def escort?(_objective_id), do: false

  @doc """
  Is QuestObjective `objective_id` done only by an arrival: an escort's or a watch's unit arriving, or
  the end of a ride (`rides/1`)? Nothing else counts it (`BezgelorWorld.Quest.ObjectiveRules`).
  """
  @spec on_arrival?(non_neg_integer()) :: boolean()
  def on_arrival?(objective_id) when is_integer(objective_id),
    do:
      match?(
        {:ok, %{kind: kind}} when kind in ["escort", "watch", "ride"],
        Store.get_escort_route(objective_id)
      )

  def on_arrival?(_objective_id), do: false

  @doc "The quest vehicle (Creature2 id) whose ride ends ride objective `objective_id`, or nil."
  @spec ride_vehicle(non_neg_integer()) :: non_neg_integer() | nil
  def ride_vehicle(objective_id) do
    case Store.get_escort_route(objective_id) do
      {:ok, %{kind: "ride", vehicle_creature_id: vehicle}} -> vehicle
      _ -> nil
    end
  end

  @doc "The ride objectives `{quest_id, objective_id}` done when a ride on Creature2 `creature_id` ends."
  @spec rides(non_neg_integer()) :: [{non_neg_integer(), non_neg_integer()}]
  def rides(creature_id) do
    for %{kind: "ride", vehicle_creature_id: ^creature_id, quest_id: q, objective_id: o} <-
          Store.escort_routes(),
        do: {q, o}
  end

  @doc "The worlds that have an escort or a watch (`BezgelorWorld.Script.Registry` binds the script there)."
  @spec worlds() :: [non_neg_integer()]
  def worlds do
    for(
      %{kind: kind, world_id: w} <- Store.escort_routes(),
      kind in ["escort", "watch"],
      is_integer(w),
      do: w
    )
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc "The escorts and watches of world `world_id` that have a route (`route/1`)."
  @spec for_world(non_neg_integer()) :: [route()]
  def for_world(world_id) do
    for %{kind: kind, world_id: ^world_id, objective_id: id} <- Store.escort_routes(),
        kind in ["escort", "watch"],
        {:ok, route} <- [route(id)],
        do: route
  end

  @doc """
  The route of escort or watch objective `objective_id`: its unit, the points it walks (the travelled
  nodes of its Spline2, or its designed points), its speed and its node events by point index; `:error`
  for a ride, an objective with no route, or one whose spline is missing.
  """
  @spec route(non_neg_integer()) :: {:ok, route()} | :error
  def route(objective_id) do
    with {:ok, %{kind: kind} = record} when kind in ["escort", "watch"] <-
           Store.get_escort_route(objective_id),
         {:ok, points} when length(points) >= 2 <- points(record),
         {:ok, info} <- Info.get(record.quest_id),
         index when is_integer(index) <-
           Enum.find_index(info.objectives, &(&1.id == objective_id)) do
      {:ok,
       %{
         quest_id: record.quest_id,
         objective_id: objective_id,
         index: index,
         kind: if(kind == "watch", do: :watch, else: :escort),
         world_id: record.world_id,
         creature_id: record.creature_id,
         copies: record[:copies] || [],
         points: points,
         destination_yaw: (record[:destination_yaw] || 0.0) / 1,
         speed: (record[:speed] || 3.0) / 1,
         events: Map.new(record[:events] || [], &{&1.node, &1}),
         jumps: record[:jumps],
         provenance: record[:provenance]
       }}
    else
      _ -> :error
    end
  end

  # A spline route: the travelled nodes (all but the first and the last, the client's control points).
  defp points(%{spline_ids: [_ | _] = ids}) do
    Enum.reduce_while(ids, {:ok, []}, fn id, {:ok, acc} ->
      case Store.get_spline(id) do
        {:ok, %{nodes: [_, _, _, _ | _] = nodes}} ->
          travelled =
            nodes
            |> Enum.sort_by(& &1.ordinal)
            |> Enum.slice(1..-2//1)
            |> Enum.map(&{&1.position0 / 1, &1.position1 / 1, &1.position2 / 1})

          {:cont, {:ok, acc ++ travelled}}

        _ ->
          {:halt, :error}
      end
    end)
  end

  defp points(%{points: [_, _ | _] = points}),
    do: {:ok, Enum.map(points, fn [x, y, z] -> {x / 1, y / 1, z / 1} end)}

  defp points(_record), do: :error

  @doc """
  The creature the player's unit is made of: the route's, else the first of its `copies` (the NPC's
  other copies for the steps of its story) whose visibility prerequisite (Creature2
  `prerequisiteIdVisibility`, as `BezgelorWorld.Zone.VisibilityGates` applies it) shows it to the player
  with quest log `log` now. Rogum's escort copy 53295 for "Touring Woodhaven" (9087), while the
  giver's Rogum 53147 is hidden from a player on the tour.
  """
  @spec walker(route(), QuestLog.t() | nil) :: non_neg_integer()
  def walker(%{creature_id: creature_id, copies: copies}, log) do
    Enum.find([creature_id | copies], creature_id, fn id ->
      case VisibilityGates.gate(id) do
        nil -> true
        gate -> log != nil and VisibilityGates.shown?(gate, log)
      end
    end)
  end

  @doc "The creatures a route's unit can be (`walker/2`): its own and its copies."
  @spec creatures(route()) :: [non_neg_integer()]
  def creatures(route), do: [route.creature_id | route.copies]

  @doc """
  Can the player with quest log `log` start `route` now? Its quest is accepted and the objective open
  and not waiting on a sequential step (`QuestLog.objective_active?/3`); a required (not optional)
  escort also waits for the required objectives before it ("Clear the Sticky Honey" before "Escort the
  Exile Tank", 5101, whose escort row is not marked sequential: designed).
  """
  @spec ready?(QuestLog.t() | nil, route()) :: boolean()
  def ready?(nil, _route), do: false

  def ready?(log, %{quest_id: quest_id, index: index}) do
    with true <- QuestLog.objective_active?(log, quest_id, index),
         {:ok, info} <- Info.get(quest_id) do
      objective = Enum.at(info.objectives, index)

      Info.optional?(objective) or
        info.objectives
        |> Enum.take(index)
        |> Enum.with_index()
        |> Enum.all?(fn {o, i} ->
          Info.optional?(o) or Info.hidden?(o) or QuestLog.objective_complete?(log, quest_id, i)
        end)
    else
      _ -> false
    end
  end
end
