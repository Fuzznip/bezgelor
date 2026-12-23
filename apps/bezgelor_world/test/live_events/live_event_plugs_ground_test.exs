defmodule BezgelorWorld.LiveEvents.PlugsGroundTest do
  @moduledoc """
  A plug with its own ground (flag 1) goes (docs/design/live-events.md, "The city plugs"). The client does not let a
  player fall who stands still there: it hangs in the air. So whoever stood on that ground is taken to a free place on the
  city's, by a full world change, once.

  The city's ground here is a flat terrain file of the test's own, at height 0.
  """
  use ExUnit.Case, async: false

  import BezgelorWorld.LivePlugWire

  alias BezgelorCore.Entity
  alias BezgelorWorld.LiveEvents
  alias BezgelorWorld.LiveEvents.{Plugs, SafeSpots}
  alias BezgelorWorld.Zone.LiveEventPlugs

  @event "winterfest"
  @world 22
  @row %{
    world_id: @world,
    socket_id: 2293,
    plug_id: 3244,
    flags: 63,
    area: {0, 0, 32, 32},
    units: []
  }
  @near [4.0, 0.0, 4.0]
  @spot {4.0, 0.0, 4.0}
  @spots %{
    "cell" => 2,
    "sockets" => %{
      "2293" => %{
        "flags" => 63,
        "targets" => [[28.0, 0.0, 28.0], @near],
        "places" => [[13, 13, 13, -1.0, 0.5, 0], [5, 5, 5, -1.0, 0.5, 1]]
      }
    }
  }
  @hill {7.0, 12.0, 7.0}

  setup do
    quiet_events()
    put_rows(%{@event => [@row]}, @spots)
    dir = Path.join(System.tmp_dir!(), "plugs_ground_#{System.unique_integer([:positive])}")
    write_flat(dir)
    before = Application.get_env(:bezgelor_data, :terrain_dir)
    Application.put_env(:bezgelor_data, :terrain_dir, dir)

    on_exit(fn ->
      if before,
        do: Application.put_env(:bezgelor_data, :terrain_dir, before),
        else: Application.delete_env(:bezgelor_data, :terrain_dir)

      File.rm_rf!(dir)
    end)

    assert BezgelorData.Terrain.height_at(@world, 7.0, 7.0) == 0.0
    :ok
  end

  # The world's map with one cell of 32 m, flat at height 0 (`BezgelorData.Terrain`).
  defp write_flat(dir) do
    File.mkdir_p!(dir)
    grid = 8 + 128 * 128 * 4
    cell = grid + 256 * 4
    grids = for i <- 0..(128 * 128 - 1), into: <<>>, do: offset(i == 64 * 128 + 64, grid)
    cells = for i <- 0..255, into: <<>>, do: offset(i == 0, cell)
    heights = for _ <- 1..289, into: <<>>, do: <<2048 * 8::little-16>>
    name = BezgelorData.Terrain.map_name(@world)
    File.write!(Path.join(dir, name <> ".bzt"), ["BZTR", <<1::little-32>>, grids, cells, heights])
  end

  defp offset(there?, at), do: <<if(there?, do: at, else: 0)::little-32>>

  defp state(position, info \\ %{}, health \\ 1000) do
    player = %Entity{
      guid: 7,
      type: :player,
      position: position,
      rotation: {0.0, 0.0, 0.0},
      health: health,
      max_health: 1000
    }

    %{
      instance_id: 1,
      zone_id: @world,
      entities: %{7 => player},
      player_info: %{7 => Map.merge(%{connection: self(), character: %{}}, info)}
    }
  end

  defp at(state, position), do: put_in(state.entities[7].position, position)
  defp health(state, health), do: put_in(state.entities[7].health, health)

  # The zone's look with the event on or off, and what the player's connection got: `{state, [message]}`.
  defp look(state, mode) do
    :ok = LiveEvents.override(@event, mode)
    state = LiveEventPlugs.sync(state)
    {state, inbox()}
  end

  defp inbox do
    receive do
      {:"$gen_cast", {:send_packet, op, data}} ->
        for({kind, _} <- [first(plugs([{op, data}], [Plugs.guid(2293)]))], do: kind) ++ inbox()

      {:teleport_to, location} ->
        [{:moved, location.position, location[:world_change]} | inbox()]
    after
      0 -> []
    end
  end

  defp first([{:up, _, _}]), do: {:up, nil}
  defp first([{:down, _}]), do: {:down, nil}

  @moved {:moved, @spot, true}

  test "who stands on it is taken to the nearest free place of the city's ground, after the plug went, once" do
    for info <- [%{}, %{mount: %{}}] do
      {state, [:up]} = look(state(@hill, info), :on)
      {state, got} = look(state, :off)
      assert got == [:down, @moved], inspect(Map.keys(info))
      # The next looks, a second apart, while the world change is on its way.
      assert {state, []} = look(state, :off)
      assert {_, []} = look(state, :off)
    end
  end

  test "many at once are spread over the nearest few free places" do
    targets = for i <- 0..7, do: [4.0 + i, 0.0, 4.0]
    places = for i <- 0..7, do: [5, i, i, -1.0, 0.5, i]

    list = %{
      "flags" => 63,
      "targets" => targets ++ [[31.0, 0.0, 31.0]],
      "places" => [[9, 9, 9, -1.0, 0.5, 8] | places]
    }

    put_rows(%{@event => [@row]}, %{"cell" => 2, "sockets" => %{"2293" => list}})
    spots = for guid <- 1..40, do: SafeSpots.down(@row, {4.0, 12.0, 4.0}, guid)
    assert Enum.frequencies(spots) == Map.new(0..4, &{{4.0 + &1, 0.0, 4.0}, 8})
    # A list for other flags, or none, has no place.
    assert SafeSpots.down(%{@row | flags: 62}, @hill, 7) == nil
    assert SafeSpots.down(%{@row | socket_id: 1}, @hill, 7) == nil
  end

  test "who stands on the city's ground stays, and so does who is outside the district" do
    for {place, moved?} <- [
          {{7.0, 0.0, 7.0}, false},
          {{7.0, 0.25, 7.0}, false},
          {{7.0, 0.5, 7.0}, true},
          # The plug's ground can lie lower than the city's.
          {{7.0, -0.5, 7.0}, true},
          {{7.0, 19.7, 7.0}, true},
          {{-9.0, 12.0, 7.0}, false},
          {{7.0, 12.0, 90.0}, false}
        ] do
      {state, [:up]} = look(state(place), :on)
      {state, got} = look(state, :off)
      assert got == if(moved?, do: [:down, @moved], else: [:down]), inspect(place)
      assert {_, []} = look(at(state, @hill), :off)
    end
  end

  test "without a terrain file nobody in the district is left out" do
    Application.put_env(:bezgelor_data, :terrain_dir, "/nowhere")
    {state, [:up]} = look(state({7.0, 0.0, 7.0}), :on)
    assert {_, [:down, @moved]} = look(state, :off)
  end

  test "a plug that left the city's ground as it is moves nobody as it goes" do
    put_rows(%{@event => [%{@row | flags: 62}]}, put_in(@spots, ["sockets", "2293", "flags"], 62))
    {state, [:up]} = look(state(@hill), :on)
    assert {_, [:down]} = look(state, :off)
  end

  test "the dead: once they live again there, and not where they woke on the city's ground or elsewhere" do
    for {wakes, moved?} <- [
          {@hill, true},
          {{9.0, 0.0, 9.0}, false},
          {{-90.0, 12.0, 7.0}, false}
        ] do
      {state, [:up]} = look(state(@hill, %{}, 0), :on)
      {state, [:down]} = look(state, :off)
      {state, []} = look(state, :off)
      {state, got} = state |> at(wakes) |> health(1000) |> look(:off)
      assert got == if(moved?, do: [@moved], else: []), inspect(wakes)
      # Nothing is left over for a later climb.
      unless moved?, do: assert({_, []} = look(at(state, @hill), :off))
    end
  end

  test "a taxi's rider: not in flight, and not where it was set down" do
    {state, [:up]} = look(state(@hill, %{taxi: %{}}), :on)
    {state, [:down]} = look(state, :off)
    {state, []} = state |> at({12.0, 30.0, 12.0}) |> look(:off)
    landed = %{state | player_info: Map.update!(state.player_info, 7, &%{&1 | taxi: nil})}
    {state, []} = landed |> at({20.0, 0.0, 20.0}) |> look(:off)
    assert {_, []} = look(at(state, @hill), :off)
  end

  test "the event off and on again: who was not moved yet has its ground back, and is moved when it goes again" do
    {state, [:up]} = look(state(@hill, %{}, 0), :on)
    {state, [:down]} = look(state, :off)
    {state, [:up]} = look(state, :on)
    {state, []} = state |> health(1000) |> look(:on)
    assert {_, [:down, @moved]} = look(state, :off)
  end

  test "the event ended while the player was loading onto it" do
    state = state(@hill, %{character: %{live_plugs: [@row]}})
    state = LiveEventPlugs.entered(state, 7)
    assert inbox() == [:down, @moved]
    assert {_, []} = look(state, :off)
  end
end
