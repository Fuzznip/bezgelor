defmodule BezgelorWorld.TeleportersTest do
  @moduledoc """
  The Eldan Teleporter pairs (`priv/data/eldan_teleporters.json`, `tools/teleporters/generate.py`) and
  the rule that carries a player through one (`BezgelorWorld.Teleporters.step/3`). Issue #383.
  """
  use ExUnit.Case, async: false

  alias BezgelorWorld.Teleporters

  defp all, do: Teleporters.all() |> Map.values() |> List.flatten()

  # Exo-Lab 79 ("Terminite Mound containing Exo-Lab 79"): the door in the hillside and the pad inside.
  @lab_79_door {-5040.0, -1006.0, -2044.0}
  @lab_79_pad {-5026.0, -1197.0, -1998.0}
  # The door's map marker (WorldLocation2 18545), where the way out lands: the invisible unit (the trigger) stands
  # 17 units from it, too far to be under the pad the marker is on.
  @lab_79_door_marker {-5038.3, -1003.1, -2026.6}

  describe "the data" do
    test "every teleporter has a reverse that leads back to where it starts, or says why it has none" do
      by_id = Map.new(all(), &{&1.id, &1})
      refute by_id == %{}

      for t <- all(), t.reverse == nil do
        assert is_binary(t.one_way) and t.one_way != "",
               "#{t.id} has no reverse and no one_way reason"

        assert t.provenance in ["derived", "guess"]
      end

      for t <- all(), t.reverse != nil do
        back = by_id[t.reverse]
        assert back, "#{t.id} has no reverse #{t.reverse}"
        assert back.reverse == t.id
        assert back.position == t.to_pad
        assert back.to_pad == t.position
        assert back.world_id == t.to.world_id
        assert t.provenance in ["derived", "guess"]
      end
    end

    test "both ends of every pair are worlds of the client's World table and valid positions" do
      for t <- all() do
        assert BezgelorProtocol.Teleport.valid_world?(t.world_id), t.id
        assert BezgelorProtocol.Teleport.valid_world?(t.to.world_id), t.id
        assert BezgelorProtocol.Teleport.valid_position?(t.position), t.id
        assert BezgelorProtocol.Teleport.valid_position?(destination_position(t)), t.id
      end
    end

    test "the Exo-Lab doors of the five blocked quests are in it (5693, 5714, 5758; 8804's Arboretum)" do
      world_22 = Teleporters.for_world(22)

      assert door = Enum.find(world_22, &(&1.name =~ "Exo-Lab 79" and &1.name =~ "in"))
      assert door.rule == "quest_direction" and door.provenance == "derived"
      assert 5693 in door.quests and 5694 in door.quests
      assert close?(door.position, @lab_79_door, 2.0)
      assert close?(destination_position(door), @lab_79_pad, 2.0)
      assert door.to.world_zone == 1293
      refute Map.has_key?(door.to, :zone_id)

      assert lab_78 = Enum.find(world_22, &(&1.name =~ "Exo-Lab 78" and &1.name =~ "in"))
      assert 5758 in lab_78.quests

      assert [_ | _] = for(t <- Teleporters.for_world(990), 8804 in t.quests, do: t)
    end

    # Report 45 (bez-ucl): the Elder Vault's pads (world 1387, Levian Bay) put the player under the other pad. The
    # trigger of a pad is its captured unit, at the foot of the pad; the marker of the pad (WorldLocation2 19336
    # outside, 20473 inside) stands on its top, 3.9 and 4.7 units higher.
    test "the Elder Vault pair lands on the markers on top of its pads, not at the pad units under them" do
      door = Teleporters.get("wl19336-wl20473:in")
      assert door.world_id == 1387

      {:ok, inside} = BezgelorProtocol.Teleport.world_location(20473)
      assert close?(door.to.position, inside.position, 0.01)

      # the unit the old data landed on is the trigger; the arrival is above it, on the pad
      {_, pad_y, _} = door.to_pad
      {_, y, _} = door.to.position
      assert_in_delta y - pad_y, 4.66, 0.05

      # where the owner stood after it (report 45, y -1326.3): under the pad, 3.7 units below its top
      assert elem(door.to.position, 1) - -1326.3 > 3.0
    end

    # Report 48: the quest arrow of Skeech Incursion (5960) led from the Caretaker to the Elder Vault's west pad
    # and it did nothing. Direction 11 of the "Kill Skeech" objective names WorldLocation2 19932 (on the pad unit
    # 26007 "Eldan Teleporter - Surface") as the way to Engineering Sublevel Theta (zone 1346, exit marker 20475);
    # no objective of that direction names a teleporter and the exit has radius 1.0, so the strict reading left the
    # pad out. Security Hub Sigma's pad on the east side (20560, zone 1310's exit 20474) is the same case.
    test "the Elder Vault's pads to Engineering Sublevel Theta and Security Hub Sigma carry a player" do
      pads = Teleporters.for_world(1387)

      for {marker, exit, zone, quest} <- [{19932, 20475, 1346, 5960}, {20560, 20474, 1310, 5859}] do
        door = Enum.find(pads, &(&1.from_marker == marker and &1.to_marker == exit))
        assert door, "no pad from WorldLocation2 #{marker} to #{exit}"
        assert door.rule == "quest_direction" and door.provenance == "derived"
        assert quest in door.quests
        assert door.to.world_zone == zone

        {:ok, inside} = BezgelorProtocol.Teleport.world_location(exit)
        assert close?(door.to.position, inside.position, 0.01)
        {:ok, outside} = BezgelorProtocol.Teleport.world_location(marker)
        assert close?(door.position, outside.position, 3.0)
      end

      # where the owner stood in report 48, walking onto the pad from the vault's hall
      {nil, state} = Teleporters.step(pads, {-2812.0, -1321.8, -5954.0}, nil)

      assert {%{id: "wl19932-wl20475:in", to_marker: 20475}, _} =
               Teleporters.step(pads, {-2826.4, -1321.8, -5953.9}, state)
    end

    test "every teleporter lands on top of its destination pad: never below the pad, and on it" do
      for t <- all(), t.rule != "captured" do
        # The pad is the reverse's trigger, or the trigger on its map marker where the unit stands off the marker
        # (a unit that far from the marker is not under the marker's pad).
        back_triggers =
          for p <- Teleporters.for_world(t.to.world_id),
              t.reverse != nil and p.id in [t.reverse, t.reverse <> "@marker"],
              do: p

        {px, py, pz} =
          case Enum.find(back_triggers, &String.ends_with?(&1.id, "@marker")) do
            nil -> t.to_pad
            marker -> marker.position
          end

        {x, y, z} = t.to.position
        # (a marker's height is a float32 in the client table, the arrival rounded to 3 decimals)
        assert y >= py - 0.001, "#{t.id} lands #{py - y} below its pad"
        assert y - py <= 5.0, "#{t.id} lands #{y - py} above its pad"

        assert :math.sqrt((x - px) * (x - px) + (z - pz) * (z - pz)) <= 2.0,
               "#{t.id} lands off its pad"

        # on the pad, the arrival is inside one of its triggers: arriving there disarms it (no bounce)
        if t.reverse do
          assert [_] = Teleporters.inside(back_triggers, t.to.position),
                 "#{t.id} lands outside the pad's trigger"
        end
      end
    end

    # Reports 347 and 537 ("Meet Me Inside", 6033): the door of Exo-Lab A37 put the player inside the wall at the end
    # of the hall, and the player fell through the world. The pad inside is the lab's exit marker (WorldLocation2
    # 20523, radius 7); the invisible unit the data landed above stands 29 units further west, in the wall.
    test "the door of Exo-Lab A37 lands on the pad inside, not in the wall at the end of the hall" do
      # the door the quest's direction (QuestDirection 858) names, at Leviathan's Rest
      door = Teleporters.get("wl19426-wl20523:in")
      assert door.from_marker == 19426 and door.to_marker == 20523
      assert door.to.world_zone == 2878

      {:ok, pad} = BezgelorProtocol.Teleport.world_location(20523)
      assert close?(door.to.position, pad.position, 0.01)

      # where the data landed before: 4.66 above the unit, 29 units away
      refute close?(door.to.position, {-5314.331, -1143.275, 410.944}, 20.0)

      # the arrival is on the marker's trigger of the way out, so the player is not sent straight back
      pads = Teleporters.for_world(22)
      assert [%{id: "wl19426-wl20523:out@marker"}] = Teleporters.inside(pads, door.to.position)
      {nil, state} = Teleporters.step(pads, door.to.position, nil)
      assert {nil, _} = Teleporters.step(pads, offset(door.to.position, 0.5), state)

      # Caretaker's room, where the quest is handed in (WorldLocation2 20152), is in front of the pad, not behind it
      {:ok, receiver} = BezgelorProtocol.Teleport.world_location(20152)
      {rx, _, _} = receiver.position
      {ax, _, _} = door.to.position
      {wx, _, _} = {-5314.331, -1143.275, 410.944}
      assert abs(rx - ax) < abs(rx - wx)
    end

    # The rule behind it: every end with a map marker lands on that marker (sideways), whatever unit the trigger is.
    test "every teleporter whose far end has a map marker lands on that marker" do
      for t <- all(), is_integer(Map.get(t, :to_marker)) and t.to_marker > 0 do
        {:ok, marker} = BezgelorProtocol.Teleport.world_location(t.to_marker)
        {mx, _, mz} = marker.position
        {x, _, z} = t.to.position

        assert :math.sqrt((x - mx) * (x - mx) + (z - mz) * (z - mz)) <= 0.05,
               "#{t.id} lands away from its marker #{t.to_marker}"
      end
    end

    # Reports on "Enter the Station" (5868) and "Lost in the Fog" (5865) after 1.1.0: nothing carried a player from
    # the Star-Comm Station surface pad into The Elder Vault once the quest step was done (the 1.1.0 move fires when
    # objective 9206 completes). The client's directions name the pad (WorldLocation2 19317/19318) as the way in.
    test "the Star-Comm Station surface pad leads into The Elder Vault, onto the hub pad" do
      pad = Teleporters.get("wl19318-wl20473:in")
      assert pad.world_id == 1387 and pad.rule == "designed" and pad.provenance == "derived"
      assert pad.reverse == "wl19318-wl20473:out"
      assert 5868 in pad.quests and 5865 in pad.quests and 5859 in pad.quests

      # the trigger is the captured pad unit (Creature2 47103), under the marker the quest points at
      {:ok, marker} = BezgelorProtocol.Teleport.world_location(19318)
      assert close?(pad.position, marker.position, 5.0)

      # it lands where the Surfskitter Cave door lands, on the hub pad's marker, inside that door's trigger
      cave = Teleporters.get("wl19336-wl20473:in")
      assert pad.to == cave.to
      assert pad.to.world_zone == 2599

      assert [%{id: "wl19318-wl20473:out"}] =
               Teleporters.inside(Teleporters.for_world(1387), pad.to.position)

      # a player walking onto it from beside the pad is carried
      pads = Teleporters.for_world(1387)
      {nil, state} = Teleporters.step(pads, {-2672.0, -1027.1, -5874.5}, nil)
      assert {%{id: "wl19318-wl20473:in"}, _} = Teleporters.step(pads, marker.position, state)
    end

    # Player reports on Levian Bay (403, 984, 1158, 1196, 1211): the pad a player arrives on in The Elder Vault led
    # to Surfskitter Cave, so they could not get back to Star-Comm Station. Retail captures put a player on the
    # Star-Comm pad at (-2690.8, -1027.7, -5877.9) (ServerChangeWorld 3460 -> 1387).
    test "the Elder Vault's hub pad leads up to Star-Comm Station, and the cave door only leads in" do
      pads = Teleporters.for_world(1387)
      hub = {-2711.996, -1327.246, -5896.079}

      assert [%{id: "wl19318-wl20473:out"} = out] = Teleporters.inside(pads, hub)
      assert close?(out.to.position, {-2690.8, -1027.7, -5877.9}, 0.01)
      assert out.reverse == "wl19318-wl20473:in"
      assert Teleporters.get(out.reverse).reverse == out.id

      cave = Teleporters.get("wl19336-wl20473:in")
      assert cave.reverse == nil and cave.one_way =~ "Star-Comm"
      assert Teleporters.get("wl19336-wl20473:out") == nil

      # arriving on the hub pad does not bounce; walking off and back on carries the player up, once
      {nil, state} = Teleporters.step(pads, cave.to.position, nil)
      {nil, state} = Teleporters.step(pads, offset(cave.to.position, 10.0), state)
      assert {%{id: "wl19318-wl20473:out"}, _} = Teleporters.step(pads, cave.to.position, state)

      # the landing at Star-Comm is outside the way down's trigger: nothing fires on arrival
      assert Teleporters.inside(pads, out.to.position) == []
    end

    # Report 678: "The Megadroids" (7768) says "Enter Primal Kinesis Lab 9 from the cave portal under the Battlemound",
    # and nothing carried the player down. Its directions end with the cave marker (WorldLocation2 30508, Overgrown
    # Passage) after the lab's entry hall (WorldZone 2162, exit marker 32466), as the Exo-Lab doors do; the lab is not
    # named "Exo-Lab", so the generator left it out. The quest is handed in outside, so the door goes both ways.
    test "the cave portal of The Megadroids leads into Primal Kinesis Lab 9 and back out" do
      door = Teleporters.get("wl30508-wl32466:in")
      back = Teleporters.get("wl30508-wl32466:out")
      assert door.rule == "quest_direction" and door.provenance == "derived"
      assert 7768 in door.quests and 7768 in back.quests
      assert door.world_id == 22 and door.to.world_id == 22
      assert door.to.world_zone == 2162 and back.to.world_zone == 2174

      {:ok, cave} = BezgelorProtocol.Teleport.world_location(30508)
      {:ok, hall} = BezgelorProtocol.Teleport.world_location(32466)
      assert close?(door.position, cave.position, 0.01)
      assert close?(door.to.position, hall.position, 0.01)
      assert close?(back.to.position, cave.position, 0.01)

      pads = Teleporters.for_world(22)
      {cx, cy, cz} = cave.position
      {hx, hy, hz} = hall.position

      # walking into the portal carries the player in
      {nil, state} = Teleporters.step(pads, {cx + 10.0, cy, cz}, nil)
      assert {%{id: "wl30508-wl32466:in"}, _} = Teleporters.step(pads, cave.position, state)

      # arriving in the hall does not bounce; walking off and back on carries the player out to the cave
      {nil, state} = Teleporters.step(pads, door.to.position, nil)
      {nil, state} = Teleporters.step(pads, {hx, hy, hz + 10.0}, state)

      assert {%{id: "wl30508-wl32466:out"} = out, _} =
               Teleporters.step(pads, hall.position, state)

      assert close?(out.to.position, cave.position, 0.01)
    end

    # Reports 650 and 651 ("Deciphering the Unknown", 6878): with the escort done and the five panels used, the step
    # "Enter the Recombination Complex" (EnterZone 406) waited at the "Ellevar Teleporter" pad at the excavation
    # (Creature2 32630, under the step's marker 25080) and nothing carried the player in. The zone's exit marker
    # 25081 stands on the pad inside the Bio-Mech AH47 Complex, 107 units below.
    test "the Ellevar Teleporter at Calidor's excavation carries a player into the Recombination Complex" do
      pads = Teleporters.for_world(22)
      door = Teleporters.get("wl25080-wl25081:in")
      assert door, "no pad from WorldLocation2 25080 to 25081"
      assert door.rule == "enter_zone_pads" and door.provenance == "derived"
      assert 6878 in door.quests
      assert door.to.world_zone == 1696

      assert 406 in zone_chain(door.to.world_zone),
             "the arrival is not in zone 406 (the step's EnterZone)"

      {:ok, marker} = BezgelorProtocol.Teleport.world_location(25_080)
      {:ok, inside} = BezgelorProtocol.Teleport.world_location(25_081)
      assert close?(door.to.position, inside.position, 0.01)

      # where Gar Gar stood when filing report 651, beside the pad, then onto the pad's marker
      {nil, state} = Teleporters.step(pads, {-2914.7, -748.0, -2485.6}, nil)
      assert {%{id: "wl25080-wl25081:in"}, _} = Teleporters.step(pads, marker.position, state)

      # and the pad inside leads back out, once the player has walked off the arrival spot
      back = Teleporters.get(door.reverse)
      assert back.to_marker == 25_080
      {nil, state} = Teleporters.step(pads, door.to.position, nil)
      {nil, state} = Teleporters.step(pads, offset(door.to.position, 10.0), state)
      assert {%{id: "wl25080-wl25081:out"}, _} = Teleporters.step(pads, door.to.position, state)
    end

    # Reports 1342 ("Language of the Gods", 6885: "Teleporter to the 4th Console is not working") and 1086 ("An Eerie
    # Eldan Glow", 6881): inside the complex, the pad on Level One (under WorldLocation2 25082) did nothing, so nobody
    # could reach Level Two. The client's directions to the Level Two consoles send a player on Level One to 25082,
    # and the directions to the Level One consoles send a player on Level Two to 25083: the two pads are a pair.
    test "the pad on Level One of the Bio-Mech AH47 Complex carries a player to Level Two and back" do
      pads = Teleporters.for_world(22)
      door = Teleporters.get("wl25082-wl25083:in")
      assert door, "no pad from WorldLocation2 25082 (Level One) to 25083 (Level Two)"
      assert door.rule == "mutual_directions" and door.provenance == "derived"
      assert 6885 in door.quests and 6881 in door.quests

      assert 407 in zone_chain(door.to.world_zone),
             "the arrival is not on Level Two (WorldZone 407)"

      {:ok, level_one} = BezgelorProtocol.Teleport.world_location(25_082)
      {:ok, level_two} = BezgelorProtocol.Teleport.world_location(25_083)
      assert close?(door.to.position, level_two.position, 0.01)

      # where the player stood when filing report 1342, 22 m from the pad, then onto the pad's marker
      {nil, state} = Teleporters.step(pads, {-2959.0, -854.4, -2317.9}, nil)
      assert {%{id: "wl25082-wl25083:in"}, _} = Teleporters.step(pads, level_one.position, state)

      # the pad on Level Two leads back down, once the player has walked off the arrival spot
      back = Teleporters.get(door.reverse)
      assert back.to_marker == 25_082
      {nil, state} = Teleporters.step(pads, door.to.position, nil)
      {nil, state} = Teleporters.step(pads, offset(door.to.position, 10.0), state)
      assert {%{id: "wl25082-wl25083:out"}, _} = Teleporters.step(pads, door.to.position, state)
    end

    # Report 130: the Eldan Teleporter in Scarhide Camp (Crimson Isle, Creature2 25886 "Crimson Isle - ACT II - Eldan
    # Teleporter - Surface", under WorldLocation2 19281) did nothing. The client's directions to places in Exo-Lab 22
    # (2401, 2402) send a player on Crimson Isle to 19281; the lab's exit marker 20393 is 54 units below. The lab is a
    # child zone of the isle, which the rule for lab doors left out.
    test "the Eldan Teleporter in Scarhide Camp carries a player into Exo-Lab 22 and back" do
      pads = Teleporters.for_world(870)
      door = Teleporters.get("wl19281-wl20393:in")
      assert door, "no pad from WorldLocation2 19281 (Scarhide Camp) to 20393 (Exo-Lab 22)"
      assert door.rule == "lab_in_zone" and door.provenance == "derived"

      assert 1244 in zone_chain(door.to.world_zone),
             "the arrival is not in Exo-Lab 22 (WorldZone 1244)"

      {:ok, inside} = BezgelorProtocol.Teleport.world_location(20_393)
      assert close?(door.to.position, inside.position, 0.01)

      # walking onto the pad, to where the player stood when filing report 130
      {nil, state} = Teleporters.step(pads, {-7038.9, -992.5, -1022.4}, nil)

      assert {%{id: "wl19281-wl20393:in"}, _} =
               Teleporters.step(pads, {-7048.9, -992.5, -1022.4}, state)

      back = Teleporters.get(door.reverse)
      assert back.to_marker == 19_281
      {nil, state} = Teleporters.step(pads, door.to.position, nil)
      {nil, state} = Teleporters.step(pads, offset(door.to.position, 12.0), state)
      assert {%{id: "wl19281-wl20393:out"}, _} = Teleporters.step(pads, door.to.position, state)
    end

    test "a quest names its doors" do
      assert [%{name: "Exo-Lab 79 - Entrance: in"} | _] =
               Teleporters.for_quest(5693) |> Enum.filter(&(&1.name =~ "in"))

      assert Teleporters.for_quest(1) == []
    end
  end

  # Report 136 (Exo-Lab 78, quest 5758): the player stood on the quest's map marker, 1.3 m from it,
  # and the pad did nothing: the door's trigger is the invisible unit 14 m across the pad.
  describe "the map marker of a door" do
    @lab_78_marker {-5357.5, -1002.4, -1789.4}

    test "a door whose marker lies away from its trigger has a trigger on the marker too" do
      world_22 = Teleporters.for_world(22)
      assert door = Enum.find(world_22, &(&1.id == "wl18762-wl20521:in"))
      assert marker = Enum.find(world_22, &(&1.id == "wl18762-wl20521:in@marker"))

      assert close?(marker.position, @lab_78_marker, 1.0)
      assert marker.to == door.to and marker.quests == door.quests
      refute close?(marker.position, door.position, 6.0)
    end

    test "stepping onto the marker of Exo-Lab 78 carries the player in; the pairs list only the doors" do
      pads = Teleporters.for_world(22)
      {nil, state} = Teleporters.step(pads, {-5340.0, -1002.4, -1760.0}, nil)

      assert {%{id: "wl18762-wl20521:in@marker"} = fired, _} =
               Teleporters.step(pads, @lab_78_marker, state)

      assert close?(destination_position(fired), {-5379.3, -1083.9, -1874.5}, 1.0)

      refute Enum.any?(all(), &String.contains?(&1.id, "@marker"))
    end

    test "a door whose marker stands on its trigger has no second one" do
      ids = for t <- Teleporters.for_world(1387), do: t.id
      refute "wl19336-wl20473:in@marker" in ids
    end
  end

  describe "step/3" do
    setup do
      {:ok,
       pads: Teleporters.for_world(22),
       door: Enum.find(Teleporters.for_world(22), &(&1.id == "wl18545-wl20522:in"))}
    end

    test "a player first seen standing on a pad is not carried (arrival, login)", %{
      pads: pads,
      door: door
    } do
      assert {nil, state} = Teleporters.step(pads, door.position, nil)
      assert MapSet.member?(state, door.id)
      # still there: nothing happens
      assert {nil, ^state} = Teleporters.step(pads, offset(door.position, 1.0), state)
    end

    test "stepping into the sphere from outside fires; the pad is then disarmed", %{
      pads: pads,
      door: door
    } do
      {nil, state} = Teleporters.step(pads, offset(door.position, 30.0), nil)
      assert {nil, state} = Teleporters.step(pads, offset(door.position, 10.0), state)
      assert {fired, state} = Teleporters.step(pads, offset(door.position, 2.0), state)
      assert fired.id == door.id
      assert MapSet.member?(state, door.id)
      # a second update in the sphere does not fire again
      assert {nil, _} = Teleporters.step(pads, offset(door.position, 1.0), state)
    end

    test "leaving the sphere by the margin arms the pad again; hovering at its rim does not", %{
      pads: pads,
      door: door
    } do
      {nil, state} = Teleporters.step(pads, door.position, nil)
      r = Teleporters.radius()
      margin = Teleporters.rearm_margin()

      # just outside the sphere, inside the margin: still disarmed, so stepping in again does not fire
      {nil, state} = Teleporters.step(pads, offset(door.position, r + margin / 2), state)
      assert {nil, state} = Teleporters.step(pads, offset(door.position, r - 0.5), state)

      # beyond the margin: armed
      {nil, state} = Teleporters.step(pads, offset(door.position, r + margin + 3.0), state)
      refute MapSet.member?(state, door.id)
      assert {%{id: id}, _} = Teleporters.step(pads, offset(door.position, 1.0), state)
      assert id == door.id
    end

    test "the pad inside sends the player out again, once it has walked off the arrival spot", %{
      pads: pads
    } do
      pad_in = Enum.find(pads, &(&1.id == "wl18545-wl20522:out"))
      # arrives on the pad: disarmed
      {nil, state} = Teleporters.step(pads, pad_in.position, nil)
      {nil, state} = Teleporters.step(pads, offset(pad_in.position, 20.0), state)

      assert {%{id: "wl18545-wl20522:out", to: to, to_pad: door}, _} =
               Teleporters.step(pads, offset(pad_in.position, 1.0), state)

      # to the door: its trigger is the captured unit, the arrival the door's map marker
      assert close?(door, @lab_79_door, 2.0)
      assert close?(to.position, @lab_79_door_marker, 1.0)
    end

    test "above or below a pad is not on it (the labs lie under the hillside)", %{
      pads: pads,
      door: door
    } do
      {nil, state} = Teleporters.step(pads, offset(door.position, 60.0), nil)
      {x, y, z} = door.position
      assert {nil, _} = Teleporters.step(pads, {x, y - 190.0, z}, state)
    end
  end

  # Round 11, case B6: a player who walked onto the Water Temple's pad (WorldLocation2 24445, quest 6794 "The Sunken
  # Temple") went nowhere. The pad's display (26221, hitRadius 15.0, the unit's modelScale 0.35) is 5.25 units round,
  # its mesh about 12 across at that scale, and the trigger was the default 4: the outer part of the pad did nothing.
  describe "the Water Temple's pads" do
    test "their trigger is the pad's own size: 5.25 units round, from its display" do
      pads = Enum.filter(Teleporters.for_world(22), &(&1.rule == "twin_quest_pads"))
      assert length(pads) == 2
      assert Enum.all?(pads, &(&1.radius == 5.25))
    end

    test "standing on the pad 5 units from its middle carries the player to the other pad" do
      pads = Teleporters.for_world(22)
      pad = Teleporters.get("cr31897-wl24444-wl24445:out")
      # on the pad's top (its map marker's height), coming from 12 units west
      {x, _, z} = pad.position
      top = -858.5
      {nil, state} = Teleporters.step(pads, {x - 12.0, top, z}, nil)

      assert {%{id: "cr31897-wl24444-wl24445:out", to: to}, _} =
               Teleporters.step(pads, {x - 5.0, top, z}, state)

      # onto the other pad, by the Augmented Bohemoth
      assert close?(to.position, {-2388.1, -858.4, -2884.6}, 0.5)
    end

    test "a player 6 units from the pad's middle is near it, not on it" do
      pads = Teleporters.for_world(22)
      pad = Teleporters.get("cr31897-wl24444-wl24445:out")
      {x, _, z} = pad.position

      assert [{%{id: "cr31897-wl24444-wl24445:out"}, d}] =
               pads
               |> Teleporters.near({x - 6.0, -858.5, z})
               |> Enum.filter(&(elem(&1, 0).rule == "twin_quest_pads"))

      assert_in_delta d, 6.0, 0.01
      assert Teleporters.inside(pads, {x - 6.0, -858.5, z}) == []
    end
  end

  test "the feature can be turned off" do
    Application.put_env(:bezgelor_world, :teleporters, false)
    on_exit(fn -> Application.delete_env(:bezgelor_world, :teleporters) end)
    assert Teleporters.for_world(22) == []
  end

  defp destination_position(%{to: %{position: p}}), do: p
  defp offset({x, y, z}, d), do: {x + d, y, z}

  defp zone_chain(zone_id, depth \\ 0)
  defp zone_chain(_zone_id, 16), do: []

  defp zone_chain(zone_id, depth) do
    case BezgelorData.Store.get(:zones, zone_id) do
      {:ok, %{parent_zone_id: p}} when is_integer(p) and p > 0 ->
        [zone_id | zone_chain(p, depth + 1)]

      _ ->
        [zone_id]
    end
  end

  defp close?({x1, y1, z1}, {x2, y2, z2}, d),
    do: :math.sqrt(:math.pow(x1 - x2, 2) + :math.pow(y1 - y2, 2) + :math.pow(z1 - z2, 2)) <= d
end
