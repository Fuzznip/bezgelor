defmodule BezgelorWorld.SuspensionKick do
  @moduledoc """
  A ban disconnects the player (bez-7yg8), and so does closing the account.

  `BezgelorDb.Accounts.create_suspension/3` is the one place an account suspension is
  created (the portal's ban button today; any later admin command or API call goes
  through it too). It emits `[:bezgelor, :account, :suspended]`; this module, attached
  when the world application starts, kicks the account's live sessions with
  `BezgelorWorld.Portal.kick_player/2`: on this node at once, and on every other
  connected node (another world instance of the same cluster) in the background.

  `BezgelorDb.Accounts.soft_delete_account/1` emits `[:bezgelor, :account, :closed]`, handled
  the same way.

  An account that is not online is a no-op. Mutes are not suspensions and never reach
  here. Login is refused separately (STS, realm and portal check the suspension).
  """

  alias BezgelorWorld.Portal

  require Logger

  @handler "bezgelor-suspension-kick"
  @events [[:bezgelor, :account, :suspended], [:bezgelor, :account, :closed]]
  @remote_timeout 5_000

  @doc "Attach the handler (world application start). Idempotent."
  @spec attach() :: :ok
  def attach do
    :telemetry.detach(@handler)
    :ok = :telemetry.attach_many(@handler, @events, &__MODULE__.handle_event/4, nil)
  end

  @doc false
  def handle_event(event, _measurements, %{account_id: account_id} = meta, _config) do
    kick_everywhere(account_id, reason(List.last(event), meta))
  end

  @doc """
  Kicks the account on this node and on every connected node. Returns the nodes where a
  session was kicked (this node first, only when it had one).
  """
  @spec kick_everywhere(non_neg_integer(), String.t()) :: [node()]
  def kick_everywhere(account_id, reason) do
    local = if Portal.kick_player(account_id, reason) == :ok, do: [node()], else: []

    # The other nodes in the background: an admin's request does not wait on them.
    case Node.list() do
      [] ->
        :ok

      nodes ->
        Task.start(fn ->
          nodes
          |> :erpc.multicall(Portal, :kick_player, [account_id, reason], @remote_timeout)
          |> Enum.zip(nodes)
          |> Enum.each(fn
            {{:ok, :ok}, n} -> Logger.info("[SuspensionKick] kicked account #{account_id} on #{n}")
            {{:ok, {:error, :not_online}}, _n} -> :ok
            {other, n} -> Logger.warning("[SuspensionKick] #{n}: #{inspect(other)}")
          end)
        end)
    end

    local
  end

  defp reason(:closed, _meta), do: "Your account has been closed"
  defp reason(:suspended, %{permanent: true}), do: "Your account has been banned"
  defp reason(:suspended, _meta), do: "Your account has been suspended"
end
