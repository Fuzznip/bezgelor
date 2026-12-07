defmodule BezgelorData.Instances do
  @moduledoc """
  The instance research data in one format, `bezgelor.instance.v2`
  (`priv/data/instances/*.json`, master plan F4b): dungeons, adventures,
  expeditions, raids and world bosses.

  A file holds one instance, or several under `instances` (the world bosses).
  Every instance has `slug`, `name`, `kind` (dungeon, adventure, expedition,
  raid, world_boss), `world_id`, `zone_ids`, `group_size`, `lockout`,
  `entrances` (`kind`: start, open_world_portal, exit_portal), `spawns` and
  `encounters`; every spawn, ability and location carries a `source` label
  (derived, reference or guess) and a `basis`. `script` blocks inside an
  encounter are the F3 encounter scripts (`BezgelorWorld.Script.EncounterSpec`).
  The format and its generators are described in docs/dungeons/README.md;
  `tools/research/instance_v2.py` converts the older shapes.

  Maps keep their JSON (string) keys. Loaded once into `:persistent_term` on
  first use; `reload/0` re-reads the files. Change files proposed with
  Holotable (`BezgelorData.Holotable`) are applied to what is read.
  """

  require Logger

  @key {__MODULE__, :data}
  @schema "bezgelor.instance.v2"
  @labels ~w(derived reference guess)

  @type instance :: %{String.t() => term()}

  # -- queries ----------------------------------------------------------------------

  @doc "Every instance (world bosses included)."
  @spec all() :: [instance()]
  def all, do: data().all

  @doc "An instance by slug, or nil."
  @spec get(String.t()) :: instance() | nil
  def get(slug), do: Map.get(data().by_slug, slug)

  @doc "The instance (not a world boss) on `world_id`, or nil."
  @spec for_world(non_neg_integer() | nil) :: instance() | nil
  def for_world(world_id), do: Map.get(data().by_world, world_id)

  @doc "World boss entries."
  @spec world_bosses() :: [instance()]
  def world_bosses, do: Enum.filter(all(), &(&1["kind"] == "world_boss"))

  @doc "The file each instance came from (diagnostics, script source names)."
  @spec source_file(String.t()) :: String.t() | nil
  def source_file(slug), do: Map.get(data().files, slug)

  @doc "The kind as an atom (`:dungeon`, `:adventure`, `:expedition`, `:raid`, `:world_boss`, `:micro`, `:tutorial`, `:pvp`)."
  @spec kind(instance() | nil) :: atom() | nil
  def kind(nil), do: nil
  def kind(%{"kind" => kind}) when kind in ~w(dungeon adventure expedition raid world_boss micro tutorial pvp),
    do: String.to_atom(kind)

  def kind(_), do: nil

  @doc "The lockout period: `:none`, `:daily` or `:weekly` (`:none` when not given)."
  @spec lockout_period(instance() | nil) :: :none | :daily | :weekly
  def lockout_period(instance) do
    case get_in(instance || %{}, ["lockout", "period"]) do
      "daily" -> :daily
      "weekly" -> :weekly
      _ -> :none
    end
  end

  @doc "Maximum players (`group_size.max`), or nil."
  @spec max_players(instance() | nil) :: pos_integer() | nil
  def max_players(instance) do
    case get_in(instance || %{}, ["group_size", "max"]) do
      n when is_integer(n) and n > 0 -> n
      _ -> nil
    end
  end

  @doc """
  Where players appear inside: the first `start` entrance as `%{position: {x,
  y, z}, yaw: radians, world_location_id, source}`, or nil.
  """
  @spec start(instance() | nil) :: map() | nil
  def start(instance), do: start(instance, nil)

  @doc """
  The start for players who came through the portal unit `portal_creature_id`:
  the `start` entrance whose `for_portal` names it (the Combat Training Room's
  Healing and Tanking teleporters lead to different rooms of one map), else the
  first `start`.
  """
  @spec start(instance() | nil, non_neg_integer() | nil) :: map() | nil
  def start(instance, portal_creature_id) do
    starts = entrances(instance, "start")

    entrance =
      Enum.find(starts, fn e -> portal_creature_id != nil and e["for_portal"] == portal_creature_id end) ||
        List.first(starts)

    location(entrance)
  end

  @doc """
  The start of one team of a PvP map (`team` 0 Red, 1 Blue: an entrance's
  `team`, as NexusForever's `map_entrance` rows); the first start when the
  instance has none for the team, or `team` is nil.
  """
  @spec team_start(instance() | nil, non_neg_integer() | nil) :: map() | nil
  def team_start(instance, nil), do: start(instance)

  def team_start(instance, team) do
    starts = entrances(instance, "start")
    (Enum.find(starts, &(&1["team"] == team)) || List.first(starts)) |> location()
  end

  @doc "The open-world portal leading in (its world and position), or nil."
  @spec open_world_entrance(instance() | nil) :: map() | nil
  def open_world_entrance(instance) do
    case instance |> entrances("open_world_portal") |> Enum.find(&is_list(&1["position"])) do
      nil -> nil
      e -> e |> location() |> Map.put(:world_id, e["world_id"])
    end
  end

  defp entrances(nil, _kind), do: []
  defp entrances(instance, kind), do: Enum.filter(instance["entrances"] || [], &(&1["kind"] == kind))

  defp location(nil), do: nil

  defp location(%{"position" => [x, y, z]} = e) do
    %{
      position: {x / 1, y / 1, z / 1},
      yaw: (e["yaw"] || 0) * :math.pi() / 180,
      world_location_id: e["world_location_id"],
      source: e["provenance"]
    }
  end

  defp location(_), do: nil

  @doc """
  Portal units named by the instance data, by Creature2 id:
  `%{slug, world_id, direction: :enter | :exit, instance_portal_id}`, and for a
  portal walked into, the optional `trigger_radius` (metres round the unit's
  centre) and `triggers` (`[%{position: {x, y, z}, radius}]`: further places
  that use the portal, where players stand to walk into it;
  `BezgelorWorld.Zone.PortalPads`).
  """
  @spec portals() :: %{non_neg_integer() => map()}
  def portals, do: data().portals

  @doc """
  Spawns of an instance at a difficulty (`:normal` or `:veteran`):
  `%{id, creature_id, position: {x, y, z}, yaw: radians, role, encounter}`.
  Veteran uses the veteran Creature2 row where the data has one.
  """
  @spec spawns(instance() | nil, :normal | :veteran) :: [map()]
  def spawns(nil, _difficulty), do: []

  def spawns(instance, difficulty) do
    for %{"position" => [x, y, z]} = s <- instance["spawns"] || [],
        creature_id = creature(s["creature_id"], difficulty),
        is_integer(creature_id) do
      %{
        id: s["id"],
        creature_id: creature_id,
        position: {x / 1, y / 1, z / 1},
        yaw: (s["yaw"] || 0) * :math.pi() / 180,
        role: s["role"],
        encounter: s["encounter"],
        phase: s["phase"] || 0,
        entity_type: s["entity_type"] || default_entity_type(creature_id),
        display_info: s["display_info"],
        outfit_info: s["outfit_info"],
        faction1: s["faction1"],
        faction2: s["faction2"],
        level: s["level"],
        # A unit drawn in place of a world prop of the map (ServerEntityCreate's ActivePropId),
        # and a door that stands open from the start.
        active_prop_id: s["active_prop_id"],
        open: s["open"] == true,
        # (the StandState the unit is created in: an animated prop's look, 3 State0, 4 State1, 5 State2)
        stand_state: s["stand_state"]
      }
    end
  end

  @doc """
  The spawns of one public event phase (expeditions: the rooms an event
  spawns as it goes; see `tools/research/expedition_phases.py`). Phase 0
  stands from the start and is part of `spawns/2` as well.
  """
  @spec phase_spawns(instance() | nil, :normal | :veteran, non_neg_integer()) :: [map()]
  def phase_spawns(instance, difficulty, phase),
    do: Enum.filter(spawns(instance, difficulty), &(&1.phase == phase))

  @doc "The phases an instance's spawns are in, ascending."
  @spec phases(instance() | nil) :: [non_neg_integer()]
  def phases(instance), do: instance |> spawns(:normal) |> Enum.map(& &1.phase) |> Enum.uniq() |> Enum.sort()

  @doc """
  Whether the instance's creatures come from the world's spawn capture
  (`creature_spawns.json`) rather than its `spawns` list.
  """
  @spec world_spawns?(instance() | nil) :: boolean()
  def world_spawns?(instance), do: (instance || %{})["spawn_source"] == "world_spawns"

  @doc """
  The encounters' boss Creature2 ids (both difficulties) to their encounter id:
  killing one defeats the encounter (lockouts, saved progress). An encounter of
  several units (a raid council, the Phagetech Prototypes) may name them in
  `defeated_by` (Creature2 ids; its script kills them together at the end).
  """
  @spec encounter_creatures(instance() | nil) :: %{non_neg_integer() => String.t()}
  def encounter_creatures(nil), do: %{}

  def encounter_creatures(instance) do
    for e <- instance["encounters"] || [],
        id = e["id"] || e["name"],
        creature_id <- creature_ids(e["creature_id"]) ++ Enum.filter(List.wrap(e["defeated_by"]), &is_integer/1),
        into: %{},
        do: {creature_id, id}
  end

  # A spawn that names no entity type of its own is a CollectableUnit (EntityType 8) when its
  # Creature2 is one (CreationTypeEnum 8), and otherwise left to the zone (NonPlayer). The
  # client gives such a creature the Collect activation (WildStar64.exe 0x140479560: Creature2
  # CreationTypeEnum 8 sets entry 26 "Collect" of the activation table at 0x140c48150), and that
  # activation's handler (0x14039d640 -> 0x14039d0f0) goes ahead only when 0x1403a6440 accepts the
  # unit: loot pending on it, or an entity type of 1 or 8. Sent as NonPlayer, the Cargo Crates of
  # They Came from Fragment Zero! (67965, objective 4431) offered the cursor and did nothing.
  # Only this kind: the other creation types (Simple objects, vehicles) work as the zone spawns them.
  @collectable_unit 8

  defp default_entity_type(creature_id) do
    case BezgelorData.Store.get(:creatures, creature_id) do
      {:ok, %{creation_type: @collectable_unit}} -> @collectable_unit
      _ -> nil
    end
  rescue
    # (the data store is not loaded: the instance documents read on their own)
    ArgumentError -> nil
  end

  defp creature(%{} = ids, :veteran), do: ids["veteran"] || ids["normal"]
  defp creature(%{} = ids, _), do: ids["normal"] || ids["veteran"]
  defp creature(id, _) when is_integer(id), do: id
  defp creature(_, _), do: nil

  defp creature_ids(%{} = ids), do: ids |> Map.take(["normal", "veteran"]) |> Map.values() |> Enum.filter(&is_integer/1)
  defp creature_ids(id) when is_integer(id), do: [id]
  defp creature_ids(_), do: []

  # -- validation -------------------------------------------------------------------

  @doc """
  Problems with an instance's data: missing required keys, and spawns,
  abilities, entrances or encounters without a derived/reference/guess label.
  `[]` when it is valid.
  """
  @spec validate(instance()) :: [String.t()]
  def validate(instance) do
    slug = instance["slug"] || "?"

    required =
      for key <- ~w(schema slug name kind world_id entrances spawns encounters),
          not Map.has_key?(instance, key),
          do: "#{slug}: missing #{key}"

    schema = if instance["schema"] == @schema, do: [], else: ["#{slug}: schema is not #{@schema}"]

    labels =
      Enum.flat_map(instance["spawns"] || [], &label_error(slug, "spawn #{&1["id"]}", &1)) ++
        Enum.flat_map(instance["entrances"] || [], &label_error(slug, "entrance #{&1["label"]}", &1)) ++
        Enum.flat_map(instance["encounters"] || [], fn e ->
          Enum.flat_map(e["abilities"] || [], &label_error(slug, "#{e["id"]} ability #{&1["name"]}", &1))
        end)

    required ++ schema ++ labels
  end

  defp label_error(_slug, _what, %{"provenance" => source}) when source in @labels, do: []
  defp label_error(slug, what, _), do: ["#{slug}: #{what} has no derived/reference/guess source"]

  # -- loading ----------------------------------------------------------------------

  @doc "Re-read the files."
  @spec reload() :: :ok
  def reload do
    :persistent_term.put(@key, load())
    :ok
  end

  @doc """
  An instance as its file has it, without the Holotable change files applied
  (what those files are checked against), or nil.
  """
  @spec source(String.t()) :: instance() | nil
  def source(slug) do
    Path.wildcard(Path.join(dir(), "*.json"))
    |> Enum.flat_map(&read/1)
    |> Enum.find(&(&1["slug"] == slug))
  end

  defp data do
    case :persistent_term.get(@key, nil) do
      nil ->
        data = load()
        :persistent_term.put(@key, data)
        data

      data ->
        data
    end
  end

  defp dir, do: Application.app_dir(:bezgelor_data, "priv/data/instances")

  defp load do
    entries =
      for path <- Path.wildcard(Path.join(dir(), "*.json")) |> Enum.sort(),
          instance <- read(path),
          do: {Path.basename(path), instance}

    # Merged Holotable change files (priv/data/instances/holotable) apply on top.
    entries = Enum.map(entries, fn {file, i} -> {file, BezgelorData.Holotable.apply_files(i)} end)
    all = Enum.map(entries, &elem(&1, 1))

    %{
      all: all,
      by_slug: Map.new(all, &{&1["slug"], &1}),
      by_world:
        all
        |> Enum.reject(&(&1["kind"] == "world_boss"))
        |> Enum.reverse()
        |> Map.new(&{&1["world_id"], &1}),
      files: Map.new(entries, fn {file, i} -> {i["slug"], file} end),
      portals: portal_index(all)
    }
  end

  defp read(path) do
    with {:ok, body} <- File.read(path),
         {:ok, %{} = doc} <- Jason.decode(body) do
      case doc do
        %{"instances" => list} when is_list(list) -> list
        %{"schema" => @schema} -> [doc]
        _ -> warn(path, "not #{@schema}")
      end
    else
      error -> warn(path, inspect(error))
    end
  end

  defp warn(path, why) do
    Logger.warning("[Instances] #{Path.basename(path)} not loaded: #{why}")
    []
  end

  defp portal_index(all) do
    for i <- all,
        e <- i["entrances"] || [],
        is_integer(e["creature_id"]),
        e["kind"] in ["open_world_portal", "exit_portal"],
        into: %{} do
      {e["creature_id"],
       %{
         slug: i["slug"],
         world_id: i["world_id"],
         direction: if(e["kind"] == "exit_portal", do: :exit, else: :enter),
         instance_portal_id: e["instance_portal_id"],
         # `"dialog": false`: the portal takes the player in without the game
         # mode dialog (the Combat Training Room has no difficulties).
         dialog: e["dialog"] != false
       }
       |> with_trigger_radius(e["trigger_radius"])
       |> with_triggers(e["triggers"])}
    end
  end

  defp with_trigger_radius(portal, r) when is_number(r) and r > 0,
    do: Map.put(portal, :trigger_radius, r / 1)

  defp with_trigger_radius(portal, _), do: portal

  defp with_triggers(portal, list) when is_list(list) do
    triggers =
      for %{"position" => [x, y, z], "radius" => r} <- list,
          is_number(r) and r > 0,
          do: %{position: {x / 1, y / 1, z / 1}, radius: r / 1}

    if triggers == [], do: portal, else: Map.put(portal, :triggers, triggers)
  end

  defp with_triggers(portal, _), do: portal
end
