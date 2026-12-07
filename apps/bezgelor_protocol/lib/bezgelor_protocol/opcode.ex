defmodule BezgelorProtocol.Opcode do
  @moduledoc """
  WildStar game message opcodes.

  ## Overview

  Opcodes are 16-bit identifiers for packet types. Values come from
  `BezgelorProtocol.Opcode.Table`, which is generated from NexusForever's
  `GameMessageOpcode` enum by `tools/gen_opcodes.py`. Never hand-edit opcode
  values; regenerate the table instead.

  Canonical atoms are the snake_cased NexusForever names
  (`ServerSpellStart` -> `:server_spell_start`). A small set of legacy atom
  names used by existing packet modules are accepted as aliases.

  Atoms that are neither canonical nor aliases are unknown: `fetch/1`
  returns `:error` and `to_integer/1` raises.

  ## Usage

      iex> Opcode.to_integer(:server_hello)
      3

      iex> Opcode.from_integer(0x0003)
      {:ok, :server_hello}
  """

  alias BezgelorProtocol.Opcode.Table

  # Legacy atom => canonical atom. Only names whose value already matched
  # NexusForever and whose packet is the same message belong here.
  @aliases %{
    client_state: :state,
    client_hello_auth_realm: :client_hello_auth,
    server_auth_accepted_realm: :server_auth_accepted,
    server_auth_denied_realm: :server_auth_denied,
    server_reward_property_set: :server_premium_rewards,
    server_account_currency_set: :server_account_currencies,
    client_unknown_0x0269: :client_credd_exchange_info_request,
    client_unknown_0x07CC: :client_reward_rotations_request_update,
    client_unknown_0x00D5: :client_combat_options,
    client_unknown_0x0635: :server0635,
    server_world_enter: :server_change_world,
    server_housing_neighbors: :server_housing_neighbours,
    server_achievement_list: :server_achievement_init,
    server_quest_list: :server_quest_init,
    server_cinematic_actor_attach: :server_cinematic_camera_attach,
    server_cinematic_transition: :server_cinematic_camera,
    server_cinematic_visual_effect: :server_cinematic_visual_effect_add,
    server_cinematic_transition_duration_set: :server_cinematic_scale_transition,
    server_cinematic_scene: :server_cinematic_flags,
    server_cinematic_actor: :server_cinematic_actor_add,
    server_cinematic_show_animate: :server_cinematic_start
  }

  # Opcodes observed from the client that NexusForever doesn't name: {atom, value, name}.
  @extra [
    {:client_unknown_0x00FB, 0x00FB, "ClientUnknown0x00FB"},
    # Flight-path taxis, from the client (docs/research/2026-10-10-taxis.md):
    # Unit:PurchaseFlightPath's message and the unlocked-node add/clear
    # messages next to ServerFlightPathUpdate (0x0188).
    {:client_purchase_flight_path, 0x00FF, "ClientPurchaseFlightPath"},
    {:server_flight_path_add, 0x0186, "ServerFlightPathAdd"},
    {:server_flight_path_clear, 0x0187, "ServerFlightPathClear"},
    # The taxi's landing sound (UnitVehicle.soundEventIdLanding of the player's taxi).
    {:server_taxi_landing, 0x083A, "ServerTaxiLanding"},
    # Boarding a vehicle unit: the client's "Vehicle" activation (0x14039e260) sends the unit
    # and a seat (BezgelorWorld.Zone.VehicleSeats).
    {:client_vehicle_board, 0x01B0, "ClientVehicleBoard"},
    # The characters an item may still be traded to, and for how long.
    {:server_item_modified, 0x007E, "ServerItemModified"},
    # Services (docs/research/2026-10-11-services.md), from the client's pack and
    # unpack functions: the repair request (Global RepairItemVendor /
    # RepairAllItemsVendor, three u64), its confirmation (RepairItemCompleted),
    # the bind point the player is bound to (sets GameLib.HasBindPoint) and an
    # item's new durability (ItemDurabilityUpdate).
    {:client_repair_items, 0x014C, "ClientRepairItems"},
    {:server_repair_completed, 0x014D, "ServerRepairCompleted"},
    {:server_bind_point, 0x016D, "ServerBindPoint"},
    # A unit's two flag words, sent right after its creation (docs/research/2026-10-21-dead-pose.md).
    {:server_unit_flags, 0x0889, "ServerUnitFlags"},
    {:server_item_durability_update, 0x01A7, "ServerItemDurabilityUpdate"},
    # The inlaid AMPs a character has unlocked (docs/research/2026-10-11-amps.md).
    {:server_unlocked_amps, 0x019C, "ServerUnlockedAmps"},
    # The client's "creature became aware" cue (ServerUnitAware).
    {:server_unit_aware, 0x0879, "ServerUnitAware"},
    # Housing neighbours (docs/research/2026-10-11-housing.md), from the client's
    # senders: HousingLib.NeighborInviteByName (residence identity + name) and
    # NeighborInviteAccept/Decline (1 bit). NexusForever's 0x0511 for the
    # response isn't a client message.
    {:client_housing_neighbour_invite, 0x0512, "ClientHousingNeighbourInvite"},
    {:client_housing_neighbour_invite_response, 0x0513, "ClientHousingNeighbourInviteResponse"},
    # Storefront (docs/research/2026-10-12-storefront.md), named from the shape of
    # the client's functions and the Lua events it raises: the history request
    # (StorefrontLib.RequestHistory), and the store error, purchase result and
    # purchase history messages.
    {:client_storefront_request_history, 0x082E, "ClientStorefrontRequestHistory"},
    {:server_store_error, 0x098A, "ServerStoreError"},
    {:server_store_purchase_offer_result, 0x098C, "ServerStorePurchaseOfferResult"},
    {:server_store_purchase_history, 0x098E, "ServerStorePurchaseHistory"},
    # A unit's stealth state (unit id, 1 bit): the client's handler calls the unit's SetStealth
    # (see Packets.World.ServerUnitStealth).
    {:server_unit_stealth, 0x08F5, "ServerUnitStealth"},
    # A pet command button of a shown bar: the bar's slot and the button's index, two u32 (the
    # client's pack function 0x14007ec70 for both; the shortcut execution, 0x1405c9b90, sends
    # 0x068A for shortcut type 11 and 0x0073 for type 12). The names are ours.
    {:client_pet_command, 0x068A, "ClientPetCommand"},
    {:client_pet_bar_command, 0x0073, "ClientPetBarCommand"}
  ]

  # NexusForever has two names for 0x07DF; prefer the one our code uses.
  @preferred %{0x07DF => :client_realm_select}

  @entries Table.entries() ++ @extra

  @opcode_map Map.new(@entries, fn {atom, value, _} -> {atom, value} end)
  @names Map.new(@entries, fn {atom, _, name} -> {atom, name} end)
  @reverse_map @entries
               |> Enum.reverse()
               |> Map.new(fn {atom, value, _} -> {value, atom} end)
               |> Map.merge(@preferred)

  for {legacy, canonical} <- @aliases do
    unless Map.has_key?(@opcode_map, canonical) do
      raise CompileError, description: "alias #{legacy} -> unknown opcode #{canonical}"
    end
  end

  @type t :: atom()

  @doc "Resolve an alias to its canonical atom. Unknown atoms are returned unchanged."
  @spec canonical(t()) :: t()
  def canonical(opcode) when is_atom(opcode), do: Map.get(@aliases, opcode, opcode)

  @doc "Is this atom a real (NexusForever-known) opcode or alias?"
  @spec known?(t()) :: boolean()
  def known?(opcode) when is_atom(opcode), do: Map.has_key?(@opcode_map, canonical(opcode))

  @doc "Look up the integer value for an opcode atom."
  @spec fetch(t()) :: {:ok, non_neg_integer()} | :error
  def fetch(opcode) when is_atom(opcode), do: Map.fetch(@opcode_map, canonical(opcode))

  @doc "Convert opcode atom to integer value. Raises for unknown opcodes."
  @spec to_integer(t()) :: non_neg_integer()
  def to_integer(opcode) when is_atom(opcode) do
    case fetch(opcode) do
      {:ok, value} ->
        value

      :error ->
        raise ArgumentError, "unknown opcode #{inspect(opcode)} (not in NexusForever table)"
    end
  end

  @doc "Convert integer to canonical opcode atom."
  @spec from_integer(non_neg_integer()) :: {:ok, t()} | {:error, :unknown_opcode}
  def from_integer(value) when is_integer(value) do
    case Map.fetch(@reverse_map, value) do
      {:ok, opcode} -> {:ok, opcode}
      :error -> {:error, :unknown_opcode}
    end
  end

  @doc "Get human-readable name for an opcode atom or integer."
  @spec name(t() | non_neg_integer()) :: String.t()
  def name(opcode) when is_atom(opcode) do
    Map.get(@names, canonical(opcode), Atom.to_string(opcode))
  end

  def name(value) when is_integer(value) do
    case from_integer(value) do
      {:ok, atom} -> name(atom)
      _ -> "Unknown(0x#{value |> Integer.to_string(16) |> String.pad_leading(4, "0")})"
    end
  end

  @doc "List all canonical opcodes."
  @spec all() :: [t()]
  def all, do: Map.keys(@opcode_map)
end
