defmodule BezgelorWorld.Loot.Commands do
  @moduledoc """
  The `/c loot` GM commands, test aids for loot pinatas (added 2026-10-12 while
  the real client crashed when a pinata appeared):

    * `/c loot pinata [copper]` - a cash pinata (10 copper by default) at your
      feet, for you alone, sent exactly as a kill's drop
      (`BezgelorWorld.Zone.Loot.gm_pinata/4`); no kill, no achievement, no lore
    * `/c loot pinata nodisplay|unit|notify|faction [copper]` - the same,
      narrowed for a crash hunt: the pinata unit without its model
      (DisplayInfo 0, as pinatas were sent until 2026-10-13), only the
      PinataLoot unit, only the ServerLootNotify, or the unit carrying your
      faction instead of 0
    * `/c loot pinata kill` - kill your target with GM damage, so its normal
      kill path drops its loot (`/c script damage 100`)
    * `/c loot pinatas` - whether drops appear as pinatas
    * `/c loot pinatas off|on` - hand drops straight to the looters instead of
      spawning pinatas, or go back to pinatas (realm-wide, kept across
      restarts; `BezgelorWorld.Loot.Settings.set_pinatas/2`)

  Each returns the reply text. Logged `[Loot] GM ...`.
  """

  require Logger

  alias BezgelorWorld.Loot.Settings
  alias BezgelorWorld.Zone.Instance

  @usage "Usage: /c loot pinata [nodisplay|unit|notify|faction] [copper] | pinata kill | pinatas [on|off]"
  # "display" is the default now (kept as a name for the morning test notes)
  @mode_atoms %{
    "full" => :full,
    "display" => :full,
    "nodisplay" => :nodisplay,
    "unit" => :unit,
    "notify" => :notify,
    "faction" => :faction
  }
  @modes Map.keys(@mode_atoms)
  @max_copper 10_000_000

  @doc "Run a `/c loot` command for the player `guid` (account `account_id`) in zone `zone`."
  @spec run([String.t()], {non_neg_integer(), non_neg_integer()} | nil, non_neg_integer() | nil, integer() | nil) ::
          String.t()
  def run(args, zone, guid, account_id)

  def run(["pinatas"], _zone, _guid, _account_id) do
    if Settings.pinatas?(),
      do: "Loot pinatas are on (drops appear on the ground).",
      else: "Loot pinatas are off (drops go straight to your bags)."
  end

  def run(["pinatas", switch], _zone, _guid, account_id) when switch in ["on", "off"] do
    Logger.info("[Loot] GM pinatas #{switch}", account_id: account_id)

    case Settings.set_pinatas(switch == "on", account_id) do
      {:ok, true} -> "Loot pinatas on: drops appear on the ground again."
      {:ok, false} -> "Loot pinatas off: drops now go straight to your bags."
      {:error, reason} -> "Could not change the setting: #{inspect(reason)}"
    end
  end

  def run(_args, nil, _guid, _account_id), do: "You are not in a zone."
  def run(_args, _zone, nil, _account_id), do: "You are not in a zone."

  def run(["pinata", "kill"], zone, guid, account_id) do
    case kill_target(zone, guid, account_id) do
      :ok -> "Your target was killed; its loot drops as on any kill."
      {:error, :no_target} -> "Target a creature first, then type /c loot pinata kill."
      {:error, reason} when reason in [:invulnerable, :evading, :creature_dead] ->
        BezgelorWorld.Script.Commands.refusal_text(reason)

      {:error, other} -> "Could not kill the target: #{inspect(other)}"
    end
  end

  def run(["pinata"], zone, guid, account_id), do: run(["pinata", "full", "10"], zone, guid, account_id)

  def run(["pinata", mode], zone, guid, account_id) when mode in @modes,
    do: run(["pinata", mode, "10"], zone, guid, account_id)

  def run(["pinata", copper], zone, guid, account_id), do: run(["pinata", "full", copper], zone, guid, account_id)

  def run(["pinata", mode, copper], zone, guid, account_id) when mode in @modes do
    case Integer.parse(copper) do
      {n, ""} when n > 0 and n <= @max_copper ->
        Logger.info("[Loot] GM pinata (#{mode}) of #{n} copper for #{guid}", account_id: account_id)
        Instance.loot_gm(zone, guid, {:pinata, n, Map.fetch!(@mode_atoms, mode)})

      _ ->
        @usage
    end
  end

  def run(_args, _zone, _guid, _account_id), do: @usage

  @doc """
  Kill the player's current target with GM damage, so its normal kill path drops its loot
  (`/c loot pinata kill`, and the Field Kit's kill-target action): `:ok` or `{:error, reason}`
  (`:no_target` when nothing is targeted).
  """
  @spec kill_target({non_neg_integer(), non_neg_integer()}, non_neg_integer(), integer() | nil) ::
          :ok | {:error, term()}
  def kill_target(zone, guid, account_id) do
    Logger.info("[Loot] GM pinata kill by #{guid}", account_id: account_id)

    case Instance.scripts(zone, {:damage_target, guid, 100.0}) do
      {:ok, _left, _lost} -> :ok
      {:error, reason} when reason in [:no_target, :invulnerable, :evading, :creature_dead] -> {:error, reason}
      # Anything else is passed on whole, as the chat reply has always shown it.
      other -> {:error, other}
    end
  end
end
