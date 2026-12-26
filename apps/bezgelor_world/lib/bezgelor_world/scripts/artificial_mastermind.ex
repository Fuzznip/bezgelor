defmodule BezgelorWorld.Scripts.ArtificialMastermind do
  @moduledoc """
  "Artificial Mastermind" (Quest2 7212, Exile, Malgrave, the Wreck of the Novus; GitHub #3586): what RIX, the ship's
  rogue AI, says to a player who comes for its terminals, and its end.

  Its holograms stand by the terminals and in sector 4 (`designed_scenery.json`), each for the players at its step
  (`BezgelorWorld.Zone.VisibilityGates`). The client says the lines of their GossipSets (839, 840) by itself. The
  others are bubbles without a chat line, as recordings of the retail quest show them (docs/design/designed-values.md,
  Quests):

    * by Security Terminals Alpha and Beta one line, as the player comes up to the terminal (this module);
    * in sector 5 three lines, 4.4 s apart, from the moment the player has come in (`Delta`);
    * RIX's last words, as the player has downloaded the backup (`End`).
  """
  use BezgelorWorld.Script, creature: [34_786, 34_787], range: 4.0

  alias BezgelorWorld.Script.Context

  @quest 7212
  @accepted 1
  # Terminal => the index of its step, the hologram beside it, and the LocalizedText it says.
  @terminals %{34_786 => {0, 42_366, 389_760}, 34_787 => {1, 42_367, 389_761}}

  @impl true
  def on_enter_range(%{guid: player}, ctx) do
    {step, hologram, line} = Map.fetch!(@terminals, Context.owner(ctx).creature_id)

    if step?(ctx, player, step),
      do: [{:say, {:creature_id, hologram}, {:line, line}}],
      else: :ok
  end

  @doc "Is the quest's step `index` the player's current one? (The four steps come one after another, a count of 1 each.)"
  def step?(ctx, player, index) do
    Context.quest_state(ctx, player, @quest) == @accepted and
      Enum.find_index(Context.quest_objectives(ctx, player, @quest) || [], &(&1 == 0)) == index
  end

  defmodule Delta do
    @moduledoc "RIX on the plate of sector 5: three lines to a player who comes in for Security Terminal Delta."
    use BezgelorWorld.Script, creature: 42_368, range: 17.0

    alias BezgelorWorld.Scripts.ArtificialMastermind

    @step 2
    @lines [389_763, 389_767, 390_476]
    @between_ms 4_400

    @doc "The LocalizedText ids of what it says, in order."
    def lines, do: @lines

    # A player who comes in while it speaks hears the rest.
    @impl true
    def on_enter_range(%{guid: player}, ctx) do
      speaking? = Context.state(ctx) == :speaking

      if not speaking? and ArtificialMastermind.step?(ctx, player, @step),
        do: speak(@lines),
        else: :ok
    end

    @impl true
    def on_timer(:line, lines, _ctx), do: speak(lines)
    def on_timer(_name, _data, _ctx), do: :ok

    defp speak([]), do: {[], nil}

    defp speak([line | rest]),
      do: {[{:say, :self, {:line, line}}, {:timer, :line, @between_ms, rest}], :speaking}
  end

  defmodule End do
    @moduledoc """
    RIX's end: as the last step is done, the hologram named "Unpluged" in the client's table (42369) appears beside the
    backup terminal for that player, says its last words, falls over (its Creature2ActionSet 2281, "Q7212 - Death") and
    is gone 9.5 s later. It stands on WorldLocation2 27833, 2.9 m from the terminal, which no client table names and
    where the recordings show it.
    """
    use BezgelorWorld.Script, quest: 7212

    @achieved 2
    @hologram 42_369
    @at {2052.46, -1052.379, 4095.136}
    @yaw -0.69682
    @last_words 440_708
    @gone_ms 9_500

    @impl true
    def on_quest_state_change(%{guid: player}, _quest, @achieved, _old, _ctx) do
      tag = {:end, player}

      [
        {:despawn, {:spawned, tag}},
        {:spawn, @hologram, @at, only_for: player, tag: tag, yaw: @yaw},
        {:say, {:spawned, tag}, {:line, @last_words}},
        {:timer, tag, @gone_ms}
      ]
    end

    def on_quest_state_change(_player, _quest, _new, _old, _ctx), do: :ok

    @impl true
    def on_timer({:end, _player} = tag, _data, _ctx), do: [{:despawn, {:spawned, tag}}]
    def on_timer(_name, _data, _ctx), do: :ok
  end
end
