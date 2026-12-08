defmodule BezgelorWorld.Instances.BossStart do
  @moduledoc """
  A tester starts an instanced map at one of its bosses (`/c instance boss <n>`,
  `BezgelorWorld.Instances.Commands`): a testing aid, the same for every instance whose data
  (`BezgelorData.Instances`) lists `encounters`. Boss `n` is the `n`th of that list. Nothing here
  is how the game plays; it only saves the tester the way there.

  A start is four things, each from the instance's data:

    * **the bosses before it are left out.** The new instance is created with their encounters
      defeated, as a saved instance comes back (`Zone.InstanceHooks.load_spawns/1`);
    * **the instance's scripts hear that each of them fell** (`fallen/3`, in the zone): the map
      scripts' `on_unit_death`, once per boss and in order, with the boss as it would have stood
      (its creature at the instance's difficulty, where the data spawns it) and no killer. That is
      the hook a dungeon's script moves on by: its doors open, its objectives are counted, its
      next room is brought in;
    * **the event counts them** (`complete_before/3`, in the zone, after that). In every public event running
      in the instance, the steps of its `sequence` before the step of the boss's objective
      succeed, in order, and so do the objectives of the bosses before it. Each succeeds as if it
      had been done (`PublicEvent.succeed/3`), so the event's phases, the next steps and the
      scripts that listen to objectives go on as in a run. Where the boss has no objective in the
      sequence, the steps up to the last one of a boss before it succeed;
    * **the tester stands where the boss does** (`place/3`): on the point the data spawns it at,
      `@above_m` above it and facing as it faces; where the data has no spawn for it, at the
      encounter's `location`; with neither, at the entrance. The spawn point is the one place
      near a boss that the data says has a floor: a point in front of it, worked out from the
      way it faces, put testers through the floor where that facing is a guess (the two optional
      bosses of Stormtalon's Lair). A boss that stands there from the start fights at once.

  A map script that runs its instance as a sequence of its own (Protogames Academy: ready circles,
  bosses that appear one at a time) says where the tester stands and moves its run there itself:
  it exports `boss_start/1` (`{position, yaw}` for boss `n`, or nil) and answers the signal
  `"goto"` (`%{boss: n}`). For such a world the event is left to the script.
  """

  alias BezgelorData.Instances, as: Data
  alias BezgelorWorld.PublicEvent
  alias BezgelorWorld.Script.Registry
  alias BezgelorWorld.Zone.PublicEvents

  # How far above the boss's spawn point the tester is put, to come down on its floor (ours: a testing aid).
  @above_m 1.0

  @type place :: {{float(), float(), float()}, float()}

  @doc "The encounters of a world's instance data, in order."
  @spec encounters(non_neg_integer()) :: [map()]
  def encounters(world_id), do: (Data.for_world(world_id) || %{})["encounters"] || []

  @doc """
  The start at boss `n` of `world_id`: `%{n, encounter, name, defeated (the encounters before
  it), at ({position, yaw}, or nil for the entrance), script (the map script that moves its own
  run, or nil)}`, or `{:error, text}`.
  """
  @spec plan(non_neg_integer(), integer(), :normal | :veteran) :: {:ok, map()} | {:error, String.t()}
  def plan(world_id, n, difficulty \\ :normal) do
    list = encounters(world_id)

    cond do
      list == [] ->
        {:error, "World #{world_id} has no bosses in its instance data."}

      not is_integer(n) or n < 1 or n > length(list) ->
        {:error, "World #{world_id} has bosses 1 to #{length(list)}: #{names(list)}."}

      true ->
        encounter = Enum.at(list, n - 1)
        script = script(world_id)

        {:ok,
         %{
           n: n,
           encounter: id(encounter),
           name: encounter["name"] || id(encounter),
           defeated: list |> Enum.take(n - 1) |> Enum.map(&id/1),
           at: (script && script.boss_start(n)) || place(Data.for_world(world_id), encounter, difficulty),
           script: script
         }}
    end
  end

  defp names(list), do: list |> Enum.with_index(1) |> Enum.map_join(", ", fn {e, i} -> "#{i} #{e["name"] || id(e)}" end)
  defp id(encounter), do: encounter["id"] || encounter["name"]

  @doc "The map script of a world that moves its own run to a boss (it exports `boss_start/1`), or nil."
  @spec script(non_neg_integer()) :: module() | nil
  def script(world_id) do
    Enum.find_value(Registry.lookup(:map, world_id), fn {module, _args} ->
      if Code.ensure_loaded?(module) and function_exported?(module, :boss_start, 1), do: module
    end)
  end

  @doc """
  Where a tester stands for an encounter: its boss's spawn point, `@above_m` above it and facing
  as the boss does; the encounter's `location` where no spawn is the boss's; nil with neither.
  """
  @spec place(map() | nil, map(), :normal | :veteran) :: place() | nil
  def place(doc, encounter, difficulty \\ :normal) do
    spawns = Data.spawns(doc, difficulty)
    bosses = for {creature_id, e} <- Data.encounter_creatures(doc), e == id(encounter), do: creature_id
    named = Enum.filter(spawns, &(&1.encounter == id(encounter)))

    spawn =
      Enum.find(spawns, &(&1.creature_id in bosses)) || Enum.find(named, &(&1.role == "boss")) || List.first(named)

    case {spawn, encounter["location"]} do
      {%{position: {x, y, z}, yaw: yaw}, _} ->
        {{x, y + @above_m, z}, yaw}

      {nil, %{"position" => [x, y, z]}} ->
        {{x / 1, y / 1, z / 1}, 0.0}

      _ ->
        nil
    end
  end

  @doc """
  The bosses before boss `n` as the map scripts are told of their deaths (`Script.Context.creature_view/1`'s
  shape, dead): one per encounter, its creature at `difficulty`, where the data spawns it.
  """
  @spec fallen(non_neg_integer(), integer(), :normal | :veteran) :: [map()]
  def fallen(world_id, n, difficulty \\ :normal) do
    doc = Data.for_world(world_id)
    spawns = Data.spawns(doc, difficulty)

    for encounter <- Enum.take(encounters(world_id), n - 1),
        creature_id = boss_creature(encounter, difficulty),
        is_integer(creature_id) do
      spawn = Enum.find(spawns, &(&1.creature_id == creature_id))
      position = if spawn, do: spawn.position, else: {0.0, 0.0, 0.0}

      %{
        guid: 0,
        type: :creature,
        creature_id: creature_id,
        name: encounter["name"] || id(encounter),
        position: position,
        rotation: {if(spawn, do: spawn.yaw, else: 0.0), 0.0, 0.0},
        level: nil,
        faction: nil,
        health: 0,
        max_health: 0,
        health_pct: 0.0,
        alive?: false,
        in_combat?: false,
        ai_state: :dead,
        target: nil,
        spawn_position: position
      }
    end
  end

  defp boss_creature(%{"creature_id" => %{} = ids}, :veteran), do: ids["veteran"] || ids["normal"]
  defp boss_creature(%{"creature_id" => %{} = ids}, _), do: ids["normal"] || ids["veteran"]
  defp boss_creature(%{"creature_id" => id}, _) when is_integer(id), do: id
  defp boss_creature(_, _), do: nil

  @doc """
  The objectives of one event that a start at a boss completes, in order: the steps of
  `sequence` before the step that holds `target` (the boss's objective), or up to the last step
  that holds one of `earlier` (the objectives of the bosses before it) where `target` is in no
  step; then those of `earlier` that are in no such step. Only objectives the event has (`present`).
  """
  @spec skipped([[integer()]], [integer()], [integer()], integer() | nil) :: [integer()]
  def skipped(sequence, present, earlier, target) do
    cut =
      Enum.find_index(sequence, &(target in &1)) ||
        sequence
        |> Enum.with_index(1)
        |> Enum.reduce(0, fn {step, i}, last -> if Enum.any?(step, &(&1 in earlier)), do: i, else: last end)

    steps = sequence |> Enum.take(cut) |> List.flatten()
    Enum.uniq(steps ++ (earlier -- steps)) |> Enum.filter(&(&1 in present))
  end

  @doc """
  In the zone (`Zone.ScriptHooks.call/3`, `{:boss_start, n}`): every running public event counts
  the bosses before boss `n` and what comes before it (`skipped/4`). Returns `{how many
  objectives succeeded, state}`.
  """
  @spec complete_before(map(), integer(), (map(), term() -> map())) :: {non_neg_integer(), map()}
  def complete_before(state, n, effect) do
    list = encounters(state.zone_id)
    objective = fn encounter -> if is_integer(encounter["objective_id"]), do: [encounter["objective_id"]], else: [] end
    earlier = list |> Enum.take(n - 1) |> Enum.flat_map(objective)
    target = list |> Enum.at(n - 1, %{}) |> objective.() |> List.first()

    for id <- Map.keys(PublicEvents.get(state).events), reduce: {0, state} do
      {count, state} ->
        case PublicEvents.get(state).events[id] do
          %PublicEvent{status: :active} = event ->
            event.definition
            |> Map.get(:sequence, [])
            |> skipped(Map.keys(event.objectives), earlier, target)
            |> Enum.reduce({count, state}, fn objective_id, {count, state} ->
              before = PublicEvents.get(state).events[id]
              state = PublicEvents.script_op(state, :succeed, id, objective_id, effect)
              now = PublicEvents.get(state).events[id]
              done? = before != nil and now != nil and before.objectives[objective_id].status != :succeeded and now.objectives[objective_id].status == :succeeded
              {if(done?, do: count + 1, else: count), state}
            end)

          _ ->
            {count, state}
        end
    end
  end
end
