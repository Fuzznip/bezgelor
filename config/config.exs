# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :bezgelor_portal,
  generators: [timestamp_type: :utc_datetime],
  # The Discord invite shown on the website; set at runtime from DISCORD_INVITE_URL
  # (config/runtime.exs). nil hides every Discord link.
  discord_invite_url: nil

# Swoosh mailer configuration
config :bezgelor_portal, BezgelorPortal.Mailer,
  adapter: Swoosh.Adapters.Local

# Hammer rate limiting
config :hammer,
  backend: {Hammer.Backend.ETS, [expiry_ms: 60_000 * 60, cleanup_interval_ms: 60_000 * 10]}

# Cloak vault for encrypting sensitive data (TOTP secrets). It lives in
# bezgelor_db so the portal and the auth server (game 2-Step Verification)
# share it. Generate a key with: :crypto.strong_rand_bytes(32) |> Base.encode64()
config :bezgelor_db, BezgelorDb.Vault,
  ciphers: [
    default: {
      Cloak.Ciphers.AES.GCM,
      tag: "AES.GCM.V1",
      # The fallback is a public dev/test key (32 bytes; the earlier fallback was
      # 31 bytes, which AES-256-GCM refuses). Production must set CLOAK_KEY
      # (config/runtime.exs refuses to start without it).
      key: Base.decode64!(System.get_env("CLOAK_KEY", "YmV6Z2Vsb3ItZGV2LWFuZC10ZXN0LW9ubHkta2V5ISE="))
    }
  ]

# Configure the endpoint
config :bezgelor_portal, BezgelorPortalWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: BezgelorPortalWeb.ErrorHTML, json: BezgelorPortalWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: BezgelorPortal.PubSub,
  live_view: [signing_salt: "eKZa3Jmc"]

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  bezgelor_portal: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../apps/bezgelor_portal/assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.1.12",
  bezgelor_portal: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("../apps/bezgelor_portal", __DIR__)
  ]

# Configure Elixir's Logger
# Metadata appears at end with pipe: account (email), char (character name), conn_id (session ID),
# then zone=<zone_id>/<instance_id>, svc=<service>, script=<name> (see BezgelorCore.LogFormatter).
# LOG_FORMAT=json switches to one JSON object per line (config/runtime.exs, docs/observability.md).
# Pipe only shown when metadata exists (via custom formatter)
config :logger, :default_formatter,
  format: {BezgelorCore.LogFormatter, :format},
  metadata: [:account, :char, :conn_id, :zone_id, :instance_id, :service, :script]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason


config :bezgelor_db,
  ecto_repos: [BezgelorDb.Repo]

# Default database config - overridden per environment
config :bezgelor_db, BezgelorDb.Repo,
  database: System.get_env("POSTGRES_DB", "bezgelor_dev"),
  username: System.get_env("POSTGRES_USER", "bezgelor"),
  password: System.get_env("POSTGRES_PASSWORD", "bezgelor_dev"),
  hostname: System.get_env("POSTGRES_HOST", "localhost"),
  port: String.to_integer(System.get_env("POSTGRES_PORT", "5433")),
  pool_size: 10

# Auth Server (STS) configuration
config :bezgelor_auth,
  host: System.get_env("AUTH_HOST", "0.0.0.0"),
  port: String.to_integer(System.get_env("AUTH_PORT", "6600"))

# Realm Server configuration
config :bezgelor_realm,
  host: System.get_env("REALM_HOST", "0.0.0.0"),
  port: String.to_integer(System.get_env("REALM_PORT", "23115")),
  # Realm info sent to clients
  realm_id: String.to_integer(System.get_env("REALM_ID", "1")),
  realm_name: System.get_env("REALM_NAME", "Bezgelor"),
  # REALM_LABEL_IN_NAME=0 shows the bare name in the realm list (no " - Testing")
  label_in_name: System.get_env("REALM_LABEL_IN_NAME", "1") not in ["0", "false"],
  realm_type: :pve,  # :pve or :pvp
  realm_flags: 0,
  realm_note_text_id: 0

# World Server configuration
config :bezgelor_world,
  # The build environment, for BezgelorWorld.GmGuard (config_env() is not available at run time)
  config_env: config_env(),
  host: System.get_env("WORLD_HOST", "0.0.0.0"),
  port: String.to_integer(System.get_env("WORLD_PORT", "24000")),
  # Public address clients connect to (defaults to 127.0.0.1; an empty or
  # unset WORLD_PUBLIC_ADDRESS must not become an empty address - the realm
  # server would hand the client a blank address and crash on it)
  public_address:
    (case String.trim(System.get_env("WORLD_PUBLIC_ADDRESS", "")) do
       "" -> "127.0.0.1"
       address -> address
     end),
  # Chat moderation log (docs/research/2026-10-11-social.md, "Privacy and retention"):
  # lines are kept this many days and then deleted; 0 logs nothing.
  chat_log_retention_days: String.to_integer(System.get_env("CHAT_LOG_RETENTION_DAYS", "7")),
  # Channel types that are logged: say 4, yell 5, whisper 6, party 7, zone 9, trade 11,
  # custom 18, nexus 33, account whisper 34. Take 6 and 34 out to keep private messages unlogged.
  chat_log_channels: [4, 5, 6, 7, 9, 11, 18, 33, 34],
  # The in-game store (docs/research/2026-10-12-storefront.md): :paid (the default; the premium
  # currencies and service tokens come only from game master grants) or :free (every price shows
  # as 0 and purchases are granted). Override per environment, or with STOREFRONT_MODE=free
  # (config/runtime.exs).
  storefront_mode: :paid,
  # The joke "Play to Win" store section (docs/design/designed-values.md, "Joke store"): off by
  # default; STOREFRONT_JOKES=1 turns it on (config/runtime.exs). It stays off on production
  # whatever this says (BezgelorWorld.Storefront.Jokes).
  storefront_jokes: false,
  # A player's own ability casts are answered with ServerSpellConfirmCast, which binds the
  # spell object the client made when it sent the cast (docs/research/2026-10-14-spell-lifecycle.md).
  # false: ServerSpellStart, as NexusForever (the client then keeps its own object unbound).
  confirm_own_casts: true,
  # Movement cancels only a Stationary cast (Spell4 propertyFlags 0x40; the client's tooltip
  # calls every other cast "Mobile"). One pressed while running goes off: movement in its first
  # stationary_cast_grace_ms doesn't cancel it, nor does drift within stationary_cast_drift_m
  # (horizontal) of where the caster stood when the grace ended.
  # Designed, to tune (docs/design/designed-values.md, Spells).
  stationary_cast_grace_ms: 1_000,
  stationary_cast_drift_m: 1.0,
  # A player's ServerSpellGo goes out as the cast goes off, so the client plays the swing's
  # weapon trail and sound with its animation; the hits still land after the spell's effect
  # delay (BezgelorWorld.Spell.Caster `go_shift`). true: the Go waits for the delay, as before.
  player_go_waits_for_effect_delay: false,
  # Creatures' hits on players (and players' pets) are multiplied by this (1.0 = unchanged,
  # 2.0 = double). Designed, not retail (BezgelorWorld.Spell.DamageCalculator.creature_scaled/3).
  # CREATURE_DAMAGE_MULTIPLIER overrides it when the server starts (config/runtime.exs).
  creature_damage_multiplier: 1.0,
  # A gathering tool's damage to its nodes, on top of the client's own per-tier figures (1.0 =
  # the client's, BezgelorWorld.Harvest.Tools). GATHERING_TOOL_DAMAGE_MULTIPLIER overrides it
  # when the server starts (config/runtime.exs).
  gathering_tool_damage_multiplier: 1.0,
  # Groups and PvE group finder teams may hold both factions (docs/design/designed-values.md,
  # "Groups"). CROSS_FACTION_GROUPS overrides it when the server starts (config/runtime.exs).
  matching_cross_faction: true,
  # Unscripted creatures cast their listed abilities (creature_abilities.json) in a fight; false:
  # they only auto-attack. CREATURE_ABILITIES overrides it when the server starts (config/runtime.exs).
  creature_abilities: true,
  # The blend bit of the SetRotationFaceUnit a creature is sent when it turns to its target
  # (BezgelorWorld.Zone.CreatureTurn): false, the client snaps the turn in one frame (what 1.1.4
  # sends); true, it sweeps it through the headings between over 0.5 s. Designed
  # (docs/design/designed-values.md). CREATURE_TURN=sweep|snap overrides it at the start
  # (config/runtime.exs); `/c creature turn sweep|snap` switches a running server.
  creature_face_blend: false,
  # An unscripted creature's Tether that names its anchor unit (Loftite Lob's Loftite Tether) places
  # that unit where it lands, and the player is held to it and can destroy it
  # (BezgelorWorld.Zone.TetherAnchors). false: the stopgap of 1.1.5, no creature casts such a tether.
  # CREATURE_TETHER_ANCHORS overrides it at the start (config/runtime.exs); `/c creature tether
  # anchors|stopgap` switches a running server.
  creature_tether_anchors: true,
  # Fall damage (BezgelorWorld.Zone.FallDamage): :off, :log (each fall is logged with what it would
  # cost; nothing is taken) or :on (falls take health and a long one kills; each is logged).
  # FALL_DAMAGE overrides it when the server starts (config/runtime.exs); a GM's /c death fall
  # switches one server until it restarts.
  fall_damage: :on,
  # A player's channeled cast sends no TelegraphPositions in its ServerSpellGo: the client draws
  # the channel's telegraph on the caster itself, and positions left a second, fixed telegraph
  # where the channel began. true: send them, as before (BezgelorWorld.Spell.Caster).
  player_channel_go_telegraphs: false,
  # A player's ServerSpellStart (and ServerSpellConfirmCast) names the caster as primary target
  # only, not as caster: the client pinned a cast's server-placed caster telegraph (the Esper's
  # Telekinetic Strike) where the cast began, beside the one that follows the player. true: name
  # it as caster too, as before (BezgelorWorld.Spell.Caster).
  player_start_caster_position: false

# Loot rates and rules: any key of BezgelorWorld.Loot.Config.defaults/0 (tiers
# merge per tier and key); documented in docs/design/designed-values.md (Loot).
# Realm-wide multipliers are set from the admin portal (/admin/loot) instead.
# config :bezgelor_world, :loot,
#   credits_factor: 1.25,
#   pinata_lifetime_ms: 180_000,
#   tiers: %{standard: %{junk: 0.65, gear: [{5, 0.0005}, {4, 0.006}, {3, 0.04}]}}

# The game event stream (foundation F12, docs/plans/2026-10-11-event-stream.md and
# docs/research/2026-10-11-event-stream.md). Retention: tiers 1 and 2 forever, the
# debug tier 14 days, raw IPs 30 days (the salted hash forever).
config :bezgelor_events,
  sink: Bezgelor.Events.Sink.Postgres,
  buffer: [max_pending: 50_000, batch_size: 500, flush_ms: 1_000],
  rollup_flush_ms: 10_000,
  debug_retention_days: 14,
  debug_default_hours: 24,
  raw_ip_days: 30,
  partition_months_ahead: 2,
  maintenance: true

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
