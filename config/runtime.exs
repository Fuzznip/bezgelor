import Config

# A variable the production release cannot run without: unset and empty both count as missing (an
# empty RESEND_API_KEY would otherwise start a server whose mail silently fails).
required_env = fn name, message ->
  case String.trim(System.get_env(name, "")) do
    "" -> raise message
    value -> value
  end
end

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/bezgelor_portal start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :bezgelor_portal, BezgelorPortalWeb.Endpoint, server: true
end

config :bezgelor_portal, BezgelorPortalWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

# DISCORD_INVITE_URL: the community's Discord invite (for example https://discord.gg/xxxx). Invites
# expire, so it is set just before release and when it changes. Unset or empty: the website shows no
# Discord links and points to GitHub issues and the in-game /c bug command instead.
# See BezgelorPortalWeb.Community.
case System.get_env("DISCORD_INVITE_URL") do
  url when url in [nil, ""] -> :ok
  url -> config :bezgelor_portal, :discord_invite_url, url
end

# LOG_FORMAT=json: one JSON object per log line with every metadata key
# (BezgelorCore.LogFormatter.JSON), for log shipping. Unset: the readable console
# format. LOG_LEVEL (debug, info, warning, error) sets the primary level in
# production (config/prod.exs defaults to info).
if System.get_env("LOG_FORMAT") == "json" do
  config :logger, :default_formatter,
    format: {BezgelorCore.LogFormatter.JSON, :format},
    metadata: :all
end

# The in-game store's economy mode: STOREFRONT_MODE=free shows every price as 0 and grants
# purchases; unset or "paid" (the default) charges, with the premium currencies by GM grant
# (docs/research/2026-10-12-storefront.md).
case System.get_env("STOREFRONT_MODE") do
  "free" -> config :bezgelor_world, storefront_mode: :free
  "paid" -> config :bezgelor_world, storefront_mode: :paid
  _ -> :ok
end

# Days the client keeps the store's offers after a catalog (the client erases an offer whose end time
# has passed; BezgelorProtocol.Packets.World.ServerStoreOffers). Default 14, at most 24 (a longer one
# overflows the client's timer). 0 sends an end time of 0, which empties the store: only to reproduce that.
case System.get_env("STOREFRONT_OFFER_LIFETIME_DAYS") do
  nil -> :ok
  days -> config :bezgelor_world, storefront_offer_lifetime_days: String.to_integer(days)
end

# CHAT_LOG_RETENTION_DAYS: how many days chat moderation log lines are kept (0 keeps none). The
# default is in config/config.exs, which a release evaluates when it is built, so the value from the
# server's environment is read here, when the release starts.
case String.trim(System.get_env("CHAT_LOG_RETENTION_DAYS", "")) do
  "" ->
    :ok

  days ->
    case Integer.parse(days) do
      {n, ""} when n >= 0 ->
        config :bezgelor_world, chat_log_retention_days: n

      _ ->
        raise "CHAT_LOG_RETENTION_DAYS is not a whole number of days: #{inspect(days)}"
    end
end

# CROSS_FACTION_GROUPS: whether groups, join requests and PvE group finder teams may hold both
# factions. On unless set to false (or 0, off, no).
case config_env() != :test && String.downcase(String.trim(System.get_env("CROSS_FACTION_GROUPS", ""))) do
  value when value in [false, ""] -> :ok
  value when value in ~w(1 true on yes) -> config :bezgelor_world, matching_cross_faction: true
  value when value in ~w(0 false off no) -> config :bezgelor_world, matching_cross_faction: false
  value -> raise "CROSS_FACTION_GROUPS is not true or false: #{inspect(value)}"
end

# CREATURE_ABILITIES: whether unscripted creatures cast abilities besides their auto-attack
# (BezgelorWorld.Zone.CreatureAbilityRotation). On unless set to false (or 0, off, no).
case config_env() != :test && String.downcase(String.trim(System.get_env("CREATURE_ABILITIES", ""))) do
  value when value in [false, ""] -> :ok
  value when value in ~w(1 true on yes) -> config :bezgelor_world, creature_abilities: true
  value when value in ~w(0 false off no) -> config :bezgelor_world, creature_abilities: false
  value -> raise "CREATURE_ABILITIES is not true or false: #{inspect(value)}"
end

# CREATURE_TURN: how a creature's client turns it to the player it fights
# (BezgelorWorld.Zone.CreatureTurn): snap (at once, the default) or sweep (through the headings
# between, over half a second). Unset keeps config/config.exs's value; `/c creature turn sweep|snap`
# switches a running server.
case config_env() != :test && String.downcase(String.trim(System.get_env("CREATURE_TURN", ""))) do
  value when value in [false, ""] -> :ok
  "sweep" -> config :bezgelor_world, creature_face_blend: true
  "snap" -> config :bezgelor_world, creature_face_blend: false
  value -> raise "CREATURE_TURN is not sweep or snap: #{inspect(value)}"
end

# CREATURE_TETHER_ANCHORS: true (the default) places a creature's tether anchor object
# (BezgelorWorld.Zone.TetherAnchors); false is the stopgap of 1.1.5 (no creature casts such a tether).
# Unset keeps config/config.exs's value; `/c creature tether anchors|stopgap` switches a running server.
case config_env() != :test && String.downcase(String.trim(System.get_env("CREATURE_TETHER_ANCHORS", ""))) do
  value when value in [false, ""] -> :ok
  value when value in ~w(1 true on yes) -> config :bezgelor_world, creature_tether_anchors: true
  value when value in ~w(0 false off no) -> config :bezgelor_world, creature_tether_anchors: false
  value -> raise "CREATURE_TETHER_ANCHORS is not true or false: #{inspect(value)}"
end

# FALL_DAMAGE: off, log or on (the default) (BezgelorWorld.Zone.FallDamage).
case config_env() != :test && String.downcase(String.trim(System.get_env("FALL_DAMAGE", ""))) do
  value when value in [false, ""] -> :ok
  value when value in ~w(off log on) -> config :bezgelor_world, fall_damage: String.to_atom(value)
  value -> raise "FALL_DAMAGE is not off, log or on: #{inspect(value)}"
end

# LOGOUT_COUNTDOWN_SECONDS: how long a logout outside a capital or a residence waits. Unset keeps
# the game's 30 seconds; 0 lets a testing server switch characters at once.
case config_env() != :test && String.trim(System.get_env("LOGOUT_COUNTDOWN_SECONDS", "")) do
  value when value in [false, ""] ->
    :ok

  value ->
    case Integer.parse(value) do
      {seconds, ""} when seconds >= 0 and seconds <= 600 ->
        config :bezgelor_protocol, logout_countdown_ms: seconds * 1_000

      _ ->
        raise "LOGOUT_COUNTDOWN_SECONDS is not a number of seconds from 0 to 600: #{inspect(value)}"
    end
end

# CREATURE_DAMAGE_MULTIPLIER: how much harder creatures hit players (1.0 = unchanged, 2 = double;
# BezgelorWorld.Spell.DamageCalculator.creature_scaled/3). Unset keeps config/config.exs's value.
# Tests always use the data's own damage (config/test.exs), whatever the shell has set.
case config_env() != :test && String.trim(System.get_env("CREATURE_DAMAGE_MULTIPLIER", "")) do
  value when value in [false, ""] ->
    :ok

  value ->
    case Float.parse(value) do
      {x, ""} when x >= 0 ->
        config :bezgelor_world, creature_damage_multiplier: x

      _ ->
        raise "CREATURE_DAMAGE_MULTIPLIER is not a number: #{inspect(value)}"
    end
end

# GATHERING_TOOL_DAMAGE_MULTIPLIER: how much faster than the client's own figures a gathering
# tool breaks its nodes (1.0 = as the client has it; BezgelorWorld.Harvest.Tools). The yield does
# not change. Unset keeps config/config.exs's value.
case config_env() != :test && String.trim(System.get_env("GATHERING_TOOL_DAMAGE_MULTIPLIER", "")) do
  value when value in [false, ""] ->
    :ok

  value ->
    case Float.parse(value) do
      {x, ""} when x >= 0 ->
        config :bezgelor_world, gathering_tool_damage_multiplier: x

      _ ->
        raise "GATHERING_TOOL_DAMAGE_MULTIPLIER is not a number: #{inspect(value)}"
    end
end

# The joke "Play to Win" store section for the testing server: STOREFRONT_JOKES=1 shows it. It
# never shows on production (INSTANCE_NAME=production, or a release without one), whatever this
# says (BezgelorWorld.Storefront.Jokes).
if System.get_env("STOREFRONT_JOKES") in ~w(1 true on yes) do
  config :bezgelor_world, storefront_jokes: true
end

# Live events (holidays) that are on (docs/design/live-events.md): LIVE_EVENTS, comma separated ids
# of apps/bezgelor_data/priv/data/designed_live_events.json (`winterfest`). Unset, none.
if live_events = System.get_env("LIVE_EVENTS") do
  config :bezgelor_world,
    live_events: live_events |> String.split(",", trim: true) |> Enum.map(&String.trim/1)
end

# The server instance this node runs (docs/design/instances.md). INSTANCE_NAME labels it
# (production, testing) in the realm list, the admin portal, bug reports and their mail; a release
# without it is production. INSTANCE_DEFAULT_ROLES names the roles every account holds on this
# instance without an assignment, comma separated (BezgelorCore.Realm.default_roles/0); unset, the
# testing instance gives everyone Tester and every other instance gives nothing. REALM_ID (below,
# and in config/config.exs) is the instance's row in the realm list.
instance_name =
  case System.get_env("INSTANCE_NAME", "") |> String.trim() |> String.downcase() do
    "" -> if config_env() == :prod, do: "production"
    name -> name
  end

instance_roles =
  System.get_env("INSTANCE_DEFAULT_ROLES") || if(instance_name == "testing", do: "Tester")

if instance_name || instance_roles do
  config :bezgelor_world, :instance, name: instance_name, default_roles: instance_roles || ""
end

# Saving player progress (BezgelorDb.WriteBehind; docs/architecture.md, "Saving Player Progress").
# WRITE_BEHIND=off writes loot, experience and quest progress before the player is told (nothing
# is queued, but a slow disk slows the game); WRITE_BEHIND_ASYNC_COMMIT=off makes those writes wait
# for the disk (a crash of Postgres or the host then loses none of them; a little slower). Unset:
# both on. The trades, mail and other synchronous writes always wait for the disk.
write_behind =
  for {name, key} <- [{"WRITE_BEHIND", :enabled}, {"WRITE_BEHIND_ASYNC_COMMIT", :async_commit}],
      value = System.get_env(name, "") |> String.trim() |> String.downcase(),
      value in ~w(on off true false 1 0),
      do: {key, value in ~w(on true 1)}

if write_behind != [] do
  config :bezgelor_db, :write_behind, write_behind
end

# The event stream's IP hash salt (docs/research/2026-10-11-event-stream.md). Unset: a
# random salt generated once and kept in the event_settings table.
if salt = System.get_env("EVENTS_IP_SALT") do
  config :bezgelor_events, ip_salt: salt
end

if config_env() == :prod and System.get_env("LOG_LEVEL") in ~w(debug info notice warning error) do
  config :logger, level: String.to_existing_atom(System.get_env("LOG_LEVEL"))
end

if config_env() == :prod do
  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    required_env.("SECRET_KEY_BASE", """
    environment variable SECRET_KEY_BASE is missing.
    You can generate one by calling: mix phx.gen.secret
    """)

  # PHX_HOST: the website's host name (links in mail, LiveView's origin check). There is no
  # default: a production server that answers for "example.com" is a misconfiguration to refuse.
  host =
    case String.trim(System.get_env("PHX_HOST", "")) do
      "" ->
        raise """
        environment variable PHX_HOST is missing: set it to the website's host name, for
        example bezgelor.com (deploy/env.example).
        """

      host ->
        host
    end

  config :bezgelor_portal, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :bezgelor_portal, BezgelorPortalWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # PHX_IP: the address the portal listens on. Unset: every interface (IPv6 and IPv4).
      # Behind a reverse proxy on the same host (deploy/), set PHX_IP=127.0.0.1.
      ip:
        case System.get_env("PHX_IP", "") do
          "" ->
            {0, 0, 0, 0, 0, 0, 0, 0}

          ip ->
            case :inet.parse_address(String.to_charlist(ip)) do
              {:ok, address} -> address
              {:error, _} -> raise "PHX_IP is not an IP address: #{inspect(ip)}"
            end
        end
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :bezgelor_portal, BezgelorPortalWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://hexdocs.pm/plug/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :bezgelor_portal, BezgelorPortalWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end

if config_env() == :prod do
  database_url =
    required_env.("DATABASE_URL", "DATABASE_URL environment variable is missing")

  config :bezgelor_db, BezgelorDb.Repo,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10")

  # TOTP secrets (portal and game 2-Step Verification) are encrypted with
  # CLOAK_KEY: refuse to start with the public dev key or a malformed key.
  cloak_key =
    with b64 when is_binary(b64) <- System.get_env("CLOAK_KEY"),
         {:ok, key} when byte_size(key) == 32 <- Base.decode64(b64) do
      key
    else
      _ ->
        raise """
        environment variable CLOAK_KEY is missing or not base64 of 32 bytes.
        Generate one with: :crypto.strong_rand_bytes(32) |> Base.encode64()
        """
    end

  config :bezgelor_db, BezgelorDb.Vault,
    ciphers: [default: {Cloak.Ciphers.AES.GCM, tag: "AES.GCM.V1", key: cloak_key}]
end

if config_env() == :prod do
  # The game servers and the health API. config/config.exs reads the same variables, but in a
  # release config.exs is evaluated when the release is built, so the values that differ per
  # server are read again here, when the release starts. deploy/env.example lists them all.
  port = fn name, default ->
    case System.get_env(name, "") do
      "" ->
        default

      value ->
        case Integer.parse(value) do
          {n, ""} when n in 1..65_535 -> n
          _ -> raise "#{name} is not a port number: #{inspect(value)}"
        end
    end
  end

  ip = fn name, default ->
    value = System.get_env(name, "")
    value = if value == "", do: default, else: value

    case :inet.parse_address(String.to_charlist(value)) do
      {:ok, address} -> address
      {:error, _} -> raise "#{name} is not an IP address: #{inspect(value)}"
    end
  end

  # START_AUTH=off / START_REALM=off: an instance that shares a host with another one leaves
  # the login and realm servers to it (one account login for every instance) and runs only
  # its world server, portal and health API.
  start? = fn name ->
    String.downcase(String.trim(System.get_env(name, ""))) not in ["off", "false", "0", "no"]
  end

  config :bezgelor_auth,
    start_server: start?.("START_AUTH"),
    host: System.get_env("AUTH_HOST", "0.0.0.0"),
    port: port.("AUTH_PORT", 6600)

  config :bezgelor_realm,
    start_server: start?.("START_REALM"),
    host: System.get_env("REALM_HOST", "0.0.0.0"),
    port: port.("REALM_PORT", 23115),
    realm_id: String.to_integer(System.get_env("REALM_ID", "1")),
    realm_name: System.get_env("REALM_NAME", "Bezgelor"),
    label_in_name: System.get_env("REALM_LABEL_IN_NAME", "1") not in ["0", "false"]

  # WORLD_PUBLIC_ADDRESS: the IPv4 address the realm server hands to clients for the world
  # server (the protocol carries it as four bytes, so it must be an IPv4 address, not a name).
  # Required in production: the 127.0.0.1 default would send every remote player to their own
  # machine.
  public_address =
    case String.trim(System.get_env("WORLD_PUBLIC_ADDRESS", "")) do
      "" ->
        raise """
        environment variable WORLD_PUBLIC_ADDRESS is missing: set it to the server's public
        IPv4 address (the address players' clients reach the world server on).
        """

      address ->
        case :inet.parse_ipv4strict_address(String.to_charlist(address)) do
          {:ok, _} -> address
          {:error, _} -> raise "WORLD_PUBLIC_ADDRESS must be an IPv4 address: #{inspect(address)}"
        end
    end

  config :bezgelor_world,
    host: System.get_env("WORLD_HOST", "0.0.0.0"),
    port: port.("WORLD_PORT", 24000),
    public_address: public_address

  # The REST API with GET /health (BezgelorApi). API_IP=127.0.0.1 keeps it on the host.
  config :bezgelor_api,
    port: port.("API_PORT", 4002),
    ip: ip.("API_IP", "0.0.0.0")

  # Email: Resend (https://resend.com) through Swoosh. The sending domain's DNS records come
  # from Resend's dashboard (docs/deploy/README.md).
  config :bezgelor_portal, BezgelorPortal.Mailer,
    api_key:
      required_env.("RESEND_API_KEY", """
      environment variable RESEND_API_KEY is missing (the Resend API key the portal
      sends its account emails with).
      """)
end
