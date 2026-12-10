defmodule BezgelorWorld.TalkingHeadsZoneTest do
  @moduledoc """
  The communicator talking heads in real instances (`BezgelorWorld.TalkingHeads`,
  `BezgelorWorld.Scripts.TalkingHeads`, `talking_heads.json`): Ruins of Kel Voreth's briefing
  to an arriving player (the Exile line to an Exile, never the Dominion one), Protogames
  Academy's Phineas A. Rotostar when a boss falls, and the Ultimate Protogames announcer's
  death commentary. Every packet is checked by the client oracle when it is available.
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorCore.AI
  alias BezgelorProtocol.PacketReader
  alias BezgelorWorld.TalkingHeads

  @kel_voreth 1336
  @protogames_academy 3173
  @ultimate_protogames 2980

  defp start(world_id, extra \\ []) do
    start_zone(
      world_id: world_id,
      instance_id: 810_000 + System.unique_integer([:positive]),
      instance: %{kind: :dungeon, difficulty: 0, owner: {:solo, 1}},
      scripts: [{:map, [world_id], BezgelorWorld.Scripts.TalkingHeads, %{slug: {:talking_heads, world_id}, world_id: world_id}} | extra]
    )
  end

  # ServerCommunicatorMessage: the row id (15 bits) and CheckConditions (1 bit).
  defp message_id(payload) do
    {:ok, id, r} = PacketReader.read_bits(PacketReader.new(payload), 15)
    {:ok, check, _} = PacketReader.read_bits(r, 1)
    {id, check}
  end

  defp messages(packets), do: for({:server_communicator_message, data} <- packets, do: message_id(data))

  test "the data names the five instances, and each trigger plays rows the client starts" do
    worlds = TalkingHeads.worlds()
    for w <- [@kel_voreth, @protogames_academy, @ultimate_protogames, 382, 1263], do: assert(w in worlds)

    for t <- TalkingHeads.triggers(), t["provenance"] in ["derived", "guess"] do
      assert is_binary(t["basis"]) and t["basis"] != ""
      assert TalkingHeads.resolve(TalkingHeads.spec(t), &hd/1) != []
    end
  end

  test "Kel Voreth: an arriving Exile hears Avra Darkos's briefing (3953), not Toric Antevian's (3940), once" do
    zone = start(@kel_voreth)
    enter(zone, connection(), position: {195.0, -899.0, 225.0}, character: [level: 20, faction_id: 167])
    lines = messages(collect_packets(1_500))
    assert {3953, 0} in lines
    refute Enum.any?(lines, &match?({3940, _}, &1))
  end

  test "Protogames Academy: Phineas comments when Invulnotron falls (7438)" do
    zone = start(@protogames_academy)
    player = enter(zone, connection(), position: {-24_330.0, -974.0, -28_917.0}, character: [level: 10])
    collect_packets(500)

    {:ok, guid} = Instance.spawn_creature(zone, 1, {-24_335.0, -974.0, -28_917.0})

    :ok =
      Instance.update_creature(zone, guid, fn c ->
        %{c | entity: %{c.entity | creature_id: 67_475, level: 10}, ai: AI.new(c.entity.position, wander_enabled: false)}
      end)

    damage(zone, guid, player, 10_000_000)
    lines = messages(collect_packets(1_500))
    assert {7438, 0} in lines
  end

  test "Protogames Academy: Phineas opens Gromka's assessment (7439) and comments once when she falls (7440)" do
    zone = start(@protogames_academy)
    player = enter(zone, connection(), position: {-24_424.6, -974.09, -28_808.1}, character: [level: 10])
    collect_packets(500)

    # (her objective opens as she appears: the map script's activation)
    trigger(zone, "TalkingHeads", :on_public_event_objective, [667, 4496, :active, 0])
    assert {7439, 0} in messages(collect_packets(1_000))

    {:ok, guid} = Instance.spawn_creature(zone, 1, {-24_424.6, -974.09, -28_788.1})

    :ok =
      Instance.update_creature(zone, guid, fn c ->
        %{c | entity: %{c.entity | creature_id: 67_594, level: 10}, ai: AI.new(c.entity.position, wander_enabled: false)}
      end)

    damage(zone, guid, player, 10_000_000)
    damage(zone, guid, player, 10_000_000)
    lines = messages(collect_packets(1_500))
    assert Enum.count(lines, &(&1 == {7440, 0})) == 1, "#{inspect(lines)}"
    refute {7439, 0} in lines, "her opening line again as she falls"
  end

  test "Protogames Academy's data: line 7446 plays when Icebox Mk. 2 falls, on either difficulty, and at no other moment" do
    plays = fn event -> Enum.flat_map(TalkingHeads.matching(TalkingHeads.for_world(@protogames_academy), event), fn t -> TalkingHeads.resolve(TalkingHeads.spec(t), &hd/1) end) end
    for id <- [67_757, 71_205], do: assert(plays.({:unit_death, id}) == [{:message, 7446}], "creature #{id}")
    refute {:message, 7446} in plays.({:objective, 4346, :active}), "7446 as Wrathbone's assessment opens"
    assert Enum.count(TalkingHeads.for_world(@protogames_academy), &(&1["play"]["messages"] == [7446])) == 1
  end

  # "Our contestants have overcome every challenge, but will they finally meet their match with this one foe?" is said
  # after Icebox Mk. 2, so it introduces Super-Invulnotron and not Wrathbone (a tester's review of reference videos,
  # 2026-12-05); it was played as Wrathbone's objective opened.
  test "Protogames Academy: Phineas's line 7446 follows Icebox Mk. 2's fall, not the opening of Wrathbone's assessment" do
    zone = start(@protogames_academy)
    player = enter(zone, connection(), position: {-24_330.0, -974.0, -28_917.0}, character: [level: 10])
    collect_packets(500)

    trigger(zone, "TalkingHeads", :on_public_event_objective, [667, 4346, :active, 0])
    refute {7446, 0} in messages(collect_packets(1_000)), "7446 as Wrathbone's assessment opens"

    {:ok, guid} = Instance.spawn_creature(zone, 1, {-24_335.0, -974.0, -28_917.0})

    :ok =
      Instance.update_creature(zone, guid, fn c ->
        %{c | entity: %{c.entity | creature_id: 67_757, level: 10}, ai: AI.new(c.entity.position, wander_enabled: false)}
      end)

    damage(zone, guid, player, 10_000_000)
    assert {7446, 0} in messages(collect_packets(1_500))
  end

  # Phineas's "Let's see how well these contestants manage threat when asked to move around" (7444) plays as Icebox
  # Mk. 2's assessment opens; his kill counts toward that objective, which comes as `:active` too, and the line played
  # again before the one after his fall (a tester on the client, 2026-12-09).
  test "Protogames Academy: an objective's opening line plays as it opens, not again as it counts; again if it reopens" do
    zone = start(@protogames_academy)
    enter(zone, connection(), position: {-24_330.0, -974.0, -28_917.0}, character: [level: 10])
    collect_packets(500)

    trigger(zone, "TalkingHeads", :on_public_event_objective, [667, 4498, :active, 0])
    assert {7444, 0} in messages(collect_packets(1_000)), "7444 as Icebox Mk. 2's assessment opens"

    trigger(zone, "TalkingHeads", :on_public_event_objective, [667, 4498, :active, 1])
    refute {7444, 0} in messages(collect_packets(1_000)), "7444 again as the objective counted"

    trigger(zone, "TalkingHeads", :on_public_event_objective, [667, 4498, :failed, 0])
    trigger(zone, "TalkingHeads", :on_public_event_objective, [667, 4498, :active, 0])
    assert {7444, 0} in messages(collect_packets(1_000)), "no 7444 as the objective opened again"
  end

  test "Ultimate Protogames: a contestant's death gets the announcer's commentary (ServerStoryTextCommunicator)" do
    zone = start(@ultimate_protogames)
    player = enter(zone, connection(), position: {0.0, 0.0, 0.0}, character: [level: 50])
    collect_packets(300)

    assert {:ok, :killed} = Instance.death_admin(zone, player, :kill)
    line = await_packet(:server_story_text_communicator)

    {:ok, text_id, r} = PacketReader.read_bits(PacketReader.new(line), 32)
    {:ok, _random, r} = PacketReader.read_bits(r, 32)
    {:ok, 0, r} = PacketReader.read_bits(r, 8)
    {:ok, creature_id, _} = PacketReader.read_bits(r, 18)

    assert text_id in 656_103..656_110
    assert creature_id == 65_788
  end
end
