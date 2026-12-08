defmodule BezgelorWorld.Zone.HoverModeTest do
  @moduledoc """
  A creature whose Creature2 flags carry 0x1000 (hover) is created in hover mode (SetMode 2), so the
  client plays its hover animations, its death among them (`ServerEntityCreate.creature_mode/2`).
  Iruki Boldbeard (67663, veteran 71538) is an Eeklu with only the hover set: in mode 0 his death
  resolved to Default_Stand and he stayed standing. Invulnotron (67475) and Gromka (67594), killed
  the same way, are ground units and keep ModeDefault.
  """
  use ExUnit.Case, async: true

  alias BezgelorProtocol.Packets.World.ServerEntityCreate

  test "Iruki Boldbeard (both difficulties) is created in hover mode" do
    assert ServerEntityCreate.creature_mode(%{}, 67_663) == 2
    assert ServerEntityCreate.creature_mode(%{}, 71_538) == 2
  end

  test "Invulnotron and Gromka, the other Protogames bosses, are not" do
    assert ServerEntityCreate.creature_mode(%{}, 67_475) == nil
    assert ServerEntityCreate.creature_mode(%{}, 67_594) == nil
  end
end
