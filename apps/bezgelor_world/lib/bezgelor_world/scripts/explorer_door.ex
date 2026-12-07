defmodule BezgelorWorld.Scripts.ExplorerDoor do
  @moduledoc """
  The Explorer Door of First Strike Mine (Algoroc, "The Final Showdown" 3930), the way to the hidden chamber.
  Player reports 160, 534, 924, 1092, 1309: pulling the Strange Lever opened nothing.

  The door (Creature2 17462) is in the captured data as an object spawn of entity type 4 on map prop 884629, and
  two levers stand beside it, one on each side: 17463 ("Explorer Door Trigger In") and 20371 ("Explorer Door
  Trigger out"). Their activate spell (Spell4 39182, "Activate Explorer Door") is an Activate and a RavelSignal
  for retail's script. `Zone.Creatures` spawns the door shut (`@scripted_doors`) and this script opens it when
  either lever is used (`{:door, ..., :open}`, StandState State1).

  Designed (docs/design/designed-values.md, "The Explorer Door"): how long it stays open is our choice
  (`open_ms/0`, 60 seconds, renewed by every use). Retail probably shut the door behind the player; its delay is
  not known. A player who comes back to a shut door opens it with the lever on the chamber side (20371). There is
  no check for a player standing in the doorway: the door shuts on its timer. Logs `[ExplorerDoor]`.
  """
  use BezgelorWorld.Script, map: [51]

  require Logger

  alias BezgelorWorld.Script.Context

  @levers [17_463, 20_371]
  @door 17_462
  @open_ms 60_000

  @doc "How long the door stays open after a lever is used (ms)."
  def open_ms, do: @open_ms

  @impl true
  def on_load(_ctx), do: {[], %{uses: 0}}

  @impl true
  def on_activate(player, %{creature_id: lever}, _kind, ctx) when lever in @levers do
    s = Context.state(ctx)
    uses = s.uses + 1

    Logger.info("[ExplorerDoor] #{Map.get(player, :name)} opens the Explorer Door (use #{uses})")

    {[{:door, {:creature_id, @door}, :open}, {:timer, :close, @open_ms, uses}], %{s | uses: uses}}
  end

  def on_activate(_player, _unit, _kind, _ctx), do: :ok

  # One state for both levers: only the latest use of either closes the door.
  @impl true
  def on_timer(:close, uses, ctx) do
    if Context.state(ctx).uses == uses,
      do: [{:door, {:creature_id, @door}, :close}],
      else: :ok
  end

  def on_timer(_name, _data, _ctx), do: :ok
end
