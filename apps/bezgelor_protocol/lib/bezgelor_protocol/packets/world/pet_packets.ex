# Vanity pet and pet flair packets (NexusForever layouts, bit-packed with no
# alignment; widths from the client's own functions, see
# docs/community/protocol/families/pets.md and
# test/client_oracle/appearance_packets_test.exs). The Lua side is the VanityPets
# and MountCustomization addons (CollectiblesLib, PetCustomizationLib).

defmodule BezgelorProtocol.Packets.World.PetCustomisationEntry do
  @moduledoc false
  # One pet customisation: PetType 2 bits, PetObjectId u32, PetName (wide string),
  # four flair ids (u32 each).
  alias BezgelorProtocol.PacketWriter

  def write(writer, pet) do
    flairs = Enum.take(Map.get(pet, :flairs, []) ++ [0, 0, 0, 0], 4)

    writer =
      writer
      |> PacketWriter.write_bits(pet.type, 2)
      |> PacketWriter.write_bits(pet.object_id, 32)
      |> PacketWriter.write_wide_string(Map.get(pet, :name) || "")

    Enum.reduce(flairs, writer, &PacketWriter.write_bits(&2, &1, 32))
  end
end

defmodule BezgelorProtocol.Packets.World.ServerPetCustomisationList do
  @moduledoc """
  ServerPetCustomisationList (0x012E), at world entry: the unlocked pet flair as
  a 512-bit set (64 bytes; flair `unlockBitIndex` n is bit 7 - n mod 8 of byte
  n div 8, NexusForever's MostSignificantBit order), then the customisations
  (count u32 and `%{type, object_id, name, flairs}` each).
  """
  @behaviour BezgelorProtocol.Packet.Writable

  import Bitwise

  alias BezgelorProtocol.PacketWriter
  alias BezgelorProtocol.Packets.World.PetCustomisationEntry

  defstruct unlocked_bits: [], customisations: []

  @impl true
  def opcode, do: :server_pet_customisation_list

  @impl true
  def write(%__MODULE__{} = p, writer) do
    writer = writer |> PacketWriter.write_bytes_bits(bitset(p.unlocked_bits)) |> PacketWriter.write_bits(length(p.customisations), 32)
    {:ok, Enum.reduce(p.customisations, writer, &PetCustomisationEntry.write(&2, &1))}
  end

  @doc "The 64-byte flair set with these bit indexes set."
  @spec bitset([non_neg_integer()]) :: binary()
  def bitset(indexes) do
    bytes =
      Enum.reduce(indexes, %{}, fn index, acc ->
        if index in 0..511 do
          Map.update(acc, div(index, 8), 1 <<< (7 - rem(index, 8)), &(&1 ||| 1 <<< (7 - rem(index, 8))))
        else
          acc
        end
      end)

    for i <- 0..63, into: <<>>, do: <<Map.get(bytes, i, 0)>>
  end
end

defmodule BezgelorProtocol.Packets.World.ServerPetCustomisation do
  @moduledoc "ServerPetCustomisation (0x012F): one pet's customisation changed (name or flair)."
  @behaviour BezgelorProtocol.Packet.Writable

  alias BezgelorProtocol.Packets.World.PetCustomisationEntry

  defstruct pet: nil

  @impl true
  def opcode, do: :server_pet_customisation

  @impl true
  def write(%__MODULE__{pet: pet}, writer), do: {:ok, PetCustomisationEntry.write(writer, pet)}
end

defmodule BezgelorProtocol.Packets.World.ServerPetCustomisationFailed do
  @moduledoc """
  ServerPetCustomisationFailed (0x068B): `reason` 4 bits (PetCustomizeResult: 1
  NotUnlocked, 2 PetTypeNotSupported, 3 UnknownFlairType, 4 InvalidObject,
  5 InvalidFlair, 6 InvalidSlot, 7 InvalidName), pet type 2 bits, pet unit id
  u32, flair slot index 16 bits, flair id 14 bits.
  """
  @behaviour BezgelorProtocol.Packet.Writable

  alias BezgelorProtocol.PacketWriter

  @reasons %{
    not_unlocked: 1,
    pet_type_not_supported: 2,
    unknown_flair_type: 3,
    invalid_object: 4,
    invalid_flair: 5,
    invalid_slot: 6,
    invalid_name: 7
  }

  defstruct reason: :not_unlocked, type: 0, pet_unit_id: 0, slot: 0, flair_id: 0

  @impl true
  def opcode, do: :server_pet_customisation_failed

  @impl true
  def write(%__MODULE__{} = p, writer) do
    {:ok,
     writer
     |> PacketWriter.write_bits(value(p.reason), 4)
     |> PacketWriter.write_bits(p.type, 2)
     |> PacketWriter.write_bits(p.pet_unit_id, 32)
     |> PacketWriter.write_bits(p.slot, 16)
     |> PacketWriter.write_bits(p.flair_id, 14)}
  end

  @doc "The wire value of a reason atom (or an integer, unchanged)."
  def value(reason) when is_atom(reason), do: Map.fetch!(@reasons, reason)
  def value(reason) when is_integer(reason), do: reason
end

defmodule BezgelorProtocol.Packets.World.ServerUnlockPetFlair do
  @moduledoc "ServerUnlockPetFlair (0x068D): a pet flair (PetFlair id, 14 bits) is unlocked (fires PetFlairUnlocked)."
  @behaviour BezgelorProtocol.Packet.Writable

  alias BezgelorProtocol.PacketWriter

  defstruct pet_flair_id: 0

  @impl true
  def opcode, do: :server_unlock_pet_flair

  @impl true
  def write(%__MODULE__{pet_flair_id: id}, writer), do: {:ok, PacketWriter.write_bits(writer, id, 14)}
end

defmodule BezgelorProtocol.Packets.World.ServerUnlockVanityPet do
  @moduledoc """
  ServerUnlockVanityPet (0x01AE): the player learned a vanity pet; Spell4 id,
  18 bits. (NexusForever sends ServerUnlockMount here, which is wrong: that
  message belongs to mounts.)
  """
  @behaviour BezgelorProtocol.Packet.Writable

  alias BezgelorProtocol.PacketWriter

  defstruct spell4_id: 0

  @impl true
  def opcode, do: :server_unlock_vanity_pet

  @impl true
  def write(%__MODULE__{spell4_id: id}, writer), do: {:ok, PacketWriter.write_bits(writer, id, 18)}
end

defmodule BezgelorProtocol.Packets.World.ServerPetClearFlair do
  @moduledoc "ServerPetClearFlair (0x023B): no payload."
  @behaviour BezgelorProtocol.Packet.Writable

  defstruct []

  @impl true
  def opcode, do: :server_pet_clear_flair

  @impl true
  def write(%__MODULE__{}, writer), do: {:ok, writer}
end

defmodule BezgelorProtocol.Packets.World.ClientPet do
  @moduledoc """
  Readers for the client's vanity pet and pet flair messages (its pack
  functions; `docs/community/protocol/families/pets.md`). `read(opcode, payload)`
  returns `{:ok, map}`.

  | Opcode | Message | Fields |
  |---|---|---|
  | 0x07ED | ClientPetCustomisation | pet type 2 bits, object id u32, flair slot index 16 bits, flair id 14 bits |
  | 0x068C | ClientPathScientistSetScannerName | pet type 2 bits, object id u32, name (wide string) |
  | 0x082F | ClientSummonVanityPet | Spell4Base id 18 bits |
  | 0x068E | ClientPetSetStance | pet unit id u32 (0: every pet), stance 5 bits (one bit per stance, `Zone.Pets`) |
  | 0x068A | ClientPetCommand | bar slot u32, button index u32 (shortcut type 11) |
  | 0x0073 | ClientPetBarCommand | bar slot u32, button index u32 (shortcut type 12) |

  The class pet messages' layouts are the client's pack functions (0x1400898b0 and
  0x14007ec70, run by the oracle). A pet command button names its place on a shown bar; the
  command is that button's object in the bar's ActionBarShortcutSet (`Zone.Pets`).
  `Pet_SetStance(unit, stance)` sends ClientPetSetStance.
  """

  alias BezgelorProtocol.PacketReader

  @spec read(atom(), binary()) :: {:ok, map()} | {:error, term()}
  def read(opcode, payload), do: do_read(opcode, PacketReader.new(payload))

  defp do_read(:client_pet_customisation, r) do
    with {:ok, type, r} <- PacketReader.read_bits(r, 2),
         {:ok, object_id, r} <- PacketReader.read_bits(r, 32),
         {:ok, slot, r} <- PacketReader.read_bits(r, 16),
         {:ok, flair_id, _r} <- PacketReader.read_bits(r, 14),
         do: {:ok, %{type: type, object_id: object_id, slot: slot, flair_id: flair_id}}
  end

  defp do_read(:client_path_scientist_set_scanner_name, r) do
    with {:ok, type, r} <- PacketReader.read_bits(r, 2),
         {:ok, object_id, r} <- PacketReader.read_bits(r, 32),
         {:ok, name, _r} <- PacketReader.read_wide_string(r),
         do: {:ok, %{type: type, object_id: object_id, name: name}}
  end

  defp do_read(:client_summon_vanity_pet, r) do
    with {:ok, spell4_base_id, _r} <- PacketReader.read_bits(r, 18),
         do: {:ok, %{spell4_base_id: spell4_base_id}}
  end

  defp do_read(:client_pet_set_stance, r) do
    with {:ok, pet_unit_id, r} <- PacketReader.read_bits(r, 32),
         {:ok, stance, _r} <- PacketReader.read_bits(r, 5),
         do: {:ok, %{pet_unit_id: pet_unit_id, stance: stance}}
  end

  defp do_read(opcode, r) when opcode in [:client_pet_command, :client_pet_bar_command] do
    with {:ok, bar, r} <- PacketReader.read_bits(r, 32),
         {:ok, button, _r} <- PacketReader.read_bits(r, 32),
         do: {:ok, %{bar: bar, button: button}}
  end

  defp do_read(opcode, _r), do: {:error, {:unknown_pet_message, opcode}}
end

defmodule BezgelorProtocol.Packets.World.ServerPetStanceChanged do
  @moduledoc """
  ServerPetStanceChanged (0x068F): a class pet's stance (one bit per stance, `Zone.Pets`), the
  answer to ClientPetSetStance. Pet unit id u32, stance 5 bits (37 bits, the client's
  unpack function 0x14008ce80).
  """
  @behaviour BezgelorProtocol.Packet.Writable

  alias BezgelorProtocol.PacketWriter

  defstruct pet_unit_id: 0, stance: 0

  @impl true
  def opcode, do: :server_pet_stance_changed

  @impl true
  def write(%__MODULE__{} = p, writer),
    do:
      {:ok,
       writer
       |> PacketWriter.write_bits(p.pet_unit_id, 32)
       |> PacketWriter.write_bits(p.stance, 5)}
end
