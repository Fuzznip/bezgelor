defmodule BezgelorWorld.Combat.PosePathTest do
  @moduledoc """
  A script's pose through several points (`CreatureCombat.script_pose/3`): on its way the unit is on
  its path (`CreatureCombat.current_position/2`), not on the straight line from its first point to
  its last; a Steamglider's lap round the Anti-Air Defense Tower ends where it began.
  """
  use ExUnit.Case, async: true
  @moduletag :no_client_data

  alias BezgelorWorld.Zone.CreatureCombat

  defp unit,
    do: %{
      entity: %{guid: 900_001, position: {0.0, 5.0, 0.0}, rotation: {0.0, 0.0, 0.0}},
      ai: nil,
      move: nil
    }

  defp close?({ax, ay, az}, {bx, by, bz}),
    do: abs(ax - bx) < 1.0e-6 and abs(ay - by) < 1.0e-6 and abs(az - bz) < 1.0e-6

  test "a motion through four points: the unit is where its path is, at each moment" do
    path = [{0.0, 5.0, 0.0}, {10.0, 5.0, 0.0}, {10.0, 5.0, 10.0}, {0.0, 5.0, 10.0}]
    samples = for {p, i} <- Enum.with_index(path), do: {i * 1_000, p, p}
    c = CreatureCombat.script_pose(unit(), samples, 0)

    assert close?(CreatureCombat.current_position(c, 0), {0.0, 5.0, 0.0})
    assert close?(CreatureCombat.current_position(c, 500), {5.0, 5.0, 0.0})
    assert close?(CreatureCombat.current_position(c, 1_500), {10.0, 5.0, 5.0})
    assert close?(CreatureCombat.current_position(c, 2_500), {5.0, 5.0, 10.0})
    assert close?(CreatureCombat.current_position(c, 3_000), {0.0, 5.0, 10.0})
    assert close?(CreatureCombat.current_position(c, 9_000), {0.0, 5.0, 10.0})
  end

  test "a lap that ends where it began is on its way round, not standing at its start" do
    path = [
      {0.0, 5.0, 0.0},
      {10.0, 5.0, 0.0},
      {10.0, 5.0, 10.0},
      {0.0, 5.0, 10.0},
      {0.0, 5.0, 0.0}
    ]

    samples = for {p, i} <- Enum.with_index(path), do: {i * 1_000, p, p}
    c = CreatureCombat.script_pose(unit(), samples, 0)

    assert close?(CreatureCombat.current_position(c, 2_000), {10.0, 5.0, 10.0})
    assert close?(CreatureCombat.current_position(c, 3_500), {0.0, 5.0, 5.0})
    assert close?(CreatureCombat.current_position(c, 4_000), {0.0, 5.0, 0.0})
  end

  test "a motion between two points is on the line between them" do
    samples = [{0, {0.0, 5.0, 0.0}, {0.0, 5.0, 0.0}}, {2_000, {8.0, 5.0, 0.0}, {8.0, 5.0, 0.0}}]
    c = CreatureCombat.script_pose(unit(), samples, 0)

    assert close?(CreatureCombat.current_position(c, 1_000), {4.0, 5.0, 0.0})
  end
end
