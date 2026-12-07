defmodule BezgelorWorld.Zone.Hazards do
  @moduledoc """
  Hazard units (lasers, traps, falling rock) cast their spell while a player is in reach.

  Such a unit is at peace with players or is drawn as an object, so it never enters a fight, and
  a creature casts only in one: an idle hazard did nothing unless a script drove it (reports 551
  and 1058).

  The rule is ours (designed; docs/design/designed-values.md, Hazards): the client tables hold
  the spells but not which unit casts one when. Each entry of the list was checked on its own:
  the spell is the unit's recorded ability (`BezgelorData.CreatureAbilities.spell_ids/1`), and a zone test
  shows that the cast hurts a player in reach. Reach and period are designed values.

  The Exile Mine (24251, spell 30674) is left out: a trigger on proximity also catches the player
  who is disarming it (quest 5593), and how close retail let a player come is not known.

  A hazard casts nothing while a script runs it, while it fights, dies or casts, or at a player
  who is dead, still loading or more than `@height_band` m above or below it. Who the spell hurts
  is the spell's and the faction rules' business (`Faction.units_hostile?/2`).
  """

  alias BezgelorWorld.Zone.CreatureCombat

  @height_band 3.0

  # Creature2 id => the spell, the ground distance (m, plus the player's hit radius) at which
  # the unit casts it, and the least time between its casts (ms). The cast is aimed at the
  # player in reach (a telegraph still lands around the unit).
  @hazards %{
    # Eldan Security Beam, the moving spot on the floor: Exo-Lab 71 (Everstar), Celestion.
    36_198 => %{spell: 35_998, reach: 2.0, every_ms: 1_000},
    33_874 => %{spell: 35_998, reach: 2.0, every_ms: 1_000},
    # Snap Trap (Celestion): the cast takes the trap away after 7 s.
    31_507 => %{spell: 46_537, reach: 1.5, every_ms: 10_000},
    # Elderoot Tendril (Everstar): the ground strike, 2 s warning.
    52_367 => %{spell: 54_518, reach: 6.0, every_ms: 6_000},
    # Falling rock (Celestion): the marked spot, 3 s warning.
    39_598 => %{spell: 38_114, reach: 2.5, every_ms: 8_000},
    # Lightning strike (Celestion): the marked spot, 2.5 s warning.
    38_674 => %{spell: 41_004, reach: 2.5, every_ms: 8_000},
    # Everstar Bee Swarm: stings for 6 s.
    46_431 => %{spell: 45_211, reach: 3.0, every_ms: 6_000}
  }

  @doc "The designed hazard list."
  @spec all() :: %{non_neg_integer() => map()}
  def all, do: @hazards

  @doc "Is this creature state a hazard on the list that no script runs?"
  @spec hazard?(map()) :: boolean()
  def hazard?(%{entity: %{creature_id: id}} = c),
    do: Map.has_key?(@hazards, id) and not Map.has_key?(c, :script_flags)

  def hazard?(_), do: false

  @doc """
  The cast an idle hazard makes now, if any: `{creature_state, [{guid, request}]}`.
  `players` is the zone's players as `CreatureCombat` sees them.
  """
  @spec cast(map(), map(), integer()) :: {map(), [{non_neg_integer(), map()}]}
  def cast(creature_state, players, now) do
    with true <- ready?(creature_state, now),
         hazard = Map.fetch!(@hazards, creature_state.entity.creature_id),
         position = CreatureCombat.current_position(creature_state, now),
         {guid, player} <- nearest(players, position, hazard.reach) do
      {Map.put(creature_state, :hazard_ready_at, now + hazard.every_ms),
       [{creature_state.entity.guid, request(hazard, guid, player)}]}
    else
      _ -> {creature_state, []}
    end
  end

  defp ready?(c, now) do
    hazard?(c) and c.ai.state not in [:combat, :evade, :dead] and (c.entity.health || 0) > 0 and
      Map.get(c, :busy) != true and (Map.get(c, :casting_until) || now) <= now and
      (Map.get(c, :hazard_ready_at) || now) <= now
  end

  defp nearest(players, {x, y, z}, reach) do
    players
    |> Enum.filter(fn {_, p} ->
      {px, py, pz} = p.position

      p.alive? and not Map.get(p, :arriving?, false) and abs(py - y) <= @height_band and
        :math.sqrt((px - x) ** 2 + (pz - z) ** 2) <= reach + p.hit_radius
    end)
    |> Enum.min_by(
      fn {_, %{position: {px, _, pz}}} -> (px - x) ** 2 + (pz - z) ** 2 end,
      fn -> nil end
    )
  end

  defp request(hazard, guid, player),
    do: %{
      spell4_id: hazard.spell,
      target_id: guid,
      target_position: player.position,
      user_initiated: false
    }
end
