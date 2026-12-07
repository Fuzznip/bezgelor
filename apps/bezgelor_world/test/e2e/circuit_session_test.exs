defmodule BezgelorWorld.E2E.CircuitSessionTest do
  @moduledoc """
  End to end through the real world listener with `BezgelorWorld.TestClient`
  (every packet the server sends is checked by the real client's parser): a
  Weaponsmith at the Gallow Crafting Station starts a circuit craft of the
  Novice's Training Brand (schematic 5599), reads the socket's group in
  ServerCraftingCurrentCraft, chooses a property (Rating_CritChanceIncrease),
  one charge step and a power core in ClientCraftingComplexCraft, and gets the
  brand with its circuit data on the wire (ServerItemAdd) and in the database.
  Then it relogs-in-place: a second craft is refused for too much charge and the
  client's craft ends with a failed ServerCraftingFinish.
  """
  use BezgelorDb.DataCase

  alias BezgelorDb.{Accounts, Characters, Realms}
  alias BezgelorProtocol.{PacketReader, PacketWriter, TcpListener}
  alias BezgelorWorld.{Inventory, TestClient, Tradeskills}
  alias BezgelorWorld.Crafting.Circuit
  alias BezgelorWorld.Zone.Instance

  @moduletag timeout: 400_000

  @station {4205.015, -1041.89, -3980.783}
  # A property of each crafting group (1 Air ... 6 Life; Fusion takes any): the player picks one that matches
  @property_of_group %{1 => 32, 2 => 29, 3 => 47, 4 => 34, 5 => 56, 6 => 5, 7 => 34}
  @quartz_core 13_940

  setup_all do
    {:ok, _} =
      TcpListener.start_link(
        port: 0,
        handler: BezgelorProtocol.Connection,
        handler_opts: [connection_type: :world],
        name: :e2e_circuit_listener
      )

    on_exit(fn -> TcpListener.stop(:e2e_circuit_listener) end)
    {:ok, port: TcpListener.get_port(:e2e_circuit_listener)}
  end

  defp new_character do
    email = "circuit#{System.unique_integer([:positive])}@test.com"
    {:ok, account} = Accounts.create_account(email, "password123")
    session_key = :crypto.strong_rand_bytes(16)
    {:ok, account} = Accounts.update_session_key(account, Base.encode16(session_key))

    realm =
      List.first(Realms.list_realms()) ||
        elem(Realms.create_realm(%{name: "E2E", address: "127.0.0.1", port: 24000, type: :pve}), 1)

    {x, y, z} = @station

    {:ok, character} =
      Characters.create_character(account.id, %{
        realm_id: realm.id,
        name: "Smith#{System.unique_integer([:positive])}",
        sex: 0,
        race: 1,
        class: 1,
        level: 10,
        faction_id: 167,
        world_id: 51,
        world_zone_id: 21,
        location_x: x,
        location_y: y,
        location_z: z
      })

    %{account: account, email: email, session_key: session_key, character: character}
  end

  defp u32s(values), do: values |> Enum.reduce(PacketWriter.new(), &PacketWriter.write_uint32(&2, &1)) |> PacketWriter.to_binary()

  defp give(cid, item_id, count) do
    {:ok, model} = cid |> Inventory.load() |> Inventory.create(item_id, count, :admin)
    {:ok, _} = Inventory.commit(model)
  end

  # ClientCraftingComplexCraft: cast u32, station u32, schematic u32, CraftStats u64, power core 18,
  # Assault/Support delta u32, count 3, count x charge steps (u32, two's complement)
  defp complex_craft(station, schematic, stats, core, apsp, charges) do
    w =
      PacketWriter.new()
      |> PacketWriter.write_uint32(0)
      |> PacketWriter.write_uint32(station)
      |> PacketWriter.write_uint32(schematic)
      |> PacketWriter.write_uint64(stats)
      |> PacketWriter.write_bits(core, 18)
      |> PacketWriter.write_uint32(apsp)
      |> PacketWriter.write_bits(length(charges), 3)

    charges |> Enum.reduce(w, &PacketWriter.write_uint32(&2, Bitwise.band(&1, 0xFFFFFFFF))) |> PacketWriter.to_binary()
  end

  # ServerCraftingCurrentCraft: schematic 15 bits, CraftStats 64, GlyphData 32
  defp current_craft(payload) do
    r = PacketReader.new(payload)
    {:ok, schematic, r} = PacketReader.read_bits(r, 15)
    {:ok, _stats, r} = PacketReader.read_bits(r, 64)
    {:ok, glyph, _} = PacketReader.read_bits(r, 32)
    {schematic, glyph}
  end

  # ServerCraftingFinish: pass 1 bit, schematic 15, item 18
  defp finish_result(payload) do
    r = PacketReader.new(payload)
    {:ok, pass, r} = PacketReader.read_bits(r, 1)
    {:ok, _schematic, r} = PacketReader.read_bits(r, 15)
    {:ok, item, _} = PacketReader.read_bits(r, 18)
    {pass == 1, item}
  end

  test "choose a property, charge and power core; the brand carries them", %{port: port} do
    who = new_character()
    cid = who.character.id
    player = BezgelorCore.EntityId.player(cid)

    # 5599: 4 Iron Chunk + 2 Iron Wiring, and a Quartz Power Core (quality 3, level 12)
    give(cid, 81_821, 4)
    give(cid, 81_866, 2)
    give(cid, @quartz_core, 1)

    client =
      port
      |> TestClient.connect()
      |> TestClient.hello_realm(who.account.id, who.session_key, who.email)
      |> TestClient.send_packet(:client_character_list, <<>>)
      |> TestClient.expect(:server_character_list)
      |> elem(0)

    select = PacketWriter.new() |> PacketWriter.write_uint64(cid) |> PacketWriter.to_binary()
    client = TestClient.send_packet(client, :client_character_select, select)
    {client, _} = TestClient.expect(client, :server_player_create, 30_000)
    {client, _} = TestClient.expect(client, :server_professions_load, 30_000)
    {client, _} = TestClient.expect(client, :server_profession_modifiers, 30_000)
    client = TestClient.send_packet(client, :client_entered_world, <<21::little-16>>)
    {client, _} = TestClient.expect(client, :server_player_entered_world, 300_000)
    {client, _} = TestClient.collect(client, 500)
    client = TestClient.clear(client)

    # -- the trainer: Weaponsmith --
    client = TestClient.send_packet(client, :client_tradeskill_learn, u32s([1, 0]))
    {client, _} = TestClient.expect(client, :server_profession_update)
    assert Tradeskills.tiers(cid)[1] == 1

    :ok = Instance.player_moved({51, 1}, player, @station, {0.0, 0.0, 0.0})
    station = Instance.creatures_in_range({51, 1}, @station, 10.0) |> Enum.find(&(&1.entity.creature_id == 21_793))
    assert station, "the Gallow Crafting Station is not spawned"
    station_guid = station.entity.guid

    # -- start: ClientCraftingCraftItemAutoCraft with cast id 0 opens the circuit craft --
    client = TestClient.send_packet(client, :client_crafting_craft_item_auto_craft, u32s([0, station_guid, 5599, 1]))
    {client, current} = TestClient.expect(client, :server_crafting_current_craft, 30_000)
    assert {5599, glyph_data} = current_craft(current)
    # the server picked the socket's crafting group and sent it as GlyphData
    assert [group, 0, 0, 0, 0] = Circuit.groups_from_glyph_data(glyph_data)
    assert group in 1..7
    client = TestClient.clear(client)

    # -- complete: a property of that group in the socket, one charge step, the Quartz Power Core --
    property = @property_of_group[group]
    # CraftStats: the client sends each socket's property plus one (WildStar64 0x14059d660)
    payload = complex_craft(station_guid, 5599, property + 1, @quartz_core, 0, [1])
    client = TestClient.send_packet(client, :client_crafting_complex_craft, payload)
    {client, finish} = TestClient.expect(client, :server_crafting_finish, 60_000)
    assert {true, 81_281} = finish_result(finish)
    {client, _} = TestClient.collect(client, 300)

    stored = cid |> BezgelorDb.Inventory.get_items() |> Enum.find(&(&1.item_id == 81_281))
    assert %{"props" => [^property | _], "charges" => [1 | _], "core" => @quartz_core, "level" => 12} = stored.circuit
    assert cid |> Inventory.load() |> Inventory.item_count(@quartz_core) == 0

    # -- a second craft with too much charge is refused and ends with a failed finish --
    give(cid, 81_821, 4)
    give(cid, 81_866, 2)
    give(cid, @quartz_core, 1)
    client = TestClient.clear(client)
    client = TestClient.send_packet(client, :client_crafting_craft_item_auto_craft, u32s([0, station_guid, 5599, 1]))
    {client, _} = TestClient.expect(client, :server_crafting_current_craft, 30_000)
    client = TestClient.send_packet(client, :client_crafting_complex_craft, complex_craft(station_guid, 5599, property + 1, @quartz_core, 0, [4]))
    {client, finish} = TestClient.expect(client, :server_crafting_finish, 30_000)
    assert {false, 0} = finish_result(finish)
    assert cid |> Inventory.load() |> Inventory.item_count(81_821) == 4
    TestClient.close(client)
  end
end
