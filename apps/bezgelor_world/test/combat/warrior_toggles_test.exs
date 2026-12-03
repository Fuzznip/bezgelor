defmodule BezgelorWorld.Combat.WarriorTogglesTest do
  @moduledoc """
  Augmented Blade (Spell4Base 30896, a Warrior toggle) in a zone instance, as its tooltips
  say it works:

    * on: "increase Melee Damage ... Gain a stack of Kinetic Rage every 1s" (46935; its "ON"
      spell 79753 casts Kinetic Rage 79757 every second);
    * Kinetic Rage: "Drains 5 Kinetic Energy per stack every 0.25s. Each stack increases
      Melee Damage by 0.5% ... Removes a stack every 0.5s when Augmented Blade is off";
    * below 250 Kinetic Energy the "ON" spell casts the toggle's "Spell Remove" (57357,
      its proc of trigger 87 with prerequisite 37374).
  """
  use BezgelorDb.DataCase

  import BezgelorWorld.CombatCase

  alias BezgelorProtocol.PacketReader
  alias BezgelorWorld.Spell.{Auras, PropertyModifiers}
  alias BezgelorWorld.Zone.Instance

  @moduletag timeout: 120_000

  @augmented_blade 30896
  @blade_tier_1 46935
  @blade_on 79753
  @kinetic_rage 79757
  @kinetic_energy 6
  @melee_multiplier 138

  setup do
    packet_log(false)
    {zone, world_id} = start_zone()
    {:ok, zone: zone, world_id: world_id}
  end

  defp auras(zone, guid), do: Map.get(zone_state(zone).player_info[guid], :auras) || %{}
  defp spells(zone, guid), do: zone |> auras(guid) |> Auras.spell_ids()

  defp rage(zone, guid),
    do: zone |> auras(guid) |> Auras.stack_counts() |> Map.get(@kinetic_rage, 0)

  # The Kinetic Energy values the client was told (ServerEntityStatUpdateFloat, Stat 3).
  defp kinetic_energy(packets) do
    for {:server_entity_stat_update_float, data} <- packets,
        r = PacketReader.new(data),
        {:ok, _unit, r} = PacketReader.read_uint32(r),
        {:ok, 3, r} <- [PacketReader.read_bits(r, 5)],
        {:ok, value, _r} = PacketReader.read_float32(r),
        do: value
  end

  defp warrior(ctx, energy) do
    player =
      enter_player(ctx.zone, 9_100 + System.unique_integer([:positive]), class: 1, level: 50)

    Instance.change_vital(ctx.zone, player, @kinetic_energy, energy)
    player
  end

  test "stacks build, each drains Kinetic Energy and adds melee damage, and they go one by one once off",
       ctx do
    player = warrior(ctx, 1_000)
    flush_sent()
    cast(ctx.zone, player, @augmented_blade)

    eventually(fn -> @blade_on in spells(ctx.zone, player) end)
    # Four stacks: a full second was spent at three.
    eventually(fn -> rage(ctx.zone, player) >= 4 end, 10_000)

    # Each stack is worth 0.5% melee damage on top of the toggle's own 4% (tier 1).
    held = auras(ctx.zone, player)
    stacks = Auras.stack_counts(held)[@kinetic_rage]
    properties = PropertyModifiers.apply(%{@melee_multiplier => 1.0}, Map.values(held), 50)
    assert_in_delta properties[@melee_multiplier], 1.04 * (1.0 + 0.005 * stacks), 0.0005

    # The drain the client was told of grew with the stacks: 5 per stack per tick.
    told = kinetic_energy(collect(50))
    drains = told |> Enum.chunk_every(2, 1, :discard) |> Enum.map(fn [a, b] -> b - a end)
    assert -5.0 in drains
    assert -10.0 in drains
    assert -15.0 in drains

    # Pressed again, the toggle goes off; the stacks follow one every 0.5 s.
    cast(ctx.zone, player, @augmented_blade, 0, 2)
    eventually(fn -> @blade_tier_1 not in spells(ctx.zone, player) end)
    refute @blade_on in spells(ctx.zone, player)

    samples =
      Stream.repeatedly(fn ->
        Process.sleep(100)
        rage(ctx.zone, player)
      end)
      |> Enum.reduce_while([], fn n, acc ->
        if n == 0, do: {:halt, [0 | acc]}, else: {:cont, [n | acc]}
      end)
      |> Enum.reverse()

    assert samples == Enum.sort(samples, :desc)
    assert Enum.any?(samples, &(&1 > 0 and &1 < hd(samples)))
    refute @kinetic_rage in spells(ctx.zone, player)
  end

  test "the toggle ends itself when Kinetic Energy falls below 250", ctx do
    player = warrior(ctx, 300)
    cast(ctx.zone, player, @augmented_blade)
    eventually(fn -> @blade_on in spells(ctx.zone, player) end)

    eventually(
      fn ->
        held = spells(ctx.zone, player)
        @blade_on not in held and @blade_tier_1 not in held
      end,
      10_000
    )

    assert zone_state(ctx.zone).player_info[player].vitals[@kinetic_energy] < 250
    eventually(fn -> rage(ctx.zone, player) == 0 end, 10_000)
  end
end
