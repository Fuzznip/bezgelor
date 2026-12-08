defmodule BezgelorWorld.Zone.GiveItemEffectTest do
  @moduledoc """
  GiveItemToPlayer (Spell4Effects 43, 38 rows) did nothing. The Weapon Locker's first button,
  55643, gives the Atom Neutralizer Gun (Item2 37259): the item goes into the player's bags
  (ServerItemAdd). Every packet sent to the player is checked against the client's parser.
  """
  use BezgelorDb.DataCase

  alias BezgelorCore.{Entity, EntityId}
  alias BezgelorProtocol.ClientOracle
  alias BezgelorWorld.Zone.{Instance, InstanceSupervisor}

  @give_gun 55_643
  @gun 37_259
  @pos {1000.0, 10.0, 1000.0}

  setup do
    world_id = 962_000 + System.unique_integer([:positive])
    {:ok, _} = InstanceSupervisor.start_instance(world_id, 1, %{id: world_id, name: "Test"})
    on_exit(fn -> InstanceSupervisor.stop_instance(world_id, 1) end)

    {_account, character} = account_with_character()
    {:ok, zone: {world_id, 1}, character: character}
  end

  defp connection(tag) do
    test = self()

    spawn_link(fn ->
      loop = fn loop ->
        receive do
          {:"$gen_cast", {:send_packet, opcode, data}} ->
            verdict =
              if ClientOracle.available?(), do: ClientOracle.accepts?(opcode, data), else: :ok

            send(test, {:sent, tag, opcode, data, verdict})

          _ ->
            :ok
        end

        loop.(loop)
      end

      loop.(loop)
    end)
  end

  defp enter(zone, conn, character) do
    guid = EntityId.player(character.id)

    player = %Entity{
      guid: guid,
      type: :player,
      name: character.name,
      level: 10,
      position: @pos,
      rotation: {0.5, 0.0, 0.0},
      health: 100,
      max_health: 100
    }

    map = %{
      id: character.id,
      account_id: character.account_id,
      name: character.name,
      race: 1,
      sex: 0,
      class: 1,
      level: 10,
      faction_id: 167
    }

    :ok = Instance.enter(zone, player, map, conn)
    guid
  end

  defp await(tag, match?, timeout) do
    receive do
      {:sent, ^tag, op, data, verdict} ->
        assert verdict == :ok, "#{op} rejected by the client: #{inspect(verdict)}"
        if match?.({op, data}), do: {op, data}, else: await(tag, match?, timeout)
    after
      timeout -> flunk("#{tag}: the expected packet didn't come within #{timeout} ms")
    end
  end

  test "the Weapon Locker's first button gives the Atom Neutralizer Gun", %{zone: zone, character: character} do
    guid = enter(zone, connection(:p), character)
    Instance.cast_spell(zone, guid, %{spell4_id: @give_gun, target_id: guid, user_initiated: false})
    await(:p, &match?({:server_item_add, _}, &1), 10_000)

    model = BezgelorWorld.Inventory.load(character.id)
    assert BezgelorWorld.Inventory.has_item_count?(model, @gun, 1)
  end
end
