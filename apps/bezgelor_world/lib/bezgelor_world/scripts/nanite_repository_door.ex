defmodule BezgelorWorld.Scripts.NaniteRepositoryDoor do
  @moduledoc """
  The Explorer door of Celestion's Nanite Repository (player report 996: the door does not open). The door
  (Creature2 33455, an irising door on map prop 1547489) and its controller (33456, activate spell 1817) are
  both captured; the zone loader skipped the door, so the controller had nothing to open.
  `Zone.Creatures` spawns the door shut (`@scripted_doors`) and this script opens it when the controller is used.

  Designed (docs/design/designed-values.md, "The Nanite Repository door"): that the controller opens this door is
  read from the unit descriptions; how long it stays open is our choice (`open_ms/0`, 10 minutes, renewed by
  every use). Logs `[NaniteDoor]`.
  """
  use BezgelorWorld.Script, map: [51]

  require Logger

  alias BezgelorWorld.Script.Context

  @controller 33_456
  @door 33_455
  @open_ms 600_000

  @doc "How long the door stays open after the controller is used (ms)."
  def open_ms, do: @open_ms

  @impl true
  def on_load(_ctx), do: {[], %{uses: 0}}

  @impl true
  def on_activate(player, %{creature_id: @controller}, _kind, ctx) do
    s = Context.state(ctx)
    uses = s.uses + 1

    Logger.info(
      "[NaniteDoor] #{Map.get(player, :name)} opens the Nanite Repository door (use #{uses})"
    )

    {[{:door, {:creature_id, @door}, :open}, {:timer, :close, @open_ms, uses}], %{s | uses: uses}}
  end

  def on_activate(_player, _unit, _kind, _ctx), do: :ok

  # Only the latest use closes the door.
  @impl true
  def on_timer(:close, uses, ctx) do
    if Context.state(ctx).uses == uses,
      do: [{:door, {:creature_id, @door}, :close}],
      else: :ok
  end

  def on_timer(_name, _data, _ctx), do: :ok
end
