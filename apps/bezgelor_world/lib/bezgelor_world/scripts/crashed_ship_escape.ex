defmodule BezgelorWorld.Scripts.CrashedShipEscape do
  @moduledoc """
  The last steps of "Blaze of Glory" aboard the crashed ships of Western Grimvault (world 1061): Exile 8099 on the
  Widowmaker, Dominion 7685 on the Fist of Azrion.

    * With the self-destruct system set, the player makes for the exit console (the second step).
      The doors are sealed: coming up to the console does the step, and the quest giver's calls about the doors and the
      empty pod follow by themselves (CommunicatorMessages 5015 and 5016, 4167 and 4168).
    * Getting into the Vacant Cryo Pod does the last step. The player is set down outside, beside the wreck, and sees
      the ship blow up from there (`BezgelorWorld.Cinematic.CrashedShipEscape`).

  Two recordings of the live game show the step done some 10 m from the pod, before the player touches the console
  (iut8KFnDgkQ at 12:49, Bfzosh-Ny0w at 11:13). Designed: the reach (`@reach`), and the landing on the client's points
  44886 and 34146 beside the pod's place.

  The scene plays when the player is outside, so that it is the wreck they see and not a black screen. A client that
  never says it is there gets it after `@grace_ms`.
  """
  # Its own objectives: by the general rule for a step done by going somewhere (type 22) the marker, which is the
  # ship's entrance, would do it outside.
  use BezgelorWorld.Script, map: 1061, objectives: [14_346, 14_629]

  alias BezgelorWorld.Cinematic.CrashedShipEscape.{FistOfAzrion, Widowmaker}
  alias BezgelorWorld.Script.Context

  @accepted 1
  @achieved 2

  # Cryomere, the zone round the wrecks.
  @outside 2751
  @grace_ms 8_000
  # How near the exit console the escape step is done (m).
  @reach 15.0

  @ships %{
    8099 => %{escape: 14_629, landing: 44_886, scene: Widowmaker},
    7685 => %{escape: 14_346, landing: 34_146, scene: FistOfAzrion}
  }
  @quests Map.keys(@ships)

  @doc "How near the exit console the escape step is done (m)."
  def reach, do: @reach

  @impl true
  def on_signal(:at_exit, {guid, quest}, ctx) when quest in @quests do
    with @accepted <- Context.quest_state(ctx, guid, quest),
         [set, escaped | _] when set >= 1 and escaped == 0 <-
           Context.quest_objectives(ctx, guid, quest) do
      [{:advance_objective, guid, @ships[quest].escape, 1}]
    else
      _ -> :ok
    end
  end

  def on_signal(_name, _data, _ctx), do: :ok

  @impl true
  def on_quest_state_change(%{guid: guid}, quest, @achieved, @accepted, ctx)
      when quest in @quests do
    {[
       {:teleport, guid, {:world_location, @ships[quest].landing}},
       {:timer, {:outside, guid}, @grace_ms, guid}
     ], Map.put(leaving(ctx), guid, quest)}
  end

  def on_quest_state_change(_player, _quest, _new, _old, _ctx), do: :ok

  @impl true
  def on_enter_zone(%{guid: guid}, @outside, ctx), do: play(guid, ctx)
  def on_enter_zone(_player, _zone, _ctx), do: :ok

  @impl true
  def on_timer({:outside, guid}, guid, ctx), do: play(guid, ctx)
  def on_timer(_name, _data, _ctx), do: :ok

  @impl true
  def on_remove_from_map(%{guid: guid}, ctx) do
    if Map.has_key?(leaving(ctx), guid),
      do: {[{:cancel_timer, {:outside, guid}}], Map.delete(leaving(ctx), guid)},
      else: :ok
  end

  defp play(guid, ctx) do
    case Map.pop(leaving(ctx), guid) do
      {nil, _} ->
        :ok

      {quest, rest} ->
        {[{:cancel_timer, {:outside, guid}}, {:cinematic, guid, @ships[quest].scene}], rest}
    end
  end

  defp leaving(ctx), do: Context.state(ctx) || %{}

  defmodule WidowmakerExit do
    @moduledoc "A player comes up to the Widowmaker's exit console (Creature2 46792): told to the map script."
    use BezgelorWorld.Script, creature: 46_792, range: 15.0

    @impl true
    def on_enter_range(%{type: :player, guid: guid}, _ctx),
      do: [{:signal, :map, :at_exit, {guid, 8099}}]

    def on_enter_range(_entity, _ctx), do: :ok
  end

  defmodule AzrionExit do
    @moduledoc "A player comes up to the Fist of Azrion's exit console (Creature2 38467): told to the map script."
    use BezgelorWorld.Script, creature: 38_467, range: 15.0

    @impl true
    def on_enter_range(%{type: :player, guid: guid}, _ctx),
      do: [{:signal, :map, :at_exit, {guid, 7685}}]

    def on_enter_range(_entity, _ctx), do: :ok
  end
end
