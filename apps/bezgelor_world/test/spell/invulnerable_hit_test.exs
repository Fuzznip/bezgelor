defmodule BezgelorWorld.Spell.InvulnerableHitTest do
  use ExUnit.Case, async: true

  alias BezgelorWorld.Spell.{Caster, PlayerProperties}

  @pistol_shot 435
  @kick 38_017

  defp unit(type, guid, position, attrs) do
    Map.merge(
      %{
        guid: guid,
        type: type,
        entity_type: if(type == :player, do: 20, else: 0),
        position: position,
        rotation: {0.0, 0.0, 0.0},
        hit_radius: 1.0,
        faction: if(type == :player, do: 166, else: 171),
        level: 6,
        health: 5_000,
        max_health: 5_000,
        shield: 0,
        max_shield: 0,
        properties: %{35 => 100.0},
        alive?: true,
        vitals: %{},
        abilities: [],
        action_set: [],
        auras: []
      },
      attrs
    )
  end

  defp warrior(position, class \\ 1),
    do:
      unit(:player, 0x2000_0001, position, %{
        class: class,
        race: 1,
        sex: 0,
        properties: PlayerProperties.base(class, 6) |> Map.put(36, 100.0) |> Map.put(35, 100.0)
      })

  defp execute(request, caster, units) do
    world = %{
      world_id: nil,
      units_near: fn _position, _radius -> units end,
      unit: fn guid -> Enum.find(units, &(&1.guid == guid)) end,
      random: fn
        95, 103 -> 100
        1, 10_000 -> 9_999
        lo, hi -> div(lo + hi, 2)
      end
    }

    {c, actions} = Caster.cast(Caster.new(), request, caster, 0)
    [{delay, id}] = for {:schedule, delay, id} <- actions, do: {delay, id}
    {_c, actions} = Caster.execute(c, id, caster, delay, world)
    actions
  end

  # What lands on `guid` at its impacts.
  defp landed(actions, guid), do: for({:impact, _ms, ^guid, landed, _} <- actions, l <- landed, do: l)
  defp damage?(landed), do: Enum.any?(landed, &(match?({:damage, _, _, _}, &1) or match?({:damage, _, _}, &1) or elem(&1, 0) == :damage))
  defp combat_log?(landed), do: Enum.any?(landed, &match?({:to_all, :server_combat_log, _}, &1))

  # (a tester, 2026-12-08: a boss behind Shield and Destroy, a script's `invulnerable`, showed damage numbers for
  # every hit, which the zone then refused; the hits should show nothing, and the interrupts still land)
  test "a hit on an invulnerable creature lands no damage and shows no number" do
    shooter = warrior({0.0, 0.0, 0.0}, 7)
    open = unit(:creature, 0x4000_0001, {0.0, 0.0, -5.0}, %{})
    shielded = unit(:creature, 0x4000_0001, {0.0, 0.0, -5.0}, %{invulnerable?: true})

    hit = landed(execute(%{spell4_id: @pistol_shot, target_id: open.guid}, shooter, [open]), open.guid)
    assert damage?(hit) and combat_log?(hit), "the control lands no damage: #{inspect(hit, limit: 4)}"

    actions = execute(%{spell4_id: @pistol_shot, target_id: shielded.guid}, shooter, [shielded])
    none = landed(actions, shielded.guid)
    refute damage?(none), "damage lands on the invulnerable creature"
    refute combat_log?(none), "a number is shown for the invulnerable creature"
  end

  test "an interrupt still lands on an invulnerable creature; only its damage is dropped" do
    me = warrior({0.0, 0.0, 0.0})
    shielded = unit(:creature, 0x4000_0001, {0.0, 0.0, -3.0}, %{invulnerable?: true})
    actions = execute(%{spell4_base_id: @kick, target_id: shielded.guid}, me, [shielded])
    assert Enum.any?(actions, &match?({:apply_aura, 0x4000_0001, _}, &1) or match?({:apply_aura, 0x4000_0001, _, _}, &1)), "Kick's interrupt does not land"
    refute damage?(landed(actions, shielded.guid)), "Kick's damage lands"
  end
end
