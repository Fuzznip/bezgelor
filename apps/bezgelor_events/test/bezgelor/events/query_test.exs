defmodule Bezgelor.Events.QueryTest do
  use BezgelorDb.DataCase, async: false

  alias BezgelorDb.Accounts
  alias Bezgelor.Events.{Event, PlayerView, Query, Rollups, Taxonomy}
  alias Bezgelor.Events.Sink.Postgres

  defp write(name, attrs, at \\ DateTime.utc_now()) do
    :ok = Postgres.write_events([Event.to_row(Taxonomy.fetch(name), attrs, DateTime.to_unix(at, :microsecond))])
  end

  defp account do
    {:ok, a} = Accounts.create_account("q#{System.unique_integer([:positive])}@test.local", "password")
    a
  end

  setup do
    me = account()
    other = account()
    mine = create_character!(me.id, %{name: "Mine#{rand()}"})
    alt = create_character!(me.id, %{name: "Alt#{rand()}"})
    theirs = create_character!(other.id, %{name: "Theirs#{rand()}"})
    {:ok, me: me, other: other, mine: mine, alt: alt, theirs: theirs}
  end

  defp rand, do: System.unique_integer([:positive]) |> Integer.to_string() |> String.to_charlist() |> Enum.map(&(&1 + 49)) |> to_string()

  test "filters, involvement and keyset pages", %{mine: mine, theirs: theirs} do
    t0 = DateTime.add(DateTime.utc_now(), -60, :second)
    for i <- 1..5, do: write(:quest_completed, %{character_id: mine.id, quest_id: i}, DateTime.add(t0, i, :second))
    write(:combat_kill, %{character_id: theirs.id, creature_id: 9, participant_character_ids: [mine.id]})
    write(:chat_message, %{character_id: theirs.id, channel: 4, length: 3})

    assert length(Query.list(%{character_id: mine.id})) == 5
    assert length(Query.list(%{involving: mine.id})) == 6
    assert [%{type: "combat.kill"}] = Query.list(%{involving: mine.id, type: "combat.kill"})
    assert Query.list(%{involving: mine.id, category: :social}) == []

    [a, b] = Query.list(%{character_id: mine.id}, limit: 2)
    assert a.subject_id == 5 and b.subject_id == 4
    [c, d] = Query.list(%{character_id: mine.id}, limit: 2, before: {b.occurred_at, b.id})
    assert c.subject_id == 3 and d.subject_id == 2

    assert Query.count(%{involving: mine.id}) == 6
    assert {"quest.completed", 5} in Query.type_counts(%{character_id: mine.id})
  end

  test "unhandled client messages are ranked by connections", %{me: me, other: other} do
    from = DateTime.add(DateTime.utc_now(), -3600, :second)

    sent = fn opcode, account ->
      write(:packet_unhandled, %{opcode: opcode, server: :world, account_id: account.id})
    end

    for account <- [me, other, other], do: sent.(:client_often, account)
    sent.(:client_rare, me)

    write(
      :packet_unhandled,
      %{opcode: :client_old, server: :world},
      DateTime.add(from, -60, :second)
    )

    assert [
             %{
               opcode: "client_often",
               server: "world",
               connections: 3,
               accounts: 2,
               last_seen: %DateTime{}
             },
             %{opcode: "client_rare", connections: 1, accounts: 1}
           ] = Query.unhandled_messages(from, DateTime.add(DateTime.utc_now(), 60, :second))
  end

  test "CSV rows quote, neutralise formulas and never carry the raw IP" do
    write(:session_login, %{account_id: 4242, ip: "10.2.3.4", server: :auth})
    [row] = Query.list(%{account_id: 4242})
    csv = IO.iodata_to_binary([Query.csv_header(), Query.csv_row(row)])
    refute csv =~ "10.2.3.4"
    assert csv =~ row.ip_hash
    assert IO.iodata_to_binary(Query.csv_field("=SUM(A1)")) == "'=SUM(A1)"
    assert IO.iodata_to_binary(Query.csv_field("a,b")) == "\"a,b\""
  end

  describe "the player's view" do
    test "their own and participated events only, player-visible types only", ctx do
      %{me: me, mine: mine, alt: alt, theirs: theirs, other: other} = ctx
      write(:quest_completed, %{character_id: mine.id, quest_id: 1})
      write(:mail_sent, %{character_id: theirs.id, mail_id: 7, participant_character_ids: [alt.id], recipient_character_id: alt.id, credits: 5})
      write(:duel_finished, %{character_id: theirs.id, participant_character_ids: [theirs.id, mine.id], loser_character_id: mine.id})
      write(:session_login, %{account_id: me.id, ip: "10.0.0.9", server: :auth})
      write(:currency_changed, %{account_id: me.id, character_id: nil, currency_id: 9, amount: 5, source: :admin})
      # Not theirs to see: another player's own event, staff-only events about them.
      write(:quest_completed, %{character_id: theirs.id, quest_id: 2})
      write(:session_login, %{account_id: other.id, ip: "10.0.0.8", server: :auth})
      write(:social_mute, %{character_id: mine.id, by_account_id: 1})
      write(:alert_raised, %{account_id: me.id, rule: :abuse_login_account, character_id: nil})
      write(:session_login_failed, %{account_id: me.id, reason: :bad_password, ip: "10.0.0.9"})
      write(:admin_action, %{account_id: 1, participant_character_ids: [mine.id], action: "character.rename"})

      rows = PlayerView.page(me.id, limit: 100)
      types = rows |> Enum.map(& &1.type) |> Enum.sort()
      assert types == Enum.sort(~w(quest.completed mail.sent duel.finished session.login currency.changed))

      # Other players by character name only; ids, accounts, IPs and hashes never.
      duel = Enum.find(rows, &(&1.type == "duel.finished"))
      assert duel.character == theirs.name
      assert duel.data["loser"] == mine.name
      assert duel.with == [mine.name]

      mail = Enum.find(rows, &(&1.type == "mail.sent"))
      assert mail.data["recipient"] == alt.name

      login = Enum.find(rows, &(&1.type == "session.login"))
      encoded = Jason.encode!(rows)
      refute encoded =~ "10.0.0.9"
      refute Map.has_key?(login, :ip_hash) or Map.has_key?(login.data, "ip_hash")
      refute encoded =~ ~s("account_id")

      # One character only.
      assert [%{type: "quest.completed"}, %{type: "duel.finished"}] =
               PlayerView.page(me.id, character_id: mine.id, limit: 100) |> Enum.sort_by(& &1.type, :desc)

      # Another account's character can't be asked for.
      assert PlayerView.page(me.id, character_id: theirs.id) == []
    end

    test "the export holds every event of theirs and nothing else, and their rollups", ctx do
      %{me: me, mine: mine, theirs: theirs} = ctx
      for q <- 1..30, do: write(:quest_completed, %{character_id: mine.id, quest_id: q})
      write(:quest_completed, %{character_id: theirs.id, quest_id: 99})

      k = {div(System.os_time(:second), 60) * 60, "combat.damage_dealt", :character, Integer.to_string(mine.id), "amount"}
      :ok = Postgres.write_rollups(Rollups.rows([{k, 3, 300}]))
      k2 = {elem(k, 0), "combat.damage_dealt", :character, Integer.to_string(theirs.id), "amount"}
      :ok = Postgres.write_rollups(Rollups.rows([{k2, 1, 100}]))

      export = PlayerView.export(me.id)
      assert length(export.events) == 30
      assert Enum.all?(export.events, &(&1.character == mine.name))
      assert [%{count: 3, character_id: name}] = export.combat_rollups
      assert name == mine.name

      csv = IO.iodata_to_binary(PlayerView.export_csv(me.id))
      assert length(String.split(String.trim(csv), "\r\n")) == 31
      refute csv =~ theirs.name
    end

    test "the summary counts and sums their data", %{me: me, mine: mine} do
      write(:character_level_up, %{character_id: mine.id, level: 4})
      write(:session_logout, %{character_id: mine.id, played_s: 600})
      write(:currency_changed, %{character_id: mine.id, currency_id: 1, amount: 50, source: :loot})
      write(:currency_changed, %{character_id: mine.id, currency_id: 1, amount: -20, sink: :repair})

      now = DateTime.utc_now()
      s = PlayerView.summary(me.id, DateTime.add(now, -3600, :second), DateTime.add(now, 60, :second))
      assert [%{level: 4}] = s.levels
      assert [%{seconds: seconds}] = s.playtime
      assert Decimal.to_integer(seconds) == 600
      assert Enum.any?(s.economy, &(&1.reason == "loot" and &1.direction == "source"))
      assert Enum.any?(s.economy, &(&1.reason == "repair" and &1.direction == "sink"))
    end
  end

  describe "dashboards" do
    test "quest funnel, economy, zone activity, population, rollups", %{mine: mine} do
      write(:quest_accepted, %{character_id: mine.id, quest_id: 10, world_id: 3})
      write(:quest_accepted, %{character_id: mine.id + 1, quest_id: 10, world_id: 3})
      write(:quest_completed, %{character_id: mine.id, quest_id: 10, world_id: 3})
      write(:currency_changed, %{character_id: mine.id, currency_id: 1, amount: 50, source: :quest})

      minute = div(System.os_time(:second), 60) * 60
      :ok = Postgres.write_rollups(Rollups.rows([{{minute, "world.online", :global, "", "players"}, 2, 6.0, 2.0, 4.0}]))
      :ok = Postgres.write_rollups(Rollups.rows([{{minute, "combat.cast", :global, "", "count"}, 7, 0}]))

      now = DateTime.utc_now()
      {from, to} = {DateTime.add(now, -3600, :second), DateTime.add(now, 3600, :second)}

      assert [%{quest_id: 10, accepted: 2, completed: 1, abandoned: 0}] = Query.quest_funnel(from, to)
      assert [%{reason: "quest", direction: "source"}] = Query.economy(from, to)
      assert [%{world_id: 3, characters: 2, quests: 1}] = Query.zone_activity(from, to)
      assert [%{max: 4.0}] = Query.population(from, to)
      assert [%{type: "combat.cast", count: count}] = Query.rollups(["combat.cast"], "global", "", from, to)
      assert Decimal.to_integer(count) == 7
      assert [%{type: "combat.cast"}] = Query.rollups(["combat.cast"], "global", nil, from, to, "day")
    end
  end
end
