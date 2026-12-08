defmodule BezgelorWorld.Instances.Commands do
  @moduledoc """
  GM chat commands for instanced maps (F4), `/c instance ...`:

    * `/c instance enter <worldId> [normal|veteran] [prime]` - into your group's
      (or your own) instance of a world, at its entrance
    * `/c instance join <worldId> <instanceId>` - into a given running instance
    * `/c instance leave` - out to your return location
    * `/c instance reset [all|<worldId>]` - reset your (as leader, your group's)
      instances nobody is in (as `/resetinstances`) and clear your saves to
      those worlds, so the next enter makes a fresh instance; says what it did
    * `/c instance kill` - reset the instance you are in by force: everyone goes
      to their return location (GM reset)
    * `/c instance boss <n> [worldId] [veteran]` - a new instance of the world you are in (or `worldId`) at
      its boss `n` (the `n`th of the instance data's encounters): the bosses before it left out and counted as
      fallen (scripts and event objectives), you where it stands; the instance of it you were in is reset (a testing
      aid: `BezgelorWorld.Instances.BossStart`)
    * `/c instance list` - running instances
    * `/c instance info` - the instance you are in, your lockouts

  Run in the player's connection; return `{packets, state}`.
  """

  alias BezgelorProtocol.PacketWriter
  alias BezgelorProtocol.Packets.World.Chat.ServerChat
  alias BezgelorWorld.Instances
  alias BezgelorWorld.Instances.{BossStart, Rules}
  alias BezgelorWorld.Zone.Instance, as: Zone

  require Logger

  @usage "Usage: /c instance enter <worldId> [normal|veteran] [prime] | join <worldId> <instanceId> | leave | " <>
           "reset [all|<worldId>] | kill | boss <n> [worldId] [veteran] | list | info"

  @doc "Run `/c instance <args>`."
  @spec run([String.t()], map()) :: {list(), map()}
  def run(["enter", world | rest], state) do
    with {world_id, ""} <- Integer.parse(world),
         true <- Rules.instanced?(world_id) || {:error, "World #{world_id} is not an instanced world."} do
      opts = %{
        difficulty: if("veteran" in rest, do: 1, else: 0),
        prime_level: Enum.find_value(rest, 0, &int/1),
        bypass_limit: true
      }

      log(state, "enter #{world_id} #{inspect(opts)}")
      entered(Instances.teleport_in(state, world_id, opts), world_id)
    else
      {:error, text} -> reply(state, text)
      _ -> reply(state, @usage)
    end
  end

  def run(["join", world, instance], state) do
    with {world_id, ""} <- Integer.parse(world),
         {instance_id, ""} <- Integer.parse(instance) do
      log(state, "join #{world_id}/#{instance_id}")
      entered(Instances.teleport_in(state, world_id, %{instance_id: instance_id}), world_id)
    else
      _ -> reply(state, @usage)
    end
  end

  def run(["leave"], state) do
    case Instances.exit_instance(state, :gm) do
      {:ok, packets, state} -> {packets, state}
      {{:error, :not_in_instance}, packets, state} -> {packets ++ system("You are not in an instance."), state}
      {{:error, reason}, packets, state} -> {packets ++ system("Can't leave: #{reason}"), state}
    end
  end

  def run(["reset"], state), do: run(["reset", "all"], state)

  # Chat only: the portal dialog's ServerInstanceResetResult/Failed would reach the
  # client's InstanceSettings addon, which reads them through the dialog's window
  # (nil when the dialog is not open: a Lua error).
  def run(["reset", scope], state) do
    world_scope =
      case {scope, Integer.parse(scope)} do
        {"all", _} -> :all
        {_, {world_id, ""}} when world_id > 0 -> world_id
        _ -> nil
      end

    if world_scope do
      log(state, "reset #{scope}")
      reply(state, reset_text(scope, Instances.gm_reset(state, world_scope)))
    else
      reply(state, @usage)
    end
  end

  def run(["kill"], state) do
    case state.session_data[:zone_key] do
      {_world_id, instance_id} = key when instance_id != 1 ->
        log(state, "kill #{inspect(key)}")

        case Instances.force_reset(key) do
          :ok -> reply(state, "Instance #{inspect(key)} reset; everyone inside is sent out.")
          {:error, reason} -> reply(state, "Can't reset #{inspect(key)}: #{reason}")
        end

      _ ->
        reply(state, "You are not in an instance.")
    end
  end

  # A tester starts over at a boss (`Instances.BossStart`): a new instance (`fresh`) without the bosses before it, the
  # tester put where that boss stands, the instance's scripts and events (or the script that runs it, `"goto"`) told
  # that those bosses fell, and the instance the tester came from reset (they have left it by then; anybody else inside is sent
  # out).
  def run(["boss", n | rest], state) do
    here =
      case state.session_data[:zone_key] do
        {world_id, instance_id} = key when instance_id != 1 -> if Rules.instanced?(world_id), do: key
        _ -> nil
      end

    world_id = Enum.find_value(rest, &int/1) || (here && elem(here, 0))
    difficulty = if "veteran" in rest, do: 1, else: 0

    with {n, ""} <- Integer.parse(n),
         true <- is_integer(world_id) || {:error, "You are not in an instance: /c instance boss <n> <worldId> [veteran]"},
         true <- Rules.instanced?(world_id) || {:error, "World #{world_id} is not an instanced world."},
         {:ok, plan} <- BossStart.plan(world_id, n, Rules.difficulty_name(difficulty)) do
      old = if here && elem(here, 0) == world_id, do: here
      opts = %{difficulty: difficulty, fresh: true, bypass_limit: true, defeated: plan.defeated}
      opts = if plan.at, do: Map.put(opts, :at, plan.at), else: opts
      log(state, "boss #{n} of #{world_id} (#{plan.encounter}, difficulty #{difficulty})")
      {packets, state} = Instances.teleport_in(state, world_id, opts)

      case state.session_data[:pending_teleport] do
        %{location: %{world_id: ^world_id, instance_id: instance_id}} when {world_id, instance_id} != old ->
          if old, do: Instances.force_reset(old, lockouts: true)
          zone = {world_id, instance_id}

          counted =
            if plan.script do
              :ok = Zone.scripts(zone, {:signal_maps, "goto", %{boss: n}})
              "its script has moved the run there"
            else
              {:ok, count} = Zone.scripts(zone, {:boss_start, n})
              "#{length(plan.defeated)} bosses before it counted as fallen, #{count} more objectives counted"
            end

          where = if plan.at, do: "", else: " The data has no place for this boss: you are at the entrance."
          {packets ++ system("A new instance (#{world_id}/#{instance_id}) at boss #{n}, #{plan.name}: #{counted}.#{where}"), state}

        _ ->
          hint = if dead?(state), do: " You are dead: /c death revive first.", else: ""
          {packets ++ system("Could not enter world #{world_id}." <> hint), state}
      end
    else
      {:error, text} -> reply(state, text)
      _ -> reply(state, "Usage: /c instance boss <n> [worldId] [veteran]")
    end
  end

  def run(["list"], state) do
    lines =
      for i <- Instances.list() do
        "#{i.world_id}/#{i.instance_id} #{i.kind} #{inspect(i.owner)} diff #{i.difficulty} " <>
          "players #{map_size(i.occupants)} defeated #{Enum.join(i.defeated, ",")}"
      end

    reply(state, if(lines == [], do: "No instances running.", else: Enum.join(lines, "\n")))
  end

  def run(["info"], state) do
    session = state.session_data

    here =
      case session[:zone_key] do
        {w, i} when i != 1 -> "In instance #{w}/#{i} (#{Rules.kind(w)})."
        {w, _} -> "In the open world #{w}."
        _ -> "Not in the world."
      end

    lockouts =
      case session[:character_id] && BezgelorDb.Instances.lockouts(session[:character_id]) do
        [_ | _] = list ->
          Enum.map_join(list, "; ", &"world #{&1.world_id} instance #{&1.instance_id} until #{&1.expires_at} (#{Enum.join(&1.encounters, ",")})")

        _ ->
          "no lockouts"
      end

    reply(state, "#{here} Lockouts: #{lockouts}")
  end

  def run(_args, state), do: reply(state, @usage)

  defp reset_text(scope, {:ok, %{reset: [], in_use: [], saves: []}}),
    do: "Nothing to reset (#{scope}): no instance or save of yours."

  defp reset_text(scope, {:ok, %{reset: reset, in_use: in_use, saves: saves}}) do
    [
      reset != [] && "Reset world #{Enum.join(reset, ", ")}.",
      saves != [] && "Your save to world #{Enum.join(saves, ", ")} is cleared.",
      in_use != [] && "World #{Enum.join(in_use, ", ")} not reset: in use (someone is in it or entering).",
      (reset != [] or saves != []) && "The next enter makes a fresh instance."
    ]
    |> Enum.filter(& &1)
    |> then(&Enum.join(["Instance reset (#{scope}):" | &1], " "))
  end

  defp reset_text(scope, {:error, :not_leader}),
    do: "Instance reset (#{scope}) refused: your group's instances are its leader's to reset."

  defp reset_text(scope, {:error, reason}), do: "Instance reset (#{scope}) failed: #{reason}."

  # (as `BezgelorProtocol.Teleport` tells a player who controls its ghost)
  defp dead?(state) do
    session = state.session_data
    session[:control_guid] != nil and session[:control_guid] != session[:mount_guid]
  end

  defp entered({packets, state}, world_id) do
    if state.session_data[:pending_teleport],
      do: {packets, state},
      else: {packets ++ system("Could not enter world #{world_id}."), state}
  end

  defp int(s) do
    case Integer.parse(s) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp log(state, what),
    do: Logger.info("[Instance] GM #{state.session_data[:character_name]}: /c instance #{what}")

  defp reply(state, text), do: {system(text), state}
  defp system(text), do: [{:server_chat, encode(ServerChat.system(text))}]

  defp encode(%module{} = packet) do
    {:ok, writer} = module.write(packet, PacketWriter.new())
    PacketWriter.to_binary(writer)
  end
end
