defmodule BezgelorWorld.Combat.ThreatTimeoutTest do
  @moduledoc """
  Out-of-combat regeneration and the creatures that hold a player in combat, in a real zone
  instance (real timers, the creature AI and the regeneration tick):

    * a creature that cannot reach its target (the player stands on a ledge above it) gives the
      player up after the threat timeout and evades; the player leaves combat and regenerates.
      Before, it chased on the spot for as long as the player stayed within the 200 m view
      range, and the player never regenerated (the levelling bots' 90 s rests that gained
      nothing, 2026-10-24);
    * so does a creature held by a crowd control that never ends;
    * a plain world object (a relic node) never enters combat, hit or not;
    * the other way round: a creature that keeps hitting the player, or that the player keeps
      hitting, keeps the player in combat, with no regeneration, past the timeout;
    * and a creature that is chasing the player is not stuck: it keeps the player, with no blow
      exchanged, until the leash ends the chase. Before, a player who ran from a creature that had
      not yet swung shook it off after the timeout. Once it stops getting anywhere (rooted), its
      timeout runs from the last progress it made.
  """
  use BezgelorDb.DataCase

  import BezgelorWorld.CombatCase

  alias BezgelorWorld.CreatureManager
  alias BezgelorWorld.Zone.{CreatureCombat, Instance}

  @pos {1000.0, 10.0, 1000.0}
  # Relentless Strikes, the Warrior's first attack (a melee swing).
  @relentless_strikes 18309

  setup do
    packet_log(false)
    {zone, world_id} = start_zone()
    {:ok, zone: zone, world_id: world_id}
  end

  defp in_combat?(zone, guid), do: MapSet.member?(zone_state(zone).players_in_combat, guid)

  # Half its health gone, once entering the zone has set its health from its properties (a level 3
  # Warrior: 600). Returns the health left.
  defp hurt(zone, guid, id) do
    assert_receive {:sent, ^id, :server_player_health_update, _}, 5_000
    health = div(player(zone, guid).max_health, 2)
    :ok = Instance.update_entity(zone, guid, &%{&1 | health: health})
    health
  end

  # Past the threat timeout, with a margin for the creature ticks and the zone's call queue.
  defp timeout, do: CreatureCombat.threat_timeout_ms() + 4_000

  # A step of a running player: a movement update every 250 ms, as a client sends.
  @step_ms 250

  # Move the player along `path` (seconds since the start => position) for `ms`, calling `check`
  # (with the seconds run) after each step. Returns the last position.
  defp run(zone, guid, path, ms, check \\ fn _ -> :ok end) do
    Enum.reduce(1..div(ms, @step_ms), nil, fn n, _ ->
      Process.sleep(@step_ms)
      at = path.(n * @step_ms / 1000)
      move(zone, guid, at)
      check.(n * @step_ms / 1000)
      at
    end)
  end

  # Round a circle of `radius` about `center` at `speed`, from the angle `a0`.
  defp circle({cx, cy, cz}, radius, speed, a0) do
    fn t ->
      a = a0 + speed / radius * t
      {cx + radius * :math.cos(a), cy, cz + radius * :math.sin(a)}
    end
  end

  # A creature that never swings (a script turning its attacks off), in combat with the player:
  # nothing it does is an exchange, so only running after the player can keep it on the list.
  # Returns its run speed.
  defp chaser(zone, creature, player) do
    :ok = Instance.update_creature(zone, creature, &Map.put(&1, :auto_attack, false))
    :ok = Instance.creature_enter_combat(zone, creature, player)
    eventually(fn -> in_combat?(zone, player) end)

    eventually(fn ->
      (c = creature(zone, creature)) && c.ai.state == :combat && c.profile.run_speed
    end)
  end

  defp distance({x1, y1, z1}, {x2, y2, z2}),
    do: :math.sqrt((x1 - x2) ** 2 + (y1 - y2) ** 2 + (z1 - z2) ** 2)

  test "a creature that cannot reach the player gives it up after the threat timeout: the player regenerates",
       ctx do
    player = enter_player(ctx.zone, 1, position: {1001.0, 22.0, 1000.0})
    creature = spawn_creature(ctx.world_id, @pos, health: 5_000)

    # It takes the player on, 12 m below it: it runs in, but a swing needs it level with its
    # target (within 3 m up or down), so it never swings.
    :ok = Instance.creature_enter_combat(ctx.zone, creature, player)
    health = hurt(ctx.zone, player, 1)
    eventually(fn -> in_combat?(ctx.zone, player) end)

    # Nothing changes hands: no regeneration for now.
    Process.sleep(2_000)
    assert in_combat?(ctx.zone, player)
    assert player(ctx.zone, player).health == health
    assert creature(ctx.zone, creature).ai.state == :combat

    # After the threat timeout it gives the player up and goes home; the player regenerates.
    eventually(
      fn -> not in_combat?(ctx.zone, player) end,
      timeout(),
      "the player never left combat"
    )

    eventually(fn -> player(ctx.zone, player).health > health end, 3_000, "no regeneration")

    c =
      eventually(fn ->
        (c = creature(ctx.zone, creature)) && c.ai.state in [:idle, :evade] && c
      end)

    assert c.ai.threat_table == %{}
    assert_consistent(ctx.zone)
  end

  test "a creature under a crowd control that never ends gives the player up too", ctx do
    player = enter_player(ctx.zone, 2, position: @pos)
    creature = spawn_creature(ctx.world_id, ahead(@pos, 0.0, 4.0), health: 5_000)

    :ok = Instance.creature_enter_combat(ctx.zone, creature, player)

    # Stunned until removed (CCState 0, no expiry): it neither acts nor ticks its threat list.
    :ok =
      Instance.update_creature(ctx.zone, creature, fn c ->
        aura = %{
          effect_unique_id: 900_001,
          cast_key: 1,
          spell4_id: 1,
          cc_state: 0,
          expires_at: nil,
          caster_guid: player
        }

        Map.put(c, :auras, %{900_001 => aura})
      end)

    health = hurt(ctx.zone, player, 2)
    eventually(fn -> in_combat?(ctx.zone, player) end)

    eventually(
      fn -> not in_combat?(ctx.zone, player) end,
      timeout(),
      "the player never left combat"
    )

    eventually(fn -> player(ctx.zone, player).health > health end, 3_000, "no regeneration")
    assert creature(ctx.zone, creature).ai.threat_table == %{}
  end

  # A Standard Relic Node (Creature2 26369, a HarvestUnit, 167 of them in world 22 and 169 in world
  # 51): its model has an auto-attack (Spikehorde), so a hit (a Warrior's cleave, a Spellslinger's
  # telegraph) used to put it in combat, and plain objects get no AI tick, so it never left: the
  # levelling bots "fought" relic nodes that had them on their threat list, taking no damage, and
  # did not regenerate after.
  test "a harvest node never enters combat, hit or not: the player keeps regenerating", ctx do
    # Only a Relic Hunter can damage a relic node (Zone.Harvest).
    character = BezgelorWorld.MailFixtures.player("RelicHitter", level: 3).character
    {:ok, _} = BezgelorWorld.Tradeskills.learn(%{id: character.id, name: character.name}, 18, 0)
    player = enter_player(ctx.zone, character.id, position: @pos)

    node =
      spawn_creature(ctx.world_id, ahead(@pos, 0.0, 3.0),
        health: 5_000,
        entity_type: 5,
        creature_id: 26369
      )

    health = hurt(ctx.zone, player, character.id)

    {:ok, :damaged, _} = CreatureManager.damage_creature(ctx.world_id, node, player, 100)
    :ok = Instance.creature_enter_combat(ctx.zone, node, player)

    c = creature(ctx.zone, node)
    assert c.ai.state == :idle
    assert c.ai.threat_table == %{}
    refute in_combat?(ctx.zone, player)
    eventually(fn -> player(ctx.zone, player).health > health end, 3_000, "no regeneration")
  end

  test "a creature that keeps hitting the player keeps it in combat past the timeout, with no regeneration",
       ctx do
    player = enter_player(ctx.zone, 4, position: @pos, level: 20)
    creature = spawn_creature(ctx.world_id, ahead(@pos, 0.0, 3.0), health: 1_000_000)

    :ok = Instance.creature_enter_combat(ctx.zone, creature, player)
    health = hurt(ctx.zone, player, 4)
    eventually(fn -> in_combat?(ctx.zone, player) end)

    # Every half second for longer than the timeout: in combat, health only ever going down.
    deadline = System.monotonic_time(:millisecond) + CreatureCombat.threat_timeout_ms() + 4_000

    healths =
      Stream.repeatedly(fn ->
        Process.sleep(500)
        h = player(ctx.zone, player).health

        assert in_combat?(ctx.zone, player),
               "the player left combat while being hit (health #{h}, creature #{inspect(creature(ctx.zone, creature).ai.state)})"

        h
      end)
      |> Enum.take_while(fn _ -> System.monotonic_time(:millisecond) < deadline end)

    assert Enum.sort(healths, :desc) == healths,
           "health went up while being hit: #{inspect(healths)}"

    assert List.last(healths) < health, "the creature never hit"
    assert creature(ctx.zone, creature).ai.state == :combat
  end

  test "a player who keeps hitting a creature that cannot hit back stays in combat; once it stops, it is released",
       ctx do
    player = enter_player(ctx.zone, 5, position: @pos)
    creature = spawn_creature(ctx.world_id, ahead(@pos, 0.0, 3.0), health: 1_000_000)
    # No attacks at all (a script turning them off).
    :ok = Instance.update_creature(ctx.zone, creature, &Map.put(&1, :auto_attack, false))

    health = hurt(ctx.zone, player, 5)
    cast(ctx.zone, player, @relentless_strikes, creature, 1)
    eventually(fn -> in_combat?(ctx.zone, player) end)

    # A hit every 3 s for longer than the timeout: in combat all along, no regeneration.
    for n <- 2..6 do
      Process.sleep(3_000)
      cast(ctx.zone, player, @relentless_strikes, creature, n)
      assert in_combat?(ctx.zone, player), "the player left combat while hitting"
    end

    assert player(ctx.zone, player).health == health

    # It stops: after the timeout the creature gives up and the player regenerates.
    eventually(
      fn -> not in_combat?(ctx.zone, player) end,
      timeout(),
      "the player never left combat"
    )

    eventually(fn -> player(ctx.zone, player).health > health end, 3_000, "no regeneration")
  end

  test "a creature chasing a player who runs from it keeps the player past the timeout, until the leash",
       ctx do
    # The player runs round the creature, 12 m out, at the creature's own speed: it chases, never
    # swings (it has no attack), and nothing passes between them.
    player = enter_player(ctx.zone, 6, position: ahead(@pos, 0.0, 12.0))
    creature = spawn_creature(ctx.world_id, @pos, health: 5_000)
    speed = chaser(ctx.zone, creature, player)
    {px, y, pz} = player(ctx.zone, player).position
    {cx, _, cz} = @pos
    path = circle(@pos, 12.0, speed, :math.atan2(pz - cz, px - cx))

    # Three times the timeout: in combat all along.
    {lx, _, lz} =
      run(ctx.zone, player, path, 3 * CreatureCombat.threat_timeout_ms(), fn t ->
        assert creature(ctx.zone, creature).ai.state == :combat,
               "the creature gave up the chase after #{t} s"

        assert in_combat?(ctx.zone, player), "the player left combat after #{t} s of being chased"
      end)

    # Straight out, away from where the fight began: it follows, and the leash (40 m from there)
    # ends the chase, not the timeout.
    {ux, uz} = {(lx - cx) / 12.0, (lz - cz) / 12.0}

    out =
      run(
        ctx.zone,
        player,
        fn t -> {lx + ux * speed * t, y, lz + uz * speed * t} end,
        10_000,
        fn _ ->
          c = creature(ctx.zone, creature)
          if c.ai.state == :evade, do: send(self(), {:evaded_from, c.move && c.move.from})
        end
      )

    assert distance(out, @pos) > 50.0
    assert_received {:evaded_from, from}, "the creature never evaded"

    assert from && distance(from, @pos) > 39.0,
           "it evaded #{inspect(from && distance(from, @pos))} m out, short of the leash"

    eventually(fn -> not in_combat?(ctx.zone, player) end, 3_000, "the player never left combat")
  end

  test "a creature that stops getting anywhere after a chase gives the player up a timeout after its last progress",
       ctx do
    player = enter_player(ctx.zone, 7, position: ahead(@pos, 0.0, 12.0))
    creature = spawn_creature(ctx.world_id, @pos, health: 5_000)
    speed = chaser(ctx.zone, creature, player)
    {px, _, pz} = player(ctx.zone, player).position
    {cx, _, cz} = @pos

    # Chased for most of the timeout: the player is still on its list.
    {lx, y, lz} =
      run(ctx.zone, player, circle(@pos, 12.0, speed, :math.atan2(pz - cz, px - cx)), 8_000)

    assert in_combat?(ctx.zone, player)

    # Rooted until removed (CCState 2, no expiry): it stands where it is. The player steps out to
    # 30 m from where the fight began and stops there, beyond the creature's reach and beyond its
    # aggro range once it is home (so it does not take the player on again).
    move(ctx.zone, player, {cx + (lx - cx) * 2.5, y, cz + (lz - cz) * 2.5})

    :ok =
      Instance.update_creature(ctx.zone, creature, fn c ->
        aura = %{
          effect_unique_id: 900_002,
          cast_key: 1,
          spell4_id: 1,
          cc_state: 2,
          expires_at: nil,
          caster_guid: player
        }

        Map.put(c, :auras, %{900_002 => aura})
      end)

    rooted_at = System.monotonic_time(:millisecond)

    # Past a timeout counted from the start of the fight (14 s in), still fighting.
    for _ <- 1..div(6_000, @step_ms) do
      Process.sleep(@step_ms)

      assert creature(ctx.zone, creature).ai.state == :combat and in_combat?(ctx.zone, player),
             "the timeout ran from the start of the fight, not from the last progress"
    end

    # It gives the player up a timeout after it stopped (less a tick or two of standing beside the
    # player before the root), and the player leaves combat.
    c =
      eventually(
        fn -> (c = creature(ctx.zone, creature)) && c.ai.state != :combat && c end,
        timeout(),
        "it never gave up"
      )

    after_root = System.monotonic_time(:millisecond) - rooted_at

    assert after_root >= CreatureCombat.threat_timeout_ms() - 2_000,
           "it gave the player up #{after_root} ms after it stopped"

    assert c.ai.threat_table == %{}
    eventually(fn -> not in_combat?(ctx.zone, player) end, 3_000, "the player never left combat")
  end
end
