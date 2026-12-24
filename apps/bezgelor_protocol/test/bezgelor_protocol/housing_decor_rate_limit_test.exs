defmodule BezgelorProtocol.HousingDecorRateLimitTest do
  @moduledoc """
  A client entering a residence reports its decor in a burst: 500 distinct, valid
  ClientHousingPlaceDecor messages in one go (the house's door decor 633, one
  residence, rotation as the real client sent it). Every one of them must reach
  its handler, in order, and must not be taken for a flood: no message dropped,
  no packet-flood disconnect.
  """
  use ExUnit.Case, async: false
  @moduletag :no_client_data

  alias BezgelorProtocol.{PacketWriter, RateLimit}
  alias BezgelorProtocol.Packets.World.ClientHousing

  @residence 1229
  @outside {1487.921875, -711.7042236328125, 1440.810546875}
  @count 500
  @first_id 7_000_000_001

  # The handler the connection would route the message to: it reads the payload
  # with the real reader and records the decor id it was given, in order.
  defmodule Forwarded do
    @moduledoc false
    @behaviour BezgelorProtocol.Handler

    @impl true
    def handle(payload, state) do
      {:ok, %{decor_id: id}} = ClientHousing.read(:client_housing_place_decor, payload)
      {:ok, put_in(state.session_data[:forwarded], [id | state.session_data[:forwarded] || []])}
    end
  end

  setup do
    previous = Application.get_env(:bezgelor_protocol, :trust_checks)
    on_exit(fn -> restore(previous) end)

    # The real defaults, with only the rate limit set to reject.
    Application.put_env(:bezgelor_protocol, :trust_checks, rate_limit: [mode: :reject])
    :ok
  end

  defp restore(nil), do: Application.delete_env(:bezgelor_protocol, :trust_checks)
  defp restore(previous), do: Application.put_env(:bezgelor_protocol, :trust_checks, previous)

  test "500 valid decor reports all reach the handler, in order" do
    ids = for i <- 0..(@count - 1), do: @first_id + i
    payloads = Enum.map(ids, &place_decor(@residence, &1, @outside))

    # Every payload is what the real reader takes: one residence, decor 633, operation 0.
    for {id, payload} <- Enum.zip(ids, payloads) do
      assert {:ok,
              %{
                residence: {1, @residence},
                decor_id: ^id,
                decor_info_id: 633,
                operation: 0,
                floats: [_, _, _, _, _, _, _]
              }} = ClientHousing.read(:client_housing_place_decor, payload)
    end

    state = %{session_data: %{client_addr: "test", character_name: "Tester"}}

    state =
      Enum.reduce(payloads, state, fn payload, state ->
        {:ok, state} = RateLimit.dispatch(state, :client_housing_place_decor, payload, Forwarded)
        state
      end)

    forwarded = state.session_data[:forwarded] |> Enum.reverse()

    assert forwarded == ids,
           "the burst lost #{@count - length(forwarded)} of #{@count} decor reports" <>
             " (first lost #{inspect(first_missing(ids, forwarded))});" <>
             " messages over the limit: #{inspect(RateLimit.totals(state.session_data))}," <>
             " packet flood marker: #{inspect(state.session_data[:packet_flood])}"

    refute state.session_data[:packet_flood]
    refute_received {:disconnect, :packet_flood}
  end

  defp first_missing(ids, forwarded) do
    seen = MapSet.new(forwarded)
    Enum.find(ids, &(not MapSet.member?(seen, &1)))
  end

  defp f(w, v), do: PacketWriter.write_float32_bits(w, v)
  defp bits(w, v, n), do: PacketWriter.write_bits(w, v, n)

  defp place_decor(rid, decor_id, {x, y, z}) do
    PacketWriter.new()
    |> bits(1, 14)
    |> bits(rid, 64)
    |> bits(decor_id, 64)
    |> bits(633, 32)
    |> bits(0, 3)
    |> f(x)
    |> f(y)
    |> f(z)
    |> f(-3.5403354559093714e-5)
    |> f(0.7071065902709961)
    |> f(3.5382287023821846e-5)
    |> f(0.70710688829422)
    |> PacketWriter.to_binary()
  end
end
