defmodule BezgelorWorld.TransportShips do
  @moduledoc """
  Transport ships: InstancePortal units that carry the player to a place in the open world
  (`apps/bezgelor_data/priv/data/transport_ships.json`).

  The capitals' "Ship to ..." terminals (Illium's Ship to Whitevale, Creature2 67494) are
  InstancePortal objects whose InstancePortal row is of type 1, so the client offers the click,
  but the row names no map and the unit's activate spells have an Activate effect only: nothing
  in the client data says where the ship goes. Without an entry here the click is refused with
  GenericError InstanceNotFound ("Unable to transfer character to instance").

  An entry gives the unit's Creature2 (`creature`) and its destination (`to`): a WorldLocation2
  (`world_location`) or an explicit world, zone, position and yaw. `BezgelorWorld.Instances.portal/1`
  reads it; the player is moved by `BezgelorProtocol.Teleport`.

  Designed (docs/design/designed-values.md, "Transport ships"); every entry says how its
  destination was found. Missing file: no entries.
  """

  require Logger

  alias BezgelorProtocol.Teleport

  @file_name "transport_ships.json"

  @type entry :: %{creature: non_neg_integer(), to: map(), label: String.t() | nil}

  @doc "The destination entry of the ship of Creature2 `creature_id`, or nil."
  @spec get(non_neg_integer(), map()) :: entry() | nil
  def get(creature_id, table \\ all()), do: Map.get(table, creature_id)

  @doc "The table: `%{creature_id => entry}`."
  @spec all() :: %{non_neg_integer() => entry()}
  def all do
    case :persistent_term.get({__MODULE__, :all}, nil) do
      nil ->
        table = load()
        :persistent_term.put({__MODULE__, :all}, table)
        table

      table ->
        table
    end
  end

  @doc false
  def parse(%{"ships" => list}) when is_list(list) do
    for %{"creature" => creature} = e <- list,
        is_integer(creature),
        to = destination(e["to"]),
        to != nil,
        into: %{},
        do: {creature, %{creature: creature, to: to, label: e["label"]}}
  end

  def parse(_), do: %{}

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
      parse(json)
    else
      error ->
        Logger.warning("[Portal] No transport ships (#{path}): #{inspect(error)}")
        parse(nil)
    end
  end
end
