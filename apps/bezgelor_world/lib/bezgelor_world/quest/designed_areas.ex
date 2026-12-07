defmodule BezgelorWorld.Quest.DesignedAreas do
  @moduledoc """
  Designed places for EnterArea (22) objectives (and ActivateEntity ones that name nothing to use) the client
  data cannot place (#400): no map marker
  (`worldLocationsIdIndicator`) and no QuestDirection location. Retail completed them inside a
  TriggerVolume2, a server table the client does not have; `apps/bezgelor_data/priv/data/designed_quest_areas.json`
  stands in for it, one record per objective, with the evidence in `basis`:

    * `world_locations` - WorldLocation2 ids; `Quest.Info` gives them to the objective as its map markers,
      so being inside one completes it like any marker (`ObjectiveRules.at_location?/3`);
    * `zones` - WorldZone ids; entering one of them (or a sub-zone, `PlayerQuests.zone_entered/4`)
      completes the objective, for places the data names only as a zone;
    * `columns` - the ground under a marker in the air: being within `radius` of WorldLocation2
      `world_location` sideways, no higher than it and at most `depth` below, completes the objective
      (`ObjectiveRules.at_location?/3`). The client's map shows the marker, so this is where it sends.

  A record with `"also": true` adds its places to an objective that has markers of its own (the
  objective completes at either): for a marker the player cannot reach, such as Spatial Anomaly's
  (5684) 75 m above the ground.

  A record with `"replace": true` takes the place of the markers the objective has: The Final Showdown's
  (3930) chamber and lair steps carry only the quest's marker in the mine, and completed there.

  The set is a designed value (docs/design/designed-values.md, "Quests"). A missing file means no designed areas.
  """

  require Logger

  @file_name "designed_quest_areas.json"

  @doc "The designed area of an objective: `%{world_locations: [id], zones: [id], provenance: String.t()}` or nil."
  @spec get(non_neg_integer()) :: map() | nil
  def get(objective_id), do: Map.get(all(), objective_id)

  @doc "Every designed area by objective id."
  @spec all() :: %{non_neg_integer() => map()}
  def all do
    case :persistent_term.get({__MODULE__, :all}, nil) do
      nil ->
        loaded = load()
        :persistent_term.put({__MODULE__, :all}, loaded)
        loaded

      loaded ->
        loaded
    end
  end

  @doc false
  def parse(%{"areas" => areas}) do
    Map.new(areas, fn a ->
      {a["objective_id"],
       %{
         quest_id: a["quest_id"],
         world_locations: a["world_locations"] || [],
         zones: a["zones"] || [],
         columns:
           for c <- a["columns"] || [] do
             %{world_location: c["world_location"], radius: c["radius"], depth: c["depth"]}
           end,
         also: a["also"] == true,
         replace: a["replace"] == true,
         provenance: a["provenance"],
         basis: a["basis"]
       }}
    end)
  end

  def parse(_), do: %{}

  defp load do
    path = Path.join(:code.priv_dir(:bezgelor_data), "data/" <> @file_name)

    with {:ok, body} <- File.read(path),
         {:ok, json} <- Jason.decode(body) do
      areas = parse(json)
      Logger.info("[Quest] #{map_size(areas)} designed area objectives")
      areas
    else
      error ->
        Logger.warning("[Quest] No designed quest areas (#{path}): #{inspect(error)}")
        %{}
    end
  end
end
