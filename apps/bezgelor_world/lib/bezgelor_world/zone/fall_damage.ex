defmodule BezgelorWorld.Zone.FallDamage do
  @moduledoc """
  Fall damage in a zone instance (`BezgelorCore.Fall`).

  `config :bezgelor_world, :fall_damage` is `:off`, `:log` (each fall is logged
  with what it would cost, and nothing is taken) or `:on` (the default).

  The damage is scaled by the player's FallingDamageMultiplier auras, as the
  client data has it: the Explorer's Safe Fall (x0.7, x0.55, x0.4) and the crafted
  boots' Featherfall reduce a fall. An aura on it with no value (Safefall, the
  PvP and quest immunities) exempts.

  Exempt, for the fall under way and `@grace_ms` after: a mount, taxi or vehicle;
  a platform (lifts); a ghost; an immunity as above; any aura on JumpHeight,
  GravityMultiplier or SlowFallMultiplier, whatever its value (slow falls, jump
  boosts, speed pads and bounces); a cast of the player's own (leaps and dashes
  move the player); a move of the server's (Gate, knockbacks). Only a landing on
  terrain counts, so a world without terrain files, a building's floor, a bridge
  or water takes nothing. A fall that takes all the health kills, through the
  zone's damage pipeline (`landed/5`), with the cause `:falling`.
  """

  require Logger

  alias BezgelorCore.{Entity, Fall}
  alias BezgelorData.Terrain
  alias BezgelorWorld.Spell.PropertyModifiers

  alias BezgelorProtocol.Packets.World.{
    ServerCombatLog,
    ServerEntityHealthUpdate,
    ServerPlayerHealthUpdate
  }

  # UnitProperty2: JumpHeight, GravityMultiplier, SlowFallMultiplier (any aura on them exempts)
  # and FallingDamageMultiplier (scales the damage; with no value, exempts).
  @exempt_properties [129, 130, 180]
  @falling_damage_multiplier 134
  # UpdateHealthMask FallDamage.
  @mask 0x40
  @grace_ms 5_000

  @doc "The configured mode."
  @spec mode() :: :off | :log | :on
  def mode, do: Application.get_env(:bezgelor_world, :fall_damage, :on)

  @doc "No fall costs player `guid` anything for a while from `now`."
  @spec exempt(map(), non_neg_integer(), integer()) :: map()
  def exempt(state, guid, now \\ System.monotonic_time(:millisecond)) do
    case state.player_info do
      %{^guid => info} ->
        info = info |> Map.put(:fall_exempt_until, now + @grace_ms) |> Map.delete(:fall)
        put_in(state.player_info[guid], info)

      _ ->
        state
    end
  end

  @doc """
  The player says it stands on platform `unit_id` (0: on none). Getting on or off one
  starts the grace; a report that changes nothing does not. The client repeats its
  whole movement state, SetPlatform(0) included, in its first packet after a teleport:
  read as a step off a platform, that report covered the drop the teleport began.
  """
  @spec platform(map(), non_neg_integer(), non_neg_integer(), integer()) :: map()
  def platform(state, guid, unit_id, now \\ System.monotonic_time(:millisecond)) do
    case state.player_info do
      %{^guid => info} ->
        on? = unit_id != 0
        state = put_in(state.player_info[guid], Map.put(info, :fall_platform, on?))

        if on? != Map.get(info, :fall_platform, false) do
          Logger.info("[Fall] player #{guid} world #{state.zone_id} #{if on?, do: "on", else: "off"} platform #{unit_id}: no fall counts for #{@grace_ms} ms")
          exempt(state, guid, now)
        else
          state
        end

      _ ->
        state
    end
  end

  @doc """
  The player moved to `position`. `ground` is `fn x, z -> height | nil end`; `hit`
  takes a fall's damage (`landed/5`).
  """
  @spec moved(
          map(),
          non_neg_integer(),
          tuple(),
          integer(),
          (number(), number() -> number() | nil) | nil,
          (map(), non_neg_integer(), pos_integer() -> map()) | nil
        ) :: map()
  def moved(state, guid, position, now \\ System.monotonic_time(:millisecond), ground \\ nil, hit \\ nil) do
    with mode when mode != :off <- mode(),
         %{^guid => info} <- state.player_info do
      cond do
        exempt_now?(info) ->
          exempt(state, guid, now)

        now < Map.get(info, :fall_exempt_until, now) ->
          state

        true ->
          ground = ground || fn x, z -> Terrain.height_at(state.zone_id, x, z) end
          before = Map.get(info, :fall)
          {tracker, drop} = Fall.step(before, position, now, ground)
          state = put_in(state.player_info[guid], Map.put(info, :fall, tracker))

          cond do
            drop -> landed(state, guid, drop, position, hit)
            ended?(before, tracker) -> not_counted(state, guid, before, position, ground)
            true -> state
          end
      end
    else
      _ -> state
    end
  end

  # A run of fast steps long enough to be a fall ended without one: logged, so a test
  # server's log shows the falls the rule passes over as well as those it counts.
  defp ended?(%{steps: steps}, %{steps: 0}), do: steps >= Fall.min_steps()
  defp ended?(_before, _tracker), do: false

  defp not_counted(state, guid, before, {x, y, z} = position, ground) do
    height = ground.(x, z)

    why =
      cond do
        height == nil ->
          "no terrain under it"

        not before.clear? ->
          "never #{Fall.clearance()} m clear of the terrain"

        true ->
          "ended #{Float.round((y - height) / 1, 1)} m from the terrain (a floor, water or a stop in mid-air)"
      end

    Logger.info(
      "[Fall] player #{guid} world #{state.zone_id} came down #{Float.round((before.top - y) / 1, 1)} m " <>
        "in #{before.steps} fast steps to #{inspect(position)}, not counted: #{why}"
    )

    state
  end

  defp exempt_now?(info) do
    Enum.any?([:mount, :taxi, :vehicle, :ghost], &(Map.get(info, &1) != nil)) or
      Map.get(info, :fall_platform, false) or
      info |> Map.get(:auras, %{}) |> Enum.any?(&exempting_aura?/1)
  end

  defp exempting_aura?({_key, %{modifier: %{property: property}}}) when property in @exempt_properties,
    do: true

  defp exempting_aura?({_key, %{modifier: %{property: @falling_damage_multiplier} = modifier}}),
    do: not valued?(modifier)

  defp exempting_aura?(_), do: false

  # A modifier with a percentage, flat or per-level value; one with none is a switch (an
  # immunity), as `Zone.Mobility.regen_blocked/1` reads a regeneration modifier with none.
  defp valued?(modifier) do
    Enum.any?([:percentage, :flat, :per_level], &(Map.get(modifier, &1, 0.0) != 0.0))
  end

  @doc """
  The FallingDamageMultiplier of player `info` at `level`: 1.0 (its UnitProperty2
  default) with the valued modifiers of its auras applied (`Spell.PropertyModifiers`),
  never below 0.
  """
  @spec multiplier(map(), pos_integer()) :: float()
  def multiplier(info, level \\ 1) do
    modifiers =
      for {_key, %{modifier: %{property: @falling_damage_multiplier} = modifier} = aura} <-
            Map.get(info, :auras, %{}),
          valued?(modifier),
          do: aura

    case modifiers do
      [] ->
        1.0

      _ ->
        %{@falling_damage_multiplier => value} =
          PropertyModifiers.apply(%{@falling_damage_multiplier => 1.0}, modifiers, level)

        max(value, 0.0)
    end
  end

  @doc """
  Player `guid` landed from a fall of `drop` metres at `position`. Every fall is
  logged with its cost, a fall under the safe drop too (cost 0), so a test
  server's log can set the curve against real falls. In `:on` mode the combat log
  entry goes to the player and `hit` takes the health: the zone's damage pipeline
  (`Zone.Instance`: DelayDeath, the death, its dialog, its cause `:falling`).
  Without one (tests of the rule) only the health is set. A dead player (no
  health) or one in `:off` mode takes nothing.
  """
  @spec landed(map(), non_neg_integer(), number(), tuple(), (map(), non_neg_integer(), pos_integer() -> map()) | nil) ::
          map()
  def landed(state, guid, drop, position, hit \\ nil) do
    with mode when mode != :off <- mode(),
         %Entity{health: health, max_health: max_health} = entity
         when is_integer(health) and health > 0 and is_integer(max_health) and max_health > 0 <-
           state.entities[guid],
         %{} = info <- state.player_info[guid],
         false <- exempt_now?(info) do
      multiplier = multiplier(info, level(entity))
      amount = Fall.damage(drop, health, max_health, multiplier)

      Logger.info(
        log_line(state.zone_id, guid, drop, position, amount, health, max_health, mode, multiplier)
      )

      if mode == :on and amount > 0 do
        send_combat_log(state, guid, amount)
        (hit || (&set_health/3)).(state, guid, amount)
      else
        state
      end
    else
      _ -> state
    end
  end

  defp level(%Entity{level: level}) when is_integer(level) and level > 0, do: level
  defp level(_entity), do: 1

  @doc false
  # "[Fall] player 7 world 51 fell 40.0 m at {..}: would take 625 of 1000 health (62.5 % of
  # 1000 max; 25.0 m past the 15 m safe drop) (log)"; a scaled fall adds "; x0.4
  # FallingDamageMultiplier" inside the brackets.
  def log_line(world_id, guid, drop, position, amount, health, max_health, mode, multiplier \\ 1.0) do
    verb = if mode == :on, do: "took", else: "would take"
    past = max(drop - Fall.safe_drop(), 0.0)

    scaled =
      if multiplier == 1.0,
        do: "",
        else: "; x#{Float.round(multiplier / 1, 3)} FallingDamageMultiplier"

    lethal = if amount > 0 and amount >= health, do: ": lethal", else: ""

    "[Fall] player #{guid} world #{world_id} fell #{Float.round(drop / 1, 1)} m at #{inspect(position)}: " <>
      "#{verb} #{amount} of #{health} health (#{Float.round(amount * 100 / max_health, 1)} % of #{max_health} max; " <>
      "#{Float.round(past / 1, 1)} m past the #{Fall.safe_drop()} m safe drop#{scaled})#{lethal} (#{mode})"
  end

  @doc "The UpdateHealthMask of a fall's health update (FallDamage)."
  @spec health_mask() :: non_neg_integer()
  def health_mask, do: @mask

  # CombatLogFallingDamage: "<unit> suffers <n> falling damage" in the player's combat log.
  defp send_combat_log(state, guid, amount) do
    with %{connection: connection} when is_pid(connection) <- state.player_info[guid] do
      send_packet(connection, %ServerCombatLog{
        entry: {:falling_damage, %{caster_id: guid, damage: amount}}
      })
    end
  end

  # Only the health and its packets, for a state with no zone behind it (tests of the rule).
  defp set_health(state, guid, amount) do
    entity = state.entities[guid]
    health = max(entity.health - amount, 0)

    for {other, %{connection: connection}} <- state.player_info, is_pid(connection) do
      if other == guid,
        do: send_packet(connection, %ServerPlayerHealthUpdate{unit_id: guid, health: health, mask: @mask}),
        else: send_packet(connection, %ServerEntityHealthUpdate{unit_id: guid, health: health})
    end

    put_in(state.entities[guid], %{entity | health: health})
  end

  defp send_packet(connection, %module{} = packet) do
    {:ok, writer} = module.write(packet, BezgelorProtocol.PacketWriter.new())

    BezgelorProtocol.Connection.send_packet(
      connection,
      module.opcode(),
      writer
      |> BezgelorProtocol.PacketWriter.flush_bits()
      |> BezgelorProtocol.PacketWriter.to_binary()
    )
  end
end
