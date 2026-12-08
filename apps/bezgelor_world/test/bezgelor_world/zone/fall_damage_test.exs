defmodule BezgelorWorld.Zone.FallDamageTest do
  use ExUnit.Case, async: false
  @moduletag :no_client_data

  alias BezgelorCore.Entity
  alias BezgelorWorld.Zone.FallDamage

  @guid 7

  setup do
    previous = Application.get_env(:bezgelor_world, :fall_damage)
    Application.put_env(:bezgelor_world, :fall_damage, :on)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:bezgelor_world, :fall_damage, previous),
        else: Application.delete_env(:bezgelor_world, :fall_damage)
    end)
  end

  defp state(info \\ %{}) do
    %{
      zone_id: 51,
      entities: %{@guid => %Entity{guid: @guid, type: :player, health: 1000, max_health: 1000}},
      player_info: %{@guid => info}
    }
  end

  # A 40 m free fall onto flat ground, a position every 200 ms.
  defp fall(state, between \\ fn state, _i -> state end, t0 \\ 0) do
    [40.0, 39.6, 38.4, 36.4, 33.6, 30.0, 25.6, 20.4, 14.4, 7.6, 0.0]
    |> Enum.with_index()
    |> Enum.reduce(state, fn {y, i}, state ->
      state
      |> between.(i)
      |> FallDamage.moved(@guid, {0.0, y, 0.0}, t0 + i * 200, fn _, _ -> 0.0 end)
    end)
  end

  defp health(state), do: state.entities[@guid].health

  test "a fall takes health and leaves the player alive" do
    assert health(fall(state())) in 1..999
  end

  test "on is the default; log and off take nothing" do
    for mode <- [:log, :off] do
      Application.put_env(:bezgelor_world, :fall_damage, mode)
      assert health(fall(state())) == 1000
    end

    Application.delete_env(:bezgelor_world, :fall_damage)
    assert FallDamage.mode() == :on
  end

  # config/config.exs, as loaded for this run (no test override).
  @configured Application.compile_env(:bezgelor_world, :fall_damage)

  test "the configured default is on" do
    assert @configured == :on
  end

  test "mounts, taxis, vehicles, platforms and ghosts are exempt" do
    for info <- [%{mount: %{}}, %{taxi: %{}}, %{vehicle: %{}}, %{fall_platform: true}, %{ghost: %{}}] do
      assert health(fall(state(info))) == 1000
    end
  end

  test "immunity (a falling damage multiplier with no value), slow fall, jump and gravity auras are exempt" do
    # 134 with no value: Safefall 27398, Falling Damage Immunity 63134, 44137's type 4; 180, 129
    # and 130: slow falls (79423 also sets 134 to x0), jump boosts, gravity.
    for property <- [129, 130, 134, 180] do
      aura = %{modifier: %{property: property, percentage: 0.0, flat: 0.0, per_level: 0.0}}
      assert health(fall(state(%{auras: %{1 => aura}}))) == 1000
    end
  end

  # The Explorer's Safe Fall (Spell4 57781, 57782, 57783): FallingDamageMultiplier x0.7, x0.55,
  # x0.4. It reduces the fall, it does not exempt from it. 40 m: 585 without it.
  test "Safe Fall reduces the damage by its multiplier" do
    for {multiplier, taken} <- [{0.7, 409}, {0.55, 321}, {0.4, 234}] do
      aura = %{modifier: %{property: 134, priority: 1, percentage: multiplier, flat: 0.0, per_level: 0.0}}
      assert health(fall(state(%{auras: %{57_781 => aura}}))) == 1000 - taken
    end
  end

  test "two reducing auras multiply" do
    auras = %{
      1 => %{modifier: %{property: 134, priority: 1, percentage: 0.5, flat: 0.0, per_level: 0.0}},
      2 => %{modifier: %{property: 134, priority: 3, percentage: 0.5, flat: 0.0, per_level: 0.0}}
    }

    # 585 x 0.25 = 146.25
    assert health(fall(state(%{auras: auras}))) == 1000 - 146
  end

  test "a buff that ends in mid-air still covers the fall" do
    aura = %{modifier: %{property: 180}}

    between = fn
      state, 5 -> put_in(state.player_info[@guid], Map.delete(state.player_info[@guid], :auras))
      state, _ -> state
    end

    assert health(fall(state(%{auras: %{1 => aura}}), between)) == 1000
  end

  # The real client's first packet after an in-world teleport carries its whole movement
  # state, SetPlatform(0) included, though it stood on no platform; then it falls from
  # where the teleport put it (vm1, case F1: no [Fall] line for drops of 31 to 60 m).
  test "a platform report of no platform from a player on none does not cover the fall" do
    between = fn
      state, 0 -> FallDamage.platform(state, @guid, 0)
      state, _ -> state
    end

    assert health(fall(state(), between, System.monotonic_time(:millisecond))) in 1..999
  end

  test "stepping off a platform still covers the fall that follows" do
    between = fn
      state, 0 -> FallDamage.platform(state, @guid, 0)
      state, _ -> state
    end

    assert health(fall(state(%{fall_platform: true}), between, System.monotonic_time(:millisecond))) == 1000
  end

  test "a cast or a server move in mid-air covers the fall" do
    between = fn
      state, 5 -> FallDamage.exempt(state, @guid, 5 * 200)
      state, _ -> state
    end

    assert health(fall(state(), between)) == 1000
  end

  # The log a test server is read by: each fall found says what it would cost, and a run of
  # fast steps that did not count says why.
  describe "the [Fall] log lines" do
    setup do
      previous = Logger.level()
      Logger.configure(level: :info)
      on_exit(fn -> Logger.configure(level: previous) end)
    end

    test "log mode tells what a fall would cost and takes nothing" do
      Application.put_env(:bezgelor_world, :fall_damage, :log)

      log =
        ExUnit.CaptureLog.capture_log([level: :info], fn ->
          send(self(), {:state, fall(state())})
        end)

      assert_received {:state, state}
      assert health(state) == 1000
      # Of the 40 m, the fall is measured from where the steps reach 10 m/s (38.4 m): 23.4 m
      # past the 15 m safe drop, 2.5 % a metre.
      assert log =~ "[Fall] player 7 world 51 fell 38.4 m at {0.0, 0.0, 0.0}"

      assert log =~
               "would take 585 of 1000 health (58.5 % of 1000 max; 23.4 m past the 15.0 m safe drop) (log)"
    end

    test "on mode says what it took" do
      log = ExUnit.CaptureLog.capture_log([level: :info], fn -> fall(state()) end)
      assert log =~ "took 585 of 1000 health"
      refute log =~ "FallingDamageMultiplier"
    end

    test "log mode says when a fall would kill, and takes nothing" do
      Application.put_env(:bezgelor_world, :fall_damage, :log)

      log =
        ExUnit.CaptureLog.capture_log([level: :info], fn ->
          send(self(), {:state, FallDamage.landed(state(), @guid, 60.0, {0.0, 0.0, 0.0})})
        end)

      assert_received {:state, state}
      assert health(state) == 1000
      assert log =~ "fell 60.0 m"
      assert log =~ "would take 1000 of 1000 health (100.0 % of 1000 max; 45.0 m past the 15.0 m safe drop): lethal (log)"
    end

    test "on mode hands a lethal fall to the zone's hit" do
      log =
        ExUnit.CaptureLog.capture_log([level: :info], fn ->
          hit = fn state, guid, amount -> send(self(), {:hit, guid, amount}) && state end
          FallDamage.landed(state(), @guid, 60.0, {0.0, 0.0, 0.0}, hit)
        end)

      assert_received {:hit, @guid, 1000}
      assert log =~ "took 1000 of 1000 health"
      assert log =~ ": lethal (on)"
    end

    test "a reduced fall says by what" do
      aura = %{modifier: %{property: 134, priority: 1, percentage: 0.4, flat: 0.0, per_level: 0.0}}

      log =
        ExUnit.CaptureLog.capture_log([level: :info], fn ->
          fall(state(%{auras: %{57_783 => aura}}))
        end)

      assert log =~ "took 234 of 1000 health (23.4 % of 1000 max; 23.4 m past the 15.0 m safe drop; " <>
                      "x0.4 FallingDamageMultiplier) (on)"
    end

    test "a fall under the safe drop is logged at no cost" do
      Application.put_env(:bezgelor_world, :fall_damage, :log)

      log =
        ExUnit.CaptureLog.capture_log([level: :info], fn ->
          [12.0, 11.6, 10.4, 8.4, 5.6, 2.0, 0.0]
          |> Enum.with_index()
          |> Enum.reduce(state(), fn {y, i}, st ->
            FallDamage.moved(st, @guid, {0.0, y, 0.0}, i * 200, fn _, _ -> 0.0 end)
          end)
        end)

      # Measured from 10.4 m (the first 10 m/s step) to the last position, 2 m up.
      assert log =~ "fell 8.4 m"
      assert log =~ "would take 0 of 1000 health"
    end

    test "a fast descent that ends off the terrain is logged as not counted, with why" do
      Application.put_env(:bezgelor_world, :fall_damage, :log)

      # 40 m down onto a floor 20 m above the terrain: the steps slow to a stop there.
      log =
        ExUnit.CaptureLog.capture_log([level: :info], fn ->
          [60.0, 59.6, 58.4, 56.4, 53.6, 50.0, 45.6, 40.4, 34.4, 27.6, 20.0, 20.0]
          |> Enum.with_index()
          |> Enum.reduce(state(), fn {y, i}, st ->
            FallDamage.moved(st, @guid, {0.0, y, 0.0}, i * 200, fn _, _ -> 0.0 end)
          end)
        end)

      assert log =~ "not counted: ended 20.0 m from the terrain"
      refute log =~ "fell"
    end
  end

  describe "/c death fall" do
    alias BezgelorWorld.Death.Commands

    test "shows and switches the mode on this server" do
      Application.put_env(:bezgelor_world, :fall_damage, :log)
      assert [status] = Commands.run(["fall"], %{})
      assert status =~ "Fall damage: log"

      assert [said] = Commands.run(["fall", "on"], %{character_name: "GM"})
      assert said =~ "now on"
      assert FallDamage.mode() == :on

      Commands.run(["fall", "off"], %{})
      assert FallDamage.mode() == :off
      assert [usage] = Commands.run(["fall", "sometimes"], %{})
      assert usage =~ "Usage"
      assert FallDamage.mode() == :off
    end
  end
end
