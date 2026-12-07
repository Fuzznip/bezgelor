defmodule BezgelorWorld.Instances.ResetCommandTest do
  @moduledoc """
  The GM command `/c instance reset [all|<worldId>]` through the real handlers:
  it answers in chat only (never the portal dialog's ServerInstanceResetResult
  or ServerInstanceResetFailed, which the client's InstanceSettings addon reads
  through a dialog window that is not open, a Lua error), it says what it did,
  and it clears the character's saves so the next `/c instance enter` makes a
  fresh instance. The test process is the player's connection.
  """
  use BezgelorDb.DataCase

  import BezgelorWorld.TestHelpers

  alias BezgelorCore.EntityId
  alias BezgelorDb.{Accounts, Characters, Realms}
  alias BezgelorProtocol.Connection
  alias BezgelorProtocol.Handler.{CharacterSelectHandler, WorldEntryHandler}
  alias BezgelorProtocol.PacketReader
  alias BezgelorWorld.Instances
  alias BezgelorWorld.Instances.{Commands, Manager}
  alias BezgelorWorld.Zone.{Instance, InstanceSupervisor}

  @open 625
  @efte 3404
  @ga 1462

  setup do
    {:ok, account} =
      Accounts.create_account(
        "ireset#{System.unique_integer([:positive])}@test.com",
        "password123"
      )

    realm =
      List.first(Realms.list_realms()) ||
        elem(
          Realms.create_realm(%{
            name: "InstRealm",
            address: "127.0.0.1",
            port: 24000,
            type: :pve
          }),
          1
        )

    {:ok, character} =
      Characters.create_character(account.id, %{
        realm_id: realm.id,
        name: "Iresetter#{System.unique_integer([:positive])}",
        sex: 0,
        race: 1,
        class: 1,
        faction_id: 167,
        level: 25,
        world_id: @open,
        world_zone_id: 0,
        location_x: 10.0,
        location_y: 20.0,
        location_z: 30.0
      })

    on_exit(fn ->
      for {world, id} <- [{@open, 1}] ++ Enum.map(Instances.list(), & &1.key) do
        Instances.force_reset({world, id})
        InstanceSupervisor.stop_instance(world, id)
      end
    end)

    state = %Connection{
      connection_type: :world,
      state: :authenticated,
      buffer: <<>>,
      session_data: %{account_id: account.id}
    }

    {:ok, character: character, state: state}
  end

  defp log_in(state, character) do
    {:reply_multi_world_encrypted, [{:server_world_enter, _} | _], state} =
      CharacterSelectHandler.handle(<<character.id::little-64>>, state)

    enter_world(state)
  end

  defp enter_world(state) do
    {:reply_multi_world_encrypted, packets, state} = WorldEntryHandler.handle(<<>>, state)
    assert {:server_player_entered_world, _} = List.last(packets)
    _ = Manager.call(:list)
    state
  end

  # The command's packets must be chat lines only; their text.
  defp reset(state, args) do
    {packets, state} = Commands.run(["reset" | args], state)
    assert Enum.map(packets, &elem(&1, 0)) == [:server_chat]
    [{:server_chat, payload}] = packets
    {system_text(payload), state}
  end

  defp system_text(payload) do
    {:ok, 2, r} = PacketReader.read_bits(PacketReader.new(payload), 14)
    {:ok, _chat_id, r} = PacketReader.read_bits(r, 64)
    {:ok, _flags, r} = PacketReader.read_bits(r, 3)
    {:ok, _from_realm_id, r} = PacketReader.read_bits(r, 14)
    {:ok, _from_id, r} = PacketReader.read_bits(r, 64)
    {:ok, _from_name, r} = PacketReader.read_wide_string(r)
    {:ok, _from_realm, r} = PacketReader.read_wide_string(r)
    {:ok, _presence, r} = PacketReader.read_bits(r, 3)
    {:ok, text, _r} = PacketReader.read_wide_string(r)
    text
  end

  test "every form with nothing to reset answers in chat, says so, and sends no reset result",
       %{character: character, state: state} do
    state = log_in(state, character)

    for args <- [[], ["all"], ["3173"], ["382"]] do
      {text, _state} = reset(state, args)
      assert text =~ "Nothing to reset", "#{inspect(args)}: #{text}"
    end

    {text, _state} = reset(state, ["nonsense"])
    assert text =~ "Usage"
  end

  test "inside the instance it is in use and stays; after leaving it is reset and the next enter is new",
       %{character: character, state: state} do
    state = log_in(state, character)
    {_packets, state} = Commands.run(["enter", "#{@efte}"], state)
    state = enter_world(state)
    key = state.session_data.zone_key

    {text, state} = reset(state, ["#{@efte}"])
    assert text =~ "in use"
    assert text =~ "#{@efte}"
    assert Enum.any?(Instances.list(), &(&1.key == key))

    {_packets, state} = Commands.run(["leave"], state)
    state = enter_world(state)

    {text, state} = reset(state, [])
    assert text =~ "Reset world #{@efte}"

    wait_until(fn ->
      BezgelorWorld.ProcessLookup.whereis(BezgelorWorld.ZoneRegistry, key) == nil
    end)

    {_packets, state} = Commands.run(["enter", "#{@efte}"], state)
    state = enter_world(state)
    assert state.session_data.zone_key != key
  end

  test "a saved (locked) instance: the reset clears the save and the next enter is a fresh instance",
       %{character: character, state: state} do
    state = log_in(state, character)
    {_packets, state} = Commands.run(["enter", "#{@ga}", "veteran"], state)
    state = enter_world(state)
    key = state.session_data.zone_key

    [boss] =
      Instance.creatures_in_range(key, {-1147.05, -111.38, -520.53}, 30.0)
      |> Enum.filter(&(&1.entity.creature_id == 49_198))

    player = EntityId.player(character.id)

    {:ok, :killed, _} =
      Instance.damage_creature(key, boss.entity.guid, player, boss.entity.max_health + 1)

    wait_until(fn -> BezgelorDb.Instances.lockout(character.id, @ga, 1) != nil end)

    {_packets, state} = Commands.run(["leave"], state)
    state = enter_world(state)

    {text, state} = reset(state, ["#{@ga}"])
    assert text =~ "save"
    assert BezgelorDb.Instances.lockout(character.id, @ga, 1) == nil

    wait_until(fn ->
      BezgelorWorld.ProcessLookup.whereis(BezgelorWorld.ZoneRegistry, key) == nil
    end)

    {_packets, state} = Commands.run(["enter", "#{@ga}", "veteran"], state)
    state = enter_world(state)
    new_key = state.session_data.zone_key
    assert new_key != key

    assert [_boss] =
             Instance.creatures_in_range(new_key, {-1147.05, -111.38, -520.53}, 30.0)
             |> Enum.filter(&(&1.entity.creature_id == 49_198))
  end

  test "in a group but not its leader: the group's instances are not reset and the reply says why",
       %{character: character, state: state} do
    state = log_in(state, character)
    leader = 900_000_000 + System.unique_integer([:positive])
    {:ok, group_id} = BezgelorWorld.Group.Manager.form_group([leader, character.id], leader)

    on_exit(fn ->
      BezgelorWorld.Group.Manager.leave_group(character.id, group_id)
      BezgelorWorld.Group.Manager.leave_group(leader, group_id)
    end)

    {text, _state} = reset(state, ["all"])
    assert text =~ "leader"
  end
end
