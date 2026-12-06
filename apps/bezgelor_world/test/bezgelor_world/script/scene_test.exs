defmodule BezgelorWorld.Script.SceneTest do
  use ExUnit.Case, async: true

  @moduletag :no_client_data

  alias BezgelorWorld.Script.{Scene, ScenePlayer}

  @unit %{
    "name" => "Camera",
    "creature_id" => 1,
    "keys" => [
      %{"at_ms" => 0, "position" => [0.0, 10.0, 0.0], "look" => [0.0, 0.0, -10.0]},
      %{"at_ms" => 1000, "position" => [0.0, 10.0, 0.0], "look" => [0.0, 0.0, -10.0]},
      %{"at_ms" => 2000, "position" => [10.0, 0.0, 0.0], "look" => [10.0, 0.0, 10.0]}
    ],
    "events" => [%{"at_ms" => 500, "spell4_id" => 7}, %{"at_ms" => 2500, "say" => 9}]
  }
  @scene %{
    "units" => [@unit],
    "players" => %{"events" => [%{"at_ms" => 2800, "spell4_id" => 8}]},
    "end_ms" => 3000
  }

  test "a unit holds, then moves and turns between two keys in one motion" do
    assert Scene.pose(@unit, 500) == {{0.0, 10.0, 0.0}, {0.0, 0.0, -10.0}}
    assert Scene.pose(@unit, 1500) == {{5.0, 5.0, 0.0}, {5.0, 0.0, 0.0}}
    assert Scene.pose(@unit, 9000) == {{10.0, 0.0, 0.0}, {10.0, 0.0, 10.0}}

    # (the hold is no motion; the glide is one, and from the middle of it when the scene is put there)
    assert Scene.motions(@unit, 0) == [{1, 1000, 2000}]
    assert Scene.motions(@unit, 1500) == [{1, 1500, 2000}]
    assert Scene.motions(@unit, 2000) == []
    assert Scene.events(@scene, 0) == [{0, 500, {:spell, 7}}, {1, 2500, {:say, 9}}]
    assert Scene.events(@scene, :players) == [{0, 2800, {:spell, 8}}]
    assert Scene.owners(@scene) == [0, :players]
    assert Scene.end_ms(@scene) == 3000
  end

  test "the samples of a motion are 100 ms of real time apart at the rate" do
    samples = Scene.samples(@unit, 1000, 2000, 1.0)
    assert length(samples) == 11
    assert hd(samples) == {0, {0.0, 10.0, 0.0}, {0.0, 0.0, -10.0}}
    assert List.last(samples) == {1000, {10.0, 0.0, 0.0}, {10.0, 0.0, 10.0}}
    # (at half speed it takes twice as long)
    assert {2000, _, _} = List.last(Scene.samples(@unit, 1000, 2000, 0.5))
    assert length(Scene.samples(@unit, 1000, 2000, 0.5)) == 21
  end

  test "the tuning paths read and change a key, an event and the end of the scene" do
    assert Scene.get(@scene, "u0.key2.x") == {:ok, 10.0}
    assert Scene.get(@scene, "u0.key2.lz") == {:ok, 10.0}
    assert Scene.get(@scene, "u0.ev0") == {:ok, 500}
    assert Scene.get(@scene, "u0.ev0.spell") == {:ok, 7}
    assert Scene.get(@scene, "p.ev0") == {:ok, 2800}
    assert Scene.get(@scene, "end_ms") == {:ok, 3000}
    assert Scene.get(@scene, "u0.key9.x") == :error
    assert Scene.get(@scene, "u3.key0.x") == :error
    assert Scene.get(@scene, "u0.ev1.spell") == :error, "a line has no spell"
    assert Scene.get(@scene, "nothing") == :error

    {:ok, scene} = Scene.put(@scene, "u0.key2.y", 2.345)
    assert Scene.get(scene, "u0.key2.y") == {:ok, 2.35}
    {:ok, scene} = Scene.put(scene, "end_ms", 4000.4)
    assert scene["end_ms"] == 4000
    {:ok, scene} = Scene.put(scene, "p.ev0.spell", 11.0)
    {:ok, scene} = Scene.put(scene, "p.ev0", 3100.2)
    assert Scene.events(scene, :players) == [{0, 3100, {:spell, 11}}]
    # (a key moved past another keeps the keys in order of time)
    {:ok, scene} = Scene.put(scene, "u0.key1.at", 2500)
    assert Enum.map(hd(scene["units"])["keys"], & &1["at_ms"]) == [0, 2000, 2500]
    assert Scene.put(@scene, "u0.key2.w", 1) == :error
  end

  test "keys and events are added and deleted; a key is put where a tester stands" do
    {:ok, scene} = Scene.add_key(@scene, 0, 1500)

    assert Enum.at(hd(scene["units"])["keys"], 2) == %{
             "at_ms" => 1500,
             "position" => [5.0, 5.0, 0.0],
             "look" => [5.0, 0.0, 0.0]
           }

    {:ok, scene} = Scene.delete_key(scene, 0, 2)
    assert scene == @scene
    {:ok, scene} = Scene.add_event(@scene, 0, 1200.3, 12)

    assert Scene.events(scene, 0) == [
             {0, 500, {:spell, 7}},
             {1, 2500, {:say, 9}},
             {2, 1200, {:spell, 12}}
           ]

    {:ok, scene} = Scene.delete_event(scene, 0, 2)
    assert scene == @scene
    {:ok, scene} = Scene.add_event(%{"units" => [@unit]}, :players, 100, 12)
    assert Scene.events(scene, :players) == [{0, 100, {:spell, 12}}]
    assert Scene.add_event(@scene, 4, 100, 12) == :error
    assert Scene.delete_event(@scene, :players, 3) == :error
    {:ok, scene} = Scene.put_point(@scene, "u0.key2", "look", {1.0, 2.0, 3.004})
    assert Scene.pose(hd(scene["units"]), 2000) == {{10.0, 0.0, 0.0}, {1.0, 2.0, 3.0}}
    assert Scene.put_point(@scene, "u0.key7", "pos", {1.0, 2.0, 3.0}) == :error
    assert Scene.delete_key(%{"units" => [%{"keys" => [hd(@unit["keys"])]}]}, 0, 0) == :error
    assert "u0.key2 at 2000 pos 10.0, 0.0, 0.0 look 10.0, 0.0, 10.0" in Scene.describe(@scene)
    assert "u0.ev1 at 2500 says text 9" in Scene.describe(@scene)
    assert "p.ev0 at 2800 spell 8" in Scene.describe(@scene)
    assert Scene.owner("u3") == 3 and Scene.owner("p") == :players and Scene.owner("x") == nil
  end

  test "a key that faces its travel looks along the line to the next key, and turns from line to line" do
    key = fn at, x, z -> %{"at_ms" => at, "position" => [x, 5.0, z], "look" => [x, 5.0, z - 1.0]} end
    scene = %{"end_ms" => 3000, "units" => [%{"creature_id" => 1, "keys" => [key.(0, 0.0, 0.0), key.(1000, 20.0, 0.0), key.(2000, 20.0, 20.0)]}]}

    {:ok, scene} = Scene.put_ahead(scene, 0, 0, true)
    {:ok, scene} = Scene.put_ahead(scene, 0, 1, true)
    {:ok, scene} = Scene.put_ahead(scene, 0, 2, true)
    [unit] = Scene.units(scene)

    # (along +X at the start, along +Z at the corner and at the end, where it keeps the line it came by)
    assert Scene.pose(unit, 0) == {{0.0, 5.0, 0.0}, {10.0, 5.0, 0.0}}
    assert Scene.pose(unit, 1000) == {{20.0, 5.0, 0.0}, {20.0, 5.0, 10.0}}
    assert Scene.pose(unit, 3000) == {{20.0, 5.0, 20.0}, {20.0, 5.0, 30.0}}
    # (half way along the first line the heading is half way between the two lines)
    assert Scene.pose(unit, 500) == {{10.0, 5.0, 0.0}, {15.0, 5.0, 5.0}}
    assert Enum.any?(Scene.describe(scene), &(&1 =~ "u0.key1 at 1000" and &1 =~ "faces its travel"))

    {:ok, scene} = Scene.put_ahead(scene, 0, 1, false)
    assert Scene.pose(hd(Scene.units(scene)), 1000) == {{20.0, 5.0, 0.0}, {20.0, 5.0, -1.0}}
    assert :error = Scene.put_ahead(scene, 0, 9, true)
  end

  test "an animation is an event of a unit; a still unit is carried through its motions" do
    key = fn at, x -> %{"at_ms" => at, "position" => [x, 0.0, 0.0], "look" => [x, 0.0, -5.0]} end
    scene = %{"end_ms" => 2000, "units" => [%{"creature_id" => 1, "still" => true, "keys" => [key.(0, 0.0), key.(1000, 10.0)]}]}

    {:ok, scene} = Scene.add_event(scene, 0, 400, {:emote, 35})
    assert [{0, 400, {:emote, 35}}] = Scene.events(scene, 0)
    assert "u0.ev0 at 400 emote 35" in Scene.describe(scene)

    {actions, play} = ScenePlayer.start(ScenePlayer.new(), scene, 0)
    assert {:timer, {:scene, :event, 0, 0}, 400} in actions
    assert {[{:emote, {:spawned, {:scene_unit, 0}}, 35}], play} = ScenePlayer.timer({:scene, :event, 0, 0}, play, scene, 400)
    {:ok, held} = Scene.add_event(scene, 0, 800, {:stance, 75})
    {_, held_play} = ScenePlayer.start(ScenePlayer.new(), held, 0)
    assert {[{:stand_state, {:spawned, {:scene_unit, 0}}, 3}, {:stand_state, {:spawned, {:scene_unit, 0}}, 7, 75}], _} = ScenePlayer.timer({:scene, :event, 0, 1}, held_play, held, 800)
    assert {[{:pose, {:spawned, {:scene_unit, 0}}, [_, _ | _], :still}], _} = ScenePlayer.timer({:scene, :glide, 0, 0}, play, scene, 0)
  end

  test "the scene's mark: a real run tells the script at it; it is tuned as the end is" do
    key = %{"at_ms" => 0, "position" => [0.0, 0.0, 0.0], "look" => [0.0, 0.0, -5.0]}
    scene = %{"end_ms" => 2000, "mark_ms" => 800, "units" => [%{"creature_id" => 1, "keys" => [key]}]}

    {actions, play} = ScenePlayer.start(ScenePlayer.new(), scene, 0)
    assert {:timer, {:scene, :mark}, 800} in actions
    assert {:mark, ^play} = ScenePlayer.timer({:scene, :mark}, play, scene, 800)

    assert {:ok, 800} = Scene.get(scene, "mark_ms")
    {:ok, later} = Scene.put(scene, "mark_ms", 1200)
    assert later["mark_ms"] == 1200
    assert "mark_ms 1200" in Scene.describe(later)
    # (at or after the end there is no cue for it: the script acts at the end)
    {actions, _} = ScenePlayer.start(ScenePlayer.new(), %{scene | "mark_ms" => 2000}, 0)
    refute Enum.any?(actions, &match?({:timer, {:scene, :mark}, _}, &1))
  end

  test "a smooth unit goes through its keys on a curve; a hold ends the curve; a key that faces its travel looks along it" do
    key = fn at, x, z -> %{"at_ms" => at, "position" => [x, 5.0, z], "look" => [x, 5.0, z - 1.0], "ahead" => true} end
    keys = [key.(0, 0.0, 0.0), key.(1000, 0.0, 0.0), key.(2000, 10.0, 0.0), key.(3000, 10.0, 10.0), key.(4000, 0.0, 10.0)]
    unit = %{"creature_id" => 1, "smooth" => true, "keys" => keys}
    near = fn {a, b, c}, {x, y, z} -> abs(a - x) < 0.001 and abs(b - y) < 0.001 and abs(c - z) < 0.001 end

    # It is at every key at the key's time, and stands still through the hold.
    for k <- keys, do: assert(near.(elem(Scene.pose(unit, k["at_ms"]), 0), List.to_tuple(k["position"])))
    assert near.(elem(Scene.pose(unit, 500), 0), {0.0, 5.0, 0.0})

    # Between keys it leaves the straight line (the corner at 10, 0 is rounded: past x = 10 on the way out of it).
    {{x, _, z}, _} = Scene.pose(unit, 2500)
    assert x > 10.2 and z > 3.0 and z < 7.0

    # Velocity is continuous across a key (the same step just before and just after it), as a straight path's is not.
    step = fn t -> {{x1, _, z1}, _} = Scene.pose(unit, t); {{x2, _, z2}, _} = Scene.pose(unit, t + 1); {x2 - x1, z2 - z1} end
    {ax, az} = step.(1998)
    {bx, bz} = step.(2001)
    assert abs(ax - bx) < 0.001 and abs(az - bz) < 0.001

    # A key that faces its travel looks along the curve: at the rounded corner neither along +X nor along +Z.
    {{px, _, pz}, {lx, _, lz}} = Scene.pose(unit, 2000)
    assert lx - px > 1.0 and lz - pz > 1.0

    # A wall (three points of its plane) is not crossed: the bulge past x = 10 is held 0.5 m inside a wall at x = 10.
    walled = Map.merge(unit, %{"walls" => [[[10.0, 0.0, 0.0], [10.0, 0.0, 5.0], [10.0, 3.0, 0.0]]], "wall_margin_m" => 0.5})
    for t <- 1000..4000//50, do: assert(elem(elem(Scene.pose(walled, t), 0), 0) <= 9.5 + 1.0e-6)

    # Without `smooth` the same keys are straight lines.
    assert near.(elem(Scene.pose(Map.delete(unit, "smooth"), 2500), 0), {10.0, 5.0, 5.0})
  end

  test "a section of the scene is moved as one" do
    scene = Scene.shift(@scene, 400, 2600, 500, [0, :players, :end])
    assert Enum.map(hd(scene["units"])["keys"], & &1["at_ms"]) == [0, 1500, 2500]
    assert Scene.events(scene, 0) == [{0, 1000, {:spell, 7}}, {1, 3000, {:say, 9}}]
    assert Scene.events(scene, :players) == [{0, 2800, {:spell, 8}}], "outside the section"
    assert scene["end_ms"] == 3000
    # (only the owners named; never before the start; the end with them when it is in the section)
    assert Scene.shift(@scene, 0, 9000, -700, [:players, :end]) ==
             %{
               @scene
               | "players" => %{"events" => [%{"at_ms" => 2100, "spell4_id" => 8}]},
                 "end_ms" => 2300
             }

    assert Enum.map(hd(Scene.shift(@scene, 0, 1000, -700, [0])["units"])["keys"], & &1["at_ms"]) ==
             [0, 300, 2000]

    {_, play} =
      ScenePlayer.command(~w(shift 400 2600 500 u0,end), %{}, ScenePlayer.new(), @scene, 0, [])

    assert Scene.get(ScenePlayer.scene(play, @scene), "u0.key1.at") == {:ok, 1500}
    {_, play} = ScenePlayer.command(~w(shift 0 99999 100), %{}, ScenePlayer.new(), @scene, 0, [])
    assert ScenePlayer.scene(play, @scene)["end_ms"] == 3100
  end

  describe "ScenePlayer" do
    test "a real run spawns the units, times every motion, event and the end, and ends for the script" do
      {actions, play} = ScenePlayer.start(ScenePlayer.new(), @scene, 1_000)
      assert ScenePlayer.real?(play)

      assert [{:spawn, 1, position, tag: {:scene_unit, 0}, yaw: yaw, birth: true}] =
               Enum.filter(actions, &(elem(&1, 0) == :spawn))

      assert position == {0.0, 10.0, 0.0} and yaw == 0.0

      assert {:pose, {:spawned, {:scene_unit, 0}}, [{0, {0.0, 10.0, 0.0}, {0.0, 0.0, -10.0}}]} in actions

      for timer <- [
            {{:scene, :glide, 0, 1}, 1000},
            {{:scene, :event, 0, 0}, 500},
            {{:scene, :event, 0, 1}, 2500},
            {{:scene, :event, :players, 0}, 2800},
            {{:scene, :end}, 3000}
          ],
          do: assert({:timer, elem(timer, 0), elem(timer, 1)} in actions)

      # (the motion: one pose action through its samples; the events; the end)
      assert {[{:pose, {:spawned, {:scene_unit, 0}}, samples}], ^play} =
               ScenePlayer.timer({:scene, :glide, 0, 1}, play, @scene, 2_000)

      assert length(samples) == 11

      assert {[{:cast, {:spawned, {:scene_unit, 0}}, 7, :self}], ^play} =
               ScenePlayer.timer({:scene, :event, 0, 0}, play, @scene, 1_500)

      assert {[{:visual, :players, 8}], ^play} =
               ScenePlayer.timer({:scene, :event, :players, 0}, play, @scene, 3_800)

      assert ScenePlayer.timer({:scene, :event, 0, 9}, play, @scene, 1_500) == nil
      assert ScenePlayer.timer(:other, play, @scene, 1_500) == nil
      # (a tester cannot wind a real run)
      assert {[], ^play} = ScenePlayer.command(~w(seek 0), %{}, play, @scene, 1_500, [])

      assert {:ended, [{:despawn, {:spawned, {:scene_unit, 0}}}], ended} =
               ScenePlayer.timer({:scene, :end}, play, @scene, 4_000)

      refute ScenePlayer.real?(ended)
      assert ScenePlayer.timer({:scene, :glide, 0, 1}, ended, @scene, 4_100) == nil
    end

    test "a preview is put anywhere, played slowly and changed; at its end it stops and ends nothing" do
      {actions, play} =
        ScenePlayer.command(~w(seek 1500), %{gm: 5}, ScenePlayer.new(), @scene, 0, [])

      assert {:pose, {:spawned, {:scene_unit, 0}}, [{0, {5.0, 5.0, 0.0}, {5.0, 0.0, 0.0}}]} in actions

      assert Enum.any?(actions, &match?({:spawn, 1, _, _}, &1))
      refute Enum.any?(actions, &match?({:timer, _, _}, &1))
      assert {:packet, 5, %{text: "[scene] At 1500 ms."}} = List.last(actions)
      refute ScenePlayer.real?(play)

      {_, play} = ScenePlayer.command(~w(rate 0.5), %{}, play, @scene, 0, [])
      {actions, play} = ScenePlayer.command(~w(play), %{}, play, @scene, 0, [])
      refute Enum.any?(actions, &match?({:spawn, _, _, _}, &1)), "the units are there already"
      assert {:timer, {:scene, :glide, 0, 1}, 1} in actions
      assert {:timer, {:scene, :event, 0, 1}, 2000} in actions
      assert {:timer, {:scene, :end}, 3000} in actions
      # (a line has one speed: not said at half speed)
      assert {[], ^play} = ScenePlayer.timer({:scene, :event, 0, 1}, play, @scene, 2_000)

      # A change while it plays: the scene is the tester's from then on, and plays on with it.
      {actions, play} = ScenePlayer.command(~w(set end_ms 5000), %{}, play, @scene, 1_000, [])
      assert ScenePlayer.scene(play, @scene)["end_ms"] == 5000
      assert {:timer, {:scene, :end}, 6000} in actions

      assert {[], stopped} =
               ScenePlayer.timer({:scene, :end}, play, ScenePlayer.scene(play, @scene), 7_000)

      assert stopped.clock.playing == false

      # The add-on's form: the state in lines, and the last message.
      {actions, _} =
        ScenePlayer.command(~w(ui nudge u0.key2.x 1), %{gm: 5}, stopped, @scene, 7_000, [])

      texts = for {:packet, 5, %{text: text}} <- actions, do: text
      assert "[scene:clock] 5000 0.5 0 5000 -1" in texts

      assert "[scene:unit] 0 Camera 0,0.0,10.0,0.0,0.0,0.0,-10.0,0;1000,0.0,10.0,0.0,0.0,0.0,-10.0,0;2000,11.0,0.0,0.0,10.0,0.0,10.0,0 500,s,7;2500,t,9" in texts

      assert "[scene:players] 2800,s,8" in texts
      assert "[scene:msg] u0.key2.x = 11.0" in texts
      refute Enum.any?(texts, &String.starts_with?(&1, "[scene] "))

      # A visual effect with no spell (`v<id>`): tried on a unit and the players, added, changed and read back.
      {actions, _} = ScenePlayer.command(~w(try u0 v20331), %{}, stopped, @scene, 7_000, [])
      assert {:visual_effect, {:spawned, {:scene_unit, 0}}, 20_331} in actions
      {actions, _} = ScenePlayer.command(~w(try p v22169), %{}, stopped, @scene, 7_000, [])
      assert {:visual_effect, :players, 22_169} in actions
      # (a tried visual that lasts, a sky, is ended by `clear`)
      {_, tried_sky} = ScenePlayer.command(~w(try p v46586), %{}, stopped, @scene, 7_000, [])
      {actions, _} = ScenePlayer.command(~w(clear), %{}, tried_sky, @scene, 7_000, [])
      assert {:visual_effect_end, :players, 46_586} in actions

      {_, with_visual} =
        ScenePlayer.command(~w(addev p 2900 v22169), %{}, stopped, @scene, 7_000, [])

      {actions, with_visual} =
        ScenePlayer.command(
          ~w(ui set p.ev1.spell 31382),
          %{gm: 5},
          with_visual,
          @scene,
          7_000,
          []
        )

      assert Enum.any?(
               actions,
               &match?({:packet, 5, %{text: "[scene:players] 2800,s,8;2900,v,31382"}}, &1)
             )

      assert Scene.events(ScenePlayer.scene(with_visual, @scene), :players) == [
               {0, 2800, {:spell, 8}},
               {1, 2900, {:visual, 31_382}}
             ]

      assert "p.ev1 at 2900 visual effect 31382" in Scene.describe(
               ScenePlayer.scene(with_visual, @scene)
             )

      {actions, _} =
        ScenePlayer.timer(
          {:scene, :event, :players, 1},
          %{with_visual | clock: %{with_visual.clock | playing: true}},
          ScenePlayer.scene(with_visual, @scene),
          7_000
        )

      assert actions == [{:visual_effect, :players, 31_382}]

      # A fade to black (`f0`; `f1` back in) is the players' only; the scene's end and `clear` lift it.
      {_, faded} = ScenePlayer.command(~w(addev p 2700 f0), %{}, stopped, @scene, 7_000, [])

      assert Scene.events(ScenePlayer.scene(faded, @scene), :players) ==
               [{0, 2800, {:spell, 8}}, {1, 2700, {:fade, 0}}]

      assert ScenePlayer.screens_off(ScenePlayer.scene(faded, @scene)) == [{:fade_end, :players}]
      {actions, _} = ScenePlayer.command(~w(try p f0), %{}, stopped, @scene, 7_000, [])
      assert {:fade, :players} in actions
      {actions, _} = ScenePlayer.command(~w(try p f1), %{}, stopped, @scene, 7_000, [])
      assert {:fade_end, :players} in actions
      {actions, _} = ScenePlayer.command(~w(clear), %{}, stopped, @scene, 7_000, [])
      assert {:fade_end, :players} in actions
      {actions, _} = ScenePlayer.command(~w(try p e2), %{}, stopped, @scene, 7_000, [])
      assert {:screen_effect, :players, 2} in actions
      # (it stays until the scene's end or `clear`: a preview's end takes the scene's own off)
      {_, screened} = ScenePlayer.command(~w(addev p 2900 e2), %{}, stopped, @scene, 7_000, [])
      screen_scene = ScenePlayer.scene(screened, @scene)
      assert ScenePlayer.screens_off(screen_scene) == [{:screen_effect_end, :players, 2}]
      {actions, _} = ScenePlayer.timer({:scene, :end}, screened, screen_scene, 7_000)
      assert actions == [{:screen_effect_end, :players, 2}]
      {actions, _} = ScenePlayer.command(~w(clear), %{}, stopped, @scene, 7_000, [])
      assert {:screen_effect_end, :players, 19} in actions
      {actions, _} = ScenePlayer.command(~w(try u0 f0), %{}, stopped, @scene, 7_000, [])
      refute Enum.any?(actions, &match?({:fade, _}, &1))

      # A tried effect that stays on the players is taken off with the scene's own.
      {_, tried} = ScenePlayer.command(~w(try p 99), %{}, stopped, @scene, 7_000, [])
      {actions, _} = ScenePlayer.command(~w(clear), %{}, tried, @scene, 7_000, [])
      for spell <- [7, 8, 99], do: assert({:remove_aura, :players, spell} in actions)

      assert {[{:remove_aura, :players, 12}], _} =
               ScenePlayer.command(~w(clear 12), %{}, stopped, @scene, 7_000, [])

      {actions, play} = ScenePlayer.command(~w(stop), %{}, stopped, @scene, 7_000, [])
      assert {:despawn, {:spawned, {:scene_unit, 0}}} in actions
      assert play.staged == false
    end
  end
end
