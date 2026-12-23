defmodule BezgelorWorld.CinematicTest do
  @moduledoc """
  The NexusForever cinematics, ported: packet order as NF `CinematicBase.StartPlayback`,
  ids in the cinematic range, faction and race choices, and (with the client
  oracle) every packet of every cinematic accepted by the client's parser.
  """
  use ExUnit.Case, async: true

  alias BezgelorProtocol.ClientOracle
  alias BezgelorProtocol.Packets.World

  alias BezgelorWorld.Cinematic

  alias BezgelorWorld.Cinematic.{
    CalidorsAugmentation,
    CrimsonIsleOnCreate,
    ElderootAwakens,
    ElderootBurns,
    EverstarGroveOnCreate,
    LevianBayOnCreate,
    NorthernWildsOnCreate,
    NoviceTutorialCombatProjector,
    NoviceTutorialOnEnter,
    OpeningDoorsGenesis,
    OpeningDoorsRescue
  }

  @cinematics [
    NorthernWildsOnCreate,
    EverstarGroveOnCreate,
    CrimsonIsleOnCreate,
    LevianBayOnCreate,
    NoviceTutorialOnEnter,
    NoviceTutorialCombatProjector,
    ElderootAwakens,
    ElderootBurns,
    OpeningDoorsGenesis,
    OpeningDoorsRescue,
    CalidorsAugmentation
  ]
  @exile %{guid: 0x2000_0042, position: {4100.0, -660.0, -5140.0}, faction: 167, race: 1}
  @dominion %{guid: 0x2000_0043, position: {40.0, -852.0, -530.0}, faction: 166, race: 4}

  defp packets(module, viewer), do: Cinematic.packets(module.build(viewer), viewer)

  test "every cinematic starts with ServerCinematicNotify and ends with the closing notify and Complete" do
    for module <- @cinematics do
      cinematic = module.build(@exile)
      packets = Cinematic.packets(cinematic, @exile)

      assert [%World.ServerCinematicNotify{flags: 7, cancel_mode: 2} = start | _] = packets
      assert start.delay == cinematic.duration
      assert start.cinematic_id == cinematic.cinematic_id

      assert [
               %World.ServerCinematicNotify{flags: 0, cancel_mode: 0, cinematic_id: 0} = close,
               %World.ServerCinematicComplete{}
             ] =
               Enum.take(packets, -2)

      assert close.delay == cinematic.duration
    end
  end

  test "Northern Wilds: NF's order (start transition, actors, player view, texts, camera, scale, keyframes)" do
    packets = packets(NorthernWildsOnCreate, @exile)
    kinds = Enum.map(packets, & &1.__struct__)

    assert kinds == [
             World.ServerCinematicNotify,
             World.ServerCinematicCamera,
             World.ServerCinematicActorAdd,
             World.ServerCinematicActorAngle,
             World.ServerCinematicVisualEffectAdd,
             World.ServerCinematicVisualEffectAdd,
             World.ServerCinematicActorAdd,
             World.ServerCinematicActorAngle,
             World.ServerCinematicStart,
             World.ServerCinematicActorVisibility,
             World.ServerCinematicText,
             World.ServerCinematicText,
             World.ServerCinematicText,
             World.ServerCinematicText,
             World.ServerCinematicCameraSpline,
             World.ServerCinematicCameraTransition,
             World.ServerCinematicScaleTransition,
             World.ServerCinematicVisualEffectAdd,
             World.ServerCinematicVisualEffectAdd,
             World.ServerCinematicVisualEffectAdd,
             World.ServerCinematicVisualEffectAdd,
             World.ServerCinematicVisualEffectAdd,
             World.ServerCinematicNotify,
             World.ServerCinematicComplete
           ]

    [_, _, %World.ServerCinematicActorAdd{unit_id: pod_actor, creature2_id: 13_562} | _] = packets
    assert pod_actor >= 0x4000_0000

    # The actor's visual effects play on it; the keyframes on the player.
    effects =
      for %World.ServerCinematicVisualEffectAdd{} = e <- packets,
          do: {e.visual_effect_id, e.unit_id}

    assert {7913, pod_actor} in effects
    assert {8345, @exile.guid} in effects

    assert [%{localized_text_id: 578_135, delay: 2900}, %{localized_text_id: 0, delay: 5700} | _] =
             for(%World.ServerCinematicText{} = t <- packets, do: t)
  end

  test "Northern Wilds: the drop pod the player can see gets its visual effect" do
    viewer = Map.put(@exile, :visible_creature, fn 13_649 -> 0x1000_0777 end)

    effects =
      for %World.ServerCinematicVisualEffectAdd{} = e <- packets(NorthernWildsOnCreate, viewer),
          do: {e.visual_effect_id, e.unit_id}

    assert {7913, 0x1000_0777} in effects
  end

  test "Everstar Grove: the player rides the ship (platform, 022B, transition position)" do
    packets = packets(EverstarGroveOnCreate, @exile)

    [%World.ServerCinematicActorAdd{unit_id: ship}] =
      for %World.ServerCinematicActorAdd{creature2_id: 48_242} = a <- packets, do: a

    [%World.ServerCinematicActorAdd{unit_id: player_actor}] =
      for %World.ServerCinematicActorAdd{creature2_id: 0} = a <- packets, do: a

    assert %World.ServerCinematicPlatformAdd{
             actor_unit_id: ^player_actor,
             platform_unit_id: ^ship,
             attachment_id: 23
           } =
             Enum.find(packets, &match?(%World.ServerCinematicPlatformAdd{}, &1))

    assert %World.ServerCinematicTransitionPosition{position: {4100.0, -660.0, -5140.0}} =
             Enum.find(packets, &match?(%World.ServerCinematicTransitionPosition{}, &1))

    assert Enum.any?(packets, &match?(%World.ServerCinematic022B{}, &1))
    # The second camera's spline starts at 4133 ms (see the moduledoc).
    assert %World.ServerCinematicCameraSpline{spline_id: 10_823, delay: 4133, spline_mode: 0} =
             Enum.find(
               packets,
               &match?(%World.ServerCinematicCameraSpline{spline_id: 10_823}, &1)
             )
  end

  test "Novice tutorial: Dorian for Exiles, Artemis for the Dominion; seat by race; holo flicker" do
    exile = packets(NoviceTutorialOnEnter, @exile)
    dominion = packets(NoviceTutorialOnEnter, @dominion)

    creatures = fn ps -> for %World.ServerCinematicActorAdd{creature2_id: id} <- ps, do: id end
    assert 73_427 in creatures.(exile) and 73_446 in creatures.(exile)
    assert 73_484 in creatures.(dominion) and 73_584 in creatures.(dominion)

    assert %{attachment_id: 69} =
             Enum.find(exile, &match?(%World.ServerCinematicPlatformAdd{}, &1))

    assert %{attachment_id: 24} =
             Enum.find(dominion, &match?(%World.ServerCinematicPlatformAdd{}, &1))

    assert length(
             for %World.ServerCinematicActorVisibility{hide: _, unit_id: u} <- exile,
                 u != 0,
                 do: u
           ) == 5

    assert Enum.any?(
             exile,
             &match?(%World.ServerCinematicFlags{delay: 32_500, flags: 262_143}, &1)
           )

    assert Enum.any?(exile, &match?(%World.ServerCinematicVisualEffectEnd{delay: 16_100}, &1))
  end

  test "Combat projector: 10 s, the player on the camera actor at the simulation start, a white-out" do
    packets = packets(NoviceTutorialCombatProjector, @exile)
    assert [%World.ServerCinematicNotify{delay: 10_000} | _] = packets
    assert Enum.count(packets, &match?(%World.ServerCinematicActorAdd{}, &1)) == 24
    assert Enum.any?(packets, &match?(%World.ServerCinematicPlatformAdd{attachment_id: 71}, &1))
    assert Enum.any?(packets, &match?(%World.ServerCinematicCamera{delay: 8500, flags: 0}, &1))
    assert Enum.any?(packets, &match?(%World.ServerCinematicScaleTransition{type: 2}, &1))
  end

  test "Opening Doors keeps projectiles on cinematic actors and removes them before the end" do
    for {module, missiles} <- [
          {OpeningDoorsGenesis, List.duplicate(7775, 8)},
          {OpeningDoorsRescue, [8091]}
        ] do
      frames = packets(module, @exile)
      actors = for %World.ServerCinematicActorAdd{unit_id: id} <- frames, do: id
      beams = for %World.ServerCinematicMissileActorAdd{} = beam <- frames, do: beam
      assert Enum.map(beams, & &1.spell4_client_missile_id) == missiles

      assert Enum.any?(frames, &match?(%World.ServerCinematicCameraTransition{delay: 0}, &1))

      for beam <- beams do
        assert beam.from_unit_id in actors
        assert beam.to_unit_id in actors

        assert Enum.any?(frames, fn
                 %World.ServerCinematicMissileActorRemove{missile_actor_unit_id: id, delay: t} ->
                   id == beam.missile_actor_unit_id and beam.delay < t and
                     t < module.duration_ms()

                 _ ->
                   false
               end)
      end
    end
  end

  test "the Genesis camera sweeps over four pairs of beams before zooming in on Drusera" do
    viewer = %{@exile | position: {-0.27, -766.9, 214.45}}
    frames = packets(OpeningDoorsGenesis, viewer)

    assert [{17_287, 0}, {17_630, 14_967}] ==
             for(%World.ServerCinematicCameraSpline{} = c <- frames, do: {c.spline_id, c.delay})

    [guide] = for %World.ServerCinematicActorAdd{creature2_id: 53_808} = a <- frames, do: a
    [focus] = for %World.ServerCinematicActorAdd{creature2_id: 53_782} = a <- frames, do: a
    [player] = for %World.ServerCinematicActorAdd{creature2_id: 0} = a <- frames, do: a
    assert player.delay == 0 and player.create_flags == 0x7
    assert player.position == viewer.position
    assert player.unit_id != viewer.guid
    assert guide.position == {0.56, -766.907, 246.064}
    assert focus.position == {0.56, -758.407, 246.064}
    assert guide.delay == 12_000 and guide.create_flags == 0x6

    [angle] =
      for %World.ServerCinematicActorAngle{} = a <- frames,
          a.unit_id == player.unit_id,
          do: a

    {x, _, z} = viewer.position
    {cx, _, cz} = focus.position
    assert angle.delay == 0
    assert_in_delta angle.angle, :math.atan2(x - cx, z - cz), 0.0001

    charges =
      for %World.ServerCinematicVisualEffectAdd{visual_effect_id: id} <- frames,
          id in [24_154, 24_192, 24_193, 24_194, 24_195, 24_196],
          do: id

    assert length(Enum.uniq(charges)) == 6

    pedestals =
      for %World.ServerCinematicActorAdd{creature2_id: id, position: pos} <- frames,
          id in [56_291, 56_292, 56_294, 56_295, 56_296, 56_297],
          do: pos

    assert length(Enum.uniq(pedestals)) == 6

    for {x, y, z} <- pedestals do
      assert y == -761.824
      assert_in_delta :math.sqrt(x * x + (z - 244.734) * (z - 244.734)), 43.0, 0.8
    end

    beams = for %World.ServerCinematicMissileActorAdd{} = beam <- frames, do: beam

    assert Enum.frequencies_by(beams, & &1.delay) == %{
             9000 => 2,
             9500 => 2,
             10_000 => 2,
             10_500 => 2
           }

    for beam <- beams do
      assert beam.to_unit_id == focus.unit_id

      assert Enum.any?(frames, fn
               %World.ServerCinematicVisualEffectAdd{visual_effect_id: 36_823} = glow ->
                 glow.unit_id == beam.from_unit_id and glow.delay < beam.delay

               _ ->
                 false
             end)
    end
  end

  test "the Genesis fade removes the floating Drusera before showing the quest NPC" do
    npc = 0x1000_0044
    viewer = Map.put(@exile, :visible_creature, fn 48_318 -> npc end)
    frames = packets(OpeningDoorsGenesis, viewer)
    [guide] = for %World.ServerCinematicActorAdd{creature2_id: 53_808} = a <- frames, do: a
    [removal] = for %World.ServerCinematicActorRemove{} = m <- frames, do: m
    assert removal.unit_id == guide.unit_id

    assert [{hide, true}, {show, false}] =
             for(
               %World.ServerCinematicActorVisibility{unit_id: ^npc} = v <- frames,
               do: {v.delay, v.hide}
             )

    duration = OpeningDoorsGenesis.duration_ms()
    assert hide < guide.delay
    assert duration - 1000 <= removal.delay and removal.delay < show and show < duration
  end

  test "the rescue holds a low shot of the fallen player through Drusera's closing cast" do
    frames = packets(OpeningDoorsRescue, @exile)
    [fallen] = for %World.ServerCinematicActorAdd{creature2_id: 0} = a <- frames, do: a
    [healer] = for %World.ServerCinematicActorAdd{creature2_id: 56_894} = a <- frames, do: a
    assert OpeningDoorsRescue.duration_ms() == 20_000
    assert fallen.position == OpeningDoorsRescue.landing()
    assert fallen.position == {0.0, -152.117, -222.0}
    assert fallen.delay == 0 and fallen.create_flags == 0x7
    assert healer.delay == 3000 and healer.create_flags == 0x6

    [turn] =
      for %World.ServerCinematicActorAngle{} = a <- frames,
          a.unit_id == healer.unit_id,
          do: a

    assert turn.delay == healer.delay
    assert_in_delta turn.angle, :math.atan2(-0.55, 5.2), 0.0001

    [pose] =
      for %World.ServerCinematicVisualEffectAdd{visual_effect_id: 32_109} = p <- frames, do: p

    assert pose.unit_id == fallen.unit_id and pose.delay == 0 and pose.remove_on_camera_end

    assert [{0, false, {-4.3, -151.55, -224.45}}, {0, true, {0.0, -149.82, -219.0}}] ==
             for(
               %World.ServerCinematicCameraPosVel{} = c <- frames,
               do: {c.delay, c.target, c.position}
             )

    fires = for %World.ServerCinematicActorAdd{creature2_id: 48_922} = f <- frames, do: f.unit_id

    assert length(fires) == 2

    assert fires ==
             for(
               %World.ServerCinematicVisualEffectAdd{visual_effect_id: 24_127} = f <- frames,
               do: f.unit_id
             )

    [heal] = for %World.ServerCinematicMissileActorAdd{} = m <- frames, do: m
    assert heal.from_unit_id == healer.unit_id and heal.to_unit_id == fallen.unit_id
    assert heal.delay == 17_000 and heal.spell4_client_missile_id == 8091

    assert %World.ServerCinematicMissileActorRemove{
             delay: 19_000,
             missile_actor_unit_id: heal.missile_actor_unit_id
           } in frames

    refute Enum.any?(frames, &match?(%World.ServerCinematicTransitionPosition{}, &1))

    subtitles = for %World.ServerCinematicText{} = t <- frames, do: t
    ids = Enum.map(subtitles, & &1.localized_text_id)
    assert ids == [618_143, 0, 618_147, 0, 618_148, 0, 618_149, 0]
    assert List.last(subtitles).delay == heal.delay
  end

  test "ids are unique across cinematics" do
    ids =
      for module <- @cinematics,
          p <- packets(module, @exile),
          id <-
            (case p do
               %World.ServerCinematicActorAdd{unit_id: id} -> [id]
               %World.ServerCinematicVisualEffectAdd{visual_effect_unique_id: id} -> [id]
               _ -> []
             end),
          do: id

    assert Enum.all?(ids, &(&1 >= 0x4000_0000))

    assert length(ids) == length(Enum.uniq(ids))
  end

  @tag :client_oracle
  @tag timeout: 600_000
  test "every packet of every cinematic is accepted by the client" do
    for module <- @cinematics, viewer <- [@exile, @dominion], packet <- packets(module, viewer) do
      payload = ClientOracle.encode(packet.__struct__, packet)

      assert :ok == ClientOracle.accepts?(packet.__struct__.opcode(), payload),
             "#{inspect(module)}: #{inspect(packet)}"
    end
  end
end
