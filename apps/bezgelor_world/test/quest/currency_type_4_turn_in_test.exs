defmodule BezgelorWorld.Quest.CurrencyType4TurnInTest do
  @moduledoc """
  Turn-ins of quests that pay a character currency other than credits (Quest2Reward type 3, objectId a
  CurrencyType id). On 1.1.4 the quest store credited only CurrencyTypes 1, 5, 7 and 9, so a work order
  paying Crafting Vouchers (CurrencyType 4) was refused with `{:unsupported_currency, 4}` and the whole
  turn-in rolled back: production report 1691 (quest 5091, "Work Orders", 111 vouchers and item 82659) and
  hundreds of rollbacks of 5091, 9026, 9028, 9438 and 9469 since 12-05. 577 quests pay vouchers; 59 more pay
  Renown (2), Elder Gems (3) or Shade's Eve silver (6), which the store refused the same way.
  """
  use BezgelorDb.DataCase

  import ExUnit.CaptureLog

  alias BezgelorDb.{Characters, Quests}
  alias BezgelorWorld.Quest.{DbStore, QuestLog, Relations}
  alias BezgelorWorld.Zone.PlayerQuests

  # The work order of report 1691: 111 Crafting Vouchers and item 82659.
  @work_order 5091
  # Pays 250 Crafting Vouchers, nothing else (rolled back on 1.1.4 too).
  @vouchers_quest 9438

  setup do
    previous = Application.fetch_env(:bezgelor_world, :quest_store)
    Application.put_env(:bezgelor_world, :quest_store, DbStore)

    on_exit(fn ->
      case previous do
        {:ok, v} -> Application.put_env(:bezgelor_world, :quest_store, v)
        :error -> Application.delete_env(:bezgelor_world, :quest_store)
      end
    end)

    {_account, character} = account_with_character()
    Characters.set_experience(character.id, 50_000, 18)
    {:ok, character: Characters.get_character(character.id)}
  end

  defp info(character) do
    %{
      character: %{
        id: character.id,
        level: character.level,
        total_xp: character.total_xp || 0,
        rest_bonus_xp: 0,
        race: character.race,
        class: character.class,
        faction_id: 167
      },
      quests: QuestLog.new(DbStore.load(character.id)),
      guid: 1
    }
  end

  # Achieved (state 2), then handed in to its receiver (for 5091 the Work Order board).
  defp turn_in(character, quest_id) do
    DbStore.save_quest(character.id, %{id: quest_id, state: 2, flags: 0, objectives: [], reset: nil})

    receivers = Relations.receivers(quest_id)
    assert receivers != []
    PlayerQuests.complete(info(character), quest_id, 0, false, %{visible_creatures: receivers})
  end

  defp vouchers(character_id) do
    {:ok, currency} = Characters.get_or_create_currency(character_id)
    currency.crafting_vouchers
  end

  test "the quest store credits Crafting Vouchers (CurrencyType 4)", %{character: c} do
    assert DbStore.add_currency(c.id, 4, 111) == {:ok, 111}
    assert vouchers(c.id) == 111
  end

  test "the quest store credits every CurrencyType a quest pays (1-7, 9)", %{character: c} do
    for type <- [1, 2, 3, 4, 5, 6, 7, 9] do
      assert {:ok, total} = DbStore.add_currency(c.id, type, 5), "CurrencyType #{type} refused"
      assert total >= 5
    end
  end

  test "work order 5091 is handed in, pays 111 vouchers and does not roll back", %{character: c} do
    log = capture_log(fn -> send(self(), {:result, turn_in(c, @work_order)}) end)
    assert_received {:result, {_info, out}}

    refute log =~ "rolled back"
    refute log =~ "unsupported_currency"
    assert out != []
    assert Quests.has_completed?(c.id, @work_order)
    assert vouchers(c.id) == 111
  end

  test "quest 9438 is handed in and pays 250 vouchers", %{character: c} do
    log = capture_log(fn -> send(self(), {:result, turn_in(c, @vouchers_quest)}) end)
    assert_received {:result, {_info, out}}

    refute log =~ "rolled back"
    assert out != []
    assert Quests.has_completed?(c.id, @vouchers_quest)
    assert vouchers(c.id) == 250
  end
end
