defmodule BezgelorWorld.LiveEvents.LiveEventScriptsTest do
  use BezgelorWorld.ScriptCase, async: false

  alias BezgelorWorld.{LiveEvents, TestHelpers}
  alias BezgelorWorld.Zone.Scripts

  # The Snowman is a real festival spawn. Give it a script whose lifetime we can observe
  # independently of Snowtron Smash and its public event.
  @snowman 72_265

  defmodule Watch do
    use BezgelorWorld.Script

    @impl true
    def on_add_to_map(ctx) do
      send(args(ctx), {:added, owner(ctx).guid})
      [{:timer, :watch, 60_000}]
    end

    @impl true
    def on_unload(ctx) do
      send(args(ctx), {:unloaded, owner(ctx).guid})
      :ok
    end
  end

  setup do
    TestHelpers.stop_all_instances()
    keys = [:live_events, :live_event_calendar_on, :live_event_overrides]
    before = for key <- keys, do: {key, Application.fetch_env(:bezgelor_world, key)}

    on_exit(fn ->
      for {key, value} <- before do
        case value do
          {:ok, previous} -> Application.put_env(:bezgelor_world, key, previous)
          :error -> Application.delete_env(:bezgelor_world, key)
        end
      end
    end)

    for key <- keys, do: Application.delete_env(:bezgelor_world, key)
    :ok
  end

  test "the calendar adds the Snowman's script once per appearance and cancels its timer on removal" do
    zone =
      start_zone(world_id: 22, instance_id: 1, scripts: [{:creature, [@snowman], Watch, self()}])

    pid = GenServer.whereis(Instance.via_tuple(22, 1))
    assert script_list(zone) == []

    for _ <- 1..2 do
      :ok = LiveEvents.schedule(["winterfest"])
      assert [%{module: Watch, owner: guid, timers: [:watch]}] = script_list(zone)
      assert_received {:added, ^guid}
      key = {:creature, guid, Watch}
      scripts = :sys.get_state(pid).scripts
      assert [^key] = Scripts.creature_keys(scripts, guid)
      assert %{timers: %{watch: {timer, _}}} = Scripts.get(scripts, key)
      assert is_integer(Process.read_timer(timer))

      # Another notification while the same unit is standing leaves its script alone.
      Instance.live_events_changed(pid)
      assert [%{module: Watch, owner: ^guid, timers: [:watch]}] = script_list(zone)
      refute_received {:added, _}
      refute_received {:unloaded, _}

      :ok = LiveEvents.schedule([])
      assert script_list(zone) == []
      assert_received {:unloaded, ^guid}
      refute_received {:unloaded, _}
      assert Process.read_timer(timer) == false
      state = :sys.get_state(pid)
      refute Map.has_key?(state.zone_creatures.creatures, guid)
      assert Scripts.creature_keys(state.scripts, guid) == []
      assert script_errors(zone) == []
    end
  end
end
