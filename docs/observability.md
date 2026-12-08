# Observability

How to see what the server is doing: logs, telemetry events, metrics, the
portal pages, health and alerts (master plan foundation F9). Design notes and
measurements: `docs/research/2026-10-11-observability.md`.

## Where to look

| What | Where | Needs |
|---|---|---|
| Live charts: zone tick times, players, gameplay rates, queues, VM | portal `/admin/metrics` | `server.view_metrics` |
| Saving player progress: write-behind queue, oldest queued write, lag, retries, dropped writes | portal `/admin/metrics`, card "Saving player progress"; `write_behind` in `/health` | `server.view_metrics` |
| Everything else (every metric, request logger, processes, ETS, Ecto stats) | portal `/admin/dashboard` (Phoenix LiveDashboard) | `server.view_metrics` |
| Log level per subsystem | portal `/admin/logging` | view `server.view_metrics`, change `server.set_log_levels` |
| Client messages that have no handler, ranked by the connections that sent them | portal `/admin/insights`, card "Client messages without a handler" | `stream.view` |
| Alerts | banner on `/admin` and `/admin/metrics`; `[Alert]` warnings in the log | `server.view_metrics` |
| Health | `GET :4002/health` (JSON, 503 when down), `GET :4002/health/live`, `scripts/health.sh` | none |
| Logs | console, `logs/dev.log` (dev), JSON lines in production (`LOG_FORMAT=json`) | |

Run `mix run apps/bezgelor_db/priv/repo/seeds.exs` after pulling this change:
it adds the two permissions and gives the Admin role `server.view_metrics`
(Super Admin has every permission).

## Logging

### Format and metadata

Every feature logs with a `[Feature]` tag at the start of the message:
`info` for player-visible state changes, `warning` for refused requests (with the
reason), `debug` for packet detail.

`Logger.metadata` carries the context of a line:

| Key | Set by | Console shows |
|---|---|---|
| `conn_id` | each connection (`Connection.start_session`) | value |
| `account` | world auth | value (the email) |
| `char`, `character_id` | character select (and chat/social/mail handlers) | `char` as value |
| `zone_id`, `instance_id` | each `Zone.Instance` on init | `zone=3/1` |
| `service` | realm-wide services: world manager, group, mail, presence, friends, moderation, realm monitor, metrics, alerts | `svc=mail` |
| `script` | the zone script hook while it runs | `script=Kraggar` |

Console line: `2026-10-11 07:04:44.767 [warning] [Loot] refused | acct@x, Tester, c1, zone=3/1`.
The keys the console and the JSON formatter can see are listed in
`config/config.exs` (`config :logger, :default_formatter, metadata: [...]`).

### JSON output (production)

Set `LOG_FORMAT=json` (read in `config/runtime.exs`) for one JSON object per
line, formatted by `BezgelorCore.LogFormatter.JSON`:

```json
{"time":"2026-10-11T07:04:44.767123Z","level":"warning","message":"[Loot] refused: full_bags","feature":"Loot","zone_id":3,"instance_id":1,"character_id":42,"char":"Tester","module":"BezgelorWorld.Zone.Loot","function":"BezgelorWorld.Zone.Loot.refuse/4","pid":"#PID<0.512.0>"}
```

`feature` is the leading `[Tag]` of the message; every other key is logger
metadata. `LOG_LEVEL=debug|info|notice|warning|error` sets the primary level in
production (default `info`, `config/prod.exs`). To switch by hand:

```elixir
config :logger, :default_formatter,
  format: {BezgelorCore.LogFormatter.JSON, :format},
  metadata: :all
```

### Levels per subsystem

`BezgelorWorld.Telemetry.LogLevels` groups module namespaces into subsystems
(packets, handlers, zone loop, spells, scripts, loot, mail, social, progression,
quests, groups, duels, auth/realm, database, game data, portal) and sets a level
for a subsystem with `Logger.put_module_level/2`, so one subsystem can be set to
`debug` while the rest stays at `info`. The portal's Logging page does this at
runtime and writes an audit entry (`logging.set_level` / `logging.set_global`)
with the previous level. From a console: `BezgelorWorld.Telemetry.LogLevels.set(:spells, :debug)`.
Runtime changes last until restart; defaults are `config :bezgelor_world,
:log_levels, [packets: :info]` (set in `config/dev.exs`: per-packet debug lines
are off by default so the console and `logs/dev.log` stay readable).

## Telemetry catalogue

**One taxonomy (F12).** Player and game-system events are emitted with
`Bezgelor.Events.emit/2` (the game event stream, `apps/bezgelor_events`), which
stores them and fires the `:telemetry` event of the same name
(`quest.completed` → `[:bezgelor, :quest, :completed]`). The list of those names
is `Bezgelor.Events.Taxonomy` (catalogue in
`docs/research/2026-10-11-event-stream.md`); the tables below keep the
performance spans and the feature-internal counters that are telemetry only.
The polled performance events (`zone.population`, `world.online`,
`connection.queues`, `packet.totals`, `vm.system`) are emitted through the
stream too, which keeps their per-minute count, mean, min and max in
`event_rollups` forever.

Convention: `[:bezgelor, :<feature>, :<event>]` (the database app's own events: `[:bezgelor_db, ...]`, as Ecto's), the feature in the singular;
counts are `%{count: n}`; durations are native time units (convert with
`System.convert_time_unit/3`); `zone_id` is the world id. Tested by
`BezgelorWorld.Telemetry.EventNamesTest`. Spans (`:telemetry.span/3`) emit
`:start`, `:stop` and `:exception` with the span name as prefix.

### Performance (spans and polled)

| Event | Measurements | Metadata | Emitted by |
|---|---|---|---|
| `[:bezgelor, :zone, :tick, :start / :stop / :exception]` | span (`duration`) | `zone_id`, `instance_id`; stop: `players`, `creatures`, `queue_len`, `lateness_us` (how long after its due time the tick started; `nil` when unknown) | `Zone.Instance` (250 ms tick) via `Telemetry.Observe.zone_tick/3` |
| `[:bezgelor, :zone, :creature_tick, :start / :stop / :exception]` | span (`duration`) | `zone_id`; stop: `casts` | `Observe.creature_tick/2` around `Zone.Creatures.tick/4` |
| `[:bezgelor, :packet, :encode]` | `duration`, `bytes` (1 packet in 64) | `opcode` | `Connection`, via `BezgelorProtocol.PacketStats` |
| `[:bezgelor, :zone, :population]` | `players`, `creatures`, `queue_len`, `tick_p50_ms`, `tick_p95_ms`, `tick_max_ms`, `lateness_p95_ms`, `lateness_max_ms` | `zone_id`, `instance_id` | poller, 10 s |
| `[:bezgelor, :world, :online]` | `players`, `zones` | | poller |
| `[:bezgelor, :connection, :queues]` | `count`, `total`, `max` (mailbox lengths of connections) | | poller |
| `[:bezgelor, :packet, :totals]` | `packets`, `bytes` | | poller |
| `[:bezgelor, :vm, :system]` | `process_count`, `port_count`, `schedulers_online`, `ets_tables`, `atom_count` | | poller |
| `[:vm, :memory]`, `[:vm, :total_run_queue_lengths]` | VM numbers | | `telemetry_poller` defaults |
| `[:bezgelor_db, :repo, :query]` | `total_time`, `queue_time`, `query_time`, `decode_time` | `source`, `query` | Ecto |
| `[:bezgelor_db, :write_behind, :written]` | `duration_ms` (the job), `lag_ms` (queued to committed) | `tag`, `character_id`, `what`, `batch_size` | `BezgelorDb.WriteBehind.Writer`, per job, after its batch commits |
| `[:bezgelor_db, :write_behind, :retried]` / `:dropped` | `count` | `tag`, `character_id`, `what` (`dropped`: `reason`) | the writer: a job failed and is retried; a job failed its last attempt |
| `[:bezgelor_db, :write_behind, :flush]` | `duration_ms` (time waited) | `character_id` | `BezgelorDb.WriteBehind.flush/3` when something was queued |

### Gameplay counters

| Event | Measurements | Metadata | Emitted by |
|---|---|---|---|
| `[:bezgelor, :session, :world_entered]` / `[:bezgelor, :session, :logout]` (stream) | `count` | `character_id`, `account_id`, `reason`, `played_s` | world entry handler, `Connection.leave_world/2` (was `social.login`/`logout`) |
| `[:bezgelor, :combat, :cast]` (stream, rollup) | `count` | `character_id`, `zone_id` | `CastSpellHandler` (client cast requests; was `spell.cast_request`) |
| `[:bezgelor, :combat, :damage_dealt]` / `:damage_taken` / `:healing` (stream, rollups) | `amount` (dealt: overkill excluded) | `character_id`, `zone_id`, target or source | `Zone.EventHooks` (was `combat.damage`, creatures only) |
| `[:bezgelor, :combat, :kill]` (stream) | `count` | `zone_id`, `creature_id`, `participant_character_ids` | `Zone.EventHooks.killed/4` |
| `[:bezgelor, :combat, :death]` (stream) | `count` | `zone_id`, `killer_type` | `Zone.EventHooks.died/3` (real player deaths; a duel defeat is not one) |
| `[:bezgelor, :quest, :completed]` (stream) | `count` | `character_id`, `quest_id` | `Zone.PlayerQuests` (the quests-completed counter) |
| `[:bezgelor, :progress, :event]` | `duration`, `effects` | `kind` | `Progress.Tracker` (its events come from the stream through `Progress.Feed`) |
| `[:bezgelor, :chat, :message]` (stream) | `count`, `length` | `channel`, `recipient_kind` | `ClientChatHandler`, `Whisper` (accepted lines; was `social.chat_line`) |
| `[:bezgelor, :spell, :effect]` | `count` | `type`, `outcome` (`:handled`, `:visual`, `:unhandled`) | `Spell.EffectCoverage.record/1`, every effect row run |
| `[:bezgelor, :spell, :effect, :unhandled]` | `count` | `type` | same, rows with no handler |
| `[:bezgelor, :spell, :aura]` / `:interrupt_armor` | `count` | `spell4_id`, `type` / `cc` | `Zone.Instance` |
| `[:bezgelor, :loot, :drop]` | `count` | `tier`, `source`, `quality`, `creature_id`, `zone_id` | `Zone.Loot` |
| `[:bezgelor, :loot, :tag / :roll / :refused / :pickup / :overflow / :winner / :despawn / :multiplier]` | `count` (`multiplier`: `value`) | zone, action, reason, quality, ... | `Zone.Loot`, `Loot.Settings` |
| `[:bezgelor, :mail, :sent]` | `credits`, `items` | `kind` | `Mail` (player and system mail) |
| `[:bezgelor, :mail, :admin_sent / :pushed / :deleted / :taken / :cod_paid / :returned / :expired / :refused]` | `count`, `credits`, `items` | by event | `Mail`, `Mail.Admin`, `Mail.Service`, `Mail.Expiry` |
| `[:bezgelor, :duel, :requested / :accepted / :started / :left_area / :finished / :refused / :ignore_setting]` | `count` (`finished`: `duration_ms`) | `zone_id`, `duel_id`, `reason`, `cause` | `Zone.DuelHooks`, `DuelHandler` |
| `[:bezgelor, :script, :error]` / `:disabled` | `count` | `module`, `name`, `hook`, `zone_id` | `Zone.Scripts` |
| `[:bezgelor, :script, :hook]` | `duration` | `module`, `name`, `hook`, `type`, `zone_id`, `outcome` | `Zone.Scripts.invoke/5` |
| `[:bezgelor, :script, :loaded / :unloaded / :trigger / :action / :public_event / :cinematic / :reload]` | `count` (`reload`: `modules`, `bindings`) | module, zone, hook, action | `Zone.ScriptHooks`, `Script.Registry` |
| `[:bezgelor, :encounter, :enrage / :reset / :defeated / :phase]` (stream) | `count` | `name`, `phase` | `Script.Encounter` (was `script.encounter.*`) |

### Other features

| Event | Measurements | Metadata |
|---|---|---|
| `[:bezgelor, :social, :whisper / :whisper_failed / :channel_join / :channel_refused / :friend_invite / :friend_added / :friend_invite_answer / :friend_removed / :friend_refused / :gm_whisper / :mute / :unmute / :chat_muted]` | `count` | reason, type, character ids |
| `[:bezgelor, :ability, :changes / :spec_switch / :stance / :respec / :commit / :unlock_spec / :unlock_amp / :tier_points / :admin / :refused]` | `count` + `tiers`, `amps`, `added`, `removed`, `price`, `points` | `zone_id`, `what`, `reason` |
| `[:bezgelor, :progress, :dropped / :error]` | `count` | `kind` |
| `[:bezgelor, :achievement, :completed]`, `[:bezgelor, :title, :granted / :revoked / :set]`, `[:bezgelor, :reputation, :changed]` | `points` / `count` / `delta` | `character_id`, ids (emitted through `Progress.Effects`) |
| `[:bezgelor, :bank, :opened / :slot_bought]`, `[:bezgelor, :repair, :done]`, `[:bezgelor, :durability, :lost]`, `[:bezgelor, :recall, :cast / :bound]`, `[:bezgelor, :pet, :summon]` | `count`, `copper`, `items`, `percent` | `character_id`, ... |
| `[:bezgelor, :portal, :kick / :broadcast / :grant_item / :clear_auras / :ability / :end_duel / :ignore_duels / :progress / :mute / :unmute / :gm_whisper / :close_channel / :reload_scripts / :trigger_script]` | `count` | what the admin did (audit-log twin) |
| `[:bezgelor, :client, :connection / :framerate / :watchdog]` | client-reported RTT, FPS, bytes/s | `character_name` |
| `[:bezgelor, :instance, :created / :entered / :left / :unloaded / :refused / :reset / :lockout / :lockout_reset / :removal]` | `count` | `world_id`, `kind`, `reason`, `result`, `encounter` (`Instances.Manager`, `Instances.Admin`) |
| `[:bezgelor, :alert, :raised / :cleared]` (stream) | `count` | `rule`, `severity`, the abuse key as actor |
| `[:bezgelor, :matching, :queued / :refused / :left_queue / :role_check / :proposal / :accepted / :declined / :match_started / :member_entered / :member_left / :match_finished / :match_closed / :backfilled / :vote_kick]` | `count`, `waited_ms`, `duration_ms` | `match_type`, `map_id`, `world_id`, `reason`, `result`, `party`, `random`, `solo_match` (`Matching.Core`, `Matching.Match`, run by `Matching.Manager`; the game event stream's source for the group finder) |
| `[:bezgelor, :matching, :restart_notice]` | `queued`, `in_matches` | (none) (`Matching.Manager.announce_restart/0`: the world server is stopping or an operator pressed "Announce restart to the queue"; the queue is not kept across a restart) |
| `[:bezgelor, :portal, :matching_announce_restart]` | `count` | (none) (`Portal.matching_announce_restart/0`, audited as `matching.announce_restart`) |
| `[:bezgelor, :pvp, :state / :finished / :objective / :kill / :reward / :deserter]` | `count`, `duration_ms` | `match_id`, `map_id`, `state`, `winner`, `reason`, `objective`, `team`, `score`, `result`, `prestige` (battlegrounds: `Matching.Pvp`, `Zone.PvpHooks`, `Scripts.WalatikiTemple`, `Scripts.HallsOfTheBloodsworn` (objectives: points captured, ejector panels, rounds started and won); the game event stream's `pvp.*` types) |
| `[:bezgelor, :pvp, :death / :wave]` | `count` (the wave: players brought back) | `match_id`, `killed_by_player` (`Zone.PvpHooks`) |
| `[:bezgelor, :alert, :raised / :cleared]` | `count` | `rule`, `severity` |
| `[:bezgelor, :logging, :level_set]` | `count`, `modules` | `subsystem`, `level` |
| `[:bezgelor, :bug, :reported / :cancelled / :refused / :filed / :status_changed / :reply_sent]` (stream) | `count` (+ `length` for reported) | `bug_report_id`, `source`, `area`, `quest_id`, `reason`, `bead_id`, `from`, `to` (never the text; `docs/design/bug-reports.md`) |
| `[:bezgelor, :bug, :sync]` | `count`, `filed`, `adopted`, `changed`, `mailed`, `mail_failed`, `duration_ms` | (none) (`BugReport.Sync.run/1`, every 5 minutes in dev) |

Normalised in F9: `[:bezgelor, :pets, :summon]` is now `[:bezgelor, :pet, :summon]`
(features are singular). Nothing else needed renaming; the event-name lint test
keeps it that way.

## Metrics

`BezgelorWorld.Telemetry.metrics/0` defines the `Telemetry.Metrics` that
LiveDashboard charts at `/admin/dashboard/metrics` (page "bezgelor"):

- **Gameplay:** logins, casts, damage, kills, deaths, quests completed, loot
  drops, mail sent, chat lines, duels, script errors, unhandled spell effects.
- **Performance:** zone tick and creature tick duration (summary per zone: p50,
  p95, max), zone players, creatures and message-queue length, connection send
  queue (longest and total), packets sent, sampled packet frame-and-encrypt
  time, database query and queue time, progression event and script hook time.
- **VM:** memory (total, processes, ETS, binary), processes, run queue, schedulers,
  ETS tables, atoms.

LiveDashboard keeps no history across page loads. The portal's `/admin/metrics`
reads `BezgelorWorld.Telemetry.Store`: ETS counters, a ring of the last 256
tick durations per zone (p50/p95/max) and a history of 360 samples taken every
5 s (30 minutes; the page shows the last 10). Readers never call a zone.

## Health

`GET http://localhost:4002/health` (the API app):

```json
{"status":"ok","build":"3f9c1a2b7e","uptime_seconds":1234,
 "listeners":{"auth":{"status":"up","port":6600},"realm":{"status":"up","port":23115},"world":{"status":"up","port":24000}},
 "database":{"status":"up","latency_ms":2},
 "zones":{"count":4,"players":2,"tick_p95_ms":3.1,"tick_lag_ms":12,"lateness_p95_ms":0.9,"stalled":[]},
 "write_behind":{"queued":3,"oldest_ms":180,"lag_p95_ms":240,"lag_max_ms":610,"retried":0,"dropped":0},
 "alerts":[]}
```

`status` is `down` (HTTP 503) when the database or an enabled listener is down,
`degraded` (HTTP 200) when an alert is active or a zone has stopped ticking,
else `ok`. A server switched off with `start_server: false` shows `disabled`.
`build` is the short git commit the server runs from (`BEZGELOR_BUILD` overrides it; in a release the commit of its `release_info.json`; after a hot deploy the deployed commit; `unknown` when none is available).
`tick_lag_ms` is how far past its 250 ms schedule the most overdue zone is.
`lateness_p95_ms` is the worst zone's tick lateness p95: a tick message carries the
time it is due, and its lateness is how long after that it started (its wait in the
zone's mailbox behind casts, loot and movement). `tick_p95_ms` is execution time only,
so a busy mailbox shows here, not there. `/api/v1/zones` gives each zone instance its
own `tick_p95_ms`, `lateness_p95_ms`, `lateness_max_ms` and `queue_len` (read from the
metrics store, not from the zone).
`write_behind` is saving player progress (`BezgelorDb.WriteBehind.Stats`): jobs
queued now, the age of the oldest, the p95 and worst lag (queued to committed)
of the last 5 minutes, and retries and dropped writes since the server started.
A lag over the threshold or a recent dropped write is an alert, so the report is
`degraded`; `deploy/bin/bezgelor-health` logs it as a warning with the queue and
the dropped count.
`/health/live` returns `OK` with no checks. `scripts/health.sh [--wait SECONDS]`
prints the report and exits 1 when down.

## Alerts

Rules run every 10 s (`BezgelorWorld.Telemetry.Alerts`):

| Rule | Fires when | Default |
|---|---|---|
| `zone_tick_p95` | a zone's tick p95 over its last 256 ticks (at least 20) is above the threshold | 125 ms |
| `zone_tick_lateness` | a zone's tick lateness p95 over its last 256 ticks (at least 20) is above the threshold | 50 ms (`zone_tick_lateness_p95_ms`) |
| `zone_tick_missed` | a zone's worst tick lateness over its last 256 ticks (at least 20) is above the threshold: a whole tick missed | 250 ms (`zone_tick_lateness_max_ms`) |
| `zone_queue` | a zone's message queue at its last tick is over the raise threshold; once raised it clears only under the clear threshold | 100 / 50 (`zone_queue_len`, `zone_queue_clear_len`) |
| `zone_stalled` | a zone has not ticked for | 5 s |
| `script_errors` | script hook errors in the last minute exceed | 5 per minute |
| `events_dropped`, `events_lost` | the event stream dropped events (buffer full) or its sink lost a batch since the last check | any |
| `abuse_*` | a gross abuse detector is over its threshold (`Telemetry.Abuse`, portal `/admin/abuse`) | see `config :bezgelor_world, :abuse` |
| `write_behind_lag` | saving player progress lags: the oldest queued write, or the p95 lag of the last 5 minutes, is over the threshold | 5 s (`write_behind_lag_ms`) |
| `write_behind_dropped` | a queued write failed its last attempt and was dropped (the player was told of a change the database never got); stays up for the window | any, 10 minutes (`write_behind_drop_window_ms`) |

A rule that starts firing logs one `[Alert]` warning, emits
`[:bezgelor, :alert, :raised]` and shows as a banner on `/admin` and
`/admin/metrics`; when it stops, an info line and `:cleared`. Thresholds:

```elixir
config :bezgelor_world, :alerts,
  zone_tick_p95_ms: 100, zone_stalled_ms: 5_000, script_errors_per_min: 10, check_ms: 10_000
```

## Adding telemetry to a feature

1. A player or game-system action: add it to `Bezgelor.Events.Taxonomy` and
   `Bezgelor.Events.emit(:name, %{character_id: ..., ...})` at the key action;
   that stores it and fires the telemetry. A feature-internal counter or a
   duration: `:telemetry.execute([:bezgelor, :<feature>, :<event>], %{count: 1}, %{...})`
   (not per packet, not per tick per entity).
2. Log with `Logger` and a `[Feature]` tag; set `Logger.metadata` in the process
   that owns the context.
3. Add the event to the table above. If it should be charted, add a metric to
   `BezgelorWorld.Telemetry.metrics/0`, and a counter in `Telemetry.Store`'s
   `@counter_events` if the portal's metrics page should chart its rate.
4. If your module namespace is new, add it to a subsystem in
   `BezgelorWorld.Telemetry.LogLevels` so its level can be set from the portal.
