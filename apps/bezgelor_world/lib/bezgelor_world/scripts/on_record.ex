defmodule BezgelorWorld.Scripts.OnRecord do
  @moduledoc """
  On Record (Quest2 7419, both factions; Malgrave, Area 77; GitHub #3419): the Protostar Formbot (Creature2 35876) puts
  the four yes/no questions of the "security safety quiz" to the player, one at each talk. Every answer counts, a yes
  and a no alike: the quiz cannot be passed ("inform him of your failure").

  From the client tables: the questions, each a spell whose cast opens the client's yes/no window (Spell4 39700 to
  39703, "Q7419 - On Record- Question 1" to "4", ClientSideInteraction 477 to 480); the Formbot's remark on each answer
  and the call that ends the quiz (CommunicatorMessages 3562 to 3571); the talks (objective 13590, TalkTo, a count of
  1000) and the four answers (objective 13589).

  From a recording of the retail quest (https://www.youtube.com/watch?v=o8PcWYjWyXc&t=4870): one Formbot; the window at
  the talk, with no greeting; the remark in a bubble at the Formbot and 25 % with each answer; the call with its portrait
  as the last answer is given. The recording answers yes each time.

  Designed (docs/design/designed-values.md, "On Record's quiz"): an answer from farther than 10 m does not count.
  """
  use BezgelorWorld.Script, map: 1061, objectives: [13_589]

  alias BezgelorWorld.Script.Context

  @quest 7419
  @accepted 1
  @answers 13_589

  @formbot 35_876
  @range 10.0

  # `{Spell4 id, the remark on a yes, on a no}`, in order.
  @questions [
    {39_700, 326_881, 326_888},
    {39_701, 326_898, 326_903},
    {39_702, 326_908, 326_949},
    {39_703, 326_956, 326_995}
  ]

  # "Your test is complete. Please return to the Safety and Security Supervisor and inform him of your failure."
  @complete 3562

  @doc "The questions in order: `{Spell4 id, the remark's LocalizedText for a yes, for a no}`."
  def questions, do: @questions

  @impl true
  def on_activate(%{guid: guid}, %{creature_id: @formbot}, _kind, ctx) do
    with {spell4_id, _yes, _no} <- question(ctx, guid),
         false <- Context.interaction_open?(ctx, guid, spell4_id) do
      # The player casts the question; the cast's start opens the window.
      [{:apply_aura, guid, spell4_id}]
    else
      _ -> :ok
    end
  end

  def on_activate(_player, _unit, _kind, _ctx), do: :ok

  # The client sends success for a yes and failure for a no (or for the window closed with its X, or after a minute).
  @impl true
  def on_interaction_answer(_guid, _spell4_id, :cancelled, _ctx), do: :ok

  def on_interaction_answer(guid, spell4_id, answer, ctx) do
    with {^spell4_id, yes, no} <- question(ctx, guid),
         %{} = formbot <- formbot_near(ctx, guid) do
      remark = if answer == :succeeded, do: yes, else: no

      [
        {:say, formbot.guid, {:text_id, remark}},
        {:advance_objective, guid, @answers, 1}
        | if(List.last(@questions) == {spell4_id, yes, no},
            do: [{:talking_head, guid, @complete}],
            else: []
          )
      ]
    else
      _ -> :ok
    end
  end

  # The question the player is at (as many are answered as the step has counted), or nil.
  defp question(ctx, guid) do
    with @accepted <- Context.quest_state(ctx, guid, @quest),
         [_talks, answered] <- Context.quest_objectives(ctx, guid, @quest) do
      Enum.at(@questions, answered)
    else
      _ -> nil
    end
  end

  defp formbot_near(ctx, guid) do
    with %{position: position} <- Context.player(ctx, guid) do
      Enum.find(
        Context.creatures(ctx, @formbot),
        &(Context.distance(&1.position, position) <= @range)
      )
    end
  end
end
