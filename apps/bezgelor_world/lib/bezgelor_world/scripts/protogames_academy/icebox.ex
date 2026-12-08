defmodule BezgelorWorld.Scripts.ProtogamesAcademy.Icebox do
  @moduledoc """
  Icebox Mk. 2 (objective 4498; Creature2 67757 / 71205): the encounter block in `protogames-academy.json`
  (his melee swings, Blast, interrupt armor that cannot be broken, the 90% step) plus the Frost Machine.
  Research: `docs/dungeons/protogames-academy.md`, `docs/research/2026-10-12-protogames-academy.md`.

    * He melees his target and Blasts it (a 25 m line) on a short cooldown of our choosing. Nothing of his can be
      interrupted: his interrupt armor is -1, armor that cannot be broken.
    * At about 90% of his health (the phase 2 of his data) **one Frost Machine** (`extra.frost_machine`) appears where the
      data puts it, and casts **Frost Blast** at once: it turns to face one of the four `safe_yaw_degrees` and casts
      `spell` (79253, the client's 10 s cast) on itself. The spell's telegraph (TelegraphDamage 14208) is a Pie, which
      covers the whole 90 m around the machine **except** the 90 degree wedge in front of it (NexusForever's reading of
      the shape, and our telegraph test's): the quadrant it faces is the safe one and the other three are hit. As the cast
      ends its proxy, the Frost Blast Aura 76576, takes whoever stands in those three quadrants (or within 8 m of the
      machine) with its frost, which hurts every second for 10 s.
    * **Three Melee Mechs** (`mechs`) come out of the machine as each cast begins.
    * The next cast starts `gap_ms` (10 s) after the last one ended, facing another of the four directions, chosen at
      random but never the one before. It goes on until he dies.

  The machine cannot be attacked or killed, never moves and attacks nobody (passive). A wipe or his death takes the
  machine and the mechs away (the data's `on_reset` / `on_death`); the next pull starts with no machine.

  Signals to the map script: `boss_engaged` / `boss_reset` / `boss_down` (the JSON's). A Frost Blast Aura that takes a
  player loses Just Right (4518): the map script's `on_creature_spell/4`.
  """
  use BezgelorWorld.Script.Encounter

  alias BezgelorWorld.Script.{Context, Encounter}

  @machine "machines"
  @mechs "mechs"
  # (how far from the machine the point it is turned to look at lies: any distance does)
  @look_m 10.0

  @impl true
  def on_load(ctx), do: Encounter.chain(super(ctx), ctx, fn ctx -> {[], Map.merge(state(ctx), fresh())} end)

  # (`machine`: whether the Frost Machine is up in this fight; `safe`: the direction, in degrees, the last cast left
  # safe; `blasts`: how many it has cast)
  defp fresh, do: %{machine: false, safe: nil, blasts: 0}

  @impl true
  def on_damaged(attacker, amount, ctx), do: Encounter.chain(super(attacker, amount, ctx), ctx, &activate/1)

  @impl true
  def on_timer(:frost_blast, _data, ctx), do: frost_blast(ctx)
  def on_timer(name, data, ctx), do: super(name, data, ctx)

  @impl true
  def on_evade(ctx), do: Encounter.chain(super(ctx), ctx, &reset/1)

  @impl true
  def on_death(killer, ctx), do: Encounter.chain(super(killer, ctx), ctx, &reset/1)

  defp reset(ctx), do: {[{:cancel_timer, :frost_blast}, {:despawn, {:spawned, @machine}}, {:despawn, {:spawned, @mechs}}], Map.merge(state(ctx), fresh())}

  # His health has reached the machine's step (its `phase`): it appears and casts at once. Once a fight.
  defp activate(ctx) do
    s = state(ctx)
    cfg = config(ctx)

    if s.machine == false and is_integer(s.phase) and s.phase >= (cfg["phase"] || 2) and is_integer(cfg["creature"]) do
      who = {:spawned, @machine}
      mechanic(ctx, "frost_machine", "active")

      {[
         {:spawn, cfg["creature"], machine_at(ctx), [tag: @machine, count: 1, faction: cfg["faction"] || 233, yaw: 0.0] ++ level(ctx)},
         {:set_flags, who, %{passive: true, stationary: true, invulnerable: true, untargetable: true}},
         {:auto_attack, who, false},
         {:timer, :frost_blast, 0}
       ], %{s | machine: true}}
    else
      :ok
    end
  end

  # A Frost Blast: the machine faces the quadrant it leaves safe (any of the four but the last one's) and casts; three
  # Melee Mechs come out of it; the next cast `gap_ms` after this one ends.
  defp frost_blast(ctx) do
    s = state(ctx)
    cfg = config(ctx)

    case machine(ctx) do
      %{position: {x, y, z}} ->
        choices = (cfg["safe_yaw_degrees"] || [0, 90, 180, 270]) -- [s.safe]
        safe = Enum.random(choices)
        yaw = safe * :math.pi() / 180
        who = {:spawned, @machine}
        mechanic(ctx, "frost_blast", "safe_#{safe}")

        # (a unit faces -Z at yaw 0: the point it looks at lies at (-sin, -cos) of its yaw)
        {[
           {:face, who, {x - :math.sin(yaw) * @look_m, y, z - :math.cos(yaw) * @look_m}},
           {:cast, who, cfg["spell"], who, hold_facing: true}
         ] ++ mechs(ctx, {x, y, z}, yaw) ++ [{:timer, :frost_blast, cfg["cast_ms"] + cfg["gap_ms"]}], %{s | safe: safe, blasts: s.blasts + 1}}

      _ ->
        :ok
    end
  end

  # The Melee Mechs of a cast, spread on a circle about the machine.
  defp mechs(ctx, {x, y, z}, yaw) do
    case config(ctx)["mechs"] do
      %{"creature" => id, "count" => n} = m when is_integer(id) and is_integer(n) and n > 0 ->
        r = (m["radius"] || 4.0) / 1

        for i <- 0..(n - 1) do
          a = yaw + 2 * :math.pi() * i / n
          {:spawn, id, {x - :math.sin(a) * r, y, z - :math.cos(a) * r}, [tag: @mechs, count: 1, faction: m["faction"] || 233, aggro: true, yaw: a] ++ level(ctx)}
        end

      _ ->
        []
    end
  end

  # The machine, if it stands.
  defp machine(ctx) do
    Enum.find_value(Context.spawned(ctx, @machine), fn guid ->
      case Context.creature(ctx, guid) do
        %{alive?: true} = c -> c
        _ -> nil
      end
    end)
  end

  # Where it stands: `at` of the data, else where he stands as it appears.
  defp machine_at(ctx) do
    case config(ctx)["at"] do
      [x, y, z] -> {x / 1, y / 1, z / 1}
      _ -> Context.owner(ctx).position
    end
  end

  defp config(ctx), do: args(ctx).extra["frost_machine"] || %{}

  defp level(ctx) do
    case (Context.owner(ctx) || %{})[:level] do
      level when is_integer(level) -> [level: level]
      _ -> []
    end
  end

  defp mechanic(ctx, mechanic, outcome),
    do: Bezgelor.Events.emit(:encounter_mechanic, %{character_id: nil, name: Context.args(ctx).name, mechanic: mechanic, outcome: outcome})
end
