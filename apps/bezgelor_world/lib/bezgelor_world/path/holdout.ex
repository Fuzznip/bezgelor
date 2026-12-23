defmodule BezgelorWorld.Path.Holdout do
  @moduledoc """
  Holdouts, the rules (pure): the Soldier's (PathMission type 0) and the quest steps that are
  one (`BezgelorData.QuestHoldouts`). NexusForever has none; the run itself is the zone script
  `BezgelorWorld.Scripts.PathHoldout`.

  What comes from the client:

    * the event (PathSoldierEvent: type, maxTimeBetweenWaves, maxEventTime,
      initialSpawnTime) and its number of waves (PathSoldierEventWave rows);
    * the beacon that starts it (the Creature2 whose pathMissionIdSoldier is
      the mission, activated with spell 1817);
    * the level of its attackers and defend units: their own Creature2
      minLevel..maxLevel, never the beacon's;
    * the messages and their enums (PlayerPathSoldierEventMode: Inactive 0,
      Setup 1, InitialDelay 2, Active 3; PlayerPathSoldierResult: FailTimeOut 1,
      FailDefenceDeath 2, FailNoParticipants 4, FailLeaveArea 5, FailDeath 6,
      Success 9; PathSoldierEventType: Holdout 0, Defend 1, Timed 2,
      TimedDefend 3, TowerDefense 4, WhackAMole 5, WhackAMoleTimed 6,
      StopTheThieves 7, StopTheThievesTimed 8).

  Designed (docs/design/designed-values.md, "Paths"):

    * who attacks in each wave (`BezgelorData.Paths.holdout/1`: the creatures
      tagged with the mission in their designer description; 3 or 4 a wave,
      easy versions first and harder ones in the second half, the boss in the
      last wave);
    * how it is won: the timed kinds (Timed, TimedDefend, WhackAMoleTimed,
      StopTheThievesTimed) by lasting `maxEventTime`, with waves every
      `maxTimeBetweenWaves`; the others by killing every wave (the next wave
      comes `maxTimeBetweenWaves` after the last, or #{3} s after a wave is
      cleared, whichever is sooner), failing when `maxEventTime` runs out. Defend kinds also fail
      when every defend unit died. WhackAMole, StopTheThieves and TowerDefense
      are run as kill waves (their burrows, thieves and towers aren't built);
    * it fails when every participant died or left (#{80} units from the
      holdout's place).

  A quest's holdout brings its own waves and pause (`clear_pause_ms`), read from recordings, and its
  attackers come in close together, as recorded: their ring has a radius of 3 units, not 20. Where a recording
  shows them running in from far off, its record has the points they come from (`attackers/2`), and a wave can
  come a while after it is announced (`wave_delay_ms/2`).
  """

  @leave_range 80.0
  @join_range 60.0
  @clear_pause_ms 3_000
  @default_initial_ms 10_000
  @default_between_ms 30_000
  @spawn_radius 20.0
  # A quest's attackers with no point of their own come in at the marker, in a group ("Defend the Gate": out from under
  # its icon on the recording's minimap).
  @quest_spawn_radius 3.0

  @timed [2, 3, 6, 8]
  @defend [1, 3]

  # PlayerPathSoldierEventMode
  @doc false
  def mode(:inactive), do: 0
  def mode(:setup), do: 1
  def mode(:initial_delay), do: 2
  def mode(:active), do: 3

  # PlayerPathSoldierResult
  @doc false
  def result(:fail_timeout), do: 1
  def result(:fail_defence_death), do: 2
  def result(:fail_no_participants), do: 4
  def result(:fail_leave_area), do: 5
  def result(:fail_death), do: 6
  def result(:script_cancel), do: 8
  def result(:success), do: 9

  @doc "Is the event won by lasting its time (the timed kinds)?"
  def timed?(%{type: type}), do: type in @timed

  @doc "Does the event have units to defend?"
  def defend?(%{type: type, defend: defend}), do: type in @defend and defend != []

  @doc "How far a participant may go from the holdout before leaving it."
  def leave_range, do: @leave_range

  @doc "How near a Soldier must be to join when the holdout starts."
  def join_range, do: @join_range

  @doc "Pause after a wave is cleared before the next: the plan's own, else designed."
  def clear_pause_ms(%{clear_pause_ms: ms}) when is_integer(ms), do: scale(ms)
  def clear_pause_ms(_plan), do: scale(@clear_pause_ms)

  # Tests run holdouts faster (`config :bezgelor_world, :holdout_time_scale`).
  @doc false
  def scale(ms),
    do: max(round(ms * Application.get_env(:bezgelor_world, :holdout_time_scale, 1.0)), 1)

  @doc "Delay before the first wave (initialSpawnTime, else designed)."
  def initial_delay_ms(%{initial_spawn_time: ms}) when is_integer(ms) and ms > 0, do: scale(ms)
  def initial_delay_ms(_), do: scale(@default_initial_ms)

  @doc "Time between waves (maxTimeBetweenWaves, else designed)."
  def between_waves_ms(%{max_time_between_waves: ms}) when is_integer(ms) and ms > 0,
    do: scale(ms)

  def between_waves_ms(_), do: scale(@default_between_ms)

  @doc "The event's time limit in ms (maxEventTime), or nil."
  def max_time_ms(%{max_event_time: ms}) when is_integer(ms) and ms > 0, do: scale(ms)
  def max_time_ms(_), do: nil

  @doc """
  Where wave `wave`'s `count` attackers appear: on a ring `radius` units
  around the holdout (`spawn_radius/1`), each wave turned a little so they
  don't stack.
  """
  @spec positions({number(), number(), number()}, non_neg_integer(), pos_integer(), number()) ::
          [{float(), float(), float()}]
  def positions({x, y, z}, wave, count, radius \\ @spawn_radius) do
    offset = wave * 0.7

    for i <- 0..(count - 1)//1 do
      angle = offset + 2 * :math.pi() * i / max(count, 1)
      {x + radius * :math.cos(angle), y / 1, z + radius * :math.sin(angle)}
    end
  end

  @doc "The creatures of a wave, one entry per creature to spawn."
  @spec wave_creatures(map(), non_neg_integer()) :: [non_neg_integer()]
  def wave_creatures(plan, wave_index) do
    case Enum.at(plan.waves, wave_index) do
      nil -> []
      %{spawns: spawns} -> for {creature, n} <- spawns, _ <- 1..n//1, do: creature
    end
  end

  @doc """
  The creatures of a wave, one `{creature, point}` per creature to spawn: the `{x, z}` or `{x, y, z}` a quest's record
  gives it, or nil for a place on the ring (`positions/4`).
  """
  @spec attackers(map(), non_neg_integer()) :: [
          {non_neg_integer(), {float(), float()} | {float(), float(), float()} | nil}
        ]
  def attackers(plan, wave_index) do
    from = Map.get(Enum.at(plan.waves, wave_index) || %{}, :from, [])
    for {creature, i} <- plan |> wave_creatures(wave_index) |> Enum.with_index(), do: {creature, Enum.at(from, i)}
  end

  @doc "How long after a wave is announced its attackers come (a quest's record), or 0."
  def wave_delay_ms(plan, wave_index) do
    case Enum.at(plan.waves, wave_index) do
      %{delay_ms: ms} when ms > 0 -> scale(ms)
      _ -> 0
    end
  end

  @doc """
  The client's number of the last wave released, `wave` of them in all: the `waveIndex` of its PathSoldierEventWave row.
  Most events number theirs 0, 1, 2 and on; 28 do not ("Gallow's Departed": 1, 2, 3, each three times over; the Soldier
  missions 1336, 1536, 1604 and 2279: from 1). The client's `GetWavesReleased` (WildStar64.exe 0x140616cf0) counts the
  different numbers up to the one it was sent, so the position in the list would leave that count behind.
  """
  @spec wave_number(map(), non_neg_integer()) :: non_neg_integer()
  def wave_number(plan, wave) do
    index = max(wave - 1, 0)
    plan.event |> BezgelorData.Paths.event_waves() |> Enum.map(& &1.waveIndex) |> Enum.dedup() |> Enum.at(index, index)
  end

  @doc "Is wave `wave_index` the boss wave?"
  def boss_wave?(plan, wave_index), do: match?(%{boss: true}, Enum.at(plan.waves, wave_index))

  @doc "How far from the holdout's place its attackers appear."
  def spawn_radius(plan), do: if(quest?(plan), do: @quest_spawn_radius, else: @spawn_radius)

  @doc "Is the plan a quest step's holdout (`BezgelorData.QuestHoldouts`), not a Soldier mission's?"
  def quest?(plan), do: is_map_key(plan, :quest_id)

  @doc "Number of waves."
  def wave_count(plan), do: length(plan.waves)
end
