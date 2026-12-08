defmodule BezgelorPortalWeb.Admin.EventStreamLiveTest do
  @moduledoc "The event stream's admin pages (F12): explorer, export, insights, abuse, debug, timeline."
  use BezgelorPortalWeb.AdminLiveCase, async: false
  @moduletag no_client_data: :database

  @moduletag permissions: ["stream.view"]

  import Ecto.Query

  alias BezgelorDb.Repo
  alias BezgelorDb.Schema.AdminAuditLog
  alias Bezgelor.Events.{Debug, Event, Rollups, Taxonomy}
  alias Bezgelor.Events.Sink.Postgres

  defp write(name, attrs) do
    :ok = Postgres.write_events([Event.to_row(Taxonomy.fetch(name), attrs, System.os_time(:microsecond))])
  end

  defp audit(action), do: Repo.all(from(l in AdminAuditLog, where: l.action == ^action))

  setup do
    on_exit(fn ->
      Debug.disable(:global)
    end)
  end

  describe "explorer" do
    test "lists events, filters by type and character, pages", %{conn: conn} do
      for q <- 1..60, do: write(:quest_completed, %{character_id: 777_001, quest_id: q, world_id: 3})
      write(:combat_kill, %{character_id: 777_002, creature_id: 5, participant_character_ids: [777_001]})
      write(:chat_message, %{character_id: 777_003, channel: 4, length: 9})

      {:ok, view, html} = live(conn, ~p"/admin/event-stream")
      assert html =~ "Event Stream"
      assert has_element?(view, "#type-counts")
      refute has_element?(view, "#export-csv")

      {:ok, view, _html} = live(conn, ~p"/admin/event-stream?#{%{character: 777_001}}")
      assert has_element?(view, "#stream-rows tr[id^=event-]")
      html = view |> element("#stream-rows") |> render()
      assert html =~ "combat.kill"
      refute html =~ "chat.message"
      assert has_element?(view, "#older")
      html = view |> element("#older") |> render_click()
      assert html =~ "quest.completed"
      assert has_element?(view, "#newest")

      {:ok, view, _} = live(conn, ~p"/admin/event-stream?#{%{type: "chat.message"}}")
      rows = view |> element("#stream-rows") |> render()
      assert rows =~ "chat.message"
      refute rows =~ "quest.completed"

      view |> form("#stream-filter", %{"type" => "", "character" => "777003"}) |> render_submit()
      assert_patch(view, ~p"/admin/event-stream?#{%{character: "777003"}}")
    end

    test "a bad filter explains itself", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/admin/event-stream?#{%{character: "NoSuchName"}}")
      assert has_element?(view, "#stream-notice", "No character named NoSuchName")
    end

    test "needs stream.view", %{conn: conn} do
      conn = Phoenix.ConnTest.init_test_session(conn, %{current_account_id: admin_account(["server.view_logs"]).id})
      assert {:error, {:redirect, %{to: "/admin"}}} = live(conn, ~p"/admin/event-stream")
    end
  end

  describe "export" do
    @tag permissions: ["stream.view", "stream.export"]
    test "streams CSV of the filter and is audited", %{conn: conn, admin: admin} do
      write(:session_login, %{account_id: 990_001, ip: "10.20.30.40", server: :auth})
      write(:session_login, %{account_id: 990_002, server: :auth})

      {:ok, view, _} = live(conn, ~p"/admin/event-stream")
      assert has_element?(view, "#export-csv")

      resp = get(conn, ~p"/admin/event-stream/export?#{%{account: 990_001}}")
      assert resp.status == 200
      body = response(resp, 200)
      [header | rows] = String.split(String.trim(body), "\r\n")
      assert header =~ "occurred_at,type"
      assert length(rows) == 1
      assert hd(rows) =~ "session.login"
      refute body =~ "10.20.30.40"
      assert [%{admin_account_id: id, details: %{"account" => "990001"}}] = audit("stream.export")
      assert id == admin.id
    end

    test "is refused without stream.export", %{conn: conn} do
      assert get(conn, ~p"/admin/event-stream/export").status == 403
      assert audit("stream.export") == []
    end
  end

  describe "insights" do
    test "draws the dashboards from the stream", %{conn: conn} do
      write(:quest_accepted, %{character_id: 1, quest_id: 4242, world_id: 22})
      write(:quest_completed, %{character_id: 1, quest_id: 4242, world_id: 22})
      write(:currency_changed, %{character_id: 1, currency_id: 1, amount: 75, source: :loot, world_id: 22})
      minute = div(System.os_time(:second), 60) * 60
      :ok = Postgres.write_rollups(Rollups.rows([{{minute, "world.online", :global, "", "players"}, 1, 3.0, 3.0, 3.0}]))
      :ok = Postgres.write_rollups(Rollups.rows([{{minute, "combat.cast", :global, "", "count"}, 12, 0}]))
      :ok = Postgres.write_rollups(Rollups.rows([{{minute, "zone.population", :zone, "22/1", "tick_p95_ms"}, 6, 30.0, 4.0, 9.5}]))
      :ok = Postgres.write_rollups(Rollups.rows([{{minute, "zone.population", :zone, "51/1", "lateness_p95_ms"}, 6, 300.0, 10.0, 140.0}]))

      {:ok, view, html} = live(conn, ~p"/admin/insights")
      assert has_element?(view, "#lateness", "51/1")
      assert html =~ "Insights"
      assert has_element?(view, "#quest-funnel", "4242")
      assert has_element?(view, "#zone-activity", "22")
      assert has_element?(view, "#economy-sources", "loot")
      assert has_element?(view, "#population svg")
      assert has_element?(view, "#casts svg")
      assert has_element?(view, "#performance", "22/1")

      view |> form("#window-form", %{"window" => "month"}) |> render_change()
      assert_patch(view, ~p"/admin/insights?#{%{window: "month"}}")
    end
  end

  describe "insights: client messages without a handler" do
    test "lists what has no handler and drops what has gained one", %{conn: conn} do
      # server_hello is a name no handler is ever registered for; client_encrypted has one.
      write(:packet_unhandled, %{opcode: :server_hello, server: :world})
      write(:packet_unhandled, %{opcode: :client_encrypted, server: :world})

      {:ok, view, _html} = live(conn, ~p"/admin/insights")
      assert has_element?(view, "#unhandled-messages", "server_hello")
      assert has_element?(view, "#unhandled-messages", "0x0003")
      refute has_element?(view, "#unhandled-messages", "client_encrypted")
    end
  end

  describe "abuse" do
    test "shows the busiest keys and the alert history", %{conn: conn} do
      BezgelorWorld.Telemetry.Abuse.reset()
      for _ <- 1..3, do: Bezgelor.Events.emit(:session_login_failed, %{account_id: 31_337, reason: :bad_password, server: :auth})
      write(:alert_raised, %{account_id: 31_337, character_id: nil, rule: :abuse_login_account, message: "abuse: 11 logins"})

      {:ok, view, html} = live(conn, ~p"/admin/abuse")
      assert html =~ "Abuse"
      assert has_element?(view, "#abuse-top", "31337")
      assert has_element?(view, "#abuse-history", "abuse: 11 logins")
      assert has_element?(view, "#no-abuse")
    end
  end

  describe "debug recording" do
    test "is read-only without stream.debug", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/admin/event-stream/debug")
      refute has_element?(view, "#global-on")
      render_hook(view, "global", %{"on" => "true"})
      refute Bezgelor.Events.debug?(5)
    end

    @tag permissions: ["stream.view", "stream.debug"]
    test "toggles for everyone and a character, audited", %{conn: conn, admin: admin} do
      {:ok, view, _} = live(conn, ~p"/admin/event-stream/debug")
      view |> form("#global-on", %{"on" => "true", "hours" => "2"}) |> render_submit()
      assert Bezgelor.Events.debug?(123)
      assert [%{admin_account_id: id, details: %{"hours" => 2.0}}] = audit("events.debug_on")
      assert id == admin.id
      view |> element("#global-off") |> render_click()
      refute Bezgelor.Events.debug?(123)
      assert [_] = audit("events.debug_off")

      view |> form("#character-on", %{"character" => "4040", "hours" => "1"}) |> render_submit()
      assert Bezgelor.Events.debug?(4040)
      assert has_element?(view, "#debug-character-4040")
      Debug.disable({:character, 4040})
    end

    test "shows a character's debug rows", %{conn: conn} do
      :ok = Postgres.write_debug([Event.to_debug_row(Taxonomy.fetch(:debug_position), %{character_id: 5151, x: 1.5}, System.os_time(:microsecond))])
      {:ok, view, _} = live(conn, ~p"/admin/event-stream/debug?#{%{character: 5151}}")
      assert has_element?(view, "#debug-rows", "debug.position")
    end
  end

  describe "character timeline" do
    @tag permissions: ["stream.view", "stream.debug", "characters.view"]
    test "lists the character's events and toggles its debug recording", %{conn: conn, admin: admin} do
      character = BezgelorDb.DataCase.create_character!(admin.id)
      write(:quest_completed, %{character_id: character.id, quest_id: 1})
      write(:combat_kill, %{character_id: character.id + 100_000, creature_id: 9, participant_character_ids: [character.id]})

      {:ok, view, _} = live(conn, ~p"/admin/characters/#{character.id}")
      html = view |> element("[phx-value-tab=timeline]") |> render_click()
      assert html =~ "quest.completed"
      assert html =~ "combat.kill"
      assert html =~ "(participant)"

      view |> form("#timeline-debug-on", %{"on" => "true", "hours" => "1"}) |> render_submit()
      assert Bezgelor.Events.debug?(character.id)
      assert [%{target_id: tid}] = audit("events.debug_on")
      assert tid == character.id
      view |> element("#timeline-debug-off") |> render_click()
      refute Bezgelor.Events.debug?(character.id)
    end
  end
end
