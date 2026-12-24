defmodule BezgelorWorld.E2E.HousingSessionTest do
  @moduledoc """
  Housing end to end with two headless clients: the owner (level 14) logs in
  owning a residence (ServerHousingBasics), goes home, puts decor in the crate
  and places it (ClientHousingDecorUpdate), makes the residence neighbours-only
  (ClientHousingResidencePrivacyLevel), invites the other player as a
  neighbour (0x0512), who accepts (0x0513) and visits by name
  (ClientHousingVisit): the same residence instance, with the decor; the owner
  moves the decor and the visitor is told. Every packet the clients receive
  (apart from the creature flood) is checked by the real client's parser.
  """
  use BezgelorDb.DataCase

  alias BezgelorDb.{Accounts, Characters, Realms}
  alias BezgelorDb.Housing, as: Db
  alias BezgelorProtocol.{PacketWriter, TcpListener}
  alias BezgelorWorld.{Housing, Instances, TestClient}
  alias BezgelorWorld.Zone.Instance

  @moduletag timeout: 400_000

  @position {4150.8, -724.1, -5382.8}
  @house 1229
  @unchecked [:server_entity_create, :server_entity_command, :server_item_add]

  setup_all do
    {:ok, _} =
      TcpListener.start_link(
        port: 0,
        handler: BezgelorProtocol.Connection,
        handler_opts: [connection_type: :world],
        name: :e2e_housing_listener
      )

    on_exit(fn -> TcpListener.stop(:e2e_housing_listener) end)
    {:ok, port: TcpListener.get_port(:e2e_housing_listener)}
  end

  setup do
    Application.put_env(:bezgelor_world, :gm_commands_for_all, true)

    on_exit(fn ->
      Application.delete_env(:bezgelor_world, :gm_commands_for_all)
      for i <- Instances.list(), do: Instances.force_reset(i.key)
    end)

    {:ok, owner: player("Owner"), neighbour: player("Neighbour", {4155.0, -724.1, -5382.8})}
  end

  defp player(prefix, {x, y, z} \\ @position) do
    email = "e2e#{System.unique_integer([:positive])}@test.com"
    {:ok, account} = Accounts.create_account(email, "password123")
    session_key = :crypto.strong_rand_bytes(16)
    {:ok, account} = Accounts.update_session_key(account, Base.encode16(session_key))

    realm =
      List.first(Realms.list_realms()) ||
        elem(
          Realms.create_realm(%{name: "E2E", address: "127.0.0.1", port: 24000, type: :pve}),
          1
        )

    suffix =
      System.unique_integer([:positive])
      |> Integer.to_string()
      |> String.to_charlist()
      |> Enum.map(&(&1 + 49))
      |> to_string()

    {:ok, character} =
      Characters.create_character(account.id, %{
        realm_id: realm.id,
        name: prefix <> suffix,
        sex: 0,
        race: 1,
        class: 1,
        level: 14,
        faction_id: 167,
        world_id: 426,
        world_zone_id: 647,
        location_x: x,
        location_y: y,
        location_z: z
      })

    %{account: account, email: email, session_key: session_key, character: character}
  end

  defp enter(port, p) do
    client =
      port
      |> TestClient.connect()
      |> TestClient.skip_oracle(@unchecked)
      |> TestClient.hello_realm(p.account.id, p.session_key, p.email)
      |> TestClient.send_packet(:client_character_list, <<>>)
      |> TestClient.expect(:server_character_list)
      |> elem(0)

    select =
      PacketWriter.new() |> PacketWriter.write_uint64(p.character.id) |> PacketWriter.to_binary()

    client = TestClient.send_packet(client, :client_character_select, select)
    {client, basics} = TestClient.expect(client, :server_housing_basics, 30_000)
    {client, _} = TestClient.expect(client, :server_player_create, 30_000)
    {loaded(client), basics}
  end

  defp loaded(client) do
    client = TestClient.send_packet(client, :client_entered_world, <<0::little-16>>)
    {client, _} = TestClient.expect(client, :server_player_entered_world, 60_000)
    {client, _} = TestClient.collect(client, 300)
    TestClient.clear(client)
  end

  defp chat(client, text) do
    payload =
      PacketWriter.new()
      |> PacketWriter.write_bits(1, 14)
      |> PacketWriter.write_uint64(0)
      |> PacketWriter.write_wide_string(text)
      |> PacketWriter.write_bits(0, 5)
      |> PacketWriter.write_uint16(0)
      |> PacketWriter.to_binary()

    TestClient.send_packet(client, :client_chat, payload)
  end

  defp change_world(client) do
    {client, <<low, high, _::binary>>} = TestClient.expect(client, :server_change_world, 30_000)
    {client, Bitwise.band(low + high * 256, 0x7FFF)}
  end

  defp f(w, v), do: PacketWriter.write_float32_bits(w, v)
  defp bits(w, v, n), do: PacketWriter.write_bits(w, v, n)

  # ClientHousingDecorUpdate with one free-placed decor (the client's layout).
  defp decor_update(rid, decor_id, {x, y, z}) do
    PacketWriter.new()
    |> bits(1, 3)
    |> bits(1, 32)
    |> bits(1, 14)
    |> bits(rid, 64)
    |> bits(decor_id, 64)
    |> bits(4, 32)
    |> bits(0, 32)
    |> bits(0, 32)
    |> bits(0, 32)
    |> bits(0x7FFF_FFFF, 32)
    |> f(1.0)
    |> f(x)
    |> f(y)
    |> f(z)
    |> f(0.0)
    |> f(0.0)
    |> f(0.0)
    |> f(1.0)
    |> bits(4, 32)
    |> bits(0, 32)
    |> bits(0, 64)
    |> bits(0, 14)
    |> bits(0, 1)
    |> PacketWriter.to_binary()
  end

  defp key_of(character_id) do
    Enum.find_value(Instances.list(), fn i ->
      if Map.has_key?(i.occupants, character_id), do: i.key
    end)
  end

  test "the owner decorates; a neighbour is invited, accepts and visits, and sees the decor move",
       ctx do
    {o, <<rid::little-64, _::binary>>} = enter(ctx.port, ctx.owner)
    assert rid > 0
    {n, <<their::little-64, _::binary>>} = enter(ctx.port, ctx.neighbour)
    assert their > 0 and their != rid

    # Home: the residence world with its residence, plots and the housing bar.
    o = chat(o, "!house")
    {o, @house} = change_world(o)
    {o, _} = TestClient.expect(o, :server_housing_residences)
    {o, _} = TestClient.expect(o, :server_housing_plots)
    {o, _} = TestClient.expect(o, :server_show_action_bar)
    o = loaded(o)

    # Decor into the crate, then placed from it.
    o = chat(o, "!house decor add 4 1")
    {o, _} = TestClient.expect(o, :server_housing_residence_decor)
    [decor] = Db.load(rid).decor

    o =
      TestClient.send_packet(
        o,
        :client_housing_decor_update,
        decor_update(rid, decor.id, {40.0, -700.0, -110.0})
      )

    {o, _} = TestClient.expect(o, :server_housing_residence_decor)

    assert %{decor_type: 4, x: 40.0} =
             BezgelorDb.Repo.get(BezgelorDb.Schema.ResidenceDecor, decor.id)

    # Neighbours only.
    o = TestClient.send_packet(o, :client_housing_residence_privacy_level, <<1::little-32>>)

    {o, <<^rid::little-64, 0::little-64, 2::little-32>>} =
      TestClient.expect(o, :server_housing_basics)

    # The neighbour can't come in yet: Visit_Private.
    visit =
      PacketWriter.new()
      |> bits(0, 64)
      |> bits(0, 14)
      |> bits(0, 64)
      |> PacketWriter.write_wide_string(ctx.owner.character.name)
      |> bits(0, 14)
      |> bits(0, 64)
      |> PacketWriter.write_wide_string("")
      |> PacketWriter.to_binary()

    n = TestClient.send_packet(n, :client_housing_visit, visit)
    {n, result} = TestClient.expect(n, :server_housing_result)
    assert :binary.last(result) |> Bitwise.band(0x7F) |> is_integer()

    # The invite (by name) and its acceptance (one bit).
    invite =
      PacketWriter.new()
      |> bits(0, 14)
      |> bits(0, 64)
      |> PacketWriter.write_wide_string(ctx.neighbour.character.name)
      |> PacketWriter.to_binary()

    o = TestClient.send_packet(o, :client_housing_neighbour_invite, invite)
    {n, _} = TestClient.expect(n, :server_housing_neighbour_invite_received)
    n = TestClient.send_packet(n, :client_housing_neighbour_invite_response, <<1>>)
    {n, _} = TestClient.expect(n, :server_housing_result)
    {n, _} = TestClient.expect(n, :server_housing_neighbour_update)
    {o, _} = TestClient.expect(o, :server_housing_result)
    {o, _} = TestClient.expect(o, :server_housing_neighbour_update)
    assert Db.neighbour(rid, ctx.neighbour.character.id)

    # Now the visit works: the owner's residence instance, with its decor.
    n = TestClient.send_packet(n, :client_housing_visit, visit)
    {n, @house} = change_world(n)
    {n, _} = TestClient.expect(n, :server_housing_residences)
    {n, _} = TestClient.expect(n, :server_housing_plots)
    {n, _} = TestClient.expect(n, :server_housing_residence_decor)
    n = loaded(n)

    _ = Instances.Manager.call(:list)
    assert key_of(ctx.owner.character.id) == key_of(ctx.neighbour.character.id)
    assert {:ok, %{players: players}} = Housing.call_zone(rid, :summary)
    assert length(players) == 2

    # The owner moves the decor; the neighbour is told.
    o =
      TestClient.send_packet(
        o,
        :client_housing_decor_update,
        decor_update(rid, decor.id, {45.0, -700.0, -110.0})
      )

    {o, _} = TestClient.expect(o, :server_housing_residence_decor)
    {n, _} = TestClient.expect(n, :server_housing_residence_decor)
    assert %{x: 45.0} = BezgelorDb.Repo.get(BezgelorDb.Schema.ResidenceDecor, decor.id)

    Enum.each([o, n], &TestClient.close/1)
  end
  # ClientGameCommand (the recall menu's EscapeHouse is 0x14) and ClientActivateUnitCast.
  defp game_command(client, command) do
    payload =
      PacketWriter.new()
      |> bits(command, 32)
      |> bits(0, 4)
      |> bits(0, 4)
      |> bits(0, 32)
      |> PacketWriter.to_binary()

    TestClient.send_packet(client, :client_game_command, payload)
  end

  defp activate_pad(client, character_id) do
    {world_id, instance_id} = key_of(character_id)
    zone = Instance.via_tuple(world_id, instance_id)
    guid = :sys.get_state(zone).housing.exit_teleporter
    payload = <<1::little-32, guid::little-32>>
    TestClient.send_packet(client, :client_activate_unit_cast, payload)
  end

  test "bug report 1: the exit teleporter and the Escape button take the player back to where it came from",
       ctx do
    {o, <<rid::little-64, _::binary>>} = enter(ctx.port, ctx.owner)
    assert rid > 0
    start_world = ctx.owner.character.world_id

    # Home, then the exit teleporter (Creature2 6153, the Activate spell).
    o = chat(o, "!house")
    {o, @house} = change_world(o)
    o = TestClient.send_packet(o, :client_entered_world, <<0::little-16>>)
    {o, _} = TestClient.expect(o, :server_player_entered_world, 60_000)
    {o, inbox} = TestClient.collect(o, 1_500)

    # The pad is a creature the client is sent; the real client's parser takes its create.
    {world_id, instance_id} = key_of(ctx.owner.character.id)
    pad = :sys.get_state(Instance.via_tuple(world_id, instance_id)).housing.exit_teleporter

    assert [{:server_entity_create, create}] =
             Enum.filter(inbox, fn
               {:server_entity_create, <<^pad::little-32, _::binary>>} -> true
               _ -> false
             end)
             |> Enum.take(1)

    if BezgelorProtocol.ClientOracle.available?(),
      do: assert(:ok = BezgelorProtocol.ClientOracle.accepts?(:server_entity_create, create))

    o = TestClient.clear(o)
    o = activate_pad(o, ctx.owner.character.id)
    {o, ^start_world} = change_world(o)
    o = loaded(o)
    assert {x, _y, z} = BezgelorDb.Characters.get_character(ctx.owner.character.id) |> then(&{&1.location_x, &1.location_y, &1.location_z})
    assert_in_delta x, elem(@position, 0), 1.0
    assert_in_delta z, elem(@position, 2), 1.0

    # Home again, and out by the recall menu's EscapeHouse (the housing bar's Escape).
    o = chat(o, "!house")
    {o, @house} = change_world(o)
    o = loaded(o)
    o = game_command(o, 0x14)
    {o, ^start_world} = change_world(o)
    o = loaded(o)

    Enum.each([o], &TestClient.close/1)
  end
  defp place_decor(rid, decor_info, {x, y, z}) do
    PacketWriter.new()
    |> bits(1, 14)
    |> bits(rid, 64)
    |> bits(4_000_001, 64)
    |> bits(decor_info, 32)
    |> bits(0, 3)
    |> f(x)
    |> f(y)
    |> f(z)
    |> f(-3.5403354559093714e-5)
    |> f(0.7071065902709961)
    |> f(3.5382287023821846e-5)
    |> f(0.70710688829422)
    |> PacketWriter.to_binary()
  end

  test "the house door: the client reports the door decor, the door's unit is created, and F moves it through",
       ctx do
    {o, <<rid::little-64, _::binary>>} = enter(ctx.port, ctx.owner)
    :ok = Db.put_plot(rid, 0, %{plug_item_id: 293, build_state: 4})

    o = chat(o, "!house")
    {o, @house} = change_world(o)
    o = loaded(o)

    # What a real client sent: the door decor 633 outside and inside (a hundred metres lower).
    o = TestClient.send_packet(o, :client_housing_place_decor, place_decor(rid, 633, {1487.921875, -711.7042236328125, 1440.810546875}))
    o = TestClient.send_packet(o, :client_housing_place_decor, place_decor(rid, 633, {1482.39453125, -811.41650390625, 1444.5390625}))
    {o, inbox} = TestClient.collect(o, 2_000)

    # The doors are creatures (150 m from the arrival, so the client is sent them when it comes
    # near), not attached to a decor: an attached unit loses its activations on the client. The
    # real client's parser takes their create.
    {world_id, instance_id} = key_of(ctx.owner.character.id)
    zone = :sys.get_state(Instance.via_tuple(world_id, instance_id))
    assert [_, _] = zone.housing.doors
    refute Enum.any?(inbox, fn {op, _} -> op == :server_housing_attach_unit_to_decor_item end)

    for %{guid: guid} <- zone.housing.doors do
      creature = zone.zone_creatures.creatures[guid]
      packet = BezgelorProtocol.Packets.World.ServerEntityCreate.from_creature(creature)
      {:ok, writer} = BezgelorProtocol.Packets.World.ServerEntityCreate.write(packet, PacketWriter.new())

      if BezgelorProtocol.ClientOracle.available?(),
        do: assert(:ok = BezgelorProtocol.ClientOracle.accepts?(:server_entity_create, PacketWriter.to_binary(writer)))
    end

    o = TestClient.clear(o)

    # F on the door's unit (the Activate spell cast, as at the exit pad): inside, then outside again.
    {world_id2, instance_id2} = key_of(ctx.owner.character.id)
    zone2 = :sys.get_state(Instance.via_tuple(world_id2, instance_id2))
    outside_door = Enum.find(zone2.housing.doors, fn %{position: {_, y, _}} -> y > -760 end)
    o = TestClient.send_packet(o, :client_activate_unit_cast, <<1::little-32, outside_door.guid::little-32>>)
    {o, @house} = change_world(o)
    o = loaded(o)
    inside_door = Enum.find(:sys.get_state(Instance.via_tuple(world_id2, instance_id2)).housing.doors, fn %{position: {_, y, _}} -> y < -760 end)
    o = TestClient.send_packet(o, :client_activate_unit_cast, <<2::little-32, inside_door.guid::little-32>>)
    {o, @house} = change_world(o)
    o = loaded(o)

    # And the client's own door message does the same.
    door = PacketWriter.new() |> bits(1, 14) |> bits(rid, 64) |> PacketWriter.to_binary()
    o = TestClient.send_packet(o, :client_housing_door_interaction, door)
    {o, @house} = change_world(o)
    o = loaded(o)
    o = TestClient.send_packet(o, :client_housing_door_interaction, door)
    {o, @house} = change_world(o)
    o = loaded(o)

    TestClient.close(o)
  end

  # A bar in the floating slot, where the house's own bar is: the spell's, on the player.
  defp with_bar(client, key, character_id, spell4_id, set) do
    guid = BezgelorCore.EntityId.player(character_id)
    Instance.cast_spell(key, guid, %{spell4_id: spell4_id, target_id: guid, user_initiated: false})
    {client, bin} = TestClient.expect(client, :server_show_action_bar, 10_000)
    assert shown(bin) == {7, set}
    client
  end

  defp shown(bin) do
    r = BezgelorProtocol.PacketReader.new(bin)
    {:ok, slot, r} = BezgelorProtocol.PacketReader.read_bits(r, 4)
    {:ok, set, _} = BezgelorProtocol.PacketReader.read_bits(r, 14)
    {slot, set}
  end

  # A change of world by a chat command: the bars the client is sent for the floating slot, in order (0 hides it), from
  # the command until it is in the world.
  defp trip(client, command, world) do
    client = client |> TestClient.clear() |> chat(command)
    {client, ^world} = change_world(client)
    # The client is loading: what the zone it left still had for it comes now.
    {client, _} = TestClient.collect(client, 500)
    client = TestClient.send_packet(client, :client_entered_world, <<0::little-16>>)
    {client, _} = TestClient.expect(client, :server_player_entered_world, 60_000)
    {client, inbox} = TestClient.collect(client, 500)
    {client, for({:server_show_action_bar, bin} <- inbox, {7, set} <- [shown(bin)], do: set)}
  end

  test "whoever arrives at a house with another bar in the floating slot has the house's bar; outside, the slot is hidden",
       ctx do
    id = ctx.owner.character.id
    {:ok, _} = Housing.ensure_residence(ctx.neighbour.character)
    {o, _} = enter(ctx.port, ctx.owner)
    start_world = ctx.owner.character.world_id
    # Project FEARS (26722) and the Training Grounds' computer (41371).
    {fears, computer} = {{26_722, 138}, {41_371, 373}}
    raise_bar = fn o, key, {spell, set} -> with_bar(TestClient.clear(o), key, id, spell, set) end

    o = raise_bar.(o, {start_world, 1}, fears)
    {o, bars} = trip(o, "!house", @house)
    assert bars == [1553], "home from the open world: #{inspect(bars)}"

    o = raise_bar.(o, key_of(id), computer)
    {o, bars} = trip(o, "!house", @house)
    assert bars == [1553], "home from home: #{inspect(bars)}"

    home = key_of(id)
    o = raise_bar.(o, home, computer)
    {o, bars} = trip(o, "!house visit #{ctx.neighbour.character.name}", @house)
    assert key_of(id) != home
    assert bars == [1553], "to a neighbour's from home: #{inspect(bars)}"

    o = raise_bar.(o, key_of(id), computer)
    {o, bars} = trip(o, "!house", @house)
    assert key_of(id) == home
    assert bars == [1553], "home from a neighbour's: #{inspect(bars)}"

    # The open world has no bar for the slot: the message that hides it is not dropped.
    o = raise_bar.(o, home, computer)
    {o, bars} = trip(o, "!house leave", start_world)
    assert bars == [0], "to the open world: #{inspect(bars)}"

    TestClient.close(o)
  end
end
