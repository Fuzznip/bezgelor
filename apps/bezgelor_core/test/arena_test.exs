defmodule BezgelorCore.ArenaTest do
  use ExUnit.Case, async: true

  alias BezgelorCore.Arena

  @circle %{center: {10.0, 20.0}, radius: 30.0}
  @square %{points: [{0.0, 0.0}, {40.0, 0.0}, {40.0, 40.0}, {0.0, 40.0}]}

  defp close?({ax, az}, {bx, bz}, eps \\ 1.0e-6), do: abs(ax - bx) < eps and abs(az - bz) < eps

  test "a run in a circle stops edge metres short of the wall and leaves it mirrored" do
    {to, len, next} = Arena.leg(@circle, {10.0, 20.0}, {1.0, 0.0}, 2.0)
    assert close?(to, {38.0, 20.0})
    assert_in_delta len, 28.0, 1.0e-6
    assert close?(next, {-1.0, 0.0})

    # at 45 degrees into a wall square to x: out at 45 degrees the other way
    {to, _len, {dx, dz}} = Arena.leg(@circle, {10.0, 20.0}, {1.0, 1.0}, 0.0)
    assert_in_delta Arena.dist(to, {10.0, 20.0}), 30.0, 1.0e-6
    # (from the middle every run meets the wall square on: straight back)
    assert_in_delta dx, -:math.sqrt(0.5), 1.0e-6
    assert_in_delta dz, -:math.sqrt(0.5), 1.0e-6
  end

  test "a unit that bounces about a room never leaves it" do
    for room <- [@circle, @square] do
      Enum.reduce(1..200, {Arena.center(room), Arena.random_direction()}, fn _, {at, dir} ->
        {to, len, next} = Arena.leg(room, at, dir, 1.5)
        assert len >= 0.0
        assert Arena.inside?(room, to, 1.5 - 1.0e-6), "#{inspect(to)} outside #{inspect(room)}"
        {to, next}
      end)
    end
  end

  test "a polygon's wall mirrors the run: in at an angle, out at the same angle" do
    {to, _len, next} = Arena.leg(@square, {10.0, 20.0}, {1.0, 0.5}, 0.0)
    assert close?(to, {40.0, 35.0})
    assert close?(next, {-2.0 / :math.sqrt(5.0), 1.0 / :math.sqrt(5.0)})

    # edge metres short of the wall, measured square to it
    {to, _len, _} = Arena.leg(@square, {10.0, 20.0}, {1.0, 0.5}, 2.0)
    assert close?(to, {38.0, 34.0})
  end

  # A tester on the client, 2026-12-10: Super-Invulnotron's Botherbots in the Seminar's 48.7 m circle went back and forth
  # through the middle. In a circle every run passes the middle as close as the first did (a chord's distance from the
  # centre is kept by the mirror); in a polygon it changes from wall to wall, and the runs cross the room.
  test "in a circle every run passes the middle as close as the first; in a polygon the runs spread" do
    closest = fn {px, pz}, {tx, tz}, {cx, cz} ->
      {dx, dz} = {tx - px, tz - pz}
      len = :math.sqrt(dx * dx + dz * dz)
      abs((cx - px) * dz - (cz - pz) * dx) / len
    end

    runs = fn room, from, dir ->
      Enum.map_reduce(1..12, {from, dir}, fn _, {at, dir} ->
        {to, _len, next} = Arena.leg(room, at, dir, 1.5)
        {closest.(at, to, Arena.center(room)), {to, next}}
      end)
      |> elem(0)
    end

    circle = runs.(@circle, {12.0, 21.0}, {1.0, 0.3})
    assert Enum.max(circle) - Enum.min(circle) < 1.0e-6

    square = runs.(@square, {21.0, 19.0}, {1.0, 0.3})

    assert Enum.max(square) - Enum.min(square) > 5.0,
           "the runs keep to the middle: #{inspect(square)}"
  end

  test "outside the room a unit heads for its middle" do
    {to, len, _} = Arena.leg(@circle, {100.0, 20.0}, {1.0, 0.0}, 1.0)
    assert close?(to, {10.0, 20.0})
    assert_in_delta len, 90.0, 1.0e-6
  end

  test "a random spot is inside, short of the walls, and away from what it must keep away from" do
    for room <- [@circle, @square], _ <- 1..100 do
      p = Arena.random_point(room, 4.0, [{{20.0, 20.0}, 12.0}])
      assert Arena.inside?(room, p, 4.0)
      assert Arena.dist(p, {20.0, 20.0}) >= 12.0
    end

    # (a room too small for the distance: the furthest spot it found)
    p = Arena.random_point(%{center: {0.0, 0.0}, radius: 5.0}, 0.0, [{{0.0, 0.0}, 50.0}])
    assert Arena.dist(p, {0.0, 0.0}) <= 5.0
  end

  test "a random spot in a room no point lies `edge` inside of is its centre, and the search ends" do
    task = Task.async(fn -> Arena.random_point(@square, 1_000.0) end)
    assert Task.yield(task, 2_000) == {:ok, Arena.center(@square)}
  end

  test "a random spot at the walls is inside, `edge` short of them, and not always the same" do
    for room <- [@circle, @square] do
      points = for _ <- 1..50, do: Arena.wall_point(room, 2.0)

      for p <- points do
        assert Arena.inside?(room, p, 2.0 - 1.0e-6)
        refute Arena.inside?(room, p, 2.0 + 0.01), "not at a wall: #{inspect(p)}"
      end

      assert length(Enum.uniq(points)) > 40
    end
  end
end
