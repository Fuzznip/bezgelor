defmodule BezgelorWorld.Scripts.OpeningDoors do
  @moduledoc """
  Opening Doors in Exo-Lab Prime for Exiles (8869) and Dominion (8870).

  The client's Genesis Prime event (444) supplies the chamber, Drusera, datacube,
  return and escape objectives. Retail footage shows the quest still pending after
  the Genesis Chamber conversation and datacube, and achieved after the rescue
  at the lab's exit (Bog Otter, "WildStar World Story - Ep 1 - Opening Doors",
  17:18 to 20:22, E7QR8vuJqHA). The escape marker, WorldLocation2 38712, is also
  where this instance starts. It must not count until the player comes back from
  the chamber. The Genesis Mainframe opens the elemental rooms. Recovering
  the primal charges and reading the Primal Lab datacube unlock the pad.

  Each quest holder gets their own instance of the event tracker. The active
  retail TalkTo row gives the client its Drusera prompt. Players share a fight,
  but conversations, consoles, datacubes and escape credit are individual.
  """
  use BezgelorWorld.Script, map: 2173, kind: :instanced_map

  alias BezgelorData.{PublicEvents, Store}
  alias BezgelorProtocol.Packets.World.ServerStoryTextUnit
  alias BezgelorWorld.Cinematic.{OpeningDoorsGenesis, OpeningDoorsRescue}
  alias BezgelorWorld.Lore.Datacubes
  alias BezgelorWorld.Progress.PlayerCache
  alias BezgelorWorld.Scripts.OpeningDoors.{Contest, Controls, Elements, FireWarnings, Hazards}
  alias BezgelorWorld.{Progress, PublicEvent}
  alias BezgelorWorld.Quest.QuestLog
  alias BezgelorWorld.Script.Context

  @quest_by_faction %{166 => 8870, 167 => 8869}
  @faction_quests Map.to_list(@quest_by_faction)
  @discover_by_quest %{8870 => 15_939, 8869 => 15_936}
  @discover_objectives Map.values(@discover_by_quest)
  @world 2173
  @event 444
  @investigate 1769
  @meet 1768
  @core 1740
  @modules 1741
  @security 1743
  @personnel 1742
  @command 1744
  @lab_cube 1745
  @briefing 2471
  @mainframe 1747
  @earth_fire 1777
  @earth 1748
  @fire 1802
  @water_air 1778
  @holdout 1749
  @life 1750
  @life_boss 1751
  @logic 1752
  @logic_boss 1753
  @primal_cube 1754
  @enter 1755
  @speak 1756
  @cube 1757
  @return 1759
  @escape 1770
  @sequence [
    [@investigate],
    [@meet],
    [@core],
    [@modules],
    [@security],
    [@personnel],
    [@command],
    [@lab_cube],
    [@briefing],
    [@mainframe],
    [@earth_fire],
    [@earth, @fire],
    [@water_air],
    [@holdout],
    [@life],
    [@life_boss],
    [@logic],
    [@logic_boss],
    [@primal_cube],
    [@enter],
    [@speak],
    [@cube],
    [@return],
    [@escape]
  ]
  @objectives List.flatten(@sequence)

  @meeting 38_772
  @appearance_range 15.0
  @arena 38_965
  @arena_radius 70.0
  # Core Control pod props 5338 and 5340, at the floor rather than the model origin.
  @west {-29.537, -151.831, -217.150}
  @east {30.196, -151.831, -217.150}
  @earth_room 39_015
  @water_room 39_018
  @room_radius 38.0
  # The mainframe and the central aisle are inside the bosses' 70 m leash.
  @boss_radius 60.0
  # The client lets the player start a cast at the edge of a prop. Allow
  # for its raised origin and the player's last movement update at cast end.
  @elemental_reach 8.0
  # The transfer starts at 16:29 and completes at 19:04 in MSWLPg2AsX8.
  @holdout_ms 155_000
  @control 38_773
  @guide_speed 10.0
  @avatar_place 38_796
  @security_guide 38_782
  @personnel_guide 38_783
  @lab_pad 38_959
  @chamber_pad 38_984
  @exit 38_712
  @drusera 48_318
  @avatar 48_320
  @cubes [
    {@lab_cube, 48_443, 48_444, 573},
    {@primal_cube, 48_445, 48_446, 574},
    {@cube, 48_447, 48_448, 575}
  ]
  @check_ms 250
  @cinematic_grace_ms 15_000
  @talk_range 6.0
  @cube_range 6.0
  # A cube the character has read already: anywhere in its room. The second one's step opens with
  # the last elemental boss, whose fight counts up to 68 m from it, and the pad it lights is 111 m away.
  @known_cube_range 115.0
  @known_cube_height 15.0

  @definition %{
    sequence: @sequence,
    locations: %{
      @investigate => @meeting,
      @meet => @meeting,
      @core => 38_983,
      @modules => @arena,
      @security => 38_968,
      @personnel => 38_967,
      @command => @arena,
      @lab_cube => 38_969,
      @briefing => @control,
      @mainframe => 39_022,
      @earth_fire => 39_014,
      @earth => @earth_room,
      @fire => @earth_room,
      @water_air => 39_017,
      @holdout => @water_room,
      @life => 39_162,
      @life_boss => 39_772,
      @logic => 39_161,
      @logic_boss => 39_771,
      @primal_cube => 39_024,
      @enter => @lab_pad,
      @speak => 39_028,
      @cube => 39_027,
      @return => @chamber_pad,
      @escape => @exit
    }
  }

  # 39018 is the room center, but its client radius is 216,483 m. Keep it for
  # the 38 m server check and point the map at the same console as step 1778.
  @event_definition put_in(@definition, [:locations, @holdout], @definition.locations[@water_air])

  # Keep the location fallback when the client event data needed by the script is unavailable.
  def scripted_objective?(id) when id in @discover_objectives,
    do: event_template() != nil

  def scripted_objective?(_id), do: false

  # Teleporter 48309 uses prerequisite 20035. A player who comes back
  # before the chamber dialogue or datacube must still be able to return.
  def chamber_open?(%PublicEvent{} = event) do
    Enum.any?([@enter, @speak, @cube, @return], &active?(event, &1))
  end

  # Visitors without an event can still use the pad to collect lore.
  def chamber_open?(nil), do: true
  def chamber_open?(_), do: false

  def escaping?(nil), do: false
  def escaping?(run), do: active?(event_of(run), @escape)

  @impl true
  def on_load(_ctx), do: {[], %{}}

  @impl true
  def on_add_to_map(%{type: :player, guid: guid} = player, ctx) do
    case state(ctx)[guid] do
      %PublicEvent{} = event ->
        if quest_active?(ctx, guid) do
          # A teleport or a reconnect reloads the client in the same running instance.
          packet =
            PublicEvent.start_packet(event, PublicEvent.team_of(event, guid), Context.now(ctx))

          avatar = if needs_avatar?(event), do: engage_avatar(ctx), else: []

          [
            {:cancel_timer, {:forget, guid}},
            {:packet, guid, packet},
            {:timer, :check, @check_ms} | avatar
          ] ++ replay(ctx, guid, event)
        else
          {cleanup(guid), forget(state(ctx), guid)}
        end

      _ ->
        start(player, ctx)
    end
  end

  def on_add_to_map(_entity, _ctx), do: :ok

  @impl true
  def on_objective_update(%{faction: faction} = player, quest, 1, _count, ctx)
      when {faction, quest} in @faction_quests,
      do: start(player, ctx)

  def on_objective_update(_player, _quest, _index, _count, _ctx), do: :ok

  @impl true
  def on_remove_from_map(%{type: :player, guid: guid} = player, ctx) do
    runs = state(ctx)

    case runs[guid] do
      nil ->
        close_empty_lab(ctx, runs, guid)

      run ->
        # Reconnect at the saved position with the same objectives. Interrupted
        # survival timers and rescues must start again with a live participant.
        if player.same_instance? or player.logout? do
          expiry =
            if player.logout?,
              do: [{:timer, {:forget, guid}, BezgelorWorld.Instances.Rules.relog_grace_ms()}],
              else: []

          end_visit(Map.put(runs, guid, event_of(run)), guid, expiry ++ stop_encounters(guid))
        else
          runs = forget(runs, guid)
          end_visit(runs, guid, cleanup(guid) ++ close_empty_lab(ctx, runs, guid))
        end
    end
  end

  def on_remove_from_map(_entity, _ctx), do: :ok

  # An empty micro instance can be reused before it unloads. Keep both doors
  # open for anyone still inside, including a pending reconnect.
  defp close_empty_lab(ctx, runs, leaving) do
    if Enum.any?(Map.keys(runs), &is_integer/1) or
         Enum.any?(Context.players(ctx), &(&1.guid != leaving)),
       do: [],
       else: doors(:close)
  end

  defp doors(action), do: for(id <- [48_974, 48_973], do: {:door, {:creature_id, id}, action})

  @impl true
  def on_quest_state_change(%{guid: guid, faction: faction}, quest, new, _old, ctx)
      when {faction, quest} in @faction_quests and new != 1 do
    case Map.pop(state(ctx), guid) do
      {nil, _} ->
        :ok

      {run, runs} ->
        {_event, out} = PublicEvent.leave(event_of(run), guid, :left_area)
        end_visit(forget(runs, guid), guid, cleanup(guid) ++ packets(out, guid))
    end
  end

  def on_quest_state_change(_player, _quest, _new, _old, _ctx), do: :ok

  defp stop_encounters(guid) do
    [
      {:cancel_timer, {:rescue_scene, guid}},
      {:cancel_timer, {:evacuate, guid}},
      {:cancel_timer, {:holdout, guid}},
      {:cancel_timer, {:transfer, guid}}
    ] ++ Hazards.stop(guid) ++ Elements.stop(guid) ++ Controls.stop(guid)
  end

  defp cleanup(guid),
    do:
      [
        remove_guide(guid),
        {:cancel_timer, {:forget, guid}},
        {:cancel_timer, {:guide_cast, guid}},
        {:cancel_timer, {:dismiss_guide, guid}} | stop_encounters(guid)
      ] ++ Controls.restore(guid) ++ chamber_visibility(guid, :show_to)

  defp forget(runs, guid) do
    runs |> Map.delete(guid) |> Map.update(:spent, %{}, &Map.delete(&1, guid))
  end

  defp replay(ctx, guid, event) do
    spent = get_in(state(ctx), [:spent, guid]) || %{}

    pods =
      for {id, room} <- [{@earth, :earth}, {@fire, :fire}], active?(event, id), reduce: [] do
        actions ->
          used =
            case Context.creature(ctx, spent[id]) do
              %{position: pos} -> Elements.spent(guid, room, pos)
              _ -> []
            end

          actions ++ Elements.start(guid, room) ++ used
      end

    chamber =
      cond do
        active?(event, @enter) ->
          chamber_visibility(guid, :hide_from)

        active?(event, @speak) ->
          chamber_visibility(guid, :hide_from) ++ Elements.start(guid, :chamber)

        active?(event, @cube) or active?(event, @return) ->
          Elements.start(guid, :chamber)

        true ->
          []
      end

    Controls.replay(guid, event, spent) ++ pods ++ chamber
  end

  defp chamber_visibility(guid, action),
    do: [{action, guid, {:creature_id, @drusera}} | chamber_cube(guid, action)]

  defp chamber_cube(guid, action),
    do: for(id <- [48_447, 48_448], do: {action, guid, {:creature_id, id}})

  defp end_visit(runs, guid, actions) do
    {token, contests} = Map.pop(Map.get(runs, :contests, %{}), guid)
    {warnings, fires} = FireWarnings.leave(Map.get(runs, :fires, %{}), guid)
    # A same-instance reload can finish before the next room check. Forget
    # the cancelled clock now so that re-entry starts a full holdout.
    {previous, _} = holdout = Map.get(runs, :holdout, {MapSet.new(), Hazards.initial_pressure()})
    {stop, runs} = holdout(Map.delete(runs, :holdout), MapSet.delete(previous, guid), holdout)

    runs =
      runs
      |> Map.put(:contests, contests)
      |> Map.put(:fires, fires)
      |> Map.update(:cues, %{}, &Map.delete(&1, guid))

    {warnings ++ Contest.stop(guid, token) ++ stop ++ actions, runs}
  end

  defp start(%{guid: guid} = player, ctx) do
    runs = state(ctx)

    with %{kind: :micro} <- Context.instance(ctx),
         false <- Map.has_key?(runs, guid),
         true <- quest_active?(ctx, guid),
         %{} = template <- event_template() do
      {event, _} = PublicEvent.new(template, @event_definition, Context.now(ctx))
      participant = %{player | class: player.class || 0, path: player.path || 0}
      {event, out} = PublicEvent.join(%{event | reward_type: 0}, participant, Context.now(ctx))
      intro = [{:talking_head, guid, 6593}, {:timer, :check, @check_ms}]
      {packets(out, guid) ++ intro, Map.put(runs, guid, event)}
    else
      _ -> :ok
    end
  end

  @impl true
  def on_activate(%{guid: guid, alive?: true} = player, %{creature_id: id} = unit, kind, ctx) do
    cube =
      Enum.find(@cubes, fn {_, known, fresh, _} ->
        {id, kind} in [{known, :plain}, {fresh, :activate}]
      end)

    # Both factions share the map. The fresh model owns the activation spell,
    # the known one owns the lore. Only event credit requires the faction's quest.
    if cube && near_unit?(player, unit, @cube_range) do
      {objective, known, fresh, _} = cube
      if id == fresh, do: Progress.publish(player.character_id, {:activate, known, 0, :plain})
      read_cube(ctx, guid, objective)
    else
      use_control(ctx, player, unit, id, kind)
    end
  end

  def on_activate(_player, _unit, _kind, _ctx), do: :ok

  defp use_control(ctx, %{guid: guid} = player, unit, id, kind) do
    runs = state(ctx)

    with %PublicEvent{} = event <- runs[guid],
         true <- quest_active?(ctx, guid),
         false <- Controls.blocked?(runs, guid, id, unit.guid) do
      terminal = Controls.terminal(id)
      pod = Controls.decanter(id)
      range = if pod || terminal in [@earth_fire, @water_air], do: @elemental_reach, else: 5.0

      cond do
        kind == :interact and id == @drusera and near_unit?(player, unit, @talk_range) ->
          talk(ctx, guid, event, unit)

        kind != :activate or not near_unit?(player, unit, range) ->
          :ok

        terminal != nil and active?(event, terminal) ->
          avatar = if terminal == @core, do: engage_avatar(ctx), else: []
          actions = avatar ++ Controls.hide(guid, terminal) ++ console_actions(guid, terminal)
          advance(ctx, guid, event, terminal, actions)

        pod != nil ->
          release_pair(runs, event, pod, unit)

        true ->
          :ok
      end
    else
      _ -> :ok
    end
  end

  # Release the pair just in front of this decanter, on the room floor.
  defp release_pair(runs, event, objective, unit) do
    ids =
      case {objective, event.objectives[objective].count} do
        {@earth, 0} -> [48_086, 48_086]
        {@earth, _} -> [48_086, 48_268]
        {@fire, _} -> [48_059, 48_271]
      end

    {x, _, z} = unit.position
    {cx, y, cz} = marker(@earth_room)
    angle = :math.atan2(cz - z, cx - x)
    dx = :math.cos(angle)
    dz = :math.sin(angle)

    pack =
      for {id, side} <- Enum.zip(ids, [-1.5, 1.5]),
          do: {id, {x + 3 * dx - side * dz, y, z + 3 * dz + side * dx}}

    {actions, runs} = spawn_pack(runs, objective, pack, unit.guid)
    {Controls.open(unit.guid) ++ actions, runs}
  end

  defp read_cube(ctx, guid, objective) do
    with %PublicEvent{} = event <- state(ctx)[guid],
         true <- active?(event, objective) and quest_active?(ctx, guid) do
      {event, actions} = cube_step(ctx, guid, event, objective)
      {actions, Map.put(state(ctx), guid, event)}
    else
      _ -> :ok
    end
  end

  # The client offers no activation for a cube already in the player's collection, so on a repeat
  # visit nothing tells the player to stop at it. It counts once its step is active and the player
  # is in its room; the pad behind it would stay dark for someone who ran past.
  defp collected_cube(ctx, player, event) do
    Enum.find_value(@cubes, fn {objective, known, _, id} ->
      if active?(event, objective) and
           Datacubes.has?(PlayerCache.datacubes(player.character_id), :datacube, id) and
           Enum.any?(Context.creatures(ctx, known), &in_cube_room?(player, &1)),
         do: objective
    end)
  end

  defp cube_step(ctx, guid, event, objective) do
    {event, actions} = check_step(ctx, guid, event, objective)

    if objective == @cube,
      do: {event, actions ++ [{:talking_head, guid, {:text, 442_874, @drusera}}]},
      else: {event, actions}
  end

  defp guide(guid), do: {:spawned, {:guide, guid}}

  defp introduce(guid) do
    [
      {:spawn, @drusera, marker(@meeting),
       tag: {:guide, guid}, only_for: guid, faction: 219, birth: true},
      {:set_flags, guide(guid), %{passive: true, invulnerable: true}},
      {:cast, guide(guid), 48_593, guide(guid)},
      {:talking_head, guid, lines(@drusera, 441_243..441_245)}
    ]
  end

  defp remove_guide(guid), do: {:despawn, guide(guid)}
  defp walk_to(guid, location), do: {:move_to, guide(guid), marker(location), @guide_speed}

  # The recorded greetings are voiced unit lines. The longer communicator
  # text has separate, unvoiced LocalizedText rows.
  defp voice(guid, speaker, text) do
    {:packet, guid, %ServerStoryTextUnit{unit_id: speaker, text_id: text, text_bubble: false}}
  end

  defp talk(ctx, guid, event, unit) do
    guide? = unit.guid in Context.spawned(ctx, {:guide, guid})

    cond do
      guide? and active?(event, @meet) ->
        advance(ctx, guid, event, @meet, [
          voice(guid, unit.guid, 505_657),
          walk_to(guid, @control),
          {:talking_head, guid, {:text, 441_246, @drusera}}
        ])

      guide? and active?(event, @briefing) ->
        advance(ctx, guid, event, @briefing, [
          voice(guid, unit.guid, 505_467),
          {:timer, {:dismiss_guide, guid}, 4000}
        ])

      active?(event, @speak) and in_chamber?(unit.position) ->
        advance(ctx, guid, event, @speak, [
          voice(guid, unit.guid, 505_692),
          {:talking_head, guid, reveal()} | chamber_cube(guid, :show_to)
        ])

      true ->
        :ok
    end
  end

  defp console_actions(guid, @core) do
    [{:talking_head, guid, lines(@avatar, 441_247..441_248) ++ lines(@drusera, 441_249..441_250)}]
  end

  defp console_actions(guid, @security) do
    [
      walk_to(guid, @personnel_guide),
      {:talking_head, guid, lines(@drusera, 441_252..441_253)}
    ]
  end

  defp console_actions(guid, @personnel) do
    [
      walk_to(guid, @control),
      {:talking_head, guid, [{:text, 441_254, @drusera} | lines(@avatar, 441_255..441_256)]}
    ]
  end

  defp console_actions(guid, @mainframe) do
    doors(:open) ++ [{:talking_head, guid, lines(@drusera, 441_269..441_270)}]
  end

  defp console_actions(guid, @earth_fire),
    do:
      [{:talking_head, guid, [{:text, 442_794, 48_306}, 6601, 6602]}] ++
        Elements.start(guid, :earth) ++ Elements.start(guid, :fire)

  defp console_actions(guid, @water_air),
    do: [{:talking_head, guid, lines(48_307, 442_795..442_796) ++ [6604, 6605]}]

  defp console_actions(guid, @life), do: [{:talking_head, guid, {:text, 442_821, @drusera}}]
  defp console_actions(guid, @logic), do: [{:talking_head, guid, {:text, 442_832, @drusera}}]

  defp lines(speaker, ids), do: for(id <- ids, do: {:text, id, speaker})

  # Share each encounter without letting a late group member block other rooms.
  # Count deaths of tagged units, never a disappearance
  # (a wipe, failed spawn or missing unit retries the unfinished pack).
  @impl true
  def on_unit_death(%{guid: unit}, _killer, ctx) do
    fights = Map.get(state(ctx), :fights, %{})

    with {room, {objective, remaining, pod}} <-
           Enum.find(fights, fn {room, _} -> unit in Context.spawned(ctx, {:attackers, room}) end) do
      if remaining > 1 do
        {[], put_in(state(ctx), [:fights, room], {objective, remaining - 1, pod})}
      else
        runs = Map.put(state(ctx), :fights, Map.delete(fights, room))
        # Let the zone expire the corpses, including the Command Console's death animation.
        # A very fast kill can precede the guide's return from the second panel.
        cleanup = if objective == @command, do: [{:timer, :dismiss_avatar, 8_000}], else: []

        for {guid, event} <- fighters(ctx, runs, objective),
            pod == nil or get_in(runs, [:spent, guid, objective]) != pod,
            reduce: {cleanup ++ Controls.close(pod), runs} do
          {actions, runs} ->
            amount = credit(objective, event)
            {event, out} = step(event, objective, guid, Context.now(ctx), amount)
            {hide, runs} = consume(ctx, runs, guid, objective, event, pod)
            actions = actions ++ packets(out, guid) ++ hide ++ cleared(guid, objective, event)
            {actions, Map.put(runs, guid, event)}
        end
      end
    else
      _ -> :ok
    end
  end

  defp consume(_ctx, runs, _guid, _objective, _event, nil), do: {[], runs}

  defp consume(ctx, runs, guid, objective, event, pod) do
    room = if objective == @earth, do: :earth, else: :fire

    if active?(event, objective) do
      position = Context.creature(ctx, pod).position
      hide = [{:hide_from, guid, pod} | Elements.spent(guid, room, position)]
      {hide, put_in(runs, [:spent, Access.key(guid, %{}), objective], pod)}
    else
      {Controls.hide(guid, objective) ++ Elements.stop(guid, room), runs}
    end
  end

  defp credit(@modules, _event), do: 5

  # Retail shows 4/7 after one pair. Commit the pair together so a wipe
  # cannot grant a second award for the same first kill.
  defp credit(id, event) when id in [@earth, @fire],
    do: if(event.objectives[id].count == 4, do: 3, else: 4)

  defp credit(_, _event), do: 1

  defp cleared(guid, @modules, event) do
    case event.objectives[@modules].count do
      5 ->
        [{:talking_head, guid, [4985, 4988, 4986, 4989]}]

      10 ->
        [{:talking_head, guid, [4987, 4990, 4993]}]

      15 ->
        [
          walk_to(guid, @security_guide),
          {:talking_head, guid, [6596, {:text, 441_251, @drusera}]}
        ]
    end
  end

  defp cleared(guid, @command, _event) do
    [
      {:timer, {:guide_cast, guid}, 1, :avatar},
      {:talking_head, guid,
       [{:text, 441_257, @drusera}] ++
         lines(@avatar, 441_258..441_259) ++ lines(@drusera, 441_267..441_268)}
    ]
  end

  defp cleared(guid, id, event) when id in [@earth, @fire] do
    if active?(event, @water_air),
      do: [{:talking_head, guid, {:text, 442_789, @drusera}}],
      else: []
  end

  defp cleared(guid, @life_boss, _event), do: [{:talking_head, guid, {:text, 442_829, @drusera}}]

  defp cleared(guid, @logic_boss, _event),
    do: [{:talking_head, guid, lines(@drusera, 442_833..442_834)}]

  @impl true
  def on_timer(:check, _data, ctx) do
    {fights, players} = Map.pop(state(ctx), :fights, %{})
    {spent, players} = Map.pop(players, :spent, %{})
    {holdout, players} = Map.pop(players, :holdout, {MapSet.new(), Hazards.initial_pressure()})
    {seen, players} = Map.pop(players, :cues, %{})
    {contests, players} = Map.pop(players, :contests, %{})
    {fires, players} = Map.pop(players, :fires, %{})

    {actions, runs} =
      Enum.reduce(players, {[], %{}}, fn {guid, event}, {actions, runs} ->
        {next, out} = check(ctx, guid, event)
        runs = if next == nil, do: runs, else: Map.put(runs, guid, next)
        {actions ++ out, runs}
      end)

    active_run? = Enum.any?(Context.players(ctx), &Map.has_key?(runs, &1.guid))
    timer = if active_run?, do: [{:timer, :check, @check_ms}], else: []
    avatar = if map_size(runs) == 0, do: [{:despawn, {:spawned, :avatar}}], else: []
    {prompts, runs} = cues(ctx, runs, seen)
    escaping = for {guid, @escape} <- runs.cues, do: guid
    {warnings, fires} = FireWarnings.sync(ctx, escaping, fires)
    {beams, runs} = contests(ctx, runs, contests)
    holders = MapSet.new(fighters(ctx, runs, @holdout), &elem(&1, 0))
    {survival, runs} = holdout(runs, holders, holdout)
    runs = Map.put(runs, :spent, Map.take(spent, Map.keys(runs)))
    {combat, runs} = combat(ctx, runs, fights)

    {warnings ++ beams ++ actions ++ avatar ++ prompts ++ survival ++ combat ++ timer,
     Map.put(runs, :fires, fires)}
  end

  def on_timer(:dismiss_avatar, _data, ctx) do
    if avatar_needed?(ctx, state(ctx)), do: :ok, else: [{:despawn, {:spawned, :avatar}}]
  end

  def on_timer({:forget, guid}, _data, ctx) do
    if Context.player(ctx, guid) == nil do
      runs = forget(state(ctx), guid)
      {cleanup(guid) ++ close_empty_lab(ctx, runs, guid) ++ [{:timer, :check, @check_ms}], runs}
    else
      :ok
    end
  end

  def on_timer({:dismiss_guide, guid}, _data, _ctx), do: [remove_guide(guid)]

  def on_timer({:holdout, guid}, _data, ctx) do
    with {^guid, event} <- List.keyfind(fighters(ctx, state(ctx), @holdout), guid, 0) do
      advance(
        ctx,
        guid,
        event,
        @holdout,
        [{:talking_head, guid, [{:text, 444_181, 48_307} | lines(@drusera, 442_816..442_818)]}]
      )
    else
      _ -> :ok
    end
  end

  def on_timer({:water_light, guid}, index, ctx) do
    runs = state(ctx)

    with {holders, _} <- runs[:holdout],
         true <- MapSet.member?(holders, guid),
         true <- List.keymember?(fighters(ctx, runs, @holdout), guid, 0) do
      Elements.water_light(guid, index)
    else
      _ -> :ok
    end
  end

  def on_timer({:transfer, guid}, text, ctx) do
    if List.keymember?(fighters(ctx, state(ctx), @holdout), guid, 0) do
      next = if text < 444_180, do: [transfer_update(guid, text + 1)], else: []
      # The spent terminal is no longer in this player's view.
      [{:talking_head, guid, {:text, text, 48_307}} | next]
    else
      :ok
    end
  end

  def on_timer({:lab_hazard, stage, guid}, kind, ctx) when stage in [:escape, :field] do
    with %PublicEvent{} = event <- state(ctx)[guid],
         true <- active?(event, @escape) and quest_active?(ctx, guid) do
      Hazards.tick(stage, guid, kind, ctx)
    else
      _ -> :ok
    end
  end

  def on_timer(:anomalies, index, ctx) do
    runs = state(ctx)

    with {holders, previous} <- runs[:holdout] do
      pressure = Hazards.next_pressure(previous)

      updates =
        for {guid, _} <- fighters(ctx, runs, @holdout),
            MapSet.member?(holders, guid),
            packet <- Hazards.pressure(guid, pressure, :update),
            do: packet

      {wave, next} =
        if updates != [] and Hazards.peak?(pressure) do
          {anomalies(ctx, index), rem(index + 1, 4)}
        else
          {[], index}
        end

      {updates ++ wave ++ [{:timer, :anomalies, 1_000, next}],
       Map.put(runs, :holdout, {holders, pressure})}
    else
      nil -> :ok
    end
  end

  def on_timer({:guide_cast, guid}, phase, ctx) do
    with %PublicEvent{} = event <- state(ctx)[guid],
         true <- active?(event, @lab_cube) and quest_active?(ctx, guid),
         [actor] <- Context.spawned(ctx, {:guide, guid}),
         %{alive?: true, position: pos} <- Context.creature(ctx, actor) do
      cond do
        not near_marker?(pos, @control, 0.5) ->
          [{:timer, {:guide_cast, guid}, @check_ms, phase}]

        phase == :avatar ->
          # Spell 47158 has a two-second cast. Keep its target through SpellGo.
          [
            {:face, {:spawned, :avatar}, pos},
            {:cast, guide(guid), 47_158, {:spawned, :avatar}, hold_facing: true},
            {:timer, :dismiss_avatar, 2_500},
            {:timer, {:guide_cast, guid}, 2_500, :cube}
          ]

        phase == :cube ->
          player = Context.player(ctx, guid)
          found = PlayerCache.datacubes(player.character_id)

          target =
            if Datacubes.has?(found, :datacube, 573), do: 48_443, else: 48_444

          [{:cast, guide(guid), 62_891, {:creature_id, target}, hold_facing: true}]
      end
    else
      _ -> :ok
    end
  end

  def on_timer({:rescue_scene, guid}, _data, ctx) do
    case state(ctx)[guid] do
      {:blasting, event} ->
        if match?(%{alive?: true}, Context.player(ctx, guid)) and quest_active?(ctx, guid) do
          # Only the west flame at the landing overlaps the low rescue camera.
          clear =
            for unit <- Context.spawned(ctx, {:lab_fires, guid}),
                %{position: {-7.0, _, -222.0}} <- [Context.creature(ctx, unit)],
                do: {:despawn, unit}

          actions = [
            {:cinematic, guid, OpeningDoorsRescue},
            {:timer, {:evacuate, guid}, OpeningDoorsRescue.duration_ms() + @cinematic_grace_ms}
          ]

          {clear ++ actions, Map.put(state(ctx), guid, {:rescuing, event})}
        else
          {[], Map.put(state(ctx), guid, event)}
        end

      _ ->
        :ok
    end
  end

  def on_timer({:evacuate, guid}, _data, ctx), do: evacuate(ctx, guid)

  def on_timer(_name, _data, _ctx), do: :ok

  @impl true
  def on_cinematic_end(guid, OpeningDoorsRescue, ctx), do: evacuate(ctx, guid)
  def on_cinematic_end(_guid, _cinematic, _ctx), do: :ok

  defp evacuate(ctx, guid) do
    with {:rescuing, event} <- state(ctx)[guid],
         %{alive?: true} <- Context.player(ctx, guid),
         true <- quest_active?(ctx, guid) do
      case step(event, @escape, guid, Context.now(ctx)) do
        {%PublicEvent{status: :success}, out} ->
          finish = [
            {:cancel_timer, {:evacuate, guid}},
            {:advance_objective, guid, discover_objective(ctx, guid), 1},
            {:leave_instance, guid}
          ]

          {packets(out, guid) ++ Hazards.stop(guid) ++ Controls.stop(guid) ++ finish,
           forget(state(ctx), guid)}

        {event, out} ->
          {packets(out, guid), Map.put(state(ctx), guid, event)}
      end
    else
      # If the player died while the rescue was playing, allow another attempt.
      _ ->
        case state(ctx)[guid] do
          {:rescuing, event} -> {[], Map.put(state(ctx), guid, event)}
          _ -> :ok
        end
    end
  end

  # Deliver each room cue once, even if the player backs away and approaches again.
  # Keep event progress independent of the animation or the guide's travel time.
  defp cues(ctx, runs, seen) do
    {actions, current} =
      Enum.reduce(runs, {[], %{}}, fn {guid, run}, {actions, current} ->
        with %PublicEvent{} = event <- run,
             %{alive?: true, position: pos} <- Context.player(ctx, guid),
             stage when not is_nil(stage) <-
               Enum.find(
                 [@security, @personnel, @earth_fire, @water_air, @speak, @escape],
                 &active?(event, &1)
               ) do
          if seen[guid] == stage do
            {actions, Map.put(current, guid, stage)}
          else
            case cue(ctx, guid, stage, pos) do
              [] -> {actions, current}
              out -> {actions ++ out, Map.put(current, guid, stage)}
            end
          end
        else
          _ -> {actions, current}
        end
      end)

    {actions, Map.put(runs, :cues, current)}
  end

  defp cue(ctx, guid, stage, _pos) when stage in [@security, @personnel] do
    {destination, panel} =
      if stage == @security, do: {@security_guide, 48_303}, else: {@personnel_guide, 48_302}

    if guide_at(ctx, guid, destination) do
      [{:cast, guide(guid), 47_159, {:creature_id, panel}, hold_facing: true}]
    else
      []
    end
  end

  defp cue(_ctx, guid, @speak, pos) do
    if near_marker?(pos, @definition.locations[@speak], 40.0),
      do: [
        # Create the NPC before the camera hides world units so her birth plays offscreen.
        {:show_to, guid, {:creature_id, @drusera}},
        {:cinematic, guid, OpeningDoorsGenesis}
      ],
      else: []
  end

  defp cue(_ctx, guid, @escape, _pos),
    do: Hazards.start(:escape, guid)

  defp cue(_ctx, guid, stage, pos) when stage in [@earth_fire, @water_air] do
    {room, message} = if stage == @earth_fire, do: {@earth_room, 6614}, else: {@water_room, 6613}
    if near_marker?(pos, room, @room_radius), do: [{:talking_head, guid, message}], else: []
  end

  defp guide_at(ctx, guid, location) do
    with [actor] <- Context.spawned(ctx, {:guide, guid}),
         %{alive?: true, position: pos} <- Context.creature(ctx, actor),
         true <- near_marker?(pos, location, 0.5) do
      actor
    else
      _ -> nil
    end
  end

  # The avatar is shared. The beam target and poses are private to
  # the viewer whose guide is currently holding off the avatar.
  defp contests(ctx, runs, previous) do
    pairs =
      for {guid, %PublicEvent{} = event} <- runs,
          active?(event, @modules),
          %{alive?: true} <- [Context.player(ctx, guid)],
          actor = guide_at(ctx, guid, @control),
          avatar <- Context.spawned(ctx, :avatar),
          into: %{},
          do: {guid, {actor, avatar}}

    stop =
      Enum.flat_map(previous, fn {guid, token} ->
        if Map.has_key?(pairs, guid), do: [], else: Contest.stop(guid, token)
      end)

    {actions, current} =
      Enum.reduce(pairs, {stop, Map.take(previous, Map.keys(pairs))}, fn {guid, {actor, avatar}},
                                                                         {actions, current} ->
        cue = if current[guid], do: [], else: [voice(guid, avatar, 340_665)]
        {frames, token} = Contest.tick(ctx, guid, actor, avatar, current[guid])
        {actions ++ cue ++ frames, Map.put(current, guid, token)}
      end)

    {actions, Map.put(runs, :contests, current)}
  end

  defp avatar_needed?(ctx, runs) do
    Enum.any?(runs, fn {guid, run} ->
      is_integer(guid) and Context.player(ctx, guid) != nil and
        needs_avatar?(event_of(run))
    end)
  end

  defp needs_avatar?(event),
    do: Enum.any?([@modules, @security, @personnel, @command], &active?(event, &1))

  defp engage_avatar(ctx) do
    if Context.spawned(ctx, :avatar) == [] do
      [
        {:spawn, @avatar, marker(@avatar_place),
         tag: :avatar,
         faction: 219,
         yaw: BezgelorCore.Telegraph.angle_to(marker(@avatar_place), marker(@control))},
        {:set_flags, {:spawned, :avatar}, %{passive: true, invulnerable: true, stationary: true}}
      ]
    else
      []
    end
  end

  # Survive in the room continuously. Leaving or dying cancels that player's
  # clock. Killing an anomaly buys time but never completes the objective.
  defp holdout(runs, current, {previous, pressure}) do
    cancel =
      Enum.flat_map(MapSet.difference(previous, current), fn guid ->
        [
          {:cancel_timer, {:holdout, guid}},
          {:cancel_timer, {:transfer, guid}}
        ] ++ Elements.stop(guid, :water_air) ++ Hazards.pressure(guid, nil, :remove)
      end)

    start =
      Enum.flat_map(MapSet.difference(current, previous), fn guid ->
        [
          {:timer, {:holdout, guid}, @holdout_ms},
          transfer_update(guid, 444_178)
        ] ++ Hazards.pressure(guid, pressure, :enable) ++ Elements.start(guid, :water_air)
      end)

    cond do
      MapSet.size(current) > 0 ->
        tick = if MapSet.size(previous) == 0, do: [{:timer, :anomalies, 1_000, 0}], else: []
        {cancel ++ start ++ tick, Map.put(runs, :holdout, {current, pressure})}

      MapSet.size(previous) > 0 ->
        {cancel ++ stop_anomalies(), runs}

      true ->
        {[], runs}
    end
  end

  defp transfer_update(guid, text), do: {:timer, {:transfer, guid}, div(@holdout_ms, 4), text}

  defp stop_anomalies,
    do: [{:cancel_timer, :anomalies}, {:despawn, {:alive, {:spawned, :anomalies}}}]

  # Four peaks in the recorded transfer. Don't stack a fresh pair on
  # survivors of an earlier wave if the room is still fighting them.
  defp anomalies(ctx, index) do
    id = if index == 1, do: 48_118, else: 48_071

    alive =
      Enum.count(Context.spawned(ctx, :anomalies), fn guid ->
        match?(%{alive?: true}, Context.creature(ctx, guid))
      end)

    for position <- Enum.drop(Elements.water_positions(), alive),
        do: {:spawn, id, position, tag: :anomalies, faction: 233, aggro: true}
  end

  defp fighters(ctx, runs, objective) do
    location = @definition.locations[objective]

    radius =
      cond do
        location == @arena -> @arena_radius
        objective in [@life_boss, @logic_boss] -> @boss_radius
        true -> @room_radius
      end

    for {guid, %PublicEvent{} = event} <- runs,
        active?(event, objective),
        %{alive?: true, position: pos} <- [Context.player(ctx, guid)],
        near_marker?(pos, location, radius),
        quest_active?(ctx, guid),
        do: {guid, event}
  end

  defp combat(ctx, runs, fights) do
    rooms = [
      @arena,
      @earth_room,
      @definition.locations[@life_boss],
      @definition.locations[@logic_boss]
    ]

    Enum.reduce(rooms, {[], Map.put(runs, :fights, fights)}, fn room, {actions, runs} ->
      {out, runs} = room_combat(ctx, runs, room, fights[room])
      {actions ++ out, runs}
    end)
  end

  defp room_combat(ctx, runs, room, {objective, remaining, pod}) do
    tag = {:attackers, room}

    alive =
      Enum.count(Context.spawned(ctx, tag), fn guid ->
        match?(%{alive?: true}, Context.creature(ctx, guid))
      end)

    if alive == remaining and fighters(ctx, runs, objective) != [] do
      {[], runs}
    else
      {[{:despawn, {:alive, {:spawned, tag}}}] ++ Controls.close(pod),
       Map.update!(runs, :fights, &Map.delete(&1, room))}
    end
  end

  # Earth and Fire require a fresh decanter interaction after a wipe.
  defp room_combat(_ctx, runs, @earth_room, nil), do: {[], runs}

  defp room_combat(ctx, runs, @arena, nil) do
    cond do
      fighters(ctx, runs, @command) != [] ->
        spawn_pack(runs, @command, [{48_135, marker(@arena)}])

      (players = fighters(ctx, runs, @modules)) != [] ->
        # Module increments are visible in the recording. Pack sizes are designed.
        count = Enum.max(for {_, event} <- players, do: event.objectives[@modules].count)

        {x, y, z} = @east

        pack =
          case count do
            0 -> [{48_130, @west}]
            5 -> [{48_131, {x - 1.5, y, z}}, {48_132, {x + 1.5, y, z}}]
            10 -> [{48_131, @west}, {48_133, @east}]
          end

        spawn_pack(runs, @modules, pack)

      true ->
        {[], runs}
    end
  end

  defp room_combat(ctx, runs, room, nil) do
    {objective, boss} =
      if room == @definition.locations[@life_boss],
        do: {@life_boss, 48_217},
        else: {@logic_boss, 48_136}

    if fighters(ctx, runs, objective) == [],
      do: {[], runs},
      else: spawn_pack(runs, objective, [{boss, marker(room)}])
  end

  defp spawn_pack(runs, objective, pack, pod \\ nil) do
    room = @definition.locations[objective]
    tag = {:attackers, room}

    enemies = {:alive, {:spawned, tag}}
    boss? = objective in [@life_boss, @logic_boss]
    opts = [tag: tag, faction: 233, aggro: true]
    opts = if boss?, do: [keep_height: true] ++ opts, else: opts
    actors = for {id, position} <- pack, do: {:spawn, id, position, opts}

    # The two transfers materialize on the raised cores before chasing.
    hold = if boss?, do: [{:hold, enemies, 4_000}], else: []

    {actors ++ hold ++ [{:set_leash, enemies, @arena_radius}],
     put_in(runs, [:fights, room], {objective, length(pack), pod})}
  end

  defp check(ctx, guid, run) do
    player = Context.player(ctx, guid)

    cond do
      player == nil ->
        {run, []}

      not quest_active?(ctx, guid) ->
        {_event, out} = PublicEvent.leave(event_of(run), guid, :left_area)
        {nil, cleanup(guid) ++ packets(out, guid)}

      not player.alive? or match?({phase, _} when phase in [:blasting, :rescuing], run) ->
        {run, []}

      active?(run, @investigate) and near_marker?(player.position, @meeting, @appearance_range) ->
        # The model's birth sequence plays at the threshold of Core Control,
        # well after the player has loaded into the arrival hall.
        intro =
          if Context.spawned(ctx, {:guide, guid}) == [], do: introduce(guid), else: []

        if near_marker?(player.position, @meeting, @talk_range) do
          {event, out} = check_step(ctx, guid, run, @investigate)
          {event, intro ++ out}
        else
          {run, intro}
        end

      objective = collected_cube(ctx, player, run) ->
        cube_step(ctx, guid, run, objective)

      active?(run, @enter) and in_chamber?(player.position) ->
        {event, packets} = check_step(ctx, guid, run, @enter)
        {event, packets ++ chamber_visibility(guid, :hide_from) ++ Elements.start(guid, :chamber)}

      active?(run, @return) and near_marker?(player.position, @lab_pad, 6.0) ->
        {event, packets} = check_step(ctx, guid, run, @return)
        {event, packets ++ Elements.stop(guid, :chamber)}

      active?(run, @escape) and at_exit?(player.position) ->
        {{:blasting, run}, Hazards.stop_attacks(guid) ++ Hazards.blast(guid)}

      true ->
        {run, []}
    end
  end

  # The rounded doorway between 38936 and 38937 starts at Z -248.
  # Allow a check beyond the sill, including a reconnect on the exit pad.
  defp at_exit?({x, y, z}),
    do: abs(x) <= 5.5 and y >= -156 and y <= -143 and z <= -248 and z >= -308

  defp check_step(ctx, guid, event, objective) do
    {event, out} = step(event, objective, guid, Context.now(ctx))
    {event, packets(out, guid)}
  end

  defp advance(ctx, guid, event, objective, extra) do
    {event, out} = step(event, objective, guid, Context.now(ctx))
    {packets(out, guid) ++ extra, Map.put(state(ctx), guid, event)}
  end

  defp step(event, objective, guid, now, amount \\ 1) do
    {event, out} = PublicEvent.advance(event, objective, amount, now, guid)
    {event, updates} = PublicEvent.tick(event, now)
    {event, out ++ updates}
  end

  # Each event has exactly one member. Don't forward event reward or spawn actions.
  defp packets(out, guid) do
    Enum.flat_map(out, fn
      {:send, ^guid, packet} -> [{:packet, guid, packet}]
      {:members, packet} -> [{:packet, guid, packet}]
      _ -> []
    end)
  end

  defp event_of({phase, event}) when phase in [:blasting, :rescuing], do: event
  defp event_of(event), do: event

  defp active?(event, id), do: match?(%{status: :active}, event.objectives[id])

  defp quest_id(ctx, guid) do
    case Context.player(ctx, guid) do
      %{faction: faction} -> @quest_by_faction[faction]
      _ -> nil
    end
  end

  defp quest_active?(ctx, guid) do
    with quest when is_integer(quest) <- quest_id(ctx, guid),
         %QuestLog{} = log <- Context.quest_log(ctx, guid) do
      QuestLog.objective_active?(log, quest, 2)
    else
      _ -> false
    end
  end

  defp discover_objective(ctx, guid), do: Map.fetch!(@discover_by_quest, quest_id(ctx, guid))

  defp event_template do
    with %{world_id: @world, objectives: objectives} = template <- PublicEvents.template(@event),
         selected = Enum.filter(objectives, &(&1.id in @objectives)),
         true <- Enum.sort(Enum.map(selected, & &1.id)) == Enum.sort(@objectives),
         true <-
           Enum.all?(
             [
               @security_guide,
               @personnel_guide,
               @avatar_place | Map.values(@definition.locations)
             ],
             &marker/1
           ) do
      %{template | objectives: selected}
    else
      _ -> nil
    end
  end

  defp marker(id) do
    case Store.get_world_location(id) do
      {:ok, %{worldId: @world, position0: x, position1: y, position2: z}} -> {x, y, z}
      _ -> nil
    end
  end

  defp near_marker?(position, id, radius) do
    case marker(id) do
      nil -> false
      where -> Context.distance(position, where) <= radius
    end
  end

  # The chamber is a separate floor, about 600 m below the lab. Accept its
  # approach too, so a player who relogs down here needn't use both pads again.
  defp in_chamber?({x, y, z}) do
    case marker(@chamber_pad) do
      {px, py, pz} -> abs(y - py) <= 30.0 and Context.distance({x, py, z}, {px, py, pz}) <= 300.0
      _ -> false
    end
  end

  defp near_unit?(player, %{alive?: true} = unit, range),
    do: Context.distance(player.position, unit.position) <= range

  defp near_unit?(_player, _unit, _range), do: false

  defp in_cube_room?(%{position: {x, y, z}}, %{alive?: true, position: {cx, cy, cz}}),
    do:
      abs(y - cy) <= @known_cube_height and
        Context.distance({x, cy, z}, {cx, cy, cz}) <= @known_cube_range

  defp in_cube_room?(_player, _unit), do: false

  defp reveal, do: for(id <- 442_871..442_873, do: {:text, id, @drusera})
end
