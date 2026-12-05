defmodule BezgelorWorld.Scripts.ProtogamesAcademy do
  @moduledoc """
  Protogames Academy (world 3173, a level 10 dungeon, veteran 50): what the bosses' encounter scripts
  (`protogames-academy.json`, `Script.Encounter`, `Scripts.ProtogamesAcademy.*`) do not do by
  themselves. Runs once per instance. Research and the label of every value:
  `docs/research/2026-10-12-protogames-academy.md`, `docs/dungeons/protogames-academy.md`.

    * starts public event 667 (medals by points). The group arrives in the saucer of zone 4509 with a
      **Start Button** (Creature2 68339, objective 4341) in front of it; activating it completes the
      initiation (the signal `"start"` does too: GM, tests). Phineas A. Rotostar and two
      Cambots appear behind it, he welcomes the trainees and the Cambots take their pictures (`routes.intro`
      of the data); then they are gone, the group is carried to the first room, the clock of the timer bonus
      starts and the gather objective (4490) opens (before that the players dissolve: a teleport-out visual). Nothing stands in the
      rooms before;
    * the **ready circles**: before every boss a gather objective opens ("Gather to begin the next assessment", the
      event's ParticipantsInTriggerVolume objectives: `@gathers`) and a blue ring (Creature2 70003 "[UPJ] Gather
      Objective Location") lies on the ground where its volume is. The boss appears only when every player in the
      instance stands in it (the event counts them once a second, within the 8.5 m of the ring: `radii` of the event's
      definition), half a second after that, so about a second after the last one stepped in; the ring goes then.
      `/c script signal ring <Creature2 id>[:<display id>[:<metres into the floor>[:<count>:<spacing>]]]` shows another unit in its place, for a tester comparing them on the client;
    * the **gauntlet**: seven bosses, one at a time. The rooms overlap and bosses 4-6 share an arena, so
      each boss is spawned (`Scripts.Expedition.phase_actions/3`, the spawns' `phase`: boss n is phase n)
      after the one before it is down. Inside the first room (to Gromka, and back for
      Iruki) a **Launcher** (Creature2 67539, `...Launcher`) appears in the middle of the room the moment its
      boss falls and stays until everybody has stepped into it and been thrown over to the next assessment;
      the ready circle opens at the last landing. To the Seminar and the Review Zone, which are kilometres
      away (the "teleporter" of objectives 4500 / 4501, whose creature is in no table), the group is carried
      20 s after the boss falls (time for the loot) with the client's loading screen, and the ready circle opens
      6 s later (`routes.transfers` of the data). Bosses 5 and 6 stay in the Seminar: their circle opens after the
      loot time;
    * the **challenges** (the event holds them unless a script fails them): a death fails Immortal (4436) and
      Deathless in the Dungeon (5156); a Shield and Destroy that completes fails Can't Hold Us Back (4437);
      Gromka's Flamethrower or Flame Wave hitting a player fails Dodge This (4438); Meteor Fire, Stay Off
      Target (4439); Magma Rock or Magma Shard, Shard Shirker (4487); a Bomb-O-Tron exploding, Defuse the
      Situation (4517); the Frost Machine, Just Right (4518); a Botherbot, Botherbot Bustle (4519); more than
      six Melee Mechs at once, Scrapyard Cleanup (4934). Veteran: five Botherbots destroyed (4935) and fifteen
      Flamelings within ten seconds (4936) are counted; the four whose mechanics are not built (4930-4933) are
      failed at the start, and on normal all seven veteran-only challenges are, so that no medal points are
      given for them;
    * **Wrathbone's death** completes his objective, earns the timer bonus 4960 within 23 minutes and completes
      the event; `instance.completed` is emitted per player when the event ends (medal by points: event 667).
  """
  use BezgelorWorld.Script, map: 3173

  require Logger

  alias BezgelorData.Instances
  alias BezgelorWorld.Script.{Context, Encounter, ScenePlayer}
  alias BezgelorWorld.Scripts.Expedition
  alias BezgelorWorld.Scripts.ProtogamesAcademy.Launcher

  @world 3173
  @event 667
  @initiation 4341
  @start_button 68_339
  @exit_console 67_330
  # A late arrival further than this from the group's room is carried there, this long after it entered.
  @catch_up_m 300.0
  @catch_up_ms 2_000
  @timer_bonus 4960
  @bonus_minutes 23

  # The bosses in order, with their objectives.
  @order [
    {"invulnotron", 4342},
    {"gromka", 4496},
    {"iruki", 4495},
    {"seek_n_slaughter", 4497},
    {"icebox", 4498},
    {"super_invulnotron", 4499},
    {"wrathbone", 4346}
  ]

  # The gather before boss n (index in @order): its objective and the place (`routes.transfers.positions`) of its
  # volume, the objective's WorldLocation2 (derived; counted within the ring, 8.5 m: the definition's `radii`). The first room's two, Gromka's and the
  # Review Zone's are the only ones at their places; which of the Seminar's three (4343, 4491, 4494) opens before
  # which of its bosses is a guess.
  @gathers [{4490, "iruki"}, {4493, "gromka"}, {4492, "iruki"}, {4491, "seminar"}, {4494, "seminar"}, {4343, "seminar"}, {4345, "review"}]
  # The ring on the ground of a gather volume: Creature2 70003 "[UPJ] Gather Objective Location [DNT]", a Simple unit
  # (entity type 10) with the display of the client's other gather rings (30327) and faction 219 (derived).
  @ring 70_003
  @ring_display 30_327
  @ring_faction 219
  # The ring stands this far above the gather point: its model reaches about as far below its origin as above it (the
  # mesh of PRP_Quest_SymbolicItems_AOIRing_000 runs from -4.96 to 5.65 at scale 1, and the unit's scale is 0.5), so at
  # the floor half of it is under the floor (a tester on the client: lifted, the whole ring shows, as in a recording).
  @ring_lift 2.8
  # The boss appears this long after the event has counted everybody inside (it counts once a second: guess).
  @ready_ms 500

  # Where the group is put before boss n (index in @order), if anywhere.
  @transfers %{1 => "gromka", 2 => "iruki", 3 => "seminar", 6 => "review"}

  @immortal 4436
  @deathless 5156
  @cant_hold 4437
  @dodge 4438
  @meteor 4439
  @shard 4487
  @defuse 4517
  @just_right 4518
  @bustle 4519
  @cleanup 4934
  @bother_bots 4935
  @flameling_finisher 4936
  @vet_only [4930, 4931, 4932, 4933, 4934, 4935, 4936]
  @unbuilt [4930, 4931, 4932, 4933]
  @challenges [@immortal, @deathless, @cant_hold, @dodge, @meteor, @shard, @defuse, @just_right, @bustle]

  # spell -> the challenge a hit on a player loses (the spells of the texts of the challenges, and the field they leave)
  @hits %{
    76_209 => @dodge,
    76_221 => @dodge,
    76_269 => @meteor,
    76_278 => @meteor,
    76_532 => @meteor,
    76_999 => @shard,
    77_003 => @shard,
    77_006 => @shard,
    76_342 => @defuse,
    76_576 => @just_right,
    77_408 => @just_right,
    77_081 => @bustle,
    81_965 => @bustle
  }

  @mechs [68_242, 71_208]
  @mech_limit 6
  @botherbots [68_101, 71_213]
  @bot_goal 5
  @flamelings [67_977, 71_229]
  @flameling_goal 15
  @flameling_window_ms 10_000

  @loot_ms 20_000
  @arrive_ms 6_000

  @doc "The public event."
  def public_event, do: @event

  @doc "The bosses in order: `{encounter id, objective}`."
  def order, do: @order

  @doc "The gathers in the order of their bosses: `{objective, place}`."
  def gathers, do: @gathers

  @doc "The ring of a gather volume (Creature2)."
  def ring, do: @ring

  @impl true
  def on_load(ctx) do
    instance = Context.instance(ctx)
    difficulty = (instance && instance[:difficulty]) || 0
    veteran? = difficulty == 1

    # (a challenge that cannot be earned here is failed at once, so the event does not hold it to the end)
    never = if veteran?, do: @unbuilt, else: @vet_only

    state = %{
      difficulty: difficulty,
      started: false,
      departed: false,
      # (where the group is: a place of `routes.transfers.positions`, nil while it is in the saucer)
      place: nil,
      # (the boss, an index in @order, whose ready circle is open)
      gather: nil,
      # (the welcome scene's play state: `ScenePlayer`)
      scene: ScenePlayer.new(),
      started_at: now(ctx),
      lost: MapSet.new(never),
      deaths: 0,
      complete: false,
      killed: [],
      bots: 0,
      flamelings: []
    }

    Logger.info("[Dungeon] Protogames Academy started (difficulty #{difficulty}, #{inspect(instance && instance.owner)})", zone_id: @world)

    {[{:public_event, :start, @event}] ++ for(id <- never, do: {:public_event, :fail, @event, id}) ++ holocrypts(), state}
  end

  # -- the Start Button -------------------------------------------------------------------------

  @impl true
  def on_activate(player, %{creature_id: @start_button}, kind, ctx) when kind in [:activate, :plain, :interact] do
    Logger.info("[Dungeon] Protogames Academy: #{player.name} pressed the Start Button", zone_id: @world)
    begin(state(ctx), ctx)
  end

  # The exit console in the saucer: out of the instance.
  def on_activate(player, %{creature_id: @exit_console}, kind, ctx) when kind in [:activate, :plain, :interact],
    do: {[{:leave_instance, player.guid}], state(ctx)}

  def on_activate(_player, _unit, _kind, _ctx), do: :ok

  # The initiation is done: the button goes and the welcome scene plays (`routes.intro`, `ScenePlayer`: Phineas and his
  # Cambots appear, he welcomes the group while they take their pictures); when it ends the group is carried to the
  # first room (`on_timer({:scene, :end})`). Once.
  defp begin(%{started: false, complete: false} = state, ctx) do
    play = play(state)
    {actions, play} = ScenePlayer.start(play, ScenePlayer.scene(play, intro()), now(ctx))
    {[{:public_event, :advance, @event, @initiation, 1}, {:despawn, {:creature_id, @start_button}}] ++ actions, Map.put(%{state | started: true}, :scene, play)}
  end

  defp begin(state, _ctx), do: {[], state}

  defp intro, do: get_in(Instances.for_world(@world) || %{}, ["routes", "intro"]) || %{}

  # (an instance that began before the scene's play state existed, after a reload of the scripts, is given one)
  defp play(%{scene: %{staged: _} = play}), do: play
  defp play(_state), do: ScenePlayer.new()

  # -- the ready circles ---------------------------------------------------------------------------

  # The ready circle of boss n opens: its gather objective, and the ring where its volume is.
  defp open_gather(index, state) do
    {objective, place} = Enum.at(@gathers, index)
    Logger.info("[Dungeon] Protogames Academy: the ready circle of #{elem(Enum.at(@order, index), 0)} opens", zone_id: @world)
    {[{:public_event, :activate, @event, objective}] ++ ring(state, place), Map.put(state, :gather, index)}
  end

  # The ring's units (a tester's other unit, `/c script signal ring`, keeps its own display unless the tester names one,
  # stands `drop` metres into the floor, and is there `count` times, each `spacing` metres above the last).
  defp ring(state, place) do
    {id, display, drop, count, spacing} = Map.get(state, :ring) || {@ring, @ring_display, -@ring_lift, 1, 0}
    {x, y, z} = position(place)
    display = if display, do: [display_info: display], else: []
    for n <- 0..(count - 1), do: {:spawn, id, {x, y - drop + n * spacing, z}, [tag: :ready_circle, entity_type: 10, faction: @ring_faction] ++ display}
  end

  # Everybody in the instance stands in the open circle (the event's count, once a second): the ring goes and the boss
  # appears a moment later. A gather objective that succeeds any other way (a GM's kill completes the steps before it)
  # brings nobody.
  @impl true
  def on_public_event_objective(@event, objective, :succeeded, _count, ctx) do
    state = state(ctx)
    index = Enum.find_index(@gathers, fn {id, _} -> id == objective end)

    if index != nil and Map.get(state, :gather) == index and not state.complete,
      do: {[{:despawn, {:spawned, :ready_circle}}, {:timer, {:appear, index}, @ready_ms}], Map.put(state, :gather, nil)},
      else: :ok
  end

  def on_public_event_objective(_event, _objective, _status, _count, _ctx), do: :ok

  # -- signals ---------------------------------------------------------------------------------

  @impl true
  def on_signal(name, data, ctx), do: signal(to_string(name), data, state(ctx), ctx)

  defp boss(%{"boss" => boss}), do: boss
  defp boss(%{boss: boss}), do: to_string(boss)
  defp boss(_), do: nil

  defp signal("boss_down", data, state, ctx) do
    id = boss(data)

    case Enum.find_index(@order, fn {boss_id, _} -> boss_id == id end) do
      nil ->
        {[], state}

      index when index == length(@order) - 1 ->
        finish(%{state | killed: [id | state.killed]}, ctx)

      index ->
        {_, objective} = Enum.at(@order, index)
        Logger.info("[Dungeon] Protogames Academy: #{id} is down", zone_id: @world)
        # (a boss that fell without the steps before him, a GM's kill: they are done with him, so the sequence goes on,
        # and a ready circle that was open for him is closed)
        {gather, _} = Enum.at(@gathers, index)
        opening = if(index == 0, do: ensure(ctx, @initiation), else: []) ++ ensure(ctx, gather)
        open? = Map.get(state, :gather) == index
        close = if open?, do: [{:despawn, {:spawned, :ready_circle}}], else: []
        state = if open?, do: Map.put(state, :gather, nil), else: state
        {opening ++ close ++ [{:cancel_timer, {:appear, index}}] ++ ensure(ctx, objective) ++ onward(index + 1), %{state | killed: [id | state.killed]}}
    end
  end

  # The Launcher has thrown everybody over (`...Launcher`): the ready circle of that assessment opens at the
  # last landing.
  defp signal("group_over", data, state, _ctx) do
    place = data["place"] || data[:place]

    case Enum.find(@transfers, fn {_index, p} -> p == place end) do
      {index, _} when not state.complete -> {[{:timer, {:gather, index}, Launcher.launch_ms()}], Map.put(state, :place, place)}
      _ -> {[], state}
    end
  end

  defp signal("start", _data, state, ctx), do: begin(state, ctx)
  # (an instance that began before the scene's fields existed, after a reload of the scripts, is given them)
  # `/c scene`: a tester plays, stops, winds and changes the welcome scene (not once the group has left the saucer).
  defp signal("scene", _data, %{departed: true} = state, _ctx), do: {[], state}

  defp signal("scene", data, state, ctx) do
    {actions, play} = ScenePlayer.command(data[:args] || data["args"] || [], data, play(state), intro(), now(ctx), name: "protogames-intro")
    {actions, Map.put(state, :scene, play)}
  end
  # `/c script signal ring <Creature2 id>[:<Creature2DisplayInfo id>[:<metres>]]`: a tester looks at another unit in
  # place of the dungeon's ring; it replaces the open one and stays for this instance. With a display (0: the unit's
  # own), the unit is drawn with that model at the unit's own scale (the client scales a model by its Creature2 row);
  # with metres, it stands that far into the floor. `:<count>:<spacing>` after those puts `count` of them there, each
  # `spacing` metres above the last (rings on one another). Without an id, the dungeon's.
  defp signal("ring", data, state, _ctx) do
    numbers = (boss(data) || "") |> to_string() |> String.split(":") |> Enum.map(&Float.parse/1)

    ring =
      if numbers != [] and length(numbers) <= 5 and Enum.all?(numbers, &match?({_, ""}, &1)) do
        [id, display, drop, count, spacing] = Enum.map(numbers, &elem(&1, 0)) |> Kernel.++([0, 0, 1, 0]) |> Enum.take(5)
        if id > 0, do: {trunc(id), if(display > 0, do: trunc(display)), drop, count |> trunc() |> max(1) |> min(8), spacing}
      end

    state = Map.put(state, :ring, ring)

    case Map.get(state, :gather) do
      nil -> {[], state}
      index -> {[{:despawn, {:spawned, :ready_circle}}] ++ ring(state, elem(Enum.at(@gathers, index), 1)), state}
    end
  end

  defp signal("shield_failed", _data, state, ctx), do: fail(state, @cant_hold, "a Shield and Destroy completed", ctx)
  defp signal(_name, _data, state, _ctx), do: {[], state}

  # -- the gauntlet: the group goes on, the next boss appears -------------------------------------

  # On to boss n (index in @order) when the one before it has fallen: the Launcher at once where the next
  # assessment is across the first room, the transfer (or the ready circle, where there is none) after the loot time.
  defp onward(index) do
    with place when is_binary(place) <- @transfers[index],
         {_, _, _} = from <- Launcher.stands(place) do
      [{:spawn, Launcher.creature_id(), from, tag: :launcher, level: Launcher.level(), faction: Launcher.faction()}]
    else
      _ -> [{:timer, {:next, index}, @loot_ms}]
    end
  end

  @impl true
  def on_timer({:next, index}, _data, ctx) do
    state = state(ctx)

    if state.complete do
      :ok
    else
      case @transfers[index] do
        nil -> open_gather(index, state)
        place -> {[{:push, :players, position(place), loading_screen: true}, {:timer, {:gather, index}, @arrive_ms}], Map.put(state, :place, place)}
      end
    end
  end

  # The group is where the next assessment is: its ready circle opens.
  def on_timer({:gather, index}, _data, ctx) do
    state = state(ctx)
    if state.complete, do: :ok, else: open_gather(index, state)
  end

  # Everybody stood in the ready circle: the boss.
  def on_timer({:appear, index}, _data, ctx), do: spawn_boss(index, ctx)
  # The welcome scene's timers (`ScenePlayer`). When it ends for real, Phineas and the Cambots are gone: the group is in
  # the first room, beside the first ready circle, which opens, and the clock runs.
  def on_timer({:scene, _, _, _} = name, _data, ctx), do: scene_timer(name, ctx)
  def on_timer({:scene, _} = name, _data, ctx), do: scene_timer(name, ctx)
  # Somebody who came in after the group had left the saucer is carried to where the group is.
  def on_timer({:catch_up, guid}, _data, ctx) do
    with place when is_binary(place) <- Map.get(state(ctx), :place),
         %{position: at} <- Context.player(ctx, guid),
         to = position(place),
         true <- Context.distance(at, to) > @catch_up_m do
      Logger.info("[Dungeon] Protogames Academy: a late arrival is carried to #{place}", zone_id: @world)
      [{:push, guid, to, loading_screen: true}]
    else
      _ -> :ok
    end
  end

  def on_timer(_name, _data, _ctx), do: :ok

  defp scene_timer(name, ctx) do
    state = state(ctx)
    play = play(state)

    scene = ScenePlayer.scene(play, intro())

    case {state.departed, ScenePlayer.timer(name, play, scene, now(ctx))} do
      {false, {:ended, actions, play}} ->
        # (a full-screen effect the scene put on the players goes behind the loading screen)
        {gather, state} = open_gather(0, state)
        depart = [{:push, :players, position("start"), loading_screen: true}] ++ gather
        {actions ++ depart ++ ScenePlayer.screens_off(scene), state |> Map.merge(%{started_at: now(ctx), departed: true, place: "start"}) |> Map.put(:scene, play)}

      {false, {actions, play}} ->
        {actions, Map.put(state, :scene, play)}

      _ ->
        :ok
    end
  end

  # The Holo-Crypts of the first room (`routes.holocrypts` of the data): there from the start; the dead wake
  # in front of the nearest (`BezgelorWorld.HoloCrypt`).
  defp holocrypts do
    case Instances.for_world(@world) do
      %{"routes" => %{"holocrypts" => %{"creature_id" => id, "stations" => stations}}} ->
        for %{"position" => [x, y, z]} = s <- stations, do: {:spawn, id, {x / 1, y / 1, z / 1}, tag: :holocrypt, yaw: (s["yaw"] || 0) / 1}

      _ ->
        []
    end
  end

  defp spawn_boss(index, ctx) do
    difficulty = if state(ctx).difficulty == 1, do: :veteran, else: :normal
    {id, _} = Enum.at(@order, index)
    Logger.info("[Dungeon] Protogames Academy: #{id} appears", zone_id: @world)
    Expedition.phase_actions(@world, index + 1, difficulty)
  end

  defp position(place) do
    case Instances.for_world(@world) do
      %{"routes" => %{"transfers" => %{"positions" => %{^place => [x, y, z]}}}} -> {x / 1, y / 1, z / 1}
      _ -> raise ArgumentError, "no transfer position #{place}"
    end
  end

  # -- deaths, kills ---------------------------------------------------------------------------------

  @impl true
  def on_unit_death(%{type: :player} = player, _killer, ctx) do
    state = %{state(ctx) | deaths: state(ctx).deaths + 1}
    Logger.info("[Dungeon] Protogames Academy: #{player.name} died (#{state.deaths} deaths)", zone_id: @world)
    {immortal, state} = fail(state, @immortal, "#{player.name} died", ctx)
    {deathless, state} = fail(state, @deathless, "#{player.name} died", ctx)
    {immortal ++ deathless, state}
  end

  def on_unit_death(%{type: :creature, creature_id: id}, _killer, ctx) do
    state = state(ctx)

    cond do
      id in @botherbots and state.difficulty == 1 ->
        bots = state.bots + 1
        {if(bots <= @bot_goal, do: [{:public_event, :advance, @event, @bother_bots, 1}], else: []), %{state | bots: bots}}

      id in @flamelings and state.difficulty == 1 ->
        t = now(ctx)
        recent = [t | Enum.filter(state.flamelings, &(t - &1 <= @flameling_window_ms))]

        if length(recent) >= @flameling_goal and not MapSet.member?(state.lost, @flameling_finisher) do
          Logger.info("[Dungeon] Protogames Academy: #{@flameling_goal} Flamelings in ten seconds", zone_id: @world)
          {[{:public_event, :advance, @event, @flameling_finisher, @flameling_goal}], %{state | flamelings: [], lost: MapSet.put(state.lost, @flameling_finisher)}}
        else
          {[], %{state | flamelings: recent}}
        end

      true ->
        :ok
    end
  end

  def on_unit_death(_unit, _killer, _ctx), do: :ok

  # More than six Melee Mechs at once: Scrapyard Cleanup (veteran 4934, the same count on normal for the record).
  @impl true
  def on_add_to_map(%{type: :creature, creature_id: id}, ctx) when id in @mechs do
    present = Enum.sum(for mech <- @mechs, do: length(Enum.filter(Context.creatures(ctx, mech), & &1.alive?)))
    if present > @mech_limit, do: fail(state(ctx), @cleanup, "#{present} Melee Mechs at once", ctx), else: :ok
  end

  # A player who enters (or comes back in) once the group has left the saucer: the saucer's Start Button is gone and
  # nothing there leads on, so they are carried to the group's room (`on_timer({:catch_up, guid})`, once their client
  # is in the world). Guess: retail's way back in is in no source we have.
  def on_add_to_map(%{type: :player, guid: guid}, ctx) do
    if is_binary(Map.get(state(ctx), :place)), do: [{:timer, {:catch_up, guid}, @catch_up_ms}], else: :ok
  end

  def on_add_to_map(_entity, _ctx), do: :ok

  # -- challenges from creature spells -------------------------------------------------------------

  @impl true
  def on_creature_spell(_caster, spell4_id, hit, ctx) do
    with objective when is_integer(objective) <- @hits[spell4_id],
         true <- Enum.any?(hit, &(Context.player(ctx, &1) != nil)) do
      fail(state(ctx), objective, "spell #{spell4_id} hit a player", ctx)
    else
      _ -> :ok
    end
  end

  # -- the end: Wrathbone down -------------------------------------------------------------------------

  defp finish(state, ctx) do
    elapsed = now(ctx) - state.started_at
    in_time? = elapsed <= @bonus_minutes * 60_000

    Logger.info("[Dungeon] Protogames Academy cleared in #{div(elapsed, 1000)} s (timer bonus #{in_time?}, #{state.deaths} deaths)", zone_id: @world)

    actions =
      ensure(ctx, 4346) ++
        if(in_time?, do: [{:public_event, :advance, @event, @timer_bonus, 1}], else: []) ++
        [{:public_event, :complete, @event, :success}, {:cancel_timers}, {:despawn, {:spawned, :ready_circle}}]

    {actions, %{state | complete: true}}
  end

  @impl true
  def on_public_event_finish(@event, result, ctx) do
    s = state(ctx)
    {world, _} = Context.zone(ctx)
    event = BezgelorWorld.Zone.PublicEvents.get(ctx.z).events[@event]
    points = if event, do: BezgelorWorld.PublicEvent.medal_points(event), else: 0
    medal = if event && result == :success, do: BezgelorWorld.PublicEvent.medal_tier(event, 0), else: 0
    won = MapSet.difference(MapSet.new(@challenges), s.lost) |> MapSet.size()

    for p <- Context.players(ctx) do
      Bezgelor.Events.emit(:instance_completed, %{
        character_id: p.character_id,
        world_id: world,
        difficulty: Encounter.difficulty(ctx),
        duration_s: div(now(ctx) - s.started_at, 1000),
        medal: medal,
        medal_points: points,
        deaths: s.deaths,
        challenges: won,
        outcome: to_string(result)
      })
    end

    Logger.info("[Dungeon] Protogames Academy event finished: #{result}, medal #{medal} (#{points} points), #{s.deaths} deaths", zone_id: world)
    [{:cancel_timers}]
  end

  def on_public_event_finish(_event, _result, _ctx), do: :ok

  # -- the event's objectives ---------------------------------------------------------------------------

  # A main objective done whatever the order the group took: activated if it wasn't, then completed.
  defp ensure(ctx, objective) do
    case objective_status(ctx, objective) do
      :succeeded -> []
      :active -> [{:public_event, :advance, @event, objective, 1}]
      _ -> [{:public_event, :activate, @event, objective}, {:public_event, :advance, @event, objective, 1}]
    end
  end

  defp objective_status(ctx, objective) do
    with %{} = event <- BezgelorWorld.Zone.PublicEvents.get(ctx.z).events[@event],
         %{status: status} <- event.objectives[objective],
         do: status,
         else: (_ -> nil)
  end

  # A medal objective lost (once): the event fails the objective, the stream hears of it.
  defp fail(state, objective, reason, _ctx) do
    if MapSet.member?(state.lost, objective) or state.complete do
      {[], state}
    else
      Logger.info("[Dungeon] Protogames Academy: challenge #{objective} lost: #{reason}", zone_id: @world)

      Bezgelor.Events.emit(:encounter_mechanic, %{
        character_id: nil,
        name: "Protogames Academy",
        mechanic: "challenge #{objective}",
        outcome: "failed"
      })

      {[{:public_event, :fail, @event, objective}], %{state | lost: MapSet.put(state.lost, objective)}}
    end
  end
end

defmodule BezgelorWorld.Scripts.ProtogamesAcademy.Launcher do
  @moduledoc """
  The Launcher of the first room (Creature2 67539 "[UPJ] Room 1 - Launcher [DNT]", an invisible unit): it
  appears in the middle of the room when its boss falls, stays where it is, and throws whoever steps into
  its circle over to the next assessment, until everybody is over.

  Its spells are the client's (derived, Spell4 and Spell4Effects): Launcher (Telegraph) 76175, a 10 m
  circle (TelegraphDamage 14043) with no end (duration 0xFFFFFFFF), proxies Launcher (Launch) 77524 on
  what stands in it after 500 ms; the Launch is a ForcedMove of kind 9 (to a unit) that takes 3 s, with
  40.0 in dataBits06, and an AbilityRestriction for the same 3 s. Both reach 200 m.

  What a player who ran the dungeon on the live servers remembers (the flight, `routes.transfers.launcher`
  of the data): the circle is there the moment the boss dies, in the middle of the room, and neither moves
  nor follows anybody; the throw takes about 3 s, the player turns twice on the way, and just above the
  fence of the room it leaves the path has a second point a little to the right of the first.

  The pipeline casts the telegraph and the Launch (the client draws them and restricts the abilities) but
  sends no ForcedMove for a player target (`Spell.SupportEffects` moves creatures only), so the server
  flies the player (`{:push, ..., flight: ...}`: the unit's control taken, the keys of NexusForever's forced movement
  along the arc, falling and turning 2.3 times (the Launch's dataBits08), the landing, the control given back).

    * every 500 ms (the telegraph's delay) each living player who has stepped into its 10 m circle is
      thrown. Whoever stands there when it appears (beside the boss that just fell, and its loot) is not:
      they step out and in again (ours: guess);
    * when nobody, dead or alive, is left nearer to it than to where it throws, it tells the map script
      (`group_over`) and is gone. A group that wipes on the next boss wakes at the Holo-Crypt of that
      boss's platform, the nearest (`BezgelorWorld.HoloCrypt`, `routes.holocrypts`).
  """
  use BezgelorWorld.Script, creature: 67_539

  alias BezgelorData.Instances
  alias BezgelorWorld.Script.Context

  @world 3173
  @creature 67_539
  @telegraph 76_175
  @launch 77_524
  # (the Creature2 row's level and faction, derived)
  @level 10
  @faction 1322
  # (TelegraphDamage 14043, the telegraph's 500 ms delay and the Launch's 3000 ms: derived)
  @radius 10.0
  @watch_ms 500
  @launch_ms 3_000

  @doc "The Launcher's creature."
  def creature_id, do: @creature

  @doc "Its level and faction (the Creature2 row's)."
  def level, do: @level
  def faction, do: @faction

  @doc "How long a throw takes (ms)."
  def launch_ms, do: @launch_ms

  @doc "Where the Launcher that throws to `place` stands (`routes.transfers.launcher.from`), or nil."
  def stands(place) do
    case data() do
      %{"from" => %{^place => [x, y, z]}} -> {x / 1, y / 1, z / 1}
      _ -> nil
    end
  end

  @doc "The flight of a throw (`routes.transfers.launcher.flight`), as `{:push, ...}` takes it."
  def flight do
    f = (data() || %{})["flight"] || %{}

    hitch =
      case f["hitch"] do
        %{"after_m" => a, "right_m" => r} -> %{after_m: a / 1, right_m: r / 1}
        _ -> nil
      end

    %{ms: @launch_ms, height: (f["height"] || 0) / 1, spins: f["spins"] || 0, hitch: hitch, fall_damage: f["fall_damage"] == true}
  end

  defp data, do: get_in(Instances.for_world(@world) || %{}, ["routes", "transfers", "launcher"])

  # The place this Launcher throws to: the one whose Launcher stands where it is, and where the throw
  # comes down (`land`, or the gather volume of the place).
  defp throw_from(here) do
    with %{"from" => from} = launcher <- data(),
         %{"routes" => %{"transfers" => %{"positions" => positions}}} <- Instances.for_world(@world),
         {place, _} <- Enum.find(from, fn {_, [x, y, z]} -> Context.distance(here, {x / 1, y / 1, z / 1}) <= 1.0 end),
         [x, y, z] <- (launcher["land"] || %{})[place] || positions[place] do
      {place, {x / 1, y / 1, z / 1}}
    else
      _ -> nil
    end
  end

  @impl true
  def on_load(ctx) do
    with %{position: here} <- owner(ctx),
         {place, to} <- throw_from(here) do
      {[
         {:set_flags, :self, %{invulnerable: true, passive: true, stationary: true}},
         {:auto_attack, :self, false},
         {:cast, :self, @telegraph, :self},
         {:timer, :watch, @watch_ms}
       ], %{place: place, to: to, thrown: false, standing: standing(ctx, here)}}
    else
      _ -> {[{:despawn, :self}], %{place: nil, to: nil, thrown: false, standing: []}}
    end
  end

  # The players inside the circle.
  defp standing(ctx, here), do: for(p <- Context.players(ctx), Context.distance(p.position, here) <= @radius, do: p.guid)

  @impl true
  def on_timer(:watch, _data, ctx) do
    s = state(ctx)

    with %{position: here} <- owner(ctx),
         %{to: {_, _, _} = to} <- s do
      players = Context.players(ctx)
      inside = standing(ctx, here)
      # (who stood in it when it appeared, until they have stepped out)
      standing = Enum.filter(s.standing, &(&1 in inside))
      thrown = for p <- players, p.alive?, p.guid in inside, p.guid not in standing, do: p.guid
      # (dead or alive: a body on this side is somebody who has still to come over)
      left = for p <- players, p.guid not in thrown, Context.distance(p.position, here) < Context.distance(p.position, to), do: p.guid
      thrown? = s.thrown or thrown != []

      throws = Enum.flat_map(thrown, &[{:cast, :self, @launch, &1}, {:push, &1, to, flight: flight()}])

      if thrown? and left == [] do
        {throws ++ [{:signal, :map, "group_over", %{"place" => s.place}}, {:despawn, :self}], %{s | thrown: true, standing: standing}}
      else
        {throws ++ [{:timer, :watch, @watch_ms}], %{s | thrown: thrown?, standing: standing}}
      end
    else
      _ -> :ok
    end
  end

  def on_timer(_name, _data, _ctx), do: :ok
end

defmodule BezgelorWorld.Scripts.ProtogamesAcademy.FlameWave do
  @moduledoc """
  A Flame Wave (Creature2 67620 "Flame Wave - Invis Unit"), Gromka's red band that crosses the room:
  it walks from where it appeared to the mirror point across the room's middle
  (`routes.gromka_room` of the data) in 10 s (the Flame Wave channel, Spell4 76222) and casts the field
  (76221: a 10 m x 2 m square, damage every 0.5 s in the tables) every half second on the way.
  """
  use BezgelorWorld.Script, creature: 67_620

  alias BezgelorData.Instances

  @field 76_221
  @cross_ms 10_000
  @tick_ms 500

  @impl true
  def on_load(ctx) do
    with %{position: {x, y, z}} <- owner(ctx),
         %{"routes" => %{"gromka_room" => %{"center" => [cx, _, cz]}}} <- Instances.for_world(3173) do
      destination = {2 * cx - x, y, 2 * cz - z}
      {dx, _, dz} = destination
      distance = :math.sqrt(:math.pow(x - dx, 2) + :math.pow(z - dz, 2))

      {[
         {:set_flags, :self, %{invulnerable: true, passive: true, stationary: false}},
         {:auto_attack, :self, false},
         {:move_to, :self, destination, max(distance / (@cross_ms / 1000), 1.0)},
         {:timer, :sweep, @tick_ms}
       ], %{ticks: 0}}
    else
      _ -> {[{:despawn, :self}], %{ticks: 0}}
    end
  end

  @impl true
  def on_timer(:sweep, _data, ctx) do
    ticks = state(ctx).ticks + 1

    if ticks * @tick_ms >= @cross_ms do
      {[{:despawn, :self}], %{ticks: ticks}}
    else
      {[{:cast, :self, @field, :self}, {:timer, :sweep, @tick_ms}], %{ticks: ticks}}
    end
  end

  def on_timer(_name, _data, _ctx), do: :ok
end

defmodule BezgelorWorld.Scripts.ProtogamesAcademy.Shrapnel do
  @moduledoc """
  A Magma Shard (Creature2 68095 "Rock Shrapnel"), thrown by Wrathbone's Magma Rock: it flies outward from
  the nearest rock (Creature2 68086) for 6 s and casts the 2 m circle of Spell4 77004 (whose damage is Magma
  Shard 77006) every 1.5 s. The retail units moved along eight fixed angles for 10 s (77005-77031).
  """
  use BezgelorWorld.Script, creature: 68_095

  alias BezgelorWorld.Script.Context

  @circle 77_004
  @speed 4.0
  @fly_ms 6_000
  @tick_ms 1_500

  @impl true
  def on_load(ctx) do
    with %{position: {x, y, z}} <- owner(ctx) do
      {cx, _cy, cz} =
        case ctx |> Context.creatures(68_086) |> Enum.filter(& &1.alive?) |> Enum.min_by(&Context.distance(&1.position, {x, y, z}), fn -> nil end) do
          %{position: center} -> center
          nil -> {x, y, z}
        end

      {dx, dz} = {x - cx, z - cz}
      length = max(:math.sqrt(dx * dx + dz * dz), 0.001)
      distance = @speed * @fly_ms / 1000
      destination = {x + dx / length * distance, y, z + dz / length * distance}

      {[
         {:set_flags, :self, %{invulnerable: true, passive: true}},
         {:auto_attack, :self, false},
         {:move_to, :self, destination, @speed},
         {:cast, :self, @circle, :self},
         {:timer, :tick, @tick_ms}
       ], %{ms: 0}}
    else
      _ -> :ok
    end
  end

  @impl true
  def on_timer(:tick, _data, ctx) do
    ms = state(ctx).ms + @tick_ms

    if ms >= @fly_ms,
      do: {[{:despawn, :self}], %{ms: ms}},
      else: {[{:cast, :self, @circle, :self}, {:timer, :tick, @tick_ms}], %{ms: ms}}
  end

  def on_timer(_name, _data, _ctx), do: :ok
end

defmodule BezgelorWorld.Scripts.ProtogamesAcademy.Flameling do
  @moduledoc """
  A Flameling (Creature2 67977 / 71229), Wrathbone's swarm: its death tells him (the swarm ends with the last one);
  when the transition ends and it lives it detonates (Spell4 76781 "Adds (Detonate)") and is gone.
  """
  use BezgelorWorld.Script, creature: [67_977, 71_229]

  @detonate 76_781
  @boss [67_944, 71_226]
  @gone_ms 800

  @impl true
  def on_death(_killer, ctx), do: for(id <- @boss, do: {:signal, {:creature_id, id}, :flameling_down, %{guid: ctx.owner}})

  @impl true
  def on_signal(name, data, ctx) when is_binary(name), do: on_signal(String.to_atom(name), data, ctx)

  def on_signal(:detonate, _data, ctx) do
    case owner(ctx) do
      %{alive?: true} -> [{:cast, :self, @detonate, :self}, {:timer, :gone, @gone_ms}]
      _ -> :ok
    end
  end

  def on_signal(_name, _data, _ctx), do: :ok

  @impl true
  def on_timer(:gone, _data, _ctx), do: [{:despawn, :self}]
  def on_timer(_name, _data, _ctx), do: :ok
end
