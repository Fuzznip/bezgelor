defmodule BezgelorWorld.Scripts.ShipDepartments do
  @moduledoc """
  The departments behind the sick bays of the two crashed ships of Western Grimvault (world 1061), 5150 of the
  Widowmaker and YYZ of the Fist of Azrion.

  "The Weapon" (Exile 8105, Dominion 7691): taking it plays the scene in which the paddock's force field goes out
  (`BezgelorWorld.Cinematic.DepartmentWeapon`), and the field (46982, 42455) is open from then on, so that the player can
  get to the beast. No script opened it before. It closes when nobody in the world is on the quest any more.

  Two recordings of the live game show it (iut8KFnDgkQ from 9:02, Bfzosh-Ny0w from 9:33). Designed: that the field is
  open for everyone while one player fights, and when it closes.
  """
  use BezgelorWorld.Script, map: 1061

  alias BezgelorWorld.Cinematic.DepartmentWeapon.{BigBaby, XPeriment}
  alias BezgelorWorld.Script.Context

  @accepted 1

  @weapons %{
    8105 => %{field: 46_982, scene: BigBaby},
    7691 => %{field: 42_455, scene: XPeriment}
  }
  @quests Map.keys(@weapons)

  @doc "The quests of the two beasts."
  def quests, do: @quests

  # Back in the world with the quest still on (a login, a restart): the field is out, without the scene.
  @impl true
  def on_enter_zone(%{guid: guid}, _zone, ctx) do
    for quest <- @quests,
        Context.quest_state(ctx, guid, quest) == @accepted,
        do: field(quest, :open)
  end

  @impl true
  def on_quest_state_change(%{guid: guid}, quest, @accepted, old, _ctx)
      when quest in @quests and old != @accepted,
      do: [{:cinematic, guid, @weapons[quest].scene}, field(quest, :open)]

  def on_quest_state_change(%{guid: guid}, quest, _new, @accepted, ctx) when quest in @quests,
    do: close(quest, guid, ctx)

  def on_quest_state_change(_player, _quest, _new, _old, _ctx), do: :ok

  @impl true
  def on_remove_from_map(%{guid: guid}, ctx) do
    Enum.flat_map(@quests, fn quest ->
      if Context.quest_state(ctx, guid, quest) == @accepted, do: close(quest, guid, ctx), else: []
    end)
  end

  defp field(quest, state), do: {:door, {:creature_id, @weapons[quest].field}, state}

  defp close(quest, leaving, ctx) do
    others =
      Enum.any?(Context.players_on_quests(ctx, [quest]), fn guid ->
        guid != leaving and Context.quest_state(ctx, guid, quest) == @accepted
      end)

    if others, do: [], else: [field(quest, :close)]
  end
end
