defmodule BezgelorWorld.Spell.DespawnSelfTest.Map do
  @moduledoc false
  use BezgelorWorld.Script

  @impl true
  def on_add_to_map(%{type: :player}, _ctx), do: [{:spawn, 45_535, {5.0, 0.0, 0.0}}]
  def on_add_to_map(_entity, _ctx), do: :ok
end

defmodule BezgelorWorld.Spell.DespawnSelfTest.Leaver do
  @moduledoc false
  use BezgelorWorld.Script

  # "[DS] e394 - Volatility Lattice - Despawn Self" (47020): one DespawnUnit row on the caster.
  @impl true
  def on_add_to_map(_ctx), do: [{:cast, :self, 47_020, :self}]
end

defmodule BezgelorWorld.Spell.DespawnSelfTest do
  @moduledoc """
  DespawnUnit on the caster (targetFlags 1, 329 of the 855 rows): a creature's own spell makes it
  leave (a mine that went off, a helper whose part is done, "Despawn Self"). The zone already did
  it; the semantic registry's generalisation test only cast with a player, so it counted those
  rows as unhandled.
  """
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorWorld.Spell.DespawnSelfTest.{Leaver, Map}

  test "a creature that casts Despawn Self on itself leaves" do
    zone =
      start_zone(scripts: [{:map, :all, Map, nil}, {:creature, [45_535], Leaver, nil}])

    _guid = enter(zone, connection(), position: {0.0, 0.0, 0.0})

    # It came, cast its spell on itself, and is gone for the player who saw it.
    assert_action(zone, {:spawn, 45_535, _})
    assert_action(zone, {:cast, :self, 47_020, :self})
    await_packet(:server_entity_destroy, 3_000)
    assert eventually(fn -> creatures_of(zone, 45_535, {0.0, 0.0, 0.0}) == [] end, 3_000)
  end
end
