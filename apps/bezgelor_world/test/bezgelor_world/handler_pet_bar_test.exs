defmodule BezgelorWorld.Handler.PetBarTest do
  @moduledoc """
  The pet bar's two button messages: both are registered and both order the button
  `{bar slot, button index}` in the player's zone (`BezgelorWorld.Zone.Pets.order/4`).
  """
  use ExUnit.Case, async: true

  alias BezgelorProtocol.{Opcode, PacketWriter}
  alias BezgelorWorld.Handler.PetHandler

  test "0x068A (type 11 buttons) and 0x0073 (type 12 buttons) are registered" do
    assert Opcode.to_integer(:client_pet_command) == 0x068A
    assert Opcode.to_integer(:client_pet_bar_command) == 0x0073
    registered = Map.new(BezgelorWorld.HandlerRegistration.registrations())
    assert registered[:client_pet_command] == PetHandler.Command
    assert registered[:client_pet_bar_command] == PetHandler.BarCommand
  end

  test "both messages read as the bar's slot and the button's index" do
    payload =
      PacketWriter.new()
      |> PacketWriter.write_bits(1, 32)
      |> PacketWriter.write_bits(2, 32)
      |> PacketWriter.to_binary()

    for opcode <- [:client_pet_command, :client_pet_bar_command] do
      assert {:ok, %{bar: 1, button: 2}} =
               BezgelorProtocol.Packets.World.ClientPet.read(opcode, payload)
    end
  end
end
