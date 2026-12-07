defmodule BezgelorProtocol.Packets.World.ItemUpdateReasonTest do
  @moduledoc """
  The ItemUpdateReason a server item packet carries (ServerItemDelete, ServerItemStackCountUpdate,
  ServerItemAdd). A reason atom the table did not have raised FunctionClauseError while the reply was
  written, in the connection process, so the player was dropped to the login screen: `:consumed` from a
  dye item used from the bags (12 times on production in three days) and `:housing` from decor put in the
  crate (12 more). Values are NexusForever's ItemUpdateReason, which the client's
  `Item.CodeEnumItemUpdateReason` lists in the same order.
  """
  use ExUnit.Case, async: true

  import Bitwise
  import ExUnit.CaptureLog

  alias BezgelorProtocol.PacketWriter
  alias BezgelorProtocol.Packets.World.{NetworkItem, ServerItemDelete, ServerItemStackCountUpdate}

  @generic_unlock 0x2F
  @housing_crate 0x18
  @no_reason 0x31

  test "a dye item used for its unlock is ItemUpdateReason GenericUnlock" do
    assert NetworkItem.reason(:generic_unlock) == @generic_unlock
  end

  test "decor put in the crate is ItemUpdateReason HousingCrate" do
    assert NetworkItem.reason(:housing) == @housing_crate
  end

  test "a reason the table does not have is sent as NoReason, not raised" do
    log = capture_log(fn -> assert NetworkItem.reason(:not_a_reason) == @no_reason end)
    assert log =~ "not_a_reason"
  end

  test "ServerItemDelete with a reason the table does not have is written" do
    capture_log(fn ->
      {:ok, writer} =
        ServerItemDelete.write(%ServerItemDelete{guid: 10, reason: :consumed}, PacketWriter.new())

      <<10::little-64, reason_bits::8>> = PacketWriter.to_binary(writer)
      assert (reason_bits &&& 0x3F) == @no_reason
    end)
  end

  test "ServerItemStackCountUpdate with a reason the table does not have is written" do
    capture_log(fn ->
      packet = %ServerItemStackCountUpdate{guid: 10, stack_count: 2, reason: :consumed}
      assert {:ok, _writer} = ServerItemStackCountUpdate.write(packet, PacketWriter.new())
    end)
  end

  test "ServerItemDelete of a dye item carries GenericUnlock" do
    {:ok, writer} =
      ServerItemDelete.write(
        %ServerItemDelete{guid: 10, reason: :generic_unlock},
        PacketWriter.new()
      )

    <<10::little-64, reason_bits::8>> = PacketWriter.to_binary(writer)
    assert (reason_bits &&& 0x3F) == @generic_unlock
  end
end
