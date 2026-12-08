defmodule BezgelorWorld.Handler.InspectHandlerTest do
  @moduledoc """
  ClientInspectPlayerRequest end to end: another player in the zone is inspected and the reply
  carries that player's equipped items, not their bags (production report 696, "cant inspect
  people").
  """
  use BezgelorDb.DataCase

  alias BezgelorCore.{Entity, EntityId}
  alias BezgelorDb.{Accounts, Characters, Realms, Repo}
  alias BezgelorDb.Schema.InventoryItem
  alias BezgelorProtocol.{PacketReader, PacketWriter}
  alias BezgelorWorld.Handler.InspectHandler
  alias BezgelorWorld.Zone.{Instance, InstanceSupervisor}

  @chest 81_359
  @weapon 81_346
  @in_bag 447

  setup do
    email = "inspect#{System.unique_integer([:positive])}@test.com"
    {:ok, account} = Accounts.create_account(email, "password123")

    realm =
      List.first(Realms.list_realms()) ||
        elem(
          Realms.create_realm(%{
            name: "InspectRealm",
            address: "127.0.0.1",
            port: 24000,
            type: :pve
          }),
          1
        )

    {:ok, character} =
      Characters.create_character(account.id, %{
        realm_id: realm.id,
        name: "Inspected#{System.unique_integer([:positive])}",
        sex: 0,
        race: 1,
        class: 1,
        faction_id: 167,
        world_id: 426,
        world_zone_id: 1
      })

    stored = [{@chest, :equipped, 0}, {@weapon, :equipped, 16}, {@in_bag, :bag, 3}]

    for {item_id, container, slot} <- stored do
      {:ok, _} =
        %InventoryItem{}
        |> InventoryItem.changeset(%{
          character_id: character.id,
          item_id: item_id,
          container_type: container,
          bag_index: 0,
          slot: slot,
          quantity: 1,
          max_stack: 1
        })
        |> Repo.insert()
    end

    world_id = 931_000 + System.unique_integer([:positive])
    {:ok, _} = InstanceSupervisor.start_instance(world_id, 1, %{id: world_id, name: "Test"})
    on_exit(fn -> InstanceSupervisor.stop_instance(world_id, 1) end)

    guid = EntityId.player(character.id)

    entity = %Entity{
      guid: guid,
      type: :player,
      name: character.name,
      level: 1,
      position: {0.0, 0.0, 0.0}
    }

    :ok = Instance.enter({world_id, 1}, entity, Map.put(character, :appearance, nil), sink())

    # The inspector: another session in the same world.
    state = %{
      session_data: %{character_id: -1, world_id: world_id, instance_id: 1, entity_guid: 1}
    }

    {:ok, guid: guid, state: state, character_id: character.id}
  end

  defp sink, do: spawn_link(fn -> Process.sleep(:infinity) end)

  defp request(unit_id),
    do: PacketWriter.new() |> PacketWriter.write_uint32(unit_id) |> PacketWriter.to_binary()

  # UnitId, the 5-bit count, and the first Item's Guid, Unknown0, ItemId and ItemLocation.
  defp decode(binary) do
    {:ok, unit_id, r} = PacketReader.read_bits(PacketReader.new(binary), 32)
    {:ok, count, r} = PacketReader.read_bits(r, 5)
    {:ok, _guid, r} = PacketReader.read_bits(r, 64)
    {:ok, _unknown, r} = PacketReader.read_bits(r, 64)
    {:ok, item_id, r} = PacketReader.read_bits(r, 18)
    {:ok, location, r} = PacketReader.read_bits(r, 9)
    {:ok, slot, _r} = PacketReader.read_bits(r, 32)
    {unit_id, count, {item_id, location, slot}}
  end

  test "the reply lists the inspected player's equipped items", %{guid: guid, state: state} do
    assert {:reply_multi_world_encrypted, [{:server_inspect_player_response, payload}], _state} =
             InspectHandler.handle(request(guid), state)

    {unit_id, count, first} = decode(payload)
    assert unit_id == guid
    assert count == 2
    # Equipped (location 0): the chest piece in slot 0 comes first.
    assert first == {@chest, 0, 0}
  end

  # The client averages EffectiveItemLevel over these items for Unit:GetEffectiveItemLevel; with 0
  # on every item each inspected player read item level 0.
  test "each inspected item carries its item level (Item2 PowerLevel)", %{guid: guid, character_id: id} do
    levels =
      for item <- InspectHandler.response(guid, id).items,
          into: %{},
          do: {item.item_id, item.effective_item_level}

    {:ok, %{power_level: chest}} = BezgelorData.Store.get(:items, @chest)
    {:ok, %{power_level: weapon}} = BezgelorData.Store.get(:items, @weapon)
    assert chest > 0 and weapon > 0
    assert levels == %{@chest => chest, @weapon => weapon}
  end

  test "a unit that is no player here gets no answer", %{state: state} do
    assert {:ok, ^state} = InspectHandler.handle(request(0x4000_0001), state)
  end
end
