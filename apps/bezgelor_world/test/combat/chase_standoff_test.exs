defmodule BezgelorWorld.Combat.ChaseStandoffTest do
  @moduledoc """
  Where a fighting creature stands and when it moves (`Zone.CreatureCombat`), tick by tick with a
  player who moves every 250 ms as a client does. From a Protogames Academy playtest: creatures
  ended on top of the player, a player walking at one pushed it backwards, and a boss with a
  ranged attack ran into melee.

    * a creature stands while its target is in reach, and a target walking at it does not move
      it: it never takes a step away from its target;
    * a player who runs through a creature and on is followed from the edge of its reach, not
      ridden along with at no distance;
    * a dragged creature keeps its target in reach, and when the player stops it stops short of
      them, not against them;
    * its reach is that of the attacks it swings with: a script's ranged attack (Iruki
      Boldbeard's, 76263, 200 m) is fired from where it stands, and its melee one (the veteran
      76176, 5 m) is run in for;
    * it stops where a melee player reaches it: a 5 m swing tested as telegraphs are, with half of
      each hit radius, lands on a creature that has run in and stopped;
    * a creature whose script turned its swings off comes as close as the abilities it casts at
      its target need (the Melee Mech's Zap, 4 m), not to its model's unused attack (15 m), where
      neither it nor a player in melee reached the other.
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorCore.{AI, Entity}
  alias BezgelorWorld.Script.EncounterSpec
  alias BezgelorWorld.Zone.CreatureCombat

  @snowstalker 11_441
  @player 10
  @tick_ms 250
  @run 8.75
  @iruki_attack 76_263
  @melee_attack 76_176

  # A hostile Famished Boreal Snowstalker at the origin (attack range 5 m, hit radius 2 m, run
  # speed 10), scripted so that no threat timeout ends the fight, on a leash that never does.
  defp creature(extra \\ %{}) do
    Map.merge(
      %{
        entity: %Entity{
          guid: 1,
          type: :creature,
          creature_id: @snowstalker,
          level: 3,
          health: 100,
          max_health: 100,
          position: {0.0, 0.0, 0.0}
        },
        ai: AI.new({0.0, 0.0, 0.0}, wander_enabled: false),
        spawn_def: %{faction1: 171, faction2: 171, entity_type: 0},
        spawn_position: {0.0, 0.0, 0.0},
        script_flags: %{},
        leash_range: 500.0
      },
      extra
    )
  end

  defp player_at(position),
    do: %{position: position, hit_radius: 1.0, faction: 166, alive?: true, level: 3, connection: nil, unseen: MapSet.new()}

  # Fight the player along `path` (seconds => x; the player and the creature stay on the x axis)
  # for `ms`. Returns a step per tick: the time, both x, the distance between them and whether
  # the creature swung.
  defp fight(c, path, ms) do
    c = %{c | ai: AI.enter_combat(c.ai, @player)} |> CreatureCombat.entered_combat({0.0, 0.0, 0.0})

    {steps, _c} =
      Enum.map_reduce(0..div(ms, @tick_ms), c, fn n, c ->
        now = 1_000_000 + n * @tick_ms
        px = path.(n * @tick_ms / 1000) / 1
        {c, casts} = CreatureCombat.tick(c, %{@player => player_at({px, 0.0, 0.0})}, now)
        {cx, _, _} = CreatureCombat.current_position(c, now)
        {%{t: n * @tick_ms / 1000, player: px, creature: cx, gap: abs(px - cx), swing?: casts != []}, c}
      end)

    steps
  end

  # Reach: range 5 + half the hit radii (2 and 1). Contact: that half.
  @reach 6.5
  @contact 1.5

  test "a player walking at a creature does not push it back" do
    # (until the player reaches it)
    steps = creature() |> fight(fn t -> 30.0 - @run * t end, 3_000) |> Enum.filter(&(&1.player > &1.creature))

    xs = Enum.map(steps, & &1.creature)
    assert xs == Enum.sort(xs), "the creature stepped back from the player walking at it: #{inspect(xs)}"
    assert Enum.any?(steps, & &1.swing?), "it never had the player in reach"
    # Once the player is in reach it stands where it is.
    [first | rest] = steps |> Enum.filter(&(&1.gap <= @reach - 1.0)) |> Enum.map(& &1.creature)
    assert Enum.all?(rest, &(&1 == first))
  end

  test "a player who runs through a creature is followed from the edge of its reach" do
    steps = fight(creature(), fn t -> 30.0 - @run * t end, 8_000)

    # From a second after the player passed it:
    passed = Enum.find(steps, &(&1.player < &1.creature)).t
    after_pass = Enum.filter(steps, &(&1.t >= passed + 1.0))
    assert Enum.all?(after_pass, &(&1.creature > &1.player)), "the creature got ahead of the player"
    assert Enum.min_by(after_pass, & &1.gap).gap > @contact + 2.0, "the creature ran along on top of the player"
    assert List.last(steps).gap <= @reach + 2.5, "the creature fell behind"
    assert after_pass |> Enum.filter(& &1.swing?) |> length() >= 1
  end

  test "a dragged creature keeps up, and stops short of a player who stops" do
    steps = fight(creature(), fn t -> 3.0 + @run * min(t, 4.0) end, 6_000)

    dragging = Enum.filter(steps, &(&1.t >= 1.0 and &1.t <= 4.0))
    assert Enum.all?(dragging, &(&1.gap <= @reach + 2.5)), "the creature fell out of reach: #{inspect(Enum.map(dragging, & &1.gap))}"
    assert Enum.all?(steps, &(&1.creature < &1.player)), "the creature passed the player"

    final = List.last(steps)
    assert final.gap <= @reach
    assert final.gap >= @contact + 1.5, "it stopped against the player (#{final.gap} m, contact at #{@contact})"
    assert steps |> Enum.filter(&(&1.t > 4.5)) |> Enum.any?(& &1.swing?)
  end

  test "a creature that has run in stands where a 5 m swing reaches it" do
    final = creature() |> fight(fn _ -> 30.0 end, 5_000) |> List.last()
    # A player's 5 m cone: its length, half the player's radius (the caster's) and half the
    # creature's (`BezgelorCore.Telegraph.inside?/3`).
    assert final.gap <= 5.0 + 0.5 + 1.0, "it stopped #{final.gap} m off, beyond a melee player's swing"
    assert final.gap > @contact
  end

  test "a creature with a script's ranged attack fires from where it stands" do
    steps = fight(creature(%{auto_attack: [@iruki_attack]}), fn t -> 30.0 - 4.0 * t end, 4_000)

    assert Enum.all?(steps, &(&1.creature == 0.0)), "it ran at a player in its attack's range"
    assert hd(steps).swing?
  end

  test "a creature with a script's melee attack runs in for it" do
    steps = fight(creature(%{auto_attack: [@melee_attack]}), fn _ -> 30.0 end, 4_000)

    refute hd(steps).swing?
    final = List.last(steps)
    assert final.gap <= @reach and final.gap > @contact
    assert Enum.any?(steps, & &1.swing?)
  end

  describe "a creature whose swings are off" do
    @melee_mech 68_242
    @zap 77_292

    defp trash(name) do
      EncounterSpec.load_instance_encounters()
      |> Enum.find_value(fn {_key, %{name: n} = spec} -> if n == name, do: spec end)
    end

    test "the Academy's adds engage at their abilities' range" do
      mech = trash("Melee Mech")
      assert mech.auto_attack == false
      assert Enum.any?(mech.abilities, &(&1.spell4_id == @zap))
      assert EncounterSpec.engage_range(mech) == 4.0

      # (Burn, 76774)
      assert EncounterSpec.engage_range(trash("Flameling")) == 7.0

      # One that swings keeps its attacks' reach.
      assert EncounterSpec.engage_range(%{auto_attack: true, abilities: mech.abilities}) == nil
    end

    test "it comes into its abilities' reach, and a melee player's" do
      mech = %{
        auto_attack: false,
        script_flags: %{engage_range: 4.0},
        entity: %Entity{
          guid: 1,
          type: :creature,
          creature_id: @melee_mech,
          level: 3,
          health: 100,
          max_health: 100,
          position: {0.0, 0.0, 0.0}
        }
      }

      final = creature(mech) |> fight(fn _ -> 30.0 end, 5_000) |> List.last()
      # (half of the hit radii, 1 and 1)
      assert final.gap <= 4.0 + 1.0, "it stopped #{final.gap} m off, out of a 4 m attack's reach"
      assert final.gap > 2.0
    end
  end

  describe "the creature_chase_reach switch" do
    setup do
      Application.put_env(:bezgelor_world, :creature_chase_reach, false)
      on_exit(fn -> Application.delete_env(:bezgelor_world, :creature_chase_reach) end)
    end

    test "off, a creature stops at whole hit radii (before PR 865), not half" do
      # Range 5 + both hit radii whole (2 and 1) = 8 m; with the switch on it stops at 6.5 m (see above).
      final = creature() |> fight(fn _ -> 30.0 end, 5_000) |> List.last()
      assert final.gap > 6.5, "it stopped #{final.gap} m off, at the half radii of the switch on"
      assert final.gap <= 8.0 + 1.0, "it stopped #{final.gap} m off, beyond whole radii"
    end
  end

  describe "a snared creature under the chase" do
    # A Chill-like snare (CCState 21, share 0.35): a lasting aura on the creature, as `Spell.AuraEffects` makes it.
    @snare %{1 => %{snare: 0.35, expires_at: nil}}

    test "closes in on a player at its snared pace, not its run speed" do
      free = creature() |> fight(fn _ -> 30.0 end, 1_000) |> List.last()
      snared = creature(%{auras: @snare}) |> fight(fn _ -> 30.0 end, 1_000) |> List.last()

      free_run = free.creature
      snared_run = snared.creature
      assert free_run > 5.0, "the free creature did not run: #{free_run} m"
      assert snared_run < free_run * 0.8, "the snare did not slow the chase: #{snared_run} m vs #{free_run} m"
      # The snared creature still reaches its target (the snare slows, it does not stop it).
      arrived = creature(%{auras: @snare}) |> fight(fn _ -> 30.0 end, 6_000) |> List.last()
      assert arrived.gap <= @reach
    end

    test "a slowed leg does not outlast the snare when the player stands still" do
      # The creature runs at its snared pace toward a still player; the Snare then ends. The next leg must
      # be planned at the full run speed, not kept at the snared one until it arrives (a leg that
      # outlasts its Snare keeps the slow pace for seconds with a still target).
      c = creature(%{auras: @snare})
      c = %{c | ai: AI.enter_combat(c.ai, @player)} |> CreatureCombat.entered_combat({0.0, 0.0, 0.0})
      target = %{@player => player_at({30.0, 0.0, 0.0})}

      c =
        Enum.reduce(0..4, c, fn n, c ->
          {c, _} = CreatureCombat.tick(c, target, 1_000_000 + n * @tick_ms)
          c
        end)

      assert is_map(c.move), "it has no leg while the player stands in its chase"
      assert leg_speed(c.move) < 7.0, "the leg is not at the snared pace before the Snare ends"

      c = %{c | auras: %{}}
      {c, _} = CreatureCombat.tick(c, target, 1_000_000 + 5 * @tick_ms)

      assert leg_speed(c.move) > 9.0,
             "the leg planned under the Snare outlasted it: #{leg_speed(c.move)} m/s after it ended"
    end

    defp leg_speed(%{from: {fx, _, _}, to: {tx, _, _}, started_at: s, arrives_at: a}),
      do: abs(tx - fx) / ((a - s) / 1000)

    test "keeps pace with a fleeing player only at its snared speed" do
      # The player walks away at 8.75 m/s from inside reach; a free creature keeps pace, a snared one falls behind.
      flee = fn t -> 6.0 + @run * t end
      free = creature() |> fight(flee, 3_000) |> List.last()
      snared = creature(%{auras: @snare}) |> fight(flee, 3_000) |> List.last()

      assert snared.gap - free.gap > 2.0,
             "the snared creature kept pace: gap #{snared.gap} m vs free #{free.gap} m"
    end
  end

  describe "a target that jumps" do
    # Fight a player at `path.(t) = {x, y}` (on the x axis), sampling the creature's height every
    # 50 ms between ticks as a client draws it, and the end of each leg it is given.
    defp fight_heights(c, path, ms) do
      c = %{c | ai: AI.enter_combat(c.ai, @player)} |> CreatureCombat.entered_combat({0.0, 0.0, 0.0})

      {steps, _c} =
        Enum.flat_map_reduce(0..div(ms, @tick_ms), c, fn n, c ->
          now = 1_000_000 + n * @tick_ms
          {px, py} = path.(n * @tick_ms / 1000)
          {c, _casts} = CreatureCombat.tick(c, %{@player => player_at({px / 1, py / 1, 0.0})}, now)
          leg_end = with %{to: {_, y, _}} <- Map.get(c, :move), do: y

          drawn =
            for dt <- 0..(@tick_ms - 50)//50 do
              {cx, cy, _} = CreatureCombat.current_position(c, now + dt)
              %{t: (n * @tick_ms + dt) / 1000, x: cx, y: cy, leg_end: leg_end, player: {px, py}}
            end

          {drawn, c}
        end)

      steps
    end

    # A jump every 1.25 s, 2 m high, 0.75 s in the air.
    defp hop(t) do
      phase = :math.fmod(t, 1.25)
      if phase < 0.75, do: 2.0 * (1.0 - :math.pow(phase / 0.375 - 1.0, 2)), else: 0.0
    end

    test "it stays on the ground under a player who kites away jumping" do
      steps = creature() |> fight_heights(fn t -> {6.0 + @run * t, hop(t)} end, 5_000)

      assert List.last(steps).x > 20.0, "the creature did not follow the player"

      for s <- steps do
        assert abs(s.y) < 0.01, "at #{s.t} s the creature was #{s.y} m off the ground (player at #{inspect(s.player)})"
        assert s.leg_end == nil or abs(s.leg_end) < 0.01, "at #{s.t} s its leg ended #{s.leg_end} m off the ground"
      end
    end

    test "it stays on the ground under a player who jumps in place" do
      steps = creature() |> fight_heights(fn t -> {20.0, hop(t)} end, 5_000)

      for s <- steps do
        assert abs(s.y) < 0.01, "at #{s.t} s the creature was #{s.y} m off the ground"
        assert s.leg_end == nil or abs(s.leg_end) < 0.01, "at #{s.t} s its leg ended #{s.leg_end} m off the ground"
      end
    end

    test "it follows a player who jumps up onto a ledge" do
      # A 2 m ledge from x 15: the player jumps up onto it (a rise no slope makes) and runs on along it.
      path = fn t ->
        x = 6.0 + @run * t
        {x, if(x >= 15.0, do: 2.0, else: 0.0)}
      end

      final = creature() |> fight_heights(path, 5_000) |> List.last()
      assert final.x > 15.0
      assert abs(final.y - 2.0) < 0.5, "the creature at x #{final.x} is at #{final.y} m, the ledge at 2 m"
    end

    test "it still climbs after a player who runs up a slope" do
      # 1 m up for every 4 along.
      path = fn t ->
        x = 6.0 + @run * t
        {x, x / 4}
      end

      steps = creature() |> fight_heights(path, 4_000)

      final = List.last(steps)
      assert abs(final.y - final.x / 4) < 1.0, "the creature at x #{final.x} is at #{final.y} m, the slope at #{final.x / 4} m"
    end
  end
end
