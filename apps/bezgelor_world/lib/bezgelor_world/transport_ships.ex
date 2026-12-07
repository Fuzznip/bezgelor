defmodule BezgelorWorld.TransportShips do
  @moduledoc """
  Transport ships: InstancePortal units that carry the player to a place in the open world
  (`apps/bezgelor_data/priv/data/transport_ships.json`).

  The capitals' ship terminals (Creature2 67494 is one) are
  InstancePortal objects whose InstancePortal row is of type 1, so the client offers the click,
  but the row names no map and the unit's activate spells have an Activate effect only: nothing
  in the client data says where the ship goes. Without an entry here the click is refused with
  GenericError InstanceNotFound.

  An entry gives the unit's Creature2 (`creature`) and its destination (`to`): a WorldLocation2
  (`world_location`) or an explicit world, zone, position and yaw. `BezgelorWorld.Instances.portal/1`
  reads it; the player is moved by `BezgelorProtocol.Teleport`.

  The file's `portals` are InstancePortal units the client offers no click for, walked into
  (`BezgelorWorld.Zone.PortalPads`): Morek Throg's Lair In and Out, between the hidden chamber of
  First Strike Mine and the lair under it, both in the open world.

  An entry may carry `faction` (166 Dominion, 167 Exile): only that faction's players can use the unit
  (`allowed?/2`); the click of the other faction does nothing.

  An entry may carry `world_change: true`: the player is moved by the full world change even within the
  world it is in. Thayd's ship to Whitevale (67490) and its way back (46185), both in world 51, carry it
  (designed-values "Transport ships").

  Designed (docs/design/designed-values.md, "Transport ships"); every entry says how its
  destination was found. Missing file: no entries.
  """

  require Logger

  alias BezgelorProtocol.Teleport

  @file_name "transport_ships.json"

  @type entry :: %{creature: non_neg_integer(), to: map()}

  @doc "The destination entry of the ship or walk-in portal of Creature2 `creature_id`, or nil."
  @spec get(non_neg_integer()) :: entry() | nil
  def get(creature_id), do: Map.get(all(), creature_id) || walk_in(creature_id)

  @doc "The destination entry of the walk-in portal (`portals`) of Creature2 `creature_id`, or nil."
  @spec walk_in(non_neg_integer()) :: entry() | nil
  def walk_in(creature_id), do: Map.get(tables().portals, creature_id)

  @doc "The ships: `%{creature_id => entry}`."
  @spec all() :: %{non_neg_integer() => entry()}
  def all, do: tables().ships

  defp tables do
    case :persistent_term.get({__MODULE__, :all}, nil) do
      nil ->
        tables = load()
        :persistent_term.put({__MODULE__, :all}, tables)
        tables

      tables ->
        tables
    end
  end

  @doc false
  def parse(%{"ships" => list}) when is_list(list) do
    for %{"creature" => creature} = e <- list,
        is_integer(creature),
        to = destination(e["to"]),
        to != nil,
        into: %{},
        do:
          {creature,
           %{creature: creature, to: with_world_change(to, e["world_change"])}
           |> with_faction(e["faction"])
           |> with_trigger_radius(e["trigger_radius"])}
  end

  def parse(_), do: %{}

  # `world_change: true`: the move takes the full world change (ServerChangeWorld, world entry) even where the
  # landing is in the world the player is in, instead of the in-world relocate (`Teleport.in_world?/2`).
  defp with_world_change(to, true), do: Map.put(to, :world_change, true)
  defp with_world_change(to, _), do: to

  # An optional `faction` (166 Dominion, 167 Exile) limits the ship to that faction's players: the derived
  # returns of the one-way ships (tools/transport_returns/generate.py) carry the faction that made the trip.
  defp with_faction(entry, faction) when is_integer(faction),
    do: Map.put(entry, :faction, faction)

  defp with_faction(entry, _), do: entry

  # An optional `trigger_radius` (metres) on a walk-in portal: the size of the trigger round its centre, where the
  # portal drawn is wider than half its unit's hit radius (`BezgelorWorld.Zone.PortalPads.radius_of/1`).
  defp with_trigger_radius(entry, r) when is_number(r) and r > 0,
    do: Map.put(entry, :trigger_radius, r / 1)

  defp with_trigger_radius(entry, _), do: entry

  @doc "True when a player of `faction_id` may use `entry` (an entry without a faction is for everyone)."
  @spec allowed?(map(), term()) :: boolean()
  def allowed?(%{faction: faction}, faction_id), do: faction == faction_id
  def allowed?(_entry, _faction_id), do: true

  defp destination(%{"world_location" => id}) when is_integer(id) do
    case Teleport.world_location(id) do
      {:ok, location} -> location
      :error -> nil
    end
  end

  defp destination(%{"world_id" => world, "position" => [x, y, z]} = to) do
    %{
      world_id: world,
      zone_id: to["zone_id"] || 0,
      position: {x / 1, y / 1, z / 1},
      rotation: {(to["yaw"] || 0) * :math.pi() / 180, 0.0, 0.0}
    }
  end

  defp destination(_), do: nil

  defp load do
    path = Path.join(:code.priv_dir(:bezgelor_data), "data/" <> @file_name)

    with {:ok, body} <- File.read(path),
         {:ok, json} <- Jason.decode(body) do
      %{ships: parse(json), portals: parse(%{"ships" => json["portals"] || []})}
    else
      error ->
        Logger.warning("[Portal] No transport ships (#{path}): #{inspect(error)}")
        %{ships: %{}, portals: %{}}
    end
  end
end
