defmodule BezgelorWorld.Script.Commands do
  @moduledoc """
  The `/c script` GM commands (NF `ScriptCommandCategory`: `reload`, `info`), with
  testing aids for scripted content:

    * `/c script list` - the scripts loaded in your zone instance
    * `/c script errors` - its recent script errors
    * `/c script reload` - reload changed script modules and the encounter data
      (`BezgelorWorld.Script.Registry.reload/0`)
    * `/c script signal <name> [boss]` - send `on_signal(name)` to your zone's map
      scripts (world bosses: `summon`, `spawn_now`, `despawn`; where a world has
      several, `[boss]` is the slug of one, otherwise the nearest hears it)
    * `/c script cinematic <name>` - play a cinematic to yourself
      (#{Enum.join(~w(northern_wilds everstar crimson levian tutorial), ", ")})
    * `/c script damage <percent>` - your target loses that share of its
      maximum health, dealt by you (health phases, kill credit)
    * `/c script where` - your position as the server has it

  Each returns the reply text. Logged `[Script] GM ...`.
  """

  require Logger

  alias BezgelorWorld.Script.Registry
  alias BezgelorWorld.Zone.Instance

  @cinematics %{
    "northern_wilds" => BezgelorWorld.Cinematic.NorthernWildsOnCreate,
    "everstar" => BezgelorWorld.Cinematic.EverstarGroveOnCreate,
    "crimson" => BezgelorWorld.Cinematic.CrimsonIsleOnCreate,
    "levian" => BezgelorWorld.Cinematic.LevianBayOnCreate,
    "tutorial" => BezgelorWorld.Cinematic.NoviceTutorialOnEnter
  }

  @usage "Usage: /c script list | errors | reload | signal <name> [boss] | cinematic <" <>
           Enum.join(Map.keys(@cinematics) |> Enum.sort(), "|") <> "> | damage <percent> | where"

  @doc "Cinematic names for `/c script cinematic` (and the portal)."
  def cinematics, do: @cinematics

  @doc "Run a `/c script` command for the player `guid` in zone `zone`; returns the reply."
  @spec run([String.t()], {non_neg_integer(), non_neg_integer()} | nil, non_neg_integer() | nil) ::
          String.t()
  def run(args, zone, guid)

  def run(["reload"], _zone, _guid) do
    result = Registry.reload()
    Logger.info("[Script] GM reload: #{inspect(result)}")

    "Scripts reloaded: #{length(result.reloaded)} modules, #{result.bindings} bindings, #{result.zones} zones told" <>
      if(result.skipped == [], do: ".", else: "; skipped #{inspect(result.skipped)}.")
  end

  def run(_args, nil, _guid), do: "You are not in a zone."

  def run(["list"], zone, _guid) do
    case Instance.scripts(zone, :list) do
      [] ->
        "No scripts in this zone."

      list ->
        "Scripts: " <>
          Enum.map_join(list, ", ", &"#{&1.name} (#{&1.type}#{if &1.disabled, do: ", disabled"})")
    end
  end

  def run(["errors"], zone, _guid) do
    case Instance.scripts(zone, :errors) do
      [] ->
        "No script errors in this zone."

      errors ->
        errors
        |> Enum.take(3)
        |> Enum.map_join(
          " | ",
          &"#{&1.name} #{inspect(&1.hook)}: #{String.slice(&1.message, 0, 120)}"
        )
    end
  end

  def run(["signal", name], zone, guid), do: signal(name, nil, zone, guid)
  def run(["signal", name, boss], zone, guid), do: signal(name, boss, zone, guid)

  def run(["cinematic", name], zone, guid) do
    case Map.fetch(@cinematics, name) do
      {:ok, module} ->
        :ok = Instance.scripts(zone, {:cinematic, guid, module})
        "Playing #{module.name()}."

      :error ->
        @usage
    end
  end

  def run(["damage", pct], zone, guid) do
    case Float.parse(pct) do
      {p, ""} when p > 0 and p <= 100 ->
        case Instance.scripts(zone, {:damage_target, guid, p}) do
          {:ok, health} -> "Your target took #{p}% of its health (#{health} left)."
          {:error, :no_target} -> "Target a creature first."
        end

      _ ->
        @usage
    end
  end

  # Where the server has the player (for placing script positions: a launcher, a landing point).
  def run(["where"], zone, guid) do
    case Instance.get_entity(zone, guid) do
      {:ok, %{position: {x, y, z}}} ->
        {world, instance} = zone
        "You are at #{Float.round(x / 1, 2)}, #{Float.round(y / 1, 2)}, #{Float.round(z / 1, 2)} (world #{world}, instance #{instance})."

      _ ->
        "No position for you in this zone."
    end
  end

  def run(_args, _zone, _guid), do: @usage

  # A world with several world bosses: `/c script signal summon metal-maw` names one; without a name the boss
  # whose anchor is nearest the GM hears it (BezgelorWorld.Scripts.WorldBoss.mine?/2).
  defp signal(name, boss, zone, guid) do
    Logger.info("[Script] GM #{guid} signals #{name}#{boss && " (#{boss})"} in zone #{inspect(zone)}")

    position =
      case Instance.get_entity(zone, guid) do
        {:ok, %{position: position}} -> position
        _ -> nil
      end

    data = %{gm: guid, position: position} |> then(&if(boss, do: Map.put(&1, :boss, boss), else: &1))
    :ok = Instance.scripts(zone, {:signal_maps, name, data})
    "Signal #{name} sent to this zone's map scripts#{boss && " (boss #{boss})"}."
  end
end
