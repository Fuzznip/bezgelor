defmodule BezgelorData.FloorsTest do
  @moduledoc """
  The surfaces of buildings and props (`BezgelorData.Floors`) from a `.bzf` file: the layout
  `tools/terrain/extract_floors.py` writes, which surface is at or under a point, and nothing where there is no
  usable file.
  """
  use ExUnit.Case, async: false

  @moduletag :no_client_data

  alias BezgelorData.Floors

  @tmp Path.join(System.tmp_dir!(), "bezgelor_floors_test_#{System.unique_integer([:positive])}")

  setup do
    previous = Application.get_env(:bezgelor_data, :terrain_dir)
    Application.put_env(:bezgelor_data, :terrain_dir, @tmp)
    File.mkdir_p!(@tmp)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:bezgelor_data, :terrain_dir, previous),
        else: Application.delete_env(:bezgelor_data, :terrain_dir)

      File.rm_rf!(@tmp)
    end)

    :ok
  end

  # A map with one cell, {cx, cz} of area {gx, gz}: `squares` is %{{x, z} in the cell => raw heights, upwards}.
  defp write_map(map, squares, {gx, gz} \\ {64, 64}, {cx, cz} \\ {0, 0}) do
    raw = for z <- 0..31, x <- 0..31, do: Map.get(squares, {x, z}, [])
    all = List.flatten(raw)

    cell =
      [
        for(heights <- raw, do: length(heights)),
        for(h <- all, do: rem(h, 256)),
        for(h <- all, do: div(h, 256))
      ]
      |> :erlang.iolist_to_binary()
      |> :zlib.compress()

    write_file(map, <<byte_size(cell)::little-32, cell::binary>>, gz * 128 + gx, cz * 16 + cx)
  end

  defp write_file(map, cell, area, index, version \\ 1) do
    grid_at = 8 + 128 * 128 * 4

    File.write!(Path.join(@tmp, map <> ".bzf"), [
      "BZFL",
      <<version::little-32>>,
      :binary.copy(<<0::32>>, area),
      <<grid_at::little-32>>,
      :binary.copy(<<0::32>>, 128 * 128 - area - 1),
      :binary.copy(<<0::32>>, index),
      <<grid_at + 256 * 4::little-32>>,
      :binary.copy(<<0::32>>, 255 - index),
      cell
    ])
  end

  defp raw(y), do: round((y + 2048) * 8)
  defp raw_terrain(y), do: raw(y) + 0x8000

  test "the highest floor at or under a point, of floors above one another" do
    write_map("House", %{{5, 7} => [raw(-20.0), raw(-10.5), raw(300.25)], {6, 7} => [raw(-15.0)]})

    assert Floors.levels("House", 5.2, 7.9) == [
             {-20.0, :floor},
             {-10.5, :floor},
             {300.25, :floor}
           ]

    assert Floors.map_below("House", {5.2, 0.0, 7.9}) == %{floor: -10.5, terrain: nil}
    # On the floor is at it; just under it is on the one below.
    assert Floors.map_below("House", {5.2, -10.5, 7.9}).floor == -10.5
    assert Floors.map_below("House", {5.2, -10.6, 7.9}).floor == -20.0
    assert Floors.map_below("House", {5.2, 400.0, 7.9}).floor == 300.25
    assert Floors.map_below("House", {5.2, -30.0, 7.9}).floor == nil
    # The next square has its own, the one after none.
    assert Floors.map_below("House", {6.0, 0.0, 7.0}).floor == -15.0
    assert Floors.map_below("House", {7.0, 0.0, 7.0}) == %{floor: nil, terrain: nil}
  end

  test "the terrain a file holds is told from the floors" do
    write_map("Cave", %{{0, 0} => [raw(-60.0), raw_terrain(-20.0), raw(-5.0)]})

    assert Floors.map_below("Cave", {0.5, -10.0, 0.5}) == %{floor: -60.0, terrain: -20.0}
    assert Floors.map_below("Cave", {0.5, 0.0, 0.5}) == %{floor: -5.0, terrain: -20.0}
    assert Floors.map_below("Cave", {0.5, -30.0, 0.5}) == %{floor: -60.0, terrain: nil}
  end

  # Area {61, 47}, cell {10, 3}: x -1536 + 320 .. + 32, z -8704 + 96 .. + 32.
  test "the squares of an area west and north of the origin" do
    write_map("Far", %{{31, 0} => [raw(-952.5)]}, {61, 47}, {10, 3})

    assert Floors.map_below("Far", {-1184.5, -950.0, -8607.5}).floor == -952.5
    assert Floors.map_below("Far", {-1185.5, -950.0, -8607.5}).floor == nil
    assert Floors.map_below("Far", {-1184.5, -950.0, -8606.5}).floor == nil
    assert Floors.map_below("Far", {-1183.5, -950.0, -8607.5}).floor == nil
  end

  test "nothing without a file, outside its areas or the map, and for a file that cannot be used" do
    none = %{floor: nil, terrain: nil}
    write_map("House", %{{5, 7} => [raw(-20.0)]})

    assert Floors.map_below("Nowhere", {5.0, 0.0, 7.0}) == none
    assert Floors.map_below("House", {5.0, 0.0, 700.0}) == none
    assert Floors.map_below("House", {40.0, 0.0, 7.0}) == none
    assert Floors.map_below("House", {1.0e9, 0.0, 7.0}) == none
    # The cell beside it was read and has no surface.
    path = Path.join(@tmp, "House.bzf")
    <<head::binary-size(8 + 128 * 128 * 4 + 4), _::32, rest::binary>> = File.read!(path)
    File.write!(path, [head, <<1::little-32>>, rest])
    assert Floors.map_below("House", {40.0, 0.0, 7.0}) == none
    assert Floors.below(nil, {5.0, 0.0, 7.0}) == none

    whole = File.read!(path)
    File.write!(path, binary_part(whole, 0, byte_size(whole) - 4))
    assert Floors.map_below("House", {5.0, 0.0, 7.0}) == none

    area = 64 * 128 + 64
    write_file("Old", "", area, 0, 2)
    assert Floors.map_below("Old", {5.0, 0.0, 7.0}) == none

    write_file("Garbled", <<4::little-32, "nope">>, area, 0)
    assert Floors.map_below("Garbled", {5.0, 0.0, 7.0}) == none

    short = :zlib.compress(:binary.copy(<<1>>, 1024) <> <<0, 0>>)
    write_file("Short", <<byte_size(short)::little-32, short::binary>>, area, 0)
    assert Floors.map_below("Short", {5.0, 0.0, 7.0}) == none
  end
end
