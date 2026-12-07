defmodule BezgelorWorld.Tradeskills.LevelGatesTest do
  @moduledoc """
  The levels at which tradeskills open (the client's texts: "Find a Tradeskill Hub to learn
  tradeskills at level 10", Farming "learned automatically at level 10", Runecrafting at 15).
  New learners wait; a character keeps what it already has. Cooking is unchanged.
  """
  use BezgelorDb.DataCase

  alias BezgelorProtocol.Packets.World.Tradeskills, as: P
  alias BezgelorWorld.Tradeskills

  @cooking 2
  @weaponsmith 1
  @mining 13
  @farming 20
  @runecrafting 22

  setup do
    {_account, character} = account_with_character()
    {:ok, cid: character.id, c: %{id: character.id, name: character.name}}
  end

  defp known(cid), do: cid |> Tradeskills.list() |> Enum.map(& &1.tradeskill_id) |> Enum.sort()

  test "a tradeskill is learned from level 10", %{c: c, cid: cid} do
    assert {:error, :level_too_low} = Tradeskills.learn(Map.put(c, :level, 9), @mining, 0)
    assert known(cid) == []
    assert {:ok, _} = Tradeskills.learn(Map.put(c, :level, 10), @mining, 0)
    assert known(cid) == [@mining]
  end

  test "Farming comes at level 10 and Runecrafting at 15; Cooking as before", %{cid: cid} do
    Tradeskills.enter_world(cid, 9)
    assert known(cid) == [@cooking]
    Tradeskills.enter_world(cid, 10)
    assert known(cid) == [@cooking, @farming]
    Tradeskills.enter_world(cid, 15)
    assert known(cid) == [@cooking, @farming, @runecrafting]
  end

  test "what a character already has stays", %{c: c, cid: cid} do
    {:ok, _} = Tradeskills.learn(Map.put(c, :level, 10), @weaponsmith, 0)
    BezgelorDb.Tradeskills.put_tradeskill(cid, @runecrafting, %{xp: 0, active: true})

    Tradeskills.enter_world(cid, 3)
    assert known(cid) == [@weaponsmith, @cooking, @runecrafting]
  end

  test "a level reached in play gives what it opens and tells the client", %{cid: cid} do
    Tradeskills.enter_world(cid, 9)

    assert [%P.ServerProfessionUpdate{profession: %{tradeskill_id: @farming, active: true}}] =
             Tradeskills.level_up(cid, 9, 10)

    assert Tradeskills.level_up(cid, 10, 14) == []

    assert [%P.ServerProfessionUpdate{profession: %{tradeskill_id: @runecrafting, active: true}}] =
             Tradeskills.level_up(cid, 14, 15)

    assert known(cid) == [@cooking, @farming, @runecrafting]
  end

  test "several levels at once give everything they pass", %{cid: cid} do
    Tradeskills.enter_world(cid, 1)
    assert [_, _] = Tradeskills.level_up(cid, 1, 20)
    assert known(cid) == [@cooking, @farming, @runecrafting]
  end
end
