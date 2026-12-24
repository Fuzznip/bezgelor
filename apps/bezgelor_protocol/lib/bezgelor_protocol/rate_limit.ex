defmodule BezgelorProtocol.RateLimit do
  @moduledoc """
  Per-connection message rate limits by family (bez-49xy): a token bucket per
  family (`BezgelorCore.TokenBucket`) in the connection's session, sized from a
  real client's traffic with a wide margin (`BezgelorProtocol.TrustChecks`).

  Families, by the message (`family/1`): **movement** (ClientEntityCommand and the
  other movement messages), **cast** (every cast and spell message), **chat**
  (chat lines, channel commands, emotes), **interaction** (selecting, talking to,
  activating and looting units, vendors, quest accept and complete) and **other**.
  The wrappers (ClientEncrypted, ClientPackedWorld) are not counted; the message
  inside them is. A wrapper may hold another wrapper (the client sends
  ClientPackedWorld inside ClientEncrypted), but a message more than eight
  wrappers deep is dropped unread in every mode (`wrapper/2`): each ClientEncrypted
  layer is decrypted in full, so one frame of wrappers nested thousands deep would
  cost seconds of work without ever being counted.

  Over a family's limit:

    * `:log`: logged (the first time, then a summary per period), nothing else;
    * `:reject`: logged and dropped; `flood_drops` dropped within `flood_window_ms`
      disconnect the connection (`{:disconnect, :packet_flood}` to itself, so the
      logout path runs) and everything after is dropped.

  Each message over the limit also fires `[:bezgelor, :trust, :rate_limited]`
  (`%{count: 1}`, `%{family, opcode, mode, dropped}`).
  """

  require Logger

  alias BezgelorCore.TokenBucket
  alias BezgelorProtocol.TrustChecks

  @wrappers [:client_encrypted, :client_packed_world]

  # How many wrappers deep a message may be (docs/design/designed-values.md, "Trust checks").
  @max_wrapper_depth 8
  # The wrappers the connection process is inside of while it handles one frame.
  @wrapper_depth :bezgelor_wrapper_depth

  @movement [
    :client_entity_command,
    :client_zone_change,
    :client_player_movement_speed_update,
    :client_dash,
    :client_set_sprint_state,
    :client_move_to_cast,
    :server0635
  ]

  @interaction [
    :client_entity_select,
    :client_entity_interact,
    :client_entity_interact_chair,
    :client_activate_unit,
    :client_dialog_opened,
    :client_quest_accept,
    :client_quest_complete,
    :client_vendor_purchase,
    :client_sell_item_to_vendor,
    :client_sell_junk_to_vendor,
    :client_buyback_item_from_vendor,
    :client_housing_door_interaction,
    :client_item_use_loot_bag,
    :client_vehicle_board,
    :client_vehicle_disembark
  ]

  @type verdict :: {:ok, map()} | {:drop, map()} | {:disconnect, map()}

  @doc "The family a message counts in."
  @spec family(atom()) :: :movement | :cast | :chat | :interaction | :other
  def family(opcode) when opcode in @movement, do: :movement
  def family(opcode) when opcode in @interaction, do: :interaction
  # /roll writes into other players' chat.
  def family(:client_random_roll_request), do: :chat

  def family(opcode) do
    name = Atom.to_string(opcode)

    cond do
      String.starts_with?(name, ["client_chat", "client_emote"]) -> :chat
      String.contains?(name, ["cast", "spell"]) -> :cast
      String.starts_with?(name, "client_loot") -> :interaction
      true -> :other
    end
  end

  @doc """
  Give a message to its handler through `guard/3`. A repeat the handler knows
  (`BezgelorProtocol.Handler.repeat?/2`) is dropped first, so it is not counted.
  """
  @spec dispatch(map(), atom(), binary(), module()) :: term()
  def dispatch(state, opcode, payload, handler) do
    if function_exported?(handler, :repeat?, 2) and handler.repeat?(payload, state),
      do: {:ok, state},
      else: guard(state, opcode, &handler.handle(payload, &1))
  end

  @doc """
  Run `fun.(state)` (the message's handler) unless the message is over its
  family's limit in `:reject` mode; a dropped message answers `{:ok, state}`.
  """
  @spec guard(map(), atom(), (map() -> term())) :: term()
  def guard(state, opcode, fun) when opcode in @wrappers, do: fun.(state)

  def guard(state, opcode, fun) do
    case admit(state, opcode) do
      {:ok, state} ->
        fun.(state)

      {:drop, state} ->
        {:ok, state}

      {:disconnect, state} ->
        send(self(), {:disconnect, :packet_flood})
        {:ok, state}
    end
  end

  @doc """
  Run `fun`, a wrapper's handler opening its wrapper and handing on the message inside
  (ClientEncrypted, ClientPacked, ClientPackedWorld), unless that message would be more
  than eight wrappers deep: then the wrapper is dropped unread and answers
  `{:ok, state}`. The first one on a connection is logged, and all are counted in the
  session (`:wrapper_depth_drops`). The depth is that of the frame being handled: it is
  back at 0 when the outermost wrapper returns.
  """
  @spec wrapper(map(), (-> term())) :: term()
  def wrapper(state, fun) do
    depth = Process.get(@wrapper_depth, 0)

    if depth >= @max_wrapper_depth do
      {:ok, too_deep(state)}
    else
      Process.put(@wrapper_depth, depth + 1)

      try do
        fun.()
      after
        Process.put(@wrapper_depth, depth)
      end
    end
  end

  defp too_deep(state) do
    drops = (state.session_data || %{})[:wrapper_depth_drops] || 0

    if drops == 0 do
      Logger.warning(
        "[RateLimit] #{who(state)}: a message inside more than #{@max_wrapper_depth} wrappers; " <>
          "dropped (later ones are counted, not logged)"
      )
    end

    put_in(state.session_data[:wrapper_depth_drops], drops + 1)
  end

  @doc "Count message `opcode` against its family's limit at `now` (ms)."
  @spec admit(map(), atom(), integer()) :: verdict()
  def admit(state, opcode, now \\ System.monotonic_time(:millisecond)) do
    config = TrustChecks.rate_limit()
    session = state.session_data || %{}

    cond do
      config.mode == :off ->
        {:ok, state}

      session[:packet_flood] ->
        {:drop, state}

      true ->
        family = family(opcode)
        {rate, burst} = Map.fetch!(config.families, family)
        limits = session[:rate_limit] || %{}
        bucket = Map.get(limits, family) || TokenBucket.new(now, burst)

        case TokenBucket.take(bucket, now, rate, burst) do
          {:ok, bucket} ->
            {:ok, put_limits(state, Map.put(limits, family, bucket))}

          {:empty, bucket} ->
            state = put_limits(state, Map.put(limits, family, bucket))
            over(state, config, family, opcode, now)
        end
    end
  end

  defp put_limits(state, limits), do: put_in(state.session_data[:rate_limit], limits)

  defp over(state, config, family, opcode, now) do
    reject? = config.mode == :reject
    stats = state.session_data[:rate_limit_stats] || %{}

    s =
      Map.get(stats, family) || %{total: 0, window_at: now, window: 0, pending: 0, logged_at: nil}

    # Messages over the limit in the current flood window (a fixed window from the first).
    s =
      if now - s.window_at >= config.flood_window_ms,
        do: %{s | window_at: now, window: 1},
        else: %{s | window: s.window + 1}

    s = %{s | total: s.total + 1, pending: s.pending + 1}
    s = maybe_log(s, state, config, family, opcode, now, reject?)
    state = put_in(state.session_data[:rate_limit_stats], Map.put(stats, family, s))

    :telemetry.execute([:bezgelor, :trust, :rate_limited], %{count: 1}, %{
      family: family,
      opcode: opcode,
      mode: config.mode,
      dropped: reject?
    })

    cond do
      not reject? ->
        {:ok, state}

      s.window >= config.flood_drops ->
        Logger.warning(
          "[RateLimit] #{who(state)}: #{s.window} #{family} messages dropped within " <>
            "#{config.flood_window_ms} ms; disconnecting (packet flood)"
        )

        {:disconnect, put_in(state.session_data[:packet_flood], true)}

      true ->
        {:drop, state}
    end
  end

  # The first message over a family's limit is logged with its details; later ones
  # as one summary per period.
  defp maybe_log(s, state, config, family, opcode, now, reject?) do
    {rate, burst} = Map.fetch!(config.families, family)
    action = if reject?, do: "dropped", else: "allowed (log mode)"

    cond do
      s.logged_at == nil ->
        Logger.warning(
          "[RateLimit] #{who(state)}: #{family} over its limit (#{rate}/s, burst #{burst}) at " <>
            "#{inspect(opcode)}; #{action}"
        )

        %{s | logged_at: now, pending: 0}

      now - s.logged_at >= config.summary_every_ms ->
        Logger.warning(
          "[RateLimit] #{who(state)}: #{s.pending} #{family} messages over the limit in the last " <>
            "#{div(now - s.logged_at, 1000)} s (#{s.total} this session); #{action}"
        )

        %{s | logged_at: now, pending: 0}

      true ->
        s
    end
  end

  @doc "A connection's rate-limit counts: `%{family => messages over the limit}`."
  @spec totals(map()) :: %{atom() => non_neg_integer()}
  def totals(session) do
    for {family, %{total: total}} <- session[:rate_limit_stats] || %{},
        into: %{},
        do: {family, total}
  end

  defp who(state) do
    session = state.session_data || %{}
    name = session[:character_name] || get_in(session, [:character, Access.key(:name)])
    "#{name || "account #{session[:account_id] || "?"}"} (#{session[:client_addr] || "?"})"
  end
end
