defmodule BezgelorCore.Arena do
  @moduledoc """
  The floor of a room seen from above, for units a script moves about inside it: a random spot in it, and the
  straight runs of a unit that bounces off its walls.

  A room is a circle, `%{center: {x, z}, radius: r}`, or a polygon of its walls' corners in order,
  `%{points: [{x, z}, ...]}` (at least three; it need not be convex). Points are `{x, z}` on the ground; the
  height is the caller's.

  A bouncing unit runs straight until it meets a wall `edge` metres short of it (its body), then leaves the wall
  as a ball would: its direction mirrored in the wall (the angle out is the angle in).
  """

  @type point :: {float(), float()}
  @type room :: %{center: point(), radius: number()} | %{points: [point()]}

  # (tries at a random spot before the best one tried is taken)
  @tries 200
  # (a run shorter than this is no run: a unit at the wall heading into it turns first)
  @min_run 0.05
  # (a unit a run left at the wall stands `edge` from it give or take rounding: it is inside, not out. Without this the
  # next run from there went to the middle of the room, every other run: Super-Invulnotron's Botherbots went back and
  # forth through the middle, a tester on the client, 2026-12-10)
  @slack 1.0e-6

  @doc "Whether `point` lies in the room at least `edge` metres from every wall."
  @spec inside?(room(), point(), number()) :: boolean()
  def inside?(room, point, edge \\ 0.0)

  def inside?(%{center: c, radius: r}, p, edge), do: dist(p, c) <= r - edge

  def inside?(%{points: points}, p, edge),
    do:
      in_polygon?(points, p) and
        Enum.all?(walls(points), fn {a, b} -> segment_distance(p, a, b) >= edge end)

  @doc "Whether `point` lies in the room or no more than `slack` metres outside its walls."
  @spec within?(room(), point(), number()) :: boolean()
  def within?(%{center: c, radius: r}, p, slack), do: dist(p, c) <= r + slack

  def within?(%{points: points}, p, slack),
    do: in_polygon?(points, p) or Enum.any?(walls(points), fn {a, b} -> segment_distance(p, a, b) <= slack end)

  @doc """
  A random spot in the room at least `edge` metres from every wall and at least `min` metres from each of `away`
  (`[{point, min}]`). When no spot is found in #{@tries} tries, the one tried that is furthest from what it must
  keep away from (a room too small for the distances asked); the room's centre when none of #{@tries * 10} random points
  of its bounds lies `edge` inside its walls (an edge as wide as the room, or a room of no area).
  """
  @spec random_point(room(), number(), [{point(), number()}]) :: point()
  def random_point(room, edge \\ 0.0, away \\ []) do
    {minx, minz, maxx, maxz} = bounds(room)

    candidates =
      Stream.repeatedly(fn ->
        {minx + :rand.uniform() * (maxx - minx), minz + :rand.uniform() * (maxz - minz)}
      end)
      |> Stream.take(@tries * 10)
      |> Stream.filter(&inside?(room, &1, edge))
      |> Enum.take(@tries)

    case Enum.find(candidates, fn p -> Enum.all?(away, fn {q, min} -> dist(p, q) >= min end) end) do
      nil when candidates == [] ->
        center(room)

      nil ->
        Enum.max_by(candidates, fn p ->
          Enum.min(Enum.map(away, fn {q, min} -> dist(p, q) - min end), fn -> 0.0 end)
        end)

      p ->
        p
    end
  end

  @doc "A random point at the walls, `edge` metres in from them: where a run from the middle in a random direction ends."
  @spec wall_point(room(), number()) :: point()
  def wall_point(room, edge \\ 0.0) do
    {to, _length, _next} = leg(room, center(room), random_direction(), edge)
    to
  end

  @doc "A random direction on the ground: a unit vector `{dx, dz}`."
  @spec random_direction() :: point()
  def random_direction do
    a = :rand.uniform() * 2 * :math.pi()
    {:math.cos(a), :math.sin(a)}
  end

  @doc """
  The next straight run of a unit at `from` heading `dir` (a vector on the ground) that keeps `edge` metres from
  the walls: `{to, length, next_dir}`, where it meets the wall, how far that is and the direction it leaves the
  wall in. A unit outside the room (or closer to a wall than `edge`) heads for the middle of the room.
  """
  @spec leg(room(), point(), point(), number()) :: {point(), float(), point()}
  def leg(room, from, dir, edge \\ 0.0) do
    dir = normalize(dir)

    if inside?(room, from, edge - @slack) do
      case hit(room, from, dir, edge) do
        {t, normal} when t > @min_run -> {along(from, dir, t), t, reflect(dir, normal)}
        # (at the wall already, heading into it: it turns, and runs from where it stands)
        {_t, normal} -> second_leg(room, from, reflect(dir, normal), edge)
        nil -> {from, 0.0, neg(dir)}
      end
    else
      to_middle(room, from, edge)
    end
  end

  defp second_leg(room, from, dir, edge) do
    case hit(room, from, dir, edge) do
      {t, normal} when t > @min_run -> {along(from, dir, t), t, reflect(dir, normal)}
      _ -> to_middle(room, from, edge)
    end
  end

  # Outside the room or at its wall: a run toward the middle, as far as the middle.
  defp to_middle(room, from, _edge) do
    c = center(room)
    d = dist(from, c)
    if d < 1.0e-6, do: {from, 0.0, random_direction()}, else: {c, d, normalize(sub(c, from))}
  end

  # How far the unit runs before it is `edge` short of a wall, and that wall's normal (pointing into the room).
  defp hit(%{center: c, radius: r}, p, d, edge) do
    rr = max(r - edge, 0.0)
    f = sub(p, c)
    b = dot(f, d)
    disc = b * b - (dot(f, f) - rr * rr)

    if disc < 0 do
      nil
    else
      t = -b + :math.sqrt(disc)
      h = along(p, d, t)
      {max(t, 0.0), normalize(sub(c, h))}
    end
  end

  # A polygon's: each wall the unit runs toward, moved `edge` into the room and made `edge` longer at both ends, so a run
  # into a corner stops short of both walls.
  defp hit(%{points: points}, p, d, edge) do
    sign = if signed_area(points) > 0, do: 1.0, else: -1.0

    for {a, b} <- walls(points),
        u = normalize(sub(b, a)),
        # (into the room: left of a wall of an anticlockwise polygon)
        n = scale({-elem(u, 1), elem(u, 0)}, sign),
        dot(d, n) < 0,
        a2 = sub(along(a, n, edge), scale(u, edge)),
        b2 = along(along(b, n, edge), u, edge),
        t = ray_segment(p, d, a2, b2),
        t != nil do
      {t, n}
    end
    |> Enum.min_by(&elem(&1, 0), fn -> nil end)
  end

  defp signed_area(points),
    do:
      Enum.reduce(walls(points), 0.0, fn {{ax, az}, {bx, bz}}, acc ->
        acc + (ax * bz - bx * az)
      end)

  # The distance along the ray p + t d to the segment a-b, or nil.
  defp ray_segment(p, d, a, b) do
    e = sub(b, a)
    denom = cross(d, e)

    if abs(denom) < 1.0e-9 do
      nil
    else
      ap = sub(a, p)
      t = cross(ap, e) / denom
      u = cross(ap, d) / denom
      if t > 1.0e-9 and u >= 0.0 and u <= 1.0, do: t, else: nil
    end
  end

  defp reflect(d, n), do: normalize(sub(d, scale(n, 2 * dot(d, n))))

  defp walls(points), do: Enum.zip(points, tl(points) ++ [hd(points)])

  defp in_polygon?(points, {px, pz}) do
    Enum.reduce(walls(points), false, fn {{ax, az}, {bx, bz}}, inside ->
      if az > pz != bz > pz and px < (bx - ax) * (pz - az) / (bz - az) + ax,
        do: not inside,
        else: inside
    end)
  end

  defp segment_distance(p, a, b) do
    ab = sub(b, a)
    len2 = dot(ab, ab)
    t = if len2 == 0, do: 0.0, else: min(max(dot(sub(p, a), ab) / len2, 0.0), 1.0)
    dist(p, along(a, ab, t))
  end

  defp bounds(%{center: {x, z}, radius: r}), do: {x - r, z - r, x + r, z + r}

  defp bounds(%{points: points}) do
    {xs, zs} = Enum.unzip(points)
    {Enum.min(xs), Enum.min(zs), Enum.max(xs), Enum.max(zs)}
  end

  @doc "The middle of the room (a polygon's: the mean of its corners)."
  @spec center(room()) :: point()
  def center(%{center: c}), do: c

  def center(%{points: points}) do
    {xs, zs} = Enum.unzip(points)
    {Enum.sum(xs) / length(xs), Enum.sum(zs) / length(zs)}
  end

  @doc "The distance between two points on the ground."
  @spec dist(point(), point()) :: float()
  def dist({ax, az}, {bx, bz}), do: :math.sqrt((ax - bx) * (ax - bx) + (az - bz) * (az - bz))

  defp along({x, z}, {dx, dz}, t), do: {x + dx * t, z + dz * t}
  defp sub({ax, az}, {bx, bz}), do: {ax - bx, az - bz}
  defp dot({ax, az}, {bx, bz}), do: ax * bx + az * bz
  defp cross({ax, az}, {bx, bz}), do: ax * bz - az * bx
  defp scale({x, z}, k), do: {x * k, z * k}
  defp neg({x, z}), do: {-x, -z}

  defp normalize({x, z}) do
    l = :math.sqrt(x * x + z * z)
    if l < 1.0e-12, do: {1.0, 0.0}, else: {x / l, z / l}
  end
end
