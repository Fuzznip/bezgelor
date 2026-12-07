defmodule BezgelorWorld.Zone.LiveEventHooks do
  @moduledoc """
  The units of live events in a zone (`BezgelorWorld.LiveEvents`): `sync/1` puts up the units of
  the events that are on and takes down those of events that are not. Open worlds only; an event's
  own instanced world spawns from its instance data and is closed while the event is off.
  """

  require Logger

  alias BezgelorWorld.LiveEvents
  alias BezgelorWorld.Zone.Creatures

  @doc "The zone `state` as the events want it now: `{state, guids of the units put up}`."
  @spec sync(map()) :: {map(), [non_neg_integer()]}
  def sync(%{instance_id: 1} = state) do
    wanted = Map.new(LiveEvents.spawn_defs(state.zone_id), &{&1.live_event, &1})

    standing =
      for {guid, %{spawn_def: %{live_event: key}}} <- state.zone_creatures.creatures,
          into: %{},
          do: {key, guid}

    creatures =
      for {key, guid} <- standing, not Map.has_key?(wanted, key), reduce: state.zone_creatures do
        cs -> Creatures.remove(cs, guid)
      end

    {creatures, added} =
      for {key, spawn_def} <- Enum.sort(wanted),
          not Map.has_key?(standing, key),
          reduce: {creatures, []} do
        {cs, added} ->
          case Creatures.spawn_dynamic(cs, spawn_def) do
            {{:ok, guid}, cs} ->
              {cs, [guid | added]}

            {{:error, reason}, cs} ->
              Logger.warning(
                "[LiveEvent] #{inspect(key)}: creature #{spawn_def.creature_id} not spawned: #{inspect(reason)}"
              )

              {cs, added}
          end
      end

    {%{state | zone_creatures: creatures}, Enum.reverse(added)}
  end

  def sync(state), do: {state, []}
end
