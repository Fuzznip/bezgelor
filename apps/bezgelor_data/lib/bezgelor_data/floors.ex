defmodule BezgelorData.Floors do
  @moduledoc """
  The surfaces of buildings, platforms, bridges and props at a point of a world, from the client's own collision
  meshes: what `BezgelorData.Terrain`, the ground alone, does not have.

  `tools/terrain/extract_floors.py` writes them as one `<Map>.bzf` per map into the terrain directory
  (`BezgelorData.Terrain.dir/0`). It holds, for the 32 m cells within 64 m of a unit or of a flyer's patrol, the heights
  of all surfaces at the middle of each 1 m square, floors above one another included. A height is within 1 m of the mesh at about nine
  points of ten; at an edge or on a steep rock it can be the neighbour's.

  The files are generated from a client installation and are not part of the repository. Where a map has no file, or
  the point lies outside its cells, `below/2` gives nothing and callers keep what they did without.

  A lookup opens the file and reads three small blocks (area, cell, the cell's packed heights): no process, no memory
  held. It is made once per death of a flyer (`BezgelorWorld.Zone.CorpseFall`).
  """

  require Logger

  alias BezgelorData.Terrain

  @magic "BZFL"
  @version 1
  @grids 128
  @origin 64
  @grid_size 512
  @cell_size 32
  @squares @cell_size * @cell_size
  # The top bit of a height: the terrain, in the files of maps `extract_terrain.py` does not write by itself.
  @terrain 0x8000
  # The offset of a cell that was read and has no surface.
  @nothing 1

  @typedoc "The highest surface of a building or prop, and the highest terrain, at or under a point (nil: none known)."
  @type below :: %{floor: float() | nil, terrain: float() | nil}

  @none %{floor: nil, terrain: nil}

  @doc "The surfaces at or under `{x, y, z}` in world `world_id`."
  @spec below(non_neg_integer() | nil, {number(), number(), number()}) :: below()
  def below(world_id, {_x, _y, _z} = position) when is_integer(world_id) do
    case Terrain.map_name(world_id) do
      nil -> @none
      map -> map_below(map, position)
    end
  end

  def below(_world_id, _position), do: @none

  @doc "As `below/2`, on map `map` (`\"NewCentral\"`)."
  @spec map_below(String.t(), {number(), number(), number()}) :: below()
  def map_below(map, {x, y, z}) do
    for {height, kind} <- levels(map, x, z), height <= y, reduce: @none do
      # (upwards: the last one is the highest)
      found -> Map.put(found, kind, height)
    end
  end

  @doc "All surfaces over and under `{x, z}` on map `map`, upwards: `[{height, :floor | :terrain}]`."
  @spec levels(String.t(), number(), number()) :: [{float(), :floor | :terrain}]
  def levels(map, x, z) when is_binary(map) and is_number(x) and is_number(z) do
    tx = floor(x) + @origin * @grid_size
    tz = floor(z) + @origin * @grid_size

    if tx in 0..(@grids * @grid_size - 1) and tz in 0..(@grids * @grid_size - 1) do
      path = Path.join(Terrain.dir(), map <> ".bzf")

      case read_cell(path, tx, tz) do
        {:ok, cell} ->
          square(cell, rem(tz, @cell_size) * @cell_size + rem(tx, @cell_size))

        :none ->
          []

        {:error, reason} ->
          unusable(map, path, reason)
          []
      end
    else
      []
    end
  end

  defp read_cell(path, tx, tz) do
    case :file.open(String.to_charlist(path), [:read, :raw, :binary]) do
      {:ok, fd} ->
        try do
          read_cell_at(fd, tx, tz)
        after
          :file.close(fd)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp read_cell_at(fd, tx, tz) do
    grid = div(tz, @grid_size) * @grids + div(tx, @grid_size)
    cell = div(rem(tz, @grid_size), @cell_size) * 16 + div(rem(tx, @grid_size), @cell_size)

    with {:ok, <<@magic, @version::little-32>>} <- :file.pread(fd, 0, 8),
         {:ok, grid_at} when grid_at > 0 <- read_u32(fd, 8 + grid * 4),
         {:ok, cell_at} when cell_at > @nothing <- read_u32(fd, grid_at + cell * 4),
         {:ok, size} <- read_u32(fd, cell_at),
         {:ok, <<packed::binary-size(^size)>>} <- :file.pread(fd, cell_at + 4, size) do
      unpack(packed)
    else
      {:ok, offset} when offset in [0, @nothing] -> :none
      {:ok, <<_::binary-size(8)>>} -> {:error, :bad_version}
      {:error, reason} -> {:error, reason}
      _ -> {:error, :cut_short}
    end
  end

  defp read_u32(fd, offset) do
    case :file.pread(fd, offset, 4) do
      {:ok, <<value::little-32>>} -> {:ok, value}
      _ -> {:error, :cut_short}
    end
  end

  # The number of heights of each square, all low bytes, all high bytes.
  defp unpack(packed) do
    <<counts::binary-size(@squares), heights::binary>> = :zlib.uncompress(packed)
    number = for <<n <- counts>>, reduce: 0, do: (sum -> sum + n)
    <<low::binary-size(^number), high::binary-size(^number)>> = heights
    {:ok, {counts, low, high}}
  rescue
    _ in [ErlangError, MatchError] -> {:error, :bad_cell}
  end

  defp square({counts, low, high}, number) do
    before = for <<n <- binary_part(counts, 0, number)>>, reduce: 0, do: (sum -> sum + n)

    case :binary.at(counts, number) do
      0 ->
        []

      n ->
        for i <- before..(before + n - 1),
            do: level(:binary.at(low, i) + 256 * :binary.at(high, i))
    end
  end

  defp level(raw) when raw >= @terrain, do: {(raw - @terrain) / 8 - 2048, :terrain}
  defp level(raw), do: {raw / 8 - 2048, :floor}

  # Logged once per map and reason, as `BezgelorData.Terrain` does.
  defp unusable(map, path, reason) do
    key = {__MODULE__, :unusable, map}

    if :persistent_term.get(key, nil) != reason do
      :persistent_term.put(key, reason)

      Logger.info(
        "[Floors] no floors of buildings for map #{map} (#{path}: #{inspect(reason)}): a dead flyer falls to the " <>
          "terrain; generate them with tools/terrain/extract_floors.py"
      )
    end
  end
end
