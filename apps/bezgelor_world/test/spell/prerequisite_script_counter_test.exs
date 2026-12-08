defmodule BezgelorWorld.Spell.PrerequisiteScriptCounterTest do
  @moduledoc """
  Spell prerequisite type 76 read as a counter an encounter script keeps on the unit: Blade-Wind's
  Shock (40599) picks one damage tier of four (prerequisites 16021-16024: counter 13638 equal to
  1, 2, 3, 4) by the Thundercall Channelers alive.
  """
  use ExUnit.Case, async: true

  alias BezgelorData.Store
  alias BezgelorWorld.Spell.{Prerequisite, Unit}

  @tiers [16_021, 16_022, 16_023, 16_024]

  test "the Shock tier rows are type 76 on counter 13638, values 1 to 4" do
    for {id, value} <- Enum.zip(@tiers, 1..4) do
      {:ok, entry} = Store.get_prerequisite(id)
      assert {entry.prerequisiteTypeId0, entry.objectId0, entry.value0} == {76, 13_638, value}
    end
  end

  test "exactly the tier of the counter's value is met" do
    for alive <- 1..4 do
      unit = %{script_counters: %{13_638 => alive}}
      assert Enum.map(@tiers, &Prerequisite.met?(&1, unit)) == Enum.map(1..4, &(&1 == alive))
    end
  end

  test "a unit without that counter is unhandled, as before, and the type stays out of handled?" do
    for unit <- [%{}, %{script_counters: %{1 => 4}}] do
      assert {:ok, _, [{_, :unhandled}]} = Prerequisite.trace(16_024, unit)
      refute Prerequisite.met?(16_024, unit)
    end

    refute 76 in Prerequisite.handled_types()
  end

  test "a creature's unit carries the counters its script set" do
    creature = %{
      entity: %BezgelorCore.Entity{guid: 0x4000_0001, type: :creature, level: 20, creature_id: 17_160, health: 10, max_health: 10},
      template: %{},
      ai: %{state: :combat},
      script_flags: %{counters: %{13_638 => 3}}
    }

    assert Unit.from_creature(creature).script_counters == %{13_638 => 3}
    assert Unit.from_creature(Map.delete(creature, :script_flags)).script_counters == %{}
  end
end
