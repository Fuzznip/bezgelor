defmodule BezgelorProtocol.Packets.World.ClientGroup do
  @moduledoc """
  Readers for the client's group (party) messages and quest sharing, in
  NexusForever's layouts (`NexusForever.Network.World/Message/Model/ClientGroup*.cs`,
  `ClientQuestShare*.cs`). `read(opcode, payload)` returns `{:ok, map}`.

  | Opcode | Message | Fields |
  |---|---|---|
  | 0x0416 | ClientGroupInvite | name, realm_name (wide strings) |
  | 0x0422 | ClientGroupRequestJoin | name, realm_name |
  | 0x041A | ClientGroupInviteResponse | group_id u64, accept 1 bit, unk u32 |
  | 0x0453 | ClientGroupRequestJoinResponse | group_id u64, accept 1 bit, name |
  | 0x042B | ClientGroupLeave | group_id u64, disband 1 bit |
  | 0x0428 | ClientGroupKick | group_id u64, target identity |
  | 0x0446 | ClientGroupPromote | group_id u64, target identity |
  | 0x0408 | ClientGroupSetRole | group_id u64, target identity, current_flags u32, changed_flag u32 |
  | 0x0406 | ClientGroupFlagsChanged | group_id u64, flags u32 |
  | 0x042E | ClientGroupLootRulesChange | group_id u64, rule 3, threshold rule 3, threshold 4, harvest 2 |
  | 0x044A | ClientGroupSendReadyCheck | group_id u64, message |
  | 0x0432 | ClientGroupMarkUnit | marker u32, unit_id u32 |
  | 0x045F | ClientQuestShare | quest_id 15 bits |
  | 0x045E | ClientQuestShareResult | quest_id 15 bits (the client sends 0), accept 1 bit |

  An identity is realm 14 bits + character id uint64; only the id is returned.
  """

  alias BezgelorProtocol.PacketReader

  @spec read(atom(), binary()) :: {:ok, map()} | {:error, term()}
  def read(opcode, payload), do: do_read(opcode, PacketReader.new(payload))

  defp do_read(op, r) when op in [:client_group_invite, :client_group_request_join] do
    with {:ok, name, r} <- PacketReader.read_wide_string(r),
         {:ok, realm, _r} <- PacketReader.read_wide_string(r) do
      {:ok, %{name: name, realm_name: realm}}
    end
  end

  defp do_read(:client_group_invite_response, r) do
    with {:ok, group_id, r} <- PacketReader.read_uint64(r),
         {:ok, accept, r} <- PacketReader.read_bit(r),
         {:ok, _unk, _r} <- PacketReader.read_uint32(r) do
      {:ok, %{group_id: group_id, accept: accept == 1}}
    end
  end

  defp do_read(:client_group_request_join_response, r) do
    with {:ok, group_id, r} <- PacketReader.read_uint64(r),
         {:ok, accept, r} <- PacketReader.read_bit(r),
         {:ok, name, _r} <- PacketReader.read_wide_string(r) do
      {:ok, %{group_id: group_id, accept: accept == 1, name: name}}
    end
  end

  defp do_read(:client_group_leave, r) do
    with {:ok, group_id, r} <- PacketReader.read_uint64(r),
         {:ok, disband, _r} <- PacketReader.read_bit(r) do
      {:ok, %{group_id: group_id, disband: disband == 1}}
    end
  end

  defp do_read(op, r) when op in [:client_group_kick, :client_group_promote] do
    with {:ok, group_id, r} <- PacketReader.read_uint64(r),
         {:ok, target, _r} <- read_identity(r) do
      {:ok, %{group_id: group_id, target: target}}
    end
  end

  defp do_read(:client_group_set_role, r) do
    with {:ok, group_id, r} <- PacketReader.read_uint64(r),
         {:ok, target, r} <- read_identity(r),
         {:ok, current, r} <- PacketReader.read_uint32(r),
         {:ok, changed, _r} <- PacketReader.read_uint32(r) do
      {:ok, %{group_id: group_id, target: target, current_flags: current, changed_flag: changed}}
    end
  end

  defp do_read(:client_group_flags_changed, r) do
    with {:ok, group_id, r} <- PacketReader.read_uint64(r),
         {:ok, flags, _r} <- PacketReader.read_uint32(r) do
      {:ok, %{group_id: group_id, flags: flags}}
    end
  end

  defp do_read(:client_group_loot_rules_change, r) do
    with {:ok, group_id, r} <- PacketReader.read_uint64(r),
         {:ok, rule, r} <- PacketReader.read_bits(r, 3),
         {:ok, threshold_rule, r} <- PacketReader.read_bits(r, 3),
         {:ok, threshold, r} <- PacketReader.read_bits(r, 4),
         {:ok, harvest, _r} <- PacketReader.read_bits(r, 2) do
      {:ok,
       %{
         group_id: group_id,
         loot_rule: rule,
         loot_rule_threshold: threshold_rule,
         loot_threshold: threshold,
         harvest_rule: harvest
       }}
    end
  end

  defp do_read(:client_group_send_ready_check, r) do
    with {:ok, group_id, r} <- PacketReader.read_uint64(r),
         {:ok, message, _r} <- PacketReader.read_wide_string(r) do
      {:ok, %{group_id: group_id, message: message}}
    end
  end

  defp do_read(:client_group_mark_unit, r) do
    with {:ok, marker, r} <- PacketReader.read_uint32(r),
         {:ok, unit_id, _r} <- PacketReader.read_uint32(r) do
      {:ok, %{marker: marker, unit_id: unit_id}}
    end
  end

  defp do_read(:client_quest_share, r) do
    with {:ok, quest_id, _r} <- PacketReader.read_bits(r, 15), do: {:ok, %{quest_id: quest_id}}
  end

  defp do_read(:client_quest_share_result, r) do
    with {:ok, quest_id, r} <- PacketReader.read_bits(r, 15),
         {:ok, accept, _r} <- PacketReader.read_bit(r) do
      {:ok, %{quest_id: quest_id, accept: accept == 1}}
    end
  end

  defp do_read(op, _r), do: {:error, {:unknown_group_message, op}}

  defp read_identity(r) do
    with {:ok, _realm, r} <- PacketReader.read_bits(r, 14),
         {:ok, id, r} <- PacketReader.read_uint64(r) do
      {:ok, id, r}
    end
  end
end
