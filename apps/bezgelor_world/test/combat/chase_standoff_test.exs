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
end
