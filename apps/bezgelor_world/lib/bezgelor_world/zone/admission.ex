defmodule BezgelorWorld.Zone.Admission do
  @moduledoc """
  Login under the account lock. Only the connection waits for other processes.
  The destination first answers without taking a unit. The old zone, if any,
  then drains and retires the exact visit before the destination loads quests.
  """

  alias BezgelorWorld.{ProcessLookup, Progress, WorldManager, ZoneRegistry}

  def enter(zone, key, entity, character, session, spells, timeout) do
    deadline = System.monotonic_time(:millisecond) + timeout
    timer = get_in(session, [:ability_entry, :timer])
    ref = session.map_entry_ref
    probe = {:enter, entity, %{prepare_login: timer}, self(), %{}, ref, spells}

    with :ready <- prepare(zone, probe, deadline),
         {:ok, tracker} <- Progress.prepare_tracker(self(), character, remaining(deadline)),
         guard = %{zone: zone, timer: timer, deadline: deadline, tracker: tracker},
         previous = WorldManager.other_visit(session, key),
         {:ok, retired} <- retire(previous, entity.guid, guard) do
      request = {:enter, entity, character, self(), %{}, ref, spells}

      case ask(zone, request, guard) do
        {:ok, _, _} = success ->
          success

        {:error, _} = error ->
          # The destination itself failed after retirement. The old socket
          # no longer has a unit. Let its normal logout close the visit.
          if retired, do: send(retired, {:disconnect, :zone_not_loaded})
          error
      end
    end
  end

  defp prepare(zone, request, deadline) do
    GenServer.call(zone, request, remaining(deadline))
  catch
    :exit, _ -> {:error, :zone_unavailable}
  end

  defp retire(nil, _, _), do: {:ok, nil}

  defp retire({key, pid, ref}, guid, guard) do
    case ProcessLookup.whereis(ZoneRegistry, key) do
      nil ->
        {:ok, nil}

      old ->
        case ask(old, {:leave_visit, guid, pid, ref}, guard) do
          :retired -> {:ok, pid}
          :absent -> {:ok, nil}
          {:error, :zone_down} -> {:ok, nil}
          {:error, _} = error -> error
        end
    end
  end

  # A GenServer timeout alone leaves a live request in the queue. Race
  # cancellation against dequeue, not against the reply. If the callback
  # already took the request, collect its answer or the monitored PID's DOWN.
  defp ask(zone, request, guard) do
    gate = :atomics.new(1, [])
    id = :gen_server.send_request(zone, Tuple.append(request, Map.put(guard, :gate, gate)))

    case :gen_server.wait_response(id, remaining(guard.deadline)) do
      :timeout ->
        case :atomics.compare_exchange(gate, 1, 0, 2) do
          :ok ->
            :gen_server.receive_response(id, 0)
            {:error, :timeout}

          1 ->
            response(:gen_server.receive_response(id, :infinity))
        end

      result ->
        response(result)
    end
  end

  defp response({:reply, result}), do: result
  defp response({:error, _}), do: {:error, :zone_down}

  defp remaining(deadline), do: max(0, deadline - System.monotonic_time(:millisecond))

  @doc false
  def current?(nil), do: true
  def current?(timer), do: Process.read_timer(timer) not in [false, 0]

  @doc false
  def take?(guard, caller, character_id) do
    # All messages ahead of this request have now submitted their writes.
    # Keep the current unit if the writer cannot finish them in time.
    live?(guard, caller) and
      BezgelorDb.WriteBehind.flush(character_id, [:quests], remaining(guard.deadline)) == :ok and
      live?(guard, caller) and :atomics.compare_exchange(guard.gate, 1, 0, 1) == :ok
  end

  defp live?(guard, caller) do
    Process.alive?(caller) and Process.alive?(guard.zone) and Process.alive?(guard.tracker) and
      current?(guard.timer) and remaining(guard.deadline) > 0
  end
end
