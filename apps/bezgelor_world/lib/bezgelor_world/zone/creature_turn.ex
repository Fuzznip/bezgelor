defmodule BezgelorWorld.Zone.CreatureTurn do
  @moduledoc """
  How a creature's client turns it to the player it fights: the blend bit of the SetRotationFaceUnit
  (entity command 18) `Zone.CreatureCombat` sends it. Designed (docs/design/designed-values.md,
  Combat: creatures).

  What the bit does (the client, WildStar64.exe 1.7.8.16042): each frame the client points a unit
  told to face another straight at it (0x140782cd0; no turn rate, no unit property). When the
  face-unit command takes over from the one before (a stop, a held cast's SetRotation, another
  target), the bit decides the change: clear, the heading jumps there in one frame (a 180-degree
  flip); set, the old heading's offset, the short way round, fades out over 0.5 s (0x140715c00: a
  weight of 1 less 0.001 x 2.0 per millisecond), so the creature sweeps through the headings between,
  fast for a big turn and slow for a small one.

      config :bezgelor_world, :creature_face_blend, false   # snap (what 1.1.4 sends; the default)
      config :bezgelor_world, :creature_face_blend, true    # sweep

  `CREATURE_TURN=sweep|snap` sets it at the start (config/runtime.exs); `/c creature turn sweep|snap`
  switches it on the server it is typed on until that restarts. It changes one bit of a command
  that is sent anyway: no command is added, and nothing more runs per tick.
  """

  require Logger

  @doc "Is a creature's turn to its target sent blended (a sweep), or not (a snap)?"
  @spec blend?() :: boolean()
  def blend?, do: Application.get_env(:bezgelor_world, :creature_face_blend, false) == true

  @doc "Run `/c creature turn [sweep | snap]`; returns lines of text for the staff member."
  @spec run([String.t()], map()) :: [String.t()]
  def run(args, session) do
    case args do
      [] -> [status()]
      ["sweep"] -> set(true, session)
      ["snap"] -> set(false, session)
      _ -> ["Usage: /c creature turn [sweep | snap]"]
    end
  end

  defp set(blend, session) do
    previous = name(blend?())
    Application.put_env(:bezgelor_world, :creature_face_blend, blend)

    Logger.info(
      "[CreatureTurn] GM #{session[:character_name]} switched creature turns from #{previous} to #{name(blend)}"
    )

    [
      "Creature turns are now #{name(blend)} on this server (until it restarts; CREATURE_TURN sets it at the start). " <>
        "A creature already facing you keeps its old setting until it next turns to someone."
    ]
  end

  defp status do
    if blend?(),
      do:
        "Creature turns: sweep (a creature turns to its target through the headings between, over half a second).",
      else:
        "Creature turns: snap (a creature turns to its target at once, in one frame: what 1.1.4 sends)."
  end

  defp name(true), do: "sweep"
  defp name(false), do: "snap"
end
