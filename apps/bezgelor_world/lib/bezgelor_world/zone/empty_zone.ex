defmodule BezgelorWorld.Zone.EmptyZone do
  @moduledoc """
  A zone with no player in it and nothing under way rests on the three ticks between its once-a-second
  (idle) ticks. On production, zone 1061/1 (22,500 creatures) ticked four times a second with nobody in
  it, at a p95 of 54 ms: about a fifth of a core spent on no one.

  ## The rule (designed, docs/design/designed-values.md, "Empty zones")

  The idle tick always runs, as before, players or not: it is where respawned and scripted units, loot
  expiry and every timer the tick checks get looked at. After it, the zone notes whether it is **quiet**:
  no player and no creature fighting or running home from a fight (`:combat`, `:evade`). That one look
  over every creature is made once a second, on the idle tick.

  A tick between two idle ticks is skipped while the zone is quiet and, looked at again on that tick
  (cheap checks only):

    * no player is in the zone (one who arrives ends the rest on the next tick);
    * no creature holds a lasting effect (`Creatures` aura holders: periodic damage or healing, an aura
      that runs out);
    * no summoned creature and no trap (they expire on the tick, `Zone.Summons`, `Zone.Traps`);
    * no script instance runs on every tick (`update?`, not disabled: `Zone.ScriptHooks.creatures_ticked/4`).

  What can wait: a lift with nobody aboard going back to its bottom (`Zone.Lifts`), a path mission's
  timers (`Zone.PathHooks`, every second anyway), and anything else the tick checks against the clock
  is done on the next idle tick, at most 750 ms late, with no one there to see it. Respawns, casts, and
  every other timer are messages of their own and are not touched. `config :bezgelor_world,
  :empty_zone_rest, false` turns the rule off.
  """

  alias BezgelorWorld.Zone.{ScriptHooks, Summons, Traps}

  @idle_ticks 4

  @doc "Is the rule on? `config :bezgelor_world, :empty_zone_rest, false` turns it off."
  @spec enabled?() :: boolean()
  def enabled?, do: Application.get_env(:bezgelor_world, :empty_zone_rest, true)

  @doc """
  The zone after its idle tick has looked at it: `:empty_quiet` is true when it has no player and no
  creature in a fight or running home from one.
  """
  @spec looked(map()) :: map()
  def looked(state) do
    quiet? =
      no_players?(state) and
        not Enum.any?(state.zone_creatures.creatures, fn {_guid, c} -> c.ai.state in [:combat, :evade] end)

    Map.put(state, :empty_quiet, quiet?)
  end

  @doc "Does tick `n` rest (skip its work) in this zone? Never an idle tick, never a zone with someone or something in it."
  @spec rest?(map(), non_neg_integer()) :: boolean()
  def rest?(state, n) do
    rem(n, @idle_ticks) != 0 and Map.get(state, :empty_quiet, false) == true and enabled?() and
      no_players?(state) and
      MapSet.size(state.zone_creatures.aura_holders) == 0 and
      map_size(Summons.summons(state)) == 0 and
      map_size(Traps.traps(state)) == 0 and
      not Enum.any?(Map.values(ScriptHooks.scripts(state).instances), &updating?/1)
  end

  defp no_players?(state), do: MapSet.size(Map.get(state, :players) || MapSet.new()) == 0

  defp updating?(%{update?: true, disabled: false}), do: true
  defp updating?(_instance), do: false
end
