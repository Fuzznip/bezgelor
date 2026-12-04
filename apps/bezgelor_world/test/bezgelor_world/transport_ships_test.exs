defmodule BezgelorWorld.TransportShipsTest do
  @moduledoc """
  Transport ships (`transport_ships.json`): Illium's Ship to Whitevale (Creature2 67494) is an
  InstancePortal unit of type 1 whose row names no map and whose activate spells are Activate
  only. Its click was refused with InstanceNotFound ("Unable to transfer character to instance");
  it now leads to Palerock Post (WorldLocation2 32543).
  """
  use ExUnit.Case, async: true

  alias BezgelorWorld.{Instances, TransportShips}
  alias BezgelorWorld.Zone.PortalPads

  @ship 67_494

  test "the Illium ship to Whitevale arrives at Palerock Post" do
    assert %{creature: @ship, to: to} = TransportShips.get(@ship)
    assert to.world_id == 51
    assert to.zone_id == 1151
    assert {x, y, z} = to.position
    assert_in_delta x, 1779.948, 0.01
    assert_in_delta y, -998.343, 0.01
    assert_in_delta z, -734.381, 0.01
  end

  test "the ship is a clickable portal that travels to its destination" do
    assert PortalPads.clickable_portal?(@ship)
    refute PortalPads.walk_in?(@ship)

    assert {:ok, %{direction: :travel, creature_id: @ship, type: 1, to: %{world_id: 51}}} =
             Instances.portal(@ship)
  end

  test "a ship without an entry stays refused" do
    # Illium's Transport to Star-Comm Basin (Creature2 70678): the same kind of unit, no destination yet.
    assert TransportShips.get(70_678) == nil
    assert {:error, :unknown_destination} = Instances.portal(70_678)
  end

  test "every ship in the table is a clickable portal with a destination in a world that exists" do
    ships = TransportShips.all()
    assert map_size(ships) == 22

    for {creature_id, %{to: to}} <- ships do
      assert PortalPads.clickable_portal?(creature_id), "#{creature_id} is not a clickable portal"
      assert {:ok, %{direction: :travel}} = Instances.portal(creature_id)
      assert BezgelorProtocol.Teleport.valid_world?(to.world_id)
      assert BezgelorProtocol.Teleport.valid_position?(to.position)
    end
  end

  test "the ships to zones with no way back are held back" do
    # Farside, Northern Wastes, Crimson Badlands, Arcterra (Illium's and Thayd's panels).
    for ship <- [67_492, 67_487, 67_501, 67_489, 67_491, 67_480, 70_783, 70_782] do
      assert TransportShips.get(ship) == nil
      assert {:error, :unknown_destination} = Instances.portal(ship)
    end
  end

  test "the return ships arrive in the capitals' spaceports" do
    for ship <- [47_606, 51_204, 70_404, 70_386, 70_388],
        do: assert(%{to: %{world_id: 22, zone_id: 2193}} = TransportShips.get(ship))

    for ship <- [47_605, 51_208, 70_405, 70_387, 70_389],
        do: assert(%{to: %{world_id: 51, zone_id: 2548}} = TransportShips.get(ship))
  end

  test "the Thayd ships land in the Exile places" do
    # Whitevale: Thermock Hold; Grimvault: The Final Stand.
    assert %{to: %{world_id: 51, zone_id: 1099}} = TransportShips.get(67_490)
    assert %{to: %{world_id: 1061, zone_id: 2526}} = TransportShips.get(67_488)
  end

  test "the Wilderrun ships land where each faction's Scientist portal arrives" do
    # Illium: Fort Vigilance (WorldLocation2 21660); Thayd: Fool's Hope (21659).
    assert %{to: %{world_id: 22, zone_id: 1404, position: {x, _, z}}} = TransportShips.get(47_505)
    assert_in_delta x, 1153.26, 0.01
    assert_in_delta z, -2001.445, 0.01

    assert %{to: %{world_id: 22, zone_id: 1403}} = TransportShips.get(47_459)
  end

  test "an entry with an explicit position, and one whose destination is unknown" do
    table =
      TransportShips.parse(%{
        "ships" => [
          %{
            "creature" => 1,
            "to" => %{"world_id" => 51, "zone_id" => 7, "position" => [1, 2, 3], "yaw" => 180}
          },
          %{"creature" => 2, "to" => nil},
          %{"creature" => 3, "to" => %{"world_location" => 0}}
        ]
      })

    assert %{
             1 => %{
               to: %{
                 world_id: 51,
                 zone_id: 7,
                 position: {x, y, z},
                 rotation: {yaw, _, _}
               }
             }
           } = table

    assert {x, y, z} == {1.0, 2.0, 3.0}
    assert_in_delta yaw, :math.pi(), 1.0e-6
    assert map_size(table) == 1
  end
end
