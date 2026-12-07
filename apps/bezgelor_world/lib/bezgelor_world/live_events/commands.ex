defmodule BezgelorWorld.LiveEvents.Commands do
  @moduledoc """
  GM chat command for live events (`BezgelorWorld.LiveEvents`):

    * `/c holiday` - every event and whether it is on
    * `/c holiday <id> on|off|auto` - force it on or off until the server restarts, or give it back
      to the schedule

  Returns the reply text.
  """

  alias BezgelorWorld.LiveEvents

  require Logger

  @usage "Usage: /c holiday [<id> on|off|auto]"

  @spec run([String.t()], map()) :: String.t()
  def run([], _session) do
    case LiveEvents.definitions() do
      [] -> "No events."
      events -> Enum.map_join(events, "\n", &line/1)
    end
  end

  def run([id, mode], session) when mode in ["on", "off", "auto"] do
    case LiveEvents.override(id, String.to_existing_atom(mode)) do
      :ok ->
        Logger.info("[LiveEvent] GM #{session[:character_name]}: /c holiday #{id} #{mode}")
        line(LiveEvents.get(id))

      {:error, :unknown_event} ->
        "No event #{id}. " <> @usage
    end
  end

  def run(_args, _session), do: @usage

  defp line(%{id: id, name: name}) do
    by =
      case LiveEvents.overrides()[id] do
        nil -> "schedule"
        mode -> "GM override #{mode}, until restart"
      end

    "#{id} (#{name}): #{if LiveEvents.active?(id), do: "on", else: "off"} (#{by})"
  end
end
