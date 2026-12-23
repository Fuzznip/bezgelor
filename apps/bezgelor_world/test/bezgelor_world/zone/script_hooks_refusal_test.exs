defmodule BezgelorWorld.Zone.ScriptHooksRefusalTest do
  @moduledoc """
  `ScriptHooks.use_refused?/3`: a press is refused only by a running public event whose script exports
  `refuses_use?/3` and says so. A zone whose event scripts have no such function refuses nothing, so a
  press there casts as before.
  """
  use ExUnit.Case, async: true

  alias BezgelorWorld.Zone.{ScriptHooks, Scripts}

  @shop BezgelorWorld.Scripts.Winterfest.ShopTillYouDrop
  # Ferris Wheel Heights is a public event script without refuses_use?/3.
  @without BezgelorWorld.Scripts.Winterfest.FerrisWheel

  @heavy 68_834
  @light 68_832
  @chest 68_855

  defp zone_with(module, script_state) do
    %{scripts: %Scripts{instances: %{{:public_event, 679, module} => %{state: script_state}}}}
  end

  # A shopper (guid 1) carrying 25 units: eight heavy gifts (24) and a light one (1).
  defp full_load, do: List.duplicate(@heavy, 8) ++ [@light]

  test "an event whose script has no refuses_use?/3 refuses nothing, even with a full load" do
    state = zone_with(@without, %{carried: %{1 => full_load()}})

    refute ScriptHooks.use_refused?(state, 1, @heavy)
    refute ScriptHooks.use_refused?(state, 1, @light)
  end

  test "the Shop refuses a gift the full load has no room for, and nothing else" do
    state = zone_with(@shop, %{carried: %{1 => full_load()}})

    assert ScriptHooks.use_refused?(state, 1, @light)

    refute ScriptHooks.use_refused?(state, 2, @light),
           "another shopper's empty hands were refused"

    refute ScriptHooks.use_refused?(state, 1, @chest), "a unit that is not a gift was refused"
  end

  test "a zone with no public event refuses nothing" do
    refute ScriptHooks.use_refused?(%{scripts: %Scripts{}}, 1, @heavy)
  end
end
