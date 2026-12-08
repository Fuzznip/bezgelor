defmodule BezgelorWorld.Telemetry do
  @moduledoc """
  Observability for the game server (foundation F9; catalogue in
  `docs/observability.md`).

  Supervises, in this order:

  1. `BezgelorWorld.Telemetry.Store`: ETS counters, per-zone tick statistics
     and the sample history the portal's `/admin/metrics` page charts.
  2. A `:telemetry_poller` that turns the store's state and the VM into
     events (`BezgelorWorld.Telemetry.Poller`) every 10 s.
  3. `BezgelorWorld.Telemetry.Alerts`: the alert rules (zone tick p95, script
     errors per minute).

  and defines the `Telemetry.Metrics` (`metrics/0`) that LiveDashboard
  charts. `BezgelorPortalWeb.Telemetry` appends them to the Phoenix metrics.

  Log levels per subsystem live in `BezgelorWorld.Telemetry.LogLevels`; the
  defaults from `config :bezgelor_world, :log_levels` are applied here when
  the supervisor starts.
  """

  use Supervisor

  import Telemetry.Metrics

  alias BezgelorWorld.Telemetry.{Alerts, LogLevels, Store}

  def start_link(opts \\ []), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    LogLevels.apply_defaults()

    children = [
      {Store, opts},
      {:telemetry_poller,
       name: :bezgelor_telemetry_poller,
       measurements: [
         {BezgelorWorld.Telemetry.Poller, :zones, []},
         {BezgelorWorld.Telemetry.Poller, :connections, []},
         {BezgelorWorld.Telemetry.Poller, :packets, []},
         {BezgelorWorld.Telemetry.Poller, :vm, []}
       ],
       period: Keyword.get(opts, :poll_ms, 10_000)},
      BezgelorWorld.Telemetry.Abuse,
      {Alerts, opts}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end

  @doc """
  The metrics LiveDashboard (and any reporter) charts:

  - gameplay counters (logins, casts, damage, kills, deaths, quests, loot,
    mail, chat, duels, script errors, unhandled spell effects);
  - performance (zone tick and creature tick durations, zone population and
    message queue, connection send queue, database query time, sampled
    packet frame/encrypt time);
  - the VM (memory, processes, run queue, schedulers).
  """
  @spec metrics() :: [Telemetry.Metrics.t()]
  def metrics do
    gameplay_metrics() ++ performance_metrics() ++ vm_metrics()
  end

  # Gameplay counters on the event stream's names (F12: `Bezgelor.Events.emit/2`
  # fires these telemetry events; one taxonomy, `Bezgelor.Events.Taxonomy`).
  defp gameplay_metrics do
    [
      counter("bezgelor.session.world_entered.count", description: "Characters entering the world"),
      counter("bezgelor.session.login.count", tags: [:server], description: "Account logins"),
      counter("bezgelor.combat.cast.count", tags: [:zone_id], description: "Spell casts requested by players"),
      sum("bezgelor.combat.damage_dealt.amount", tags: [:zone_id], description: "Damage dealt by players"),
      sum("bezgelor.combat.damage_taken.amount", tags: [:zone_id], description: "Damage taken by players"),
      counter("bezgelor.combat.kill.count", tags: [:zone_id], description: "Creatures killed"),
      counter("bezgelor.combat.death.count", tags: [:zone_id], description: "Players killed"),
      counter("bezgelor.quest.completed.count", description: "Quests completed"),
      sum("bezgelor.loot.drop.count", tags: [:tier], description: "Items and currency dropped"),
      counter("bezgelor.mail.sent.count", description: "Mails sent by players and the system"),
      counter("bezgelor.mail.admin_sent.count", description: "Mail batches sent from the portal"),
      counter("bezgelor.chat.message.count", tags: [:channel], description: "Accepted chat lines"),
      counter("bezgelor.duel.started.count", tags: [:zone_id], description: "Duels started"),
      counter("bezgelor.script.error.count", tags: [:zone_id], description: "Zone script hook errors"),
      counter("bezgelor.instance.created.count", tags: [:kind], description: "Instanced map instances created"),
      counter("bezgelor.instance.refused.count", tags: [:reason], description: "Instance entries refused"),
      counter("bezgelor.matching.queued.count", tags: [:match_type], description: "Group finder requests queued"),
      counter("bezgelor.matching.refused.count", tags: [:reason], description: "Group finder requests refused"),
      counter("bezgelor.matching.proposal.count", tags: [:match_type], description: "Match proposals made"),
      counter("bezgelor.matching.declined.count", tags: [:reason], description: "Match proposals declined or expired"),
      counter("bezgelor.matching.match_started.count", tags: [:match_type], description: "Matches started"),
      counter("bezgelor.matching.match_finished.count", tags: [:result], description: "Matches finished"),
      counter("bezgelor.spell.effect.unhandled.count",
        tags: [:type],
        description: "Spell effect rows with no handler"
      )
    ]
  end

  defp performance_metrics do
    [
      summary("bezgelor.zone.tick.stop.duration",
        tags: [:zone_id],
        unit: {:native, :millisecond},
        description: "Zone tick (250 ms budget)"
      ),
      summary("bezgelor.zone.creature_tick.stop.duration",
        tags: [:zone_id],
        unit: {:native, :millisecond},
        description: "Creature AI step of the zone tick"
      ),
      last_value("bezgelor.zone.population.players", tags: [:zone_id, :instance_id], description: "Players in the zone"),
      last_value("bezgelor.zone.population.creatures", tags: [:zone_id, :instance_id]),
      last_value("bezgelor.zone.population.queue_len",
        tags: [:zone_id, :instance_id],
        description: "Zone process message queue"
      ),
      last_value("bezgelor.zone.population.tick_p95_ms", tags: [:zone_id, :instance_id]),
      last_value("bezgelor.zone.population.tick_max_ms", tags: [:zone_id, :instance_id]),
      last_value("bezgelor.zone.population.lateness_p95_ms",
        tags: [:zone_id, :instance_id],
        description: "How late the zone's ticks start (p95 of the last 256)"
      ),
      last_value("bezgelor.zone.population.lateness_max_ms", tags: [:zone_id, :instance_id]),
      last_value("bezgelor.world.online.players", description: "Players online"),
      last_value("bezgelor.world.online.zones", description: "Running zone instances"),
      last_value("bezgelor.connection.queues.max", description: "Longest connection send queue"),
      last_value("bezgelor.connection.queues.total", description: "Packets queued to all connections"),
      last_value("bezgelor.packet.totals.packets", description: "Packets sent since start"),
      last_value("bezgelor.packet.totals.bytes", unit: :byte),
      summary("bezgelor.packet.encode.duration",
        unit: {:native, :microsecond},
        description: "Frame and encrypt time of 1 packet in 64"
      ),
      summary("bezgelor_db.repo.query.total_time", unit: {:native, :millisecond}, description: "Database query time"),
      summary("bezgelor_db.repo.query.queue_time", unit: {:native, :millisecond}, description: "Wait for a connection"),
      summary("bezgelor.progress.event.duration", tags: [:kind], unit: {:native, :microsecond}),
      summary("bezgelor.script.hook.duration", tags: [:hook], unit: {:native, :microsecond})
    ]
  end

  defp vm_metrics do
    [
      last_value("vm.memory.total", unit: {:byte, :megabyte}),
      last_value("vm.memory.processes_used", unit: {:byte, :megabyte}),
      last_value("vm.memory.ets", unit: {:byte, :megabyte}),
      last_value("vm.memory.binary", unit: {:byte, :megabyte}),
      last_value("vm.total_run_queue_lengths.total"),
      last_value("vm.total_run_queue_lengths.cpu"),
      last_value("vm.total_run_queue_lengths.io"),
      last_value("bezgelor.vm.system.process_count"),
      last_value("bezgelor.vm.system.schedulers_online"),
      last_value("bezgelor.vm.system.ets_tables"),
      last_value("bezgelor.vm.system.atom_count")
    ]
  end
end
