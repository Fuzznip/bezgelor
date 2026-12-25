defmodule BezgelorWorld.Scripts.CaptivePell do
  @moduledoc """
  The captive in the cage of "Pell Interrogation" (Quest2 5500, Galeras, XAS Forward Camp; GitHub #3443): Creature2
  16600, the Thundercall Wind-Runner (`designed_scenery.json`), seen by a player who has "Taken Away" (4508) achieved
  or completed (`BezgelorWorld.Zone.VisibilityGates`).

  It rants at whoever is near: one of three lines every 15 s, as a bubble without a chat line. In a recording of the
  retail quest (https://www.youtube.com/watch?v=zleXBuwP5eE&t=396) a line comes at 0, 29.5, 105, 121, 136 and 150 s,
  before, during and after the quest, and none is missed while the cage is in the picture.
  """
  use BezgelorWorld.Script, creature: 16_600

  @every_ms 15_000
  # "You cannot stop us!", "We've learned the secrets of Veiled Canyon!", "Stormtalon will be released!"
  @lines [153_731, 153_732, 153_733]

  @doc "The LocalizedText ids of what it says."
  def lines, do: @lines

  @impl true
  def on_load(_ctx), do: [{:timer, :rant, @every_ms}]

  @impl true
  def on_timer(:rant, _data, _ctx),
    do: [{:say, :self, {:line, Enum.random(@lines)}}, {:timer, :rant, @every_ms}]

  def on_timer(_name, _data, _ctx), do: :ok
end
