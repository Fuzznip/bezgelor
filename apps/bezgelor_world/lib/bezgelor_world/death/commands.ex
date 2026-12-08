defmodule BezgelorWorld.Death.Commands do
  @moduledoc """
  `/c death` (GM): try and tune the death flow (`BezgelorWorld.Death`).

      /c death                 the rules in force, your Wake Here cost and cooldown
      /c death kill            die now (to try the dialog)
      /c death revive          wake up where you lie, at full health, free
      /c death cooldown        end your Wake Here cooldown
      /c death mode gentle     switch the whole server to the gentle values
      /c death mode retail     ... or to the retail ones (until the next restart)
      /c death fall            fall damage's mode (`BezgelorWorld.Zone.FallDamage`)
      /c death fall on         take fall damage on this server; `log` only logs what each
                               fall would cost, `off` stops finding falls (until the next restart)

  Runs in the player's connection; the zone instance does the work
  (`BezgelorWorld.Zone.Instance.death_admin/3`).
  """

  require Logger

  alias BezgelorWorld.Zone.{FallDamage, Instance}

  @doc "Run `/c death <args>`; returns lines of text for the player."
  @spec run([String.t()], map()) :: [String.t()]
  def run(args, session) do
    case args do
      [] -> admin(session, :status)
      ["status"] -> admin(session, :status)
      ["kill"] -> admin(session, :kill)
      ["revive"] -> admin(session, :revive)
      ["cooldown" | _] -> admin(session, :clear_cooldown)
      ["mode", mode] when mode in ["gentle", "retail"] -> set_mode(String.to_existing_atom(mode), session)
      ["fall"] -> [fall_status()]
      ["fall", mode] when mode in ["off", "log", "on"] -> set_fall(String.to_existing_atom(mode), session)
      _ -> ["Usage: /c death [status | kill | revive | cooldown | mode gentle|retail | fall [off|log|on]]"]
    end
  end

  defp admin(session, action) do
    case perform(session, action) do
      {:ok, %{} = status} -> describe(status)
      {:ok, :killed} -> ["You died (GM). The death dialog shows the rules in force."]
      {:ok, :revived} -> ["You wake up (GM)."]
      {:ok, :cleared} -> ["Your Wake Here cooldown is over."]
      {:error, :not_in_world} -> ["/c death: you are not in the world"]
      {:error, :no_answer} -> ["/c death: the zone did not answer"]
      {:error, reason} -> ["/c death: #{reason_text(reason)}"]
    end
  end

  @doc """
  The death action behind `/c death status|kill|revive|cooldown`, shared with the Field Kit:
  `action` is `:status`, `:kill`, `:revive` or `:clear_cooldown`. `{:ok, result}` (the zone's
  answer) or `{:error, reason}` (`:not_in_world`, `:no_answer`, `:already_dead`, `:not_dead`, ...).
  """
  @spec perform(map(), :status | :kill | :revive | :clear_cooldown) ::
          {:ok, term()} | {:error, term()}
  def perform(session, action) do
    with world_id when is_integer(world_id) <- session[:world_id],
         guid when is_integer(guid) <- session[:entity_guid] do
      Instance.death_admin({world_id, session[:instance_id] || 1}, guid, action)
    else
      _ -> {:error, :not_in_world}
    end
  catch
    :exit, _ -> {:error, :no_answer}
  end

  defp set_mode(mode, session) do
    Application.put_env(:bezgelor_world, :death_penalty, mode)
    Logger.info("[Death] GM #{session[:character_name]} switched the death rules to #{mode}")
    :telemetry.execute([:bezgelor, :death, :mode], %{count: 1}, %{mode: mode})
    ["The death rules are now #{mode} (until the server restarts)."] ++ admin(session, :status)
  end

  # Fall damage's mode for this server (one node: the live realm and a test realm each have
  # their own), until it restarts; FALL_DAMAGE sets it at the start.
  defp set_fall(mode, session) do
    previous = FallDamage.mode()
    Application.put_env(:bezgelor_world, :fall_damage, mode)
    Logger.info("[Fall] GM #{session[:character_name]} switched fall damage from #{previous} to #{mode}")
    ["Fall damage is now #{mode} on this server (until it restarts; FALL_DAMAGE sets it at the start)."]
  end

  defp fall_status do
    case FallDamage.mode() do
      :on -> "Fall damage: on (falls take health; the server log has a [Fall] line for each)."
      :log -> "Fall damage: log (nothing is taken; the server log has a [Fall] line with what each fall would cost)."
      :off -> "Fall damage: off (falls are not looked for)."
    end
  end

  defp describe(s) do
    [
      "Death rules: #{s.mode}. Here: #{s.place}.",
      "Countdown #{secs(s.countdown_ms)}; Wake Here costs #{money(s.wake_here_cost)}" <>
        if(s.place == :open, do: "", else: " (not offered here)") <>
        "; its cooldown: #{if s.wake_here_cooldown_left_ms > 0, do: secs(s.wake_here_cooldown_left_ms) <> " left", else: "ready"}.",
      "Auto-release to a Holo-Crypt after #{secs(s.force_rez_ms)}." <> if(s.dead?, do: " You are dead.", else: "")
    ]
  end

  defp secs(ms) when ms >= 60_000, do: "#{div(ms, 60_000)} min #{rem(div(ms, 1000), 60)} s"
  defp secs(ms), do: "#{div(ms, 1000)} s"

  defp money(copper) when copper >= 100, do: "#{div(copper, 100)} silver #{rem(copper, 100)} copper"
  defp money(copper), do: "#{copper} copper"

  @doc "A refused death action (`perform/2`) in plain words."
  @spec reason_text(term()) :: String.t()
  def reason_text(:already_dead), do: "you are already dead"
  def reason_text(:not_dead), do: "you are not dead"
  def reason_text(:not_here), do: "you are not in this zone"
  def reason_text(:not_in_world), do: "you are not in the world"
  def reason_text(:no_answer), do: "the zone did not answer"
  def reason_text(reason), do: inspect(reason)
end
