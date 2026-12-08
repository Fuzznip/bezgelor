defmodule BezgelorProtocol.ClientOracle.ServicesPacketsTest do
  @moduledoc """
  Packets of the everyday services (bank, repair and durability, bind point and
  recall), checked against the client's own parser (accepted whole, rejected
  when cut short), and the readers of the client's requests built from the
  decompiled pack layouts.
  """
  use ExUnit.Case, async: true

  @moduletag :client_oracle

  alias BezgelorProtocol.{ClientOracle, PacketReader, PacketWriter}

  alias BezgelorProtocol.Packets.World.{
    ClientCastBindPointSpell,
    ClientRepairItems,
    ClientStuck,
    ServerBindPoint,
    ServerCombatLog,
    ServerEntityCreate,
    ServerEntitlement,
    ServerItemDurabilityUpdate,
    ServerPlayerCreate,
    ServerRepairCompleted,
    ServerRewardPropertySet,
    ServerVendorItemsUpdated
  }

  defp cut(payload), do: binary_part(payload, 0, byte_size(payload) - 1)

  defp check(opcode, module, packet) do
    payload = ClientOracle.encode(module, packet)
    assert :ok = ClientOracle.accepts?(opcode, payload)
    assert {:error, _} = ClientOracle.accepts?(opcode, cut(payload))
    payload
  end

  describe "server packets" do
    test "ServerItemDurabilityUpdate (0x01A7): item guid and the durability fraction" do
      payload =
        check(
          :server_item_durability_update,
          ServerItemDurabilityUpdate,
          %ServerItemDurabilityUpdate{
            item_guid: 0x1122_3344_5566,
            durability: 0.75
          }
        )

      assert <<0x1122_3344_5566::little-64, 0.75::little-float-32>> = payload
    end

    test "ServerRepairCompleted (0x014D) has no payload" do
      payload = ClientOracle.encode(ServerRepairCompleted, %ServerRepairCompleted{})
      assert payload == <<>>
      assert :ok = ClientOracle.accepts?(:server_repair_completed, payload)
    end

    test "ServerVendorItemsUpdated (0x090B) of an empty shop (a vendor without published stock)" do
      check(:server_vendor_items_updated, ServerVendorItemsUpdated, %ServerVendorItemsUpdated{
        guid: 0x4000_0010,
        categories: [],
        items: [],
        sell_price_multiplier: 1.0,
        buy_price_multiplier: 1.0
      })
    end

    test "ServerBindPoint (0x016D): a 16-bit BindPoint id" do
      payload = check(:server_bind_point, ServerBindPoint, %ServerBindPoint{bind_point_id: 21})
      assert <<21::little-16>> = payload
    end

    test "ServerEntitlement (0x0918): ExtraBankSlots" do
      check(:server_entitlement, ServerEntitlement, %ServerEntitlement{entitlement: 27, count: 3})
    end

    test "ServerPremiumRewards (0x092C) with the BankSlots property" do
      check(
        :server_reward_property_set,
        ServerRewardPropertySet,
        ServerRewardPropertySet.with_bank_slots(5)
      )
    end

    test "ServerCombatLog (0x0247) durability loss, type 29" do
      payload =
        check(:server_combat_log, ServerCombatLog, %ServerCombatLog{
          entry: {:durability_loss, %{unit_id: 0x2000_0001, amount: 0.1}}
        })

      # the entry type is the first 6 bits
      assert Bitwise.band(:binary.first(payload), 0x3F) == 29
    end

    test "ServerPlayerCreate (0x025E) carries the bind point and ExtraBankSlots" do
      packet = %ServerPlayerCreate{
        faction_id: 167,
        bind_point_id: 21,
        entitlements: [{27, 3}]
      }

      payload = check(:server_player_create, ServerPlayerCreate, packet)

      without = ClientOracle.encode(ServerPlayerCreate, %ServerPlayerCreate{faction_id: 167})
      refute payload == without
    end

    test "a bind point entity (EntityType 19) has the creature id alone, no unit stats" do
      state = %{
        entity: %BezgelorCore.Entity{
          guid: 0x4000_0003,
          type: :creature,
          name: "Transmat Terminal",
          level: 1,
          position: {4136.58, -1058.25, -4088.81},
          rotation: {2.9, 0.0, 0.0},
          health: 10,
          max_health: 10,
          creature_id: 10_483,
          faction: 219
        },
        template: %{display_info: 22_371, max_health: 10, level: 1, faction: :neutral},
        ai: BezgelorCore.AI.new({4136.58, -1058.25, -4088.81}, wander_enabled: false),
        spawn_def: %{
          entity_type: 19,
          creature_id: 10_483,
          display_info: 22_371,
          faction1: 219,
          faction2: 219
        },
        world_id: 51
      }

      packet = ServerEntityCreate.from_creature(state)
      assert packet.entity_type == 19
      assert packet.stats == []
      assert packet.properties == []

      payload = ClientOracle.encode(ServerEntityCreate, packet)
      assert :ok = ClientOracle.accepts?(:server_entity_create, payload)

      assert {:error, _} =
               ClientOracle.accepts?(
                 :server_entity_create,
                 binary_part(payload, 0, byte_size(payload) - 4)
               )
    end
  end

  # The client's pack functions (WildStar64): ClientRepairItems 0x014C is three
  # uint64 (0x140088e60); ClientStuck 0x0831 is 3 bits and a uint32 (0x14007c7c0);
  # ClientCastBindPointSpell 0x0098 is two uint32 (0x14007ec70).
  describe "client packet readers" do
    test "ClientRepairItems: item guid, guild id, price" do
      payload = <<4242::little-64, 0::little-64, 777::little-64>>

      assert {:ok, %ClientRepairItems{guild_id: 0, item_guid: 4242, price: 777}, _} =
               ClientRepairItems.read(PacketReader.new(payload))

      # Captured from the live client: RepairItemVendor on item 321, then RepairAllItemsVendor.
      one = Base.decode16!("410100000000000000000000000000000000000000000000")

      assert {:ok, %ClientRepairItems{item_guid: 321, guild_id: 0, price: 0}, _} =
               ClientRepairItems.read(PacketReader.new(one))

      all = Base.decode16!("00000000000000000000000000000000F44A4C0000000000")

      assert {:ok, %ClientRepairItems{item_guid: 0, guild_id: 0, price: 4_999_924}, _} =
               ClientRepairItems.read(PacketReader.new(all))

      # Guild:RepairAllItemsVendor for guild 8: the guild id in the second field, the price all ones.
      guild = Base.decode16!("00000000000000000800000000000000FFFFFFFFFFFFFFFF")

      assert {:ok, %ClientRepairItems{item_guid: 0, guild_id: 8, price: 0xFFFF_FFFF_FFFF_FFFF}, _} =
               ClientRepairItems.read(PacketReader.new(guild))

      assert {:error, _} = ClientRepairItems.read(PacketReader.new(binary_part(payload, 0, 16)))
    end

    test "ClientStuck: a 3-bit action, then the cast id" do
      payload =
        PacketWriter.new()
        |> PacketWriter.write_bits(1, 3)
        |> PacketWriter.write_bits(0xAABBCCDD, 32)
        |> PacketWriter.flush_bits()
        |> PacketWriter.to_binary()

      assert {:ok, %ClientStuck{action: 1, cast_id: 0xAABBCCDD}, _} =
               ClientStuck.read(PacketReader.new(payload))

      assert ClientStuck.recall_bind() == 1
      assert ClientStuck.recall_house() == 2
      assert ClientStuck.recall_death() == 3
    end

    test "ClientCastBindPointSpell: cast id, then the terminal's unit id" do
      payload = <<5::little-32, 0x4000_0003::little-32>>

      assert {:ok, %ClientCastBindPointSpell{cast_id: 5, unit_id: 0x4000_0003}, _} =
               ClientCastBindPointSpell.read(PacketReader.new(payload))
    end
  end
end
