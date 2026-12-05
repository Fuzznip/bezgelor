defmodule BezgelorWorld.E2E.InstanceSessionTest do
  @moduledoc """
  Instanced maps end to end with three headless clients (F4): Alpha and Beta
  group up in Northern Wilds and enter Evil from the Ether (world 3404): the
  same instance; Gamma, alone, gets its own. Beta leaves the group inside and
  is warned of its removal (ServerPendingWorldRemoval), leaves at once with
  the warning's Leave button (ClientLeavePendingRemovalInstance) and is back
  in Northern Wilds; Alpha leaves by command; `/raidinfo` answers. Every
  packet the clients receive (apart from the creature flood) is checked by the
  real client's parser.
  """
  use BezgelorDb.DataCase

  alias BezgelorDb.{Accounts, Characters, Realms}
  alias BezgelorProtocol.{PacketWriter, TcpListener}
  alias BezgelorWorld.{Instances, TestClient}

  @moduletag timeout: 400_000

  @position {4150.8, -724.1, -5382.8}
  @efte 3404
  @unchecked [:server_entity_create, :server_entity_command, :server_item_add]

  setup_all do
    {:ok, _} =
      TcpListener.start_link(
        port: 0,
        handler: BezgelorProtocol.Connection,
        handler_opts: [connection_type: :world],
        name: :e2e_instance_listener
      )

    on_exit(fn -> TcpListener.stop(:e2e_instance_listener) end)
    {:ok, port: TcpListener.get_port(:e2e_instance_listener)}
  end

  setup do
    Application.put_env(:bezgelor_world, :gm_commands_for_all, true)

    on_exit(fn ->
      Application.delete_env(:bezgelor_world, :gm_commands_for_all)
      for i <- Instances.list(), do: Instances.force_reset(i.key)
    end)

    {:ok, alpha: player("Alpha"), beta: player("Beta", {4155.0, -724.1, -5382.8}), gamma: player("Gamma", {4160.0, -724.1, -5382.8})}
  end

  defp player(prefix, {x, y, z} \\ @position) do
    email = "e2e#{System.unique_integer([:positive])}@test.com"
    {:ok, account} = Accounts.create_account(email, "password123")
    session_key = :crypto.strong_rand_bytes(16)
    {:ok, account} = Accounts.update_session_key(account, Base.encode16(session_key))

    realm =
      List.first(Realms.list_realms()) ||
        elem(Realms.create_realm(%{name: "E2E", address: "127.0.0.1", port: 24000, type: :pve}), 1)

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
        level: 23,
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

    select = PacketWriter.new() |> PacketWriter.write_uint64(p.character.id) |> PacketWriter.to_binary()
    client = TestClient.send_packet(client, :client_character_select, select)
    {client, _} = TestClient.expect(client, :server_player_create, 30_000)
    loaded(client)
  end

  # The client has loaded the world it was sent: ClientEnteredWorld.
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

  # ServerChangeWorld's world id.
  defp change_world(client) do
    {client, <<low, high, _::binary>>} = TestClient.expect(client, :server_change_world, 30_000)
    {client, Bitwise.band(low + high * 256, 0x7FFF)}
  end

  defp group_up(a, b, beta_name) do
    invite = PacketWriter.new() |> PacketWriter.write_wide_string(beta_name) |> PacketWriter.write_wide_string("") |> PacketWriter.to_binary()
    a = TestClient.send_packet(a, :client_group_invite, invite)
    {a, _} = TestClient.expect(a, :server_group_join)
    {b, <<group::little-64, _::bits>>} = TestClient.expect(b, :server_group_invite_received)

    response =
      PacketWriter.new()
      |> PacketWriter.write_uint64(group)
      |> PacketWriter.write_bits(1, 1)
      |> PacketWriter.write_uint32(0)
      |> PacketWriter.to_binary()

    b = TestClient.send_packet(b, :client_group_invite_response, response)
    {b, _} = TestClient.expect(b, :server_group_join)
    {a, _} = TestClient.expect(a, :server_group_member_add)
    BezgelorWorld.Group.Manager.sync()
    {a, b, group}
  end

  defp key_of(character_id) do
    Enum.find_value(Instances.list(), fn i -> if Map.has_key?(i.occupants, character_id), do: i.key end)
  end

  test "a group shares an instance, a solo player gets its own; leaving the group inside, and leaving", ctx do
    a = enter(ctx.port, ctx.alpha)
    b = enter(ctx.port, ctx.beta)
    g = enter(ctx.port, ctx.gamma)
    {alpha, beta, gamma} = {ctx.alpha.character.id, ctx.beta.character.id, ctx.gamma.character.id}

    {a, b, group} = group_up(a, b, ctx.beta.character.name)

    # Alpha goes in: a new instance of world 3404, its settings, at its entrance.
    a = chat(a, "!instance enter #{@efte}")
    {a, world} = change_world(a)
    assert world == @efte
    {a, _settings} = TestClient.expect(a, :server_instance_settings)
    a = loaded(a)

    # Beta follows: the group's instance.
    b = chat(b, "!instance enter #{@efte}")
    {b, @efte} = change_world(b)
    b = loaded(b)

    # Gamma, not in the group: its own.
    g = chat(g, "!instance enter #{@efte}")
    {g, @efte} = change_world(g)
    g = loaded(g)

    _ = Instances.Manager.call(:list)
    {@efte, group_instance} = key_of(alpha)
    assert key_of(beta) == {@efte, group_instance}
    assert {@efte, solo_instance} = key_of(gamma)
    assert solo_instance != group_instance
    assert Enum.find(Instances.list(), &(&1.key == {@efte, group_instance})).owner == {:group, group}
    assert BezgelorWorld.Zone.Instance.player_count({@efte, group_instance}) == 2
    assert BezgelorWorld.Zone.Instance.player_count({@efte, solo_instance}) == 1

    # Beta leaves the group inside: a removal warning, then Leave now.
    leave = PacketWriter.new() |> PacketWriter.write_uint64(group) |> PacketWriter.write_bits(0, 1) |> PacketWriter.to_binary()
    b = TestClient.send_packet(b, :client_group_leave, leave)
    {b, _} = TestClient.expect(b, :server_group_leave)
    {b, <<0>>} = TestClient.expect(b, :server_pending_world_removal, 5_000)
    b = TestClient.send_packet(b, :client_leave_pending_removal_instance, <<>>)
    # (the warning is taken off before the world changes: outside, its Leave button would do nothing)
    {b, _} = TestClient.expect(b, :server_pending_world_removal_cancel, 5_000)
    {b, 426} = change_world(b)
    b = loaded(b)
    assert {:ok, _} = BezgelorWorld.Zone.Instance.get_entity({426, 1}, BezgelorCore.EntityId.player(beta))

    # The group disbanded too (two members): Alpha is warned as well; it leaves by command.
    {a, _} = TestClient.expect(a, :server_pending_world_removal, 5_000)
    a = chat(a, "!instance leave")
    {a, _} = TestClient.expect(a, :server_pending_world_removal_cancel, 5_000)
    {a, 426} = change_world(a)
    a = loaded(a)

    # Gamma leaves too; /raidinfo: no lockouts (expeditions have none).
    g = chat(g, "!instance leave")
    {g, 426} = change_world(g)
    g = loaded(g)
    g = TestClient.send_packet(g, :client_raid_info_request, <<>>)
    {g, <<0::little-32>>} = TestClient.expect(g, :server_raid_info_response)

    _ = Instances.Manager.call(:list)
    assert Enum.all?(Instances.list(), &(&1.occupants == %{}))

    Enum.each([a, b, g], &TestClient.close/1)
  end
end
