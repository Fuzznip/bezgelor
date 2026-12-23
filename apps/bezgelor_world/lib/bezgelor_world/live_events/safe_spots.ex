defmodule BezgelorWorld.LiveEvents.SafeSpots do
  @moduledoc """
  Where a player goes who would stand inside a live event's decoration (docs/design/live-events.md, "The
  city plugs"). A plug (`BezgelorWorld.LiveEvents.Plugs`) puts solid things, snow beds above all, where the
  plain city has walkable floor, and with flag 1 other ground; and it walls in places that stay free
  themselves. Who logged out on such a place, or stands there when the event begins, would be shut in.

  `designed_live_event_safe_spots.json` lists those places per socket, with the nearest free place for each:

      "1968": {"flags": 62, "targets": [[x, y, z]], "places": [[iz, ix0, ix1, y_lo, y_hi, target]]}

  A place is a run of cells of `cell` metres along x (`ix0..ix1`, in the row `iz` of cells) between two
  heights; `target` is an index into `targets`. The list alone decides: whoever is on a listed place is
  moved, whatever is there, and a place that is not listed moves nobody. A list counts
  only while its socket's plug is there with the flags the list was worked out for.

  - A login, and a teleport or the way out of an instance into the city: `arrival/1`
    (`BezgelorWorld.Instances`). A GM's teleport goes where it says.
  - Standing there when the plugs come up: `find/2` (`BezgelorWorld.Zone.LiveEventPlugs`).

  The free places also serve the other way: who stands on a plug's own ground as it goes is taken to one, `down/3`.
  """

  require Logger

  alias BezgelorWorld.LiveEvents
  alias BezgelorWorld.LiveEvents.Plugs

  @type position :: {number(), number(), number()}
  @type spots :: %{
          cell: number(),
          sockets: %{
            pos_integer() => %{
              flags: 1..63,
              places: %{{integer(), integer()} => [{number(), number(), position()}]}
            }
          },
          free: %{pos_integer() => [position()]}
        }

  # A run of cells in the file is a stretch of one district; a longer one is a wrong number.
  @longest_run 1_000

  @doc """
  The decoded file, by socket and cell. What is wrong in it is left out, and the log says so, a line for each:
  a place, a socket, or the whole list where its cells have no size. The rest counts.
  """
  @spec parse(term()) :: spots()
  def parse(json) when json == %{}, do: %{cell: 2, sockets: %{}, free: %{}}

  def parse(%{"cell" => cell, "sockets" => %{} = sockets}) when is_number(cell) and cell > 0 do
    whole =
      for {id, entry} <- sockets, {socket, spots} <- List.wrap(socket(id, entry)), into: %{} do
        {socket, spots}
      end

    free =
      for {socket, %{places: places}} <- whole, into: %{} do
        {socket, Enum.uniq(for {_cell, bands} <- places, {_, _, spot} <- bands, do: spot)}
      end

    %{cell: cell, sockets: whole, free: free}
  end

  def parse(_json) do
    refuse("the list has no size of its cells, or no sockets: nobody is moved")
    %{cell: 2, sockets: %{}, free: %{}}
  end

  defp socket(id, %{"flags" => flags, "targets" => targets, "places" => places})
       when flags in 1..63 and is_list(targets) and is_list(places) do
    case Integer.parse(id) do
      {socket, ""} ->
        targets = List.to_tuple(targets)

        cells =
          for place <- places, cell <- cells(id, place, targets) do
            cell
          end

        {socket, %{flags: flags, places: Enum.group_by(cells, &elem(&1, 0), &elem(&1, 1))}}

      _ ->
        refuse("socket #{inspect(id)} is no number: left out")
    end
  end

  defp socket(id, _entry),
    do: refuse("socket #{id} needs flags from 1 to 63, targets and places: left out")

  defp cells(id, place, targets) do
    with [iz, ix0, ix1, low, high, target]
         when is_integer(iz) and is_integer(ix0) and is_integer(ix1) and
                (ix1 - ix0) in 0..@longest_run and
                is_number(low) and is_number(high) and low < high and
                is_integer(target) and target >= 0 and target < tuple_size(targets) <- place,
         [x, y, z] when is_number(x) and is_number(y) and is_number(z) <- elem(targets, target) do
      for ix <- ix0..ix1, do: {{ix, iz}, {low, high, {x, y, z}}}
    else
      _ ->
        refuse(
          "socket #{id}: the place #{inspect(place, limit: 10, width: :infinity)} is not [iz, ix0, ix1, low, high, target] " <>
            "with a whole target: left out"
        )

        []
    end
  end

  defp refuse(why) do
    Logger.error("[LiveEvent] safe spots: #{why}")
    nil
  end

  @doc "The free place for a player at `position` once the plugs `rows` are there; nil where it can stay."
  @spec find([Plugs.row()], position()) :: position() | nil
  def find([], _position), do: nil

  def find(rows, {x, y, z}) do
    %{cell: size, sockets: sockets} = LiveEvents.safe_spots()
    cell = {floor(x / size), floor(z / size)}

    Enum.find_value(rows, fn %{socket_id: socket, flags: flags} ->
      with %{flags: ^flags, places: %{^cell => places}} <- sockets[socket] do
        Enum.find_value(places, fn {low, high, spot} -> if y >= low and y <= high, do: spot end)
      else
        _ -> nil
      end
    end)
  end

  # Who is taken off a plug's ground at once is spread over this many places, none this much farther than the nearest.
  @spread 5
  @spread_m 10

  @doc """
  A free place for a player at `position` as the plug `row` goes, on the city's own floor: every free place of the list is
  one, with the plug and without it. One of the nearest few, by `guid`; nil without a list for the row.
  """
  @spec down(Plugs.row(), position(), non_neg_integer()) :: position() | nil
  def down(%{socket_id: socket, flags: flags}, position, guid) do
    with %{sockets: %{^socket => %{flags: ^flags}}, free: %{^socket => [_ | _] = free}} <-
           LiveEvents.safe_spots() do
      [{nearest, _} | _] =
        few = free |> Enum.map(&{distance(&1, position), &1}) |> Enum.sort() |> Enum.take(@spread)

      few = Enum.take_while(few, fn {metres, _} -> metres <= nearest + @spread_m end)
      few |> Enum.at(rem(guid, length(few))) |> elem(1)
    else
      _ -> nil
    end
  end

  defp distance({ax, ay, az}, {bx, by, bz}),
    do: :math.sqrt((ax - bx) ** 2 + (ay - by) ** 2 + (az - bz) ** 2)

  @doc "The `location` of somebody arriving in an open world, off a place its live events' plugs take up."
  @spec arrival(map()) :: map()
  def arrival(%{source: :gm} = location), do: location

  def arrival(%{world_id: world_id, position: {_, _, _} = position} = location) do
    if (Map.get(location, :instance_id) || 1) == 1 do
      case find(LiveEvents.plugs(world_id), position) do
        nil -> location
        spot -> %{location | position: spot}
      end
    else
      location
    end
  end

  def arrival(location), do: location
end
