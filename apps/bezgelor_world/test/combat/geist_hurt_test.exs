defmodule BezgelorWorld.Combat.GeistHurtTest do
  @moduledoc """
  An Esper's Geist can be hurt and killed (docs/design/designed-values.md): it has its owner's maximum health at the
  summon, what may attack a bot may attack it, and when it dies what it gave its owner ("While Geist is alive Damage
  Taken is reduced by 15%", Spell4 70277) and what it took of their threat go with it. In nothing else is it a bot.
  """
  use BezgelorDb.DataCase

  import BezgelorWorld.CombatCase

  alias BezgelorData.Store
  alias BezgelorProtocol.PacketReader
  alias BezgelorWorld.Spell.{Caster, DamageCalculator, Unit}
  alias BezgelorWorld.Zone.{Instance, Pets}

  @moduletag :capture_log

  @pos {1000.0, 10.0, 1000.0}
  @esper 3
  @engineer 2
  @geist_base 21_743
  @geist_t1 36_155
  @geist_t7 55_894
  @geist_t8 55_895
  @geist_buff 70_277
  # Damage Taken Multiplier: physical, tech, magic.
  @damage_taken [159, 160, 161]
  @swarm 55_672
  @artillerybot 42_814
  @health 1_000_000
  @threat 1_000_000

  setup do
    {zone, world_id} = start_zone()
    {:ok, zone: zone, world_id: world_id, esper: enter(zone, 1, @esper)}
  end

  test "of the class pets, the bots and every tier of the Geist can be hurt" do
    summons = for %{base_spell_id: @geist_base, id: id} <- Store.list(:spells), do: id
    assert Enum.sort(summons) == [@geist_t1 | Enum.to_list(55_888..@geist_t8)]

    pet = fn spell, more ->
      Map.merge(%{owner: 1, spell4_id: spell, expires_at: 15_000, passive: false}, more)
    end

    for id <- summons do
      assert Pets.hurtable?(pet.(id, %{}))
      refute Pets.bot?(pet.(id, %{}))
    end

    assert Pets.hurtable?(pet.(@artillerybot, %{expires_at: nil}))
    refute Pets.hurtable?(pet.(@swarm, %{}))
    # The Scientist's scanbot, a quest's companion, and what is no pet at all.
    refute Pets.hurtable?(pet.(0, %{expires_at: nil, passive: true}))
    refute Pets.hurtable?(pet.(nil, %{expires_at: nil, companion: 1}))
    refute Pets.hurtable?(nil)
  end

  test "its health is its owner's maximum at the summon, at the first tier and the last", ctx do
    %{zone: zone, esper: esper} = ctx
    set_player_health(zone, esper, 400_000)

    for spell <- [@geist_t1, @geist_t8] do
      geist = summon(zone, esper, spell)
      assert %{health: health, max_health: @health} = player(zone, esper)
      assert health < @health
      assert %{health: @health, max_health: @health} = creature(zone, geist).entity
      assert Unit.attackable?(unit(zone, geist))
      dismiss(zone, esper)
    end
  end

  test "a creature it holds hurts it and kills it, and turns back to the Esper", ctx do
    %{zone: zone, esper: esper} = ctx
    npc = foe(ctx)
    geist = summon(zone, esper, @geist_t8)

    eventually(
      fn -> target(zone, npc) == geist end,
      3_000,
      "the creature does not turn to the Geist"
    )

    eventually(
      fn -> health(zone, geist) < @health end,
      8_000,
      "the creature does not hurt the Geist"
    )

    assert Map.has_key?(threat(zone, npc), geist)

    one_hit_left(zone, geist)

    eventually(
      fn -> creature(zone, geist) == nil end,
      8_000,
      "the creature does not kill the Geist"
    )

    eventually(
      fn -> target(zone, npc) == esper end,
      3_000,
      "the creature does not turn to the Esper"
    )

    assert creature(zone, npc).ai.state == :combat
    assert pets(zone, esper) == []
    # What it took went with it: the Esper has what they kept.
    assert threat(zone, npc) == %{esper => div(@threat, 4)}
    before = health(zone, esper)

    eventually(
      fn -> health(zone, esper) < before end,
      8_000,
      "the creature does not fight the Esper"
    )
  end

  test "when it is killed the 15% less damage ends, and the cooldown of its button stays as it was",
       ctx do
    %{zone: zone, esper: esper} = ctx
    npc = foe(ctx)
    geist = summon(zone, esper, @geist_t8, &press/3)
    eventually(fn -> buffed?(zone, esper) end, 3_000, "the Geist gives no buff")

    for property <- @damage_taken,
        do: assert_in_delta(unit(zone, esper).properties[property], 0.85, 0.001)

    cooldown = Instance.spell_state(zone, esper).cooldowns[@geist_t8]
    assert is_integer(cooldown)
    flush_sent()
    assert {:ok, :killed, _} = Instance.damage_creature(zone, geist, npc, 2 * @health)

    refute buffed?(zone, esper)

    for property <- @damage_taken,
        do: assert_in_delta(unit(zone, esper).properties[property] || 1.0, 1.0, 0.001)

    # What is left of it runs on: neither over nor started again.
    left = Instance.spell_state(zone, esper).cooldowns[@geist_t8]
    assert left in (cooldown - 10_000)..cooldown//1

    # Their client is told: the pet is gone, and the properties are as before.
    sent = collect(400, 1)
    assert List.keymember?(sent, :server_pet_despawned, 0)

    told =
      for {:server_entity_properties_update, bin} <- sent,
          {^esper, p, value} <- [property(bin)],
          do: {p, value}

    assert Enum.sort(told) == for(p <- @damage_taken, do: {p, 1.0})
  end

  test "a hit that is not aimed at it does it a tenth, as a bot", ctx do
    %{zone: zone, esper: esper} = ctx
    geist = unit(zone, summon(zone, esper, @geist_t8))
    npc = unit(zone, foe(ctx))

    hit = fn victim, flags ->
      # (The same middling roll each time; no chance succeeds.)
      effect = %{targetFlags: flags, damageType: 0, parameterType00: 7, parameterValue00: 0.5}

      {:hit, d} =
        DamageCalculator.calculate(npc, victim, effect,
          random: fn low, high -> div(low + high, 2) end
        )

      d.adjusted_damage + d.shield_absorb_amount
    end

    aimed = hit.(geist, 0x02)
    assert aimed > 1_000
    assert_in_delta hit.(geist, 0x04) / aimed, 0.1, 0.001
  end

  test "an area hit of a player or a player's pet does it all, a creature's a tenth; a bot takes a tenth of each", ctx do
    %{zone: zone, esper: esper} = ctx
    engineer = enter(zone, 2, @engineer)
    geist = unit(zone, summon(zone, esper, @geist_t8))
    server_cast(zone, engineer, @artillerybot)
    [bot] = eventually(fn -> match?([_], pets(zone, engineer)) && pets(zone, engineer) end)
    bot = unit(zone, bot)
    npc = unit(zone, foe(ctx))
    player = unit(zone, engineer)

    share = fn attacker, victim ->
      [area, aimed] =
        for flags <- [0x04, 0x02] do
          # (The same middling roll each time; no chance succeeds.)
          effect = %{targetFlags: flags, damageType: 0, parameterType00: 7, parameterValue00: 0.5}
          roll = fn low, high -> div(low + high, 2) end
          {:hit, d} = DamageCalculator.calculate(attacker, victim, effect, random: roll)
          d.adjusted_damage + d.shield_absorb_amount
        end

      assert aimed > 1_000
      area / aimed
    end

    for attacker <- [player, bot], do: assert_in_delta(share.(attacker, geist), 1.0, 0.001)
    assert_in_delta share.(npc, geist), 0.1, 0.001
    for attacker <- [player, geist, npc], do: assert_in_delta(share.(attacker, bot), 0.1, 0.001)
  end

  test "Experiment X-89's Shattering Shockwave does a pet no damage, and its owner does take it", ctx do
    %{zone: zone, esper: esper} = ctx
    engineer = enter(zone, 2, @engineer)
    geist = summon(zone, esper, @geist_t8)
    server_cast(zone, engineer, @artillerybot)
    [bot] = eventually(fn -> match?([_], pets(zone, engineer)) && pets(zone, engineer) end)
    npc = unit(zone, foe(ctx))
    {:ok, row} = Store.get(:spell4_effects, 110_974)
    {:ok, shockwave} = Store.get(:spells, 47_271)
    # (No chance succeeds, so nothing is deflected.)
    world = Map.put(Instance.spell_world(zone_state(zone)), :random, fn low, high -> div(low + high, 2) end)

    run = fn guid, spell4 ->
      acc = {[%{flags: row.targetFlags, unit: unit(zone, guid), effects: []}], [], []}
      Caster.run_effect(row, spell4, npc, acc, world)
    end

    hits = fn guid, spell4 ->
      {_, actions, _} = run.(guid, spell4)
      for {:damage, ^guid, amount, _} <- actions, do: amount
    end

    # Is the row left out of what the clients are told of the cast?
    untold? = fn guid ->
      {[%{effects: [entry]}], _, _} = run.(guid, shockwave)
      Map.get(entry, :dropped, false)
    end

    assert [amount] = hits.(esper, shockwave)
    assert amount > 0
    refute untold?.(esper)

    for pet <- [geist, bot] do
      assert hits.(pet, shockwave) == []
      assert untold?.(pet), "the pet is shown as hit"
      # The same row of any other spell hurts it.
      assert [_] = hits.(pet, %{shockwave | id: 47_272})
    end
  end

  test "Administering Medicine is for its patients, not for pets", ctx do
    %{zone: zone, world_id: world_id, esper: esper} = ctx
    engineer = enter(zone, 2, @engineer)
    geist = summon(zone, esper, @geist_t8)
    server_cast(zone, engineer, @artillerybot)
    [bot] = eventually(fn -> match?([_], pets(zone, engineer)) && pets(zone, engineer) end)
    # (170: the Dominion's own, a friend of these players)
    patient = spawn_creature(world_id, ahead(@pos, 0.0, 4.0), level: 50, health: @health, faction: 170)
    medic = unit(zone, enter(zone, 3, 1))
    {:ok, row} = Store.get(:spell4_effects, 96_306)
    {:ok, medicine} = Store.get(:spells, 29_487)
    world = Map.put(Instance.spell_world(zone_state(zone)), :random, fn low, high -> div(low + high, 2) end)

    hits = fn guid ->
      victim = unit(zone, guid)
      refute Caster.damageable?(victim, medic)
      acc = {[%{flags: row.targetFlags, unit: victim, effects: []}], [], []}
      {_, actions, _} = Caster.run_effect(row, medicine, medic, acc, world)
      for {:damage, ^guid, amount, _} <- actions, do: amount
    end

    assert [_] = hits.(patient)
    for pet <- [geist, bot], do: assert(hits.(pet) == [])
  end

  test "it has no bar, no stance, no Dismiss and no place in the bots' limit, and does not recover",
       ctx do
    %{zone: zone, esper: esper} = ctx
    flush_sent()
    geist = summon(zone, esper, @geist_t7)
    sent = collect(400, 1)
    refute List.keymember?(sent, :server_show_action_bar, 0)
    refute List.keymember?(sent, :server_pet_stance_changed, 0)
    assert [{^geist, @geist_t7, 0}] = for({:server_pet_spawned, bin} <- sent, do: spawned(bin))
    assert Pets.live_bot_count(zone_state(zone), esper) == 0

    Instance.pet_order(zone, esper, {:command, 2})
    # Nobody fights the owner: a bot would be whole again at the next tick.
    :ok = Instance.update_creature(zone, geist, &put_in(&1.entity, %{&1.entity | health: 1_000}))
    Process.sleep(700)
    assert pets(zone, esper) == [geist]
    assert health(zone, geist) == 1_000

    flush_sent()
    assert {:ok, :killed, _} = Instance.damage_creature(zone, geist, foe(ctx), 1_000)
    refute List.keymember?(collect(400, 1), :server_show_action_bar, 0)
  end

  test "a player who may not fight its owner may not fight it", ctx do
    %{zone: zone, esper: esper} = ctx
    other = enter(zone, 2, 1, faction: 167)
    geist = summon(zone, esper, @geist_t8)
    refute Caster.damageable?(unit(zone, geist), unit(zone, other))
    assert Caster.damageable?(unit(zone, geist), unit(zone, foe(ctx)))
  end

  test "a bot and the Phantoms are as before", ctx do
    %{zone: zone, esper: esper} = ctx
    engineer = enter(zone, 2, @engineer)
    server_cast(zone, engineer, @artillerybot)
    [bot] = eventually(fn -> match?([_], pets(zone, engineer)) && pets(zone, engineer) end)
    %{max_health: max} = player(zone, engineer)
    assert %{health: ^max, max_health: ^max} = creature(zone, bot).entity
    assert Unit.attackable?(unit(zone, bot))

    server_cast(zone, esper, @swarm)
    phantoms = eventually(fn -> match?([_, _, _], pets(zone, esper)) && pets(zone, esper) end)

    for phantom <- phantoms do
      refute Unit.attackable?(unit(zone, phantom))
      assert creature(zone, phantom).entity.max_health < player(zone, esper).max_health
    end
  end

  # With a maximum of @health, which an entry would set from the class, level and gear.
  defp enter(zone, id, class, opts \\ []) do
    guid = enter_player(zone, id, [class: class, position: @pos, level: 50] ++ opts)
    :ok = Instance.update_entity(zone, guid, &%{&1 | health: @health, max_health: @health})
    guid
  end

  # A creature 6 m in front of the Esper, which fights them: they have @threat on it.
  defp foe(%{zone: zone, world_id: world_id, esper: esper}) do
    npc = spawn_creature(world_id, ahead(@pos, 0.0, 6.0), level: 50, health: 1_000_000_000)
    {:ok, :damaged, _} = Instance.damage_creature(zone, npc, esper, @threat)
    npc
  end

  defp summon(zone, esper, spell, cast \\ &server_cast/3) do
    cast.(zone, esper, spell)

    [geist] =
      eventually(fn -> match?([_], pets(zone, esper)) && pets(zone, esper) end, 3_000, "no Geist")

    geist
  end

  # As the player's press, with its cooldown; the server's own cast has none and costs nothing.
  defp press(zone, guid, spell), do: cast(zone, guid, {:spell4, spell})

  defp server_cast(zone, guid, spell),
    do:
      Instance.cast_spell(zone, guid, %{spell4_id: spell, target_id: guid, user_initiated: false})

  defp dismiss({world, instance}, owner),
    do: :sys.replace_state(Instance.via_tuple(world, instance), &Pets.dismiss_all(&1, owner))

  # One hit from death, and it deflects none (33, 101: deflect).
  defp one_hit_left(zone, pet) do
    :ok =
      Instance.update_creature(zone, pet, fn c ->
        entity = Map.put(%{c.entity | health: 1}, :properties, %{33 => 0.0, 101 => 0.0})
        %{c | entity: entity}
      end)
  end

  defp pets(zone, owner),
    do: zone_state(zone).player_info[owner] |> Map.get(:pets, %{}) |> Map.keys()

  defp unit(zone, guid), do: Instance.spell_world(zone_state(zone)).unit.(guid)
  defp threat(zone, guid), do: creature(zone, guid).ai.threat_table
  defp target(zone, guid), do: creature(zone, guid).ai.target_guid

  defp health(zone, guid) do
    case creature(zone, guid) do
      %{entity: %{health: health}} -> health
      nil -> player(zone, guid).health
    end
  end

  defp buffed?(zone, guid),
    do:
      Enum.any?(
        Map.values(zone_state(zone).player_info[guid][:auras] || %{}),
        &(&1.spell4_id == @geist_buff)
      )

  # ServerEntityPropertiesUpdate with one property: `{unit, property, value}`.
  defp property(bin) do
    r = PacketReader.new(bin)
    {:ok, unit, r} = PacketReader.read_uint32(r)
    {:ok, 1, r} = PacketReader.read_bits(r, 8)
    {:ok, property, r} = PacketReader.read_bits(r, 8)
    {:ok, _base, r} = PacketReader.read_float32(r)
    {:ok, value, _} = PacketReader.read_float32(r)
    {unit, property, value}
  end

  # ServerPetSpawned: `{pet, spell, valid stances}`.
  defp spawned(bin) do
    r = PacketReader.new(bin)
    {:ok, pet, r} = PacketReader.read_bits(r, 32)
    {:ok, spell, r} = PacketReader.read_bits(r, 18)
    {:ok, stances, _} = PacketReader.read_bits(r, 5)
    {pet, spell, stances}
  end
end
