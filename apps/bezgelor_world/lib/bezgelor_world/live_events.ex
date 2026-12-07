defmodule BezgelorWorld.LiveEvents do
  @moduledoc """
  Live events (holidays): which exist, and which are on (docs/design/live-events.md).

  An event is defined by `apps/bezgelor_data/priv/data/designed_live_events.json`: an id, the client's
  LiveEvent and PublicEvent rows, the worlds only it opens, and its vendor and store tags (none
  read yet). Its open-world units are in `designed_live_event_spawns.json`, by event id.

  "Is event X on now?" is `active?/1`; everything of an event asks it. The answer has two layers:

    * the **scheduled** set: `config :bezgelor_world, :live_events` (`LIVE_EVENTS` in a release),
      none by default. A calendar of dates drives this layer with `schedule/1`; there is none yet.
    * a **GM override** (`override/2`, `/c holiday <id> on|off|auto`): on or off whatever is
      scheduled, until the server restarts.

  A change takes effect at once: the open worlds put up or take down the event's units
  (`BezgelorWorld.Zone.LiveEventHooks`), players are told (ServerPublicEventTriggerUiUpdates, which
  is also sent at login), and the instances of a closed event's worlds send their players back to
  where they came from.
  """

  require Logger

  alias BezgelorProtocol.{Connection, PacketWriter}
  alias BezgelorProtocol.Packets.World.ServerPublicEventTriggerUiUpdates
  alias BezgelorWorld.{DesignedSpawns, Instances, WorldManager}
  alias BezgelorWorld.Zone.{Instance, InstanceSupervisor}

  @compile {:no_warn_undefined, [BezgelorProtocol.Connection]}

  @events_file "designed_live_events.json"
  @spawns_file "designed_live_event_spawns.json"

  @type id :: String.t()
  @type definition :: %{
          id: id(),
          name: String.t(),
          live_event_id: non_neg_integer(),
          public_event_ids: [non_neg_integer()],
          world_ids: [non_neg_integer()],
          vendor_tags: [String.t()],
          store_tags: [String.t()]
        }
  @type override :: :on | :off | :auto

  # -- definitions ----------------------------------------------------------------------

  @doc "Every event the server knows."
  @spec definitions() :: [definition()]
  def definitions, do: data().events

  @doc "The event `id`, or nil."
  @spec get(id()) :: definition() | nil
  def get(id), do: Enum.find(definitions(), &(&1.id == id))

  # -- is it on -------------------------------------------------------------------------

  @doc "Is event `id` on now? False for an unknown id."
  @spec active?(id()) :: boolean()
  def active?(id) do
    case overrides()[id] do
      :on -> get(id) != nil
      :off -> false
      nil -> id in scheduled() and get(id) != nil
    end
  end

  @doc "The ids of the events that are on, in definition order."
  @spec active() :: [id()]
  def active, do: for(%{id: id} <- definitions(), active?(id), do: id)

  @doc "The scheduled set: configuration, or what a calendar last passed to `schedule/1`."
  @spec scheduled() :: [id()]
  def scheduled, do: Application.get_env(:bezgelor_world, :live_events, [])

  @doc "The GM overrides in force, `%{id => :on | :off}`."
  @spec overrides() :: %{id() => :on | :off}
  def overrides, do: Application.get_env(:bezgelor_world, :live_event_overrides, %{})

  @doc "May players be in `world_id`: false only for a world of events none of which is on."
  @spec world_open?(non_neg_integer()) :: boolean()
  def world_open?(world_id) do
    case Enum.filter(definitions(), &(world_id in &1.world_ids)) do
      [] -> true
      owners -> Enum.any?(owners, &active?(&1.id))
    end
  end

  # -- changes --------------------------------------------------------------------------

  @doc "Replace the scheduled set (what a calendar of dates would call)."
  @spec schedule([id()]) :: :ok
  def schedule(ids) when is_list(ids) do
    change(fn -> Application.put_env(:bezgelor_world, :live_events, ids) end)
  end

  @doc "Force event `id` on or off, or give it back to the schedule (`:auto`)."
  @spec override(id(), override()) :: :ok | {:error, :unknown_event}
  def override(id, mode) when mode in [:on, :off, :auto] do
    if get(id) do
      overrides =
        if mode == :auto,
          do: Map.delete(overrides(), id),
          else: Map.put(overrides(), id, mode)

      change(fn -> Application.put_env(:bezgelor_world, :live_event_overrides, overrides) end)
    else
      {:error, :unknown_event}
    end
  end

  defp change(fun) do
    before = active()
    fun.()
    now = active()

    for id <- now -- before, do: changed(get(id), true)
    for id <- before -- now, do: changed(get(id), false)
    :ok
  end

  defp changed(event, on?) do
    Logger.info("[LiveEvent] #{event.id} is now #{if on?, do: "on", else: "off"}")

    for session <- Map.values(WorldManager.list_sessions()) do
      send_updates(session.connection_pid, event, on?)
    end

    for {_world_id, _instance_id, pid} <- InstanceSupervisor.list_instances() do
      Instance.live_events_changed(pid)
    end

    unless on?, do: close(event)
  end

  # The instances of the event's worlds: everyone in them goes back where they came from.
  defp close(event) do
    for %{world_id: world_id, instance_id: instance_id} <- Instances.list(),
        world_id in event.world_ids,
        not world_open?(world_id) do
      Instances.force_reset({world_id, instance_id})
    end
  end

  # -- players --------------------------------------------------------------------------

  @doc "A character logged in: light the events that are on (ServerPublicEventTriggerUiUpdates)."
  @spec login(pid()) :: :ok
  def login(connection) when is_pid(connection) do
    for id <- active(), do: send_updates(connection, get(id), true)
    :ok
  end

  defp send_updates(connection, event, on?) when is_pid(connection) do
    for public_event_id <- event.public_event_ids do
      packet = %ServerPublicEventTriggerUiUpdates{event_id: public_event_id, start: on?}
      {:ok, writer} = ServerPublicEventTriggerUiUpdates.write(packet, PacketWriter.new())

      Connection.send_packet(
        connection,
        ServerPublicEventTriggerUiUpdates.opcode(),
        PacketWriter.to_binary(writer)
      )
    end
  end

  defp send_updates(_connection, _event, _on?), do: :ok

  # -- spawns ---------------------------------------------------------------------------

  @doc """
  The units of the events that are on in `world_id`, as spawn definitions
  (`BezgelorWorld.DesignedSpawns`), each marked `live_event: {event id, index}`.
  """
  @spec spawn_defs(non_neg_integer()) :: [map()]
  def spawn_defs(world_id) do
    for id <- active(),
        def <- get_in(data().spawns, [id, world_id]) || [],
        do: def
  end

  @doc "Say at boot what is on, and which scheduled ids no event has."
  @spec announce() :: :ok
  def announce do
    case scheduled() -- Enum.map(definitions(), & &1.id) do
      [] ->
        :ok

      unknown ->
        Logger.warning("[LiveEvent] LIVE_EVENTS names unknown events: #{inspect(unknown)}")
    end

    Logger.info("[LiveEvent] on: #{inspect(active())}")
  end

  # -- data -----------------------------------------------------------------------------

  defp data do
    case :persistent_term.get({__MODULE__, :data}, nil) do
      nil ->
        data = %{events: load_events(), spawns: load_spawns()}
        :persistent_term.put({__MODULE__, :data}, data)
        data

      data ->
        data
    end
  end

  defp load_events do
    for e <- read(@events_file)["events"] || [] do
      %{
        id: e["id"],
        name: e["name"],
        live_event_id: e["live_event_id"],
        public_event_ids: e["public_event_ids"] || [],
        world_ids: e["world_ids"] || [],
        vendor_tags: e["vendor_tags"] || [],
        store_tags: e["store_tags"] || []
      }
    end
  end

  # %{event id => %{world id => [spawn definition]}}
  defp load_spawns do
    for {id, doc} <- read(@spawns_file)["events"] || %{}, into: %{} do
      indexed =
        doc
        |> DesignedSpawns.parse()
        |> Map.new(fn {world_id, defs} ->
          {world_id, Enum.with_index(defs, &Map.put(&1, :live_event, {id, &2}))}
        end)

      {id, indexed}
    end
  end

  defp read(file) do
    path = Path.join(:code.priv_dir(:bezgelor_data), "data/" <> file)

    with {:ok, body} <- File.read(path),
         {:ok, json} <- Jason.decode(body) do
      json
    else
      error ->
        Logger.warning("[LiveEvent] #{file} not read: #{inspect(error)}")
        %{}
    end
  end
end
