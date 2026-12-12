defmodule BezgelorWorld.Zone.CombatHooks do
  @moduledoc """
  Combat rules the zone instance applies around the spell pipeline, kept out
  of `Zone.Instance` (one-line hooks there):

    * **Moment of Opportunity.** A creature whose cast (one with a cast bar:
      a castTime, or a channel's channelMaxTime) is interrupted by crowd control that got through
      its interrupt armor gets a Moment of Opportunity: it casts
      "MoO - 4s" (Spell4 30334, CCState 9 Vulnerability on itself for 4 s:
      it can't act and takes 50% more damage, `Spell.DamageCalculator`).
      Its viewers are told the cast stopped (ServerSpellFinish), as the
      client's cast bar would otherwise run on. Retail: "Interrupting a
      telegraph cast gives a MoO: the creature is stunned, its bar turns
      purple and it takes +50% damage" (docs/research/2026-10-11-combat-audit.md);
      which MoO spell the server used in the open world is designed (the
      data's world one, "MoO - 4s"; the others are "(Dungeon Only)").
  """

  require Logger

  alias BezgelorProtocol.PacketWriter
  alias BezgelorProtocol.Packets.World.{ServerSpellFinish, ServerSpellInterrupted1}

  # CastResult CasterMovement: the only result for which the client ends every telegraph of a spell
  # (0x1405a5550 -> 0x14053e1b0; as for a creature that dies mid-cast, `Zone.Instance`).
  @cast_result_ends_telegraphs 0x22

  @moo_spell 30334

  @doc "The Spell4 a creature casts on itself for its Moment of Opportunity."
  def moo_spell, do: @moo_spell

  @doc """
  Tell everyone (`broadcast.(opcode, payload)`) that each real cast (one with a
  cast bar: `Spell.CastMethod.duration/1`, so a channel's channelMaxTime counts, Wrathbone's Ground and Pound) in
  `pending` stopped, as `{cast id, Spell4 id}`. A cast that drew a warning area is
  first ended with ServerSpellInterrupted1, since a Finish alone leaves the area filling to its end.
  """
  @spec casts_stopped(map(), (atom(), binary() -> any())) :: [{non_neg_integer(), non_neg_integer()}]
  def casts_stopped(pending, broadcast) do
    casts = for {id, %{spell4: spell4}} <- pending, BezgelorWorld.Spell.CastMethod.duration(spell4) > 0, do: {id, spell4.id}

    for {id, cast} <- pending, match?([_ | _], Map.get(cast, :telegraphs)) do
      packet = %ServerSpellInterrupted1{server_unique_id: id, cast_result: @cast_result_ends_telegraphs, cancel_cast: true}
      {:ok, writer} = ServerSpellInterrupted1.write(packet, PacketWriter.new())
      broadcast.(:server_spell_interrupted1, PacketWriter.to_binary(writer))
    end

    for {id, _spell4_id} <- casts do
      {:ok, writer} = ServerSpellFinish.write(%ServerSpellFinish{server_unique_id: id}, PacketWriter.new())
      broadcast.(:server_spell_finish, PacketWriter.to_binary(writer))
    end

    casts
  end

  @doc """
  A creature's casts were interrupted: `pending` is its caster's pending casts
  before the interrupt. Tells everyone (`broadcast.(opcode, payload)`) each
  real cast stopped and returns the Moment of Opportunity request for the
  creature to cast, or nil.
  """
  @spec creature_interrupted(non_neg_integer(), map(), (atom(), binary() -> any()), non_neg_integer() | nil) ::
          map() | nil
  def creature_interrupted(guid, pending, broadcast, moo_spell \\ nil) do
    casts = casts_stopped(pending, broadcast)

    case casts do
      [] ->
        nil

      [{_id, spell4_id} | _] ->
        Logger.debug("[Combat] creature #{guid} interrupted casting #{spell4_id}: Moment of Opportunity")
        Bezgelor.Events.emit(:combat_moment_of_opportunity, %{spell4_id: spell4_id})
        # (a boss's script can name its own: `moo_spell` in its encounter). It names
        # the creature itself as the target: the rows of an encounter's own Moment of
        # Opportunity aim at the primary target (the tutorial turrets' 85472, targetFlags 2),
        # those of "MoO - 4s" at the caster.
        %{spell4_id: moo_spell || @moo_spell, target_id: guid, user_initiated: false, ignore_global_cooldown: true}
    end
  end
end
