defmodule BezgelorWorld.HoloCrypt do
  @moduledoc """
  Where "Wake at Holo-Crypt" takes a dead player, and the first place `/c stuck`
  tries in the open world. Pure functions over the static data.

  ## What retail had

  Holo-Crypts were Eldan resurrection structures in the camps and towns of each
  zone and at checkpoints inside instances; the server picked the nearest one
  the player could use (patch notes: "Exile Players who die near Darkbite in
  the Verdant Vale will now wake at the Holocrypt in Camp Virdian", 2014-07-31;
  Datascape "players ... will now be able to unlock new holocrypts after
  defeating certain mini-bosses", 2014-07-01; Skullcano "Upon entering
  Mordechai's terraformer room, players now unlock a holocrypt just outside").
  The places were server data: the client tables have no graveyard table, and
  the Holo-Crypt structures are part of the map geometry, not units.

  ## What is used here (nearest first)

  **Open world** (`open_world/1`), the nearest of:

    1. the Holo-Crypt units of the world's spawns (Creature2 rows named
       "Holo-Crypt", from NexusForever's retail capture; two stand in
       Auroria): reference;
    2. the Transmat Terminals the player's faction may use: the terminals stand
       in the same camps and towns as retail's Holo-Crypts, so they stand in
       for them (guess, `docs/design/designed-values.md` "Death").

  **Instance** (`instance/2`), the nearest of the checkpoints the group has
  reached:

    1. the instance's start;
    2. the Holo-Crypts its public event objectives name ("Enable the Invoker's
       Holocrypt", Stormtalon's Lair objective 4867 at WorldLocation2 20740),
       once the objective succeeded: derived;
    3. the place of each boss the group has defeated (its "Defeat ..."
       objective succeeded): designed, after the patch notes above.

  An instance whose data places its Holo-Crypts (`routes.holocrypts`, Protogames
  Academy) uses those alone: the player wakes in front of the nearest
  (`docs/design/designed-values.md`).

  Returns `{:ok, location, label}` with a teleport location, or nil.
  """

  alias BezgelorData.Instances, as: InstanceData
  alias BezgelorWorld.BindPoint

  # Creature2 rows whose name is "Holo-Crypt" or "Holocrypt" (the client's
  # Creature2 and LocalizedText tables), excluding the loot chests named
  # "Holo-Crypt Full of ...".
  @holo_crypt_creatures [
    32_097,
    32_450,
    32_496,
    33_306,
    36_495,
    38_605,
    38_613,
    38_614,
    47_640,
    47_882,
    47_883,
    48_746,
    50_009,
    54_994,
    58_374,
    69_024,
    71_140,
    72_366,
    73_134
  ]

  # Instance objective texts that name a Holo-Crypt.
  @named ~r/holo-?crypt/i

  @doc "Creature2 ids of the Holo-Crypt units."
  def creature_ids, do: @holo_crypt_creatures

  @doc """
  The nearest open-world Holo-Crypt. `ctx`: `world_id`, `position`,
  `faction_id`; tests may pass `crypts` and `terminals`.
  """
  @spec open_world(map()) :: {:ok, map(), String.t()} | nil
  def open_world(ctx) do
    crypts =
      Map.get_lazy(ctx, :crypts, fn -> spawned_crypts(ctx.world_id) end)
      |> Enum.map(fn c -> {c.position, location(ctx.world_id, c.position, c[:yaw] || 0.0), "the Holo-Crypt"} end)

    terminals =
      Map.get_lazy(ctx, :terminals, fn -> Map.values(BindPoint.all()) end)
      |> Enum.filter(&(&1.world_id == ctx.world_id and BindPoint.faction_allowed?(&1, ctx[:faction_id])))
      |> Enum.map(fn t -> {t.position, BindPoint.arrival(t), "the Holo-Crypt at #{t.name || "a Transmat Terminal"}"} end)

    nearest(crypts ++ terminals, ctx.position)
  end

  @doc """
  The nearest Holo-Crypt of an instance the group has reached. `ctx`:
  `world_id`, `position`; `succeeded?` is a function telling whether a public
  event objective succeeded. Tests may pass `instance` (the instance document).
  """
  @spec instance(map(), (non_neg_integer() -> boolean())) :: {:ok, map(), String.t()} | nil
  def instance(ctx, succeeded?) do
    doc = Map.get_lazy(ctx, :instance, fn -> InstanceData.for_world(ctx.world_id) end)

    start =
      case InstanceData.start(doc) do
        %{position: position, yaw: yaw} -> [{position, location(ctx.world_id, position, yaw), "the start of this place"}]
        _ -> []
      end

    checkpoints =
      for o <- (doc || %{})["objectives"] || [],
          checkpoint?(o),
          is_integer(o["objective_id"]) and succeeded?.(o["objective_id"]),
          [x, y, z] <- [o["position"]],
          do: {{x / 1, y / 1, z / 1}, location(ctx.world_id, {x / 1, y / 1, z / 1}, 0.0), "a Holo-Crypt of this place"}

    stations(doc, ctx) || nearest(start ++ checkpoints ++ tutorial_arrivals(doc, ctx), ctx.position)
  end

  # The Holo-Crypts the instance's data places (`routes.holocrypts`): the nearest, `wake_m` in front
  # of it and facing away from it (the model's forward is -Z).
  defp stations(%{"routes" => %{"holocrypts" => %{"stations" => [_ | _] = stations} = crypts}}, ctx) do
    ahead = (crypts["wake_m"] || 0) / 1

    candidates =
      for %{"position" => [x, y, z]} = s <- stations do
        yaw = (s["yaw"] || 0) / 1
        at = {Float.round(x - :math.sin(yaw) * ahead, 2), y / 1, Float.round(z - :math.cos(yaw) * ahead, 2)}
        {{x / 1, y / 1, z / 1}, location(ctx.world_id, at, yaw), "the Holo-Crypt of this place"}
      end

    nearest(candidates, ctx.position)
  end

  defp stations(_doc, _ctx), do: nil

  @doc """
  The arrival places of a tutorial instance's stages (the `tutorial.locations`
  of its instance data) the player's faction uses: a location a faction's side
  names (`combat_location: "combat_exile"`) belongs to that faction only. A
  player who dies in a later stage of the New Player Experience wakes at that
  stage's arrival, not back at the cryo start (the stages are separate places
  of one map, so the nearest arrival is the stage's own).
  """
  @spec tutorial_arrivals(map() | nil, map()) :: [{tuple(), map(), String.t()}]
  def tutorial_arrivals(%{"tutorial" => %{"locations" => %{} = locations} = t}, ctx) do
    own = BezgelorWorld.Tutorial.faction_key(ctx[:faction_id])
    named = Map.new(t["factions"] || %{}, fn {key, side} -> {key, side_locations(side)} end)
    mine = Map.get(named, own, MapSet.new())

    others =
      named |> Map.delete(own) |> Map.values() |> Enum.reduce(MapSet.new(), &MapSet.union/2)

    for {key, %{"position" => [x, y, z]} = l} <- locations,
        l["world_id"] in [nil, ctx.world_id],
        MapSet.member?(mine, key) or not MapSet.member?(others, key) do
      position = {x / 1, y / 1, z / 1}
      yaw = (l["yaw"] || 0) * :math.pi() / 180
      arrival = Map.put(location(ctx.world_id, position, yaw), :zone_id, l["zone_id"] || 0)
      {position, arrival, "the start of #{l["label"] || key}"}
    end
  end

  def tutorial_arrivals(_doc, _ctx), do: []

  # The location keys a faction's side of the tutorial names (its string values).
  defp side_locations(side) when is_map(side),
    do: for({_, v} <- side, is_binary(v), into: MapSet.new(), do: v)

  defp side_locations(_), do: MapSet.new()

  @doc "Is this instance objective a Holo-Crypt checkpoint (named, or a defeated boss)?"
  @spec checkpoint?(map()) :: boolean()
  def checkpoint?(o) do
    text = o["text"] || ""
    position? = match?([_, _, _], o["position"])

    position? and
      (Regex.match?(@named, text) or (o["type"] == 0 and (o["creature_ids"] || []) != [] and String.starts_with?(text, "Defeat")))
  end

  # -- helpers ---------------------------------------------------------------------

  defp spawned_crypts(world_id) do
    ids = MapSet.new(@holo_crypt_creatures)

    case BezgelorData.Store.get_creature_spawns(world_id) do
      {:ok, %{creature_spawns: spawns}} ->
        for s <- spawns, MapSet.member?(ids, s.creature_id) do
          {x, y, z} = to_tuple(s.position)
          %{position: {x, y, z}, yaw: yaw_of(s)}
        end

      _ ->
        []
    end
  rescue
    _ -> []
  end

  defp yaw_of(%{rotation: [yaw | _]}) when is_number(yaw), do: yaw / 1
  defp yaw_of(%{rotation: {yaw, _, _}}) when is_number(yaw), do: yaw / 1
  defp yaw_of(_), do: 0.0

  defp to_tuple([x, y, z]), do: {x / 1, y / 1, z / 1}
  defp to_tuple({x, y, z}), do: {x / 1, y / 1, z / 1}

  defp location(world_id, position, yaw),
    do: %{world_id: world_id, position: position, rotation: {yaw / 1, 0.0, 0.0}}

  defp nearest([], _position), do: nil

  defp nearest(candidates, position) do
    {_p, location, label} = Enum.min_by(candidates, fn {p, _, _} -> distance(p, position) end)
    {:ok, location, label}
  end

  defp distance({ax, ay, az}, {bx, by, bz}),
    do: :math.sqrt(:math.pow(ax - bx, 2) + :math.pow(ay - by, 2) + :math.pow(az - bz, 2))
end
