defmodule BezgelorProtocol.ClientOracle.FallPacketsTest do
  @moduledoc "The messages of fall damage, checked against the client's parser."
  use ExUnit.Case, async: true

  @moduletag :client_oracle

  alias BezgelorProtocol.ClientOracle
  alias BezgelorProtocol.Packets.World.{ServerCombatLog, ServerPlayerHealthUpdate}

  defp check(opcode, module, packet) do
    payload = ClientOracle.encode(module, packet)
    assert :ok = ClientOracle.accepts?(opcode, payload)

    assert {:error, _} =
             ClientOracle.accepts?(opcode, binary_part(payload, 0, byte_size(payload) - 1))
  end

  test "CombatLogFallingDamage" do
    check(:server_combat_log, ServerCombatLog, %ServerCombatLog{
      entry: {:falling_damage, %{caster_id: 0x2000_0001, damage: 250}}
    })
  end

  test "ServerPlayerHealthUpdate with the fall damage mask" do
    check(:server_player_health_update, ServerPlayerHealthUpdate, %ServerPlayerHealthUpdate{
      unit_id: 0x2000_0001,
      health: 750,
      mask: 0x40
    })
  end
end
