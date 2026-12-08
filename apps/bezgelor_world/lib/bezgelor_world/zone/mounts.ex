defmodule BezgelorWorld.Zone.Mounts do
  @moduledoc """
  A player's mount in a zone instance, ported from NexusForever's
  `SpellHandler.HandleEffectSummonMount`, `MountEntity`, `VehicleEntity`
  (PassengerAdd / PassengerRemove, shared with taxis in
  `BezgelorWorld.Zone.Vehicles`) and `Player.Dismount`.

  The zone keeps the mount in the pilot's player info (`info.mount`); these
  functions build it and the packets, which the instance sends. Outbound items
  are `{:player, packet}` (the pilot), `{:all, packet}` (everyone in the zone,
  the pilot included) and `{:others, packet}` (everyone but the pilot); players
  see each other zone-wide, so NexusForever's "visible" is the zone here.

  Summoning (SummonMount effect: dataBits00 Creature2, dataBits01 UnitVehicle
  (else the creature's), dataBits04 the pilot's ItemDisplay, used by
  hoverboards):

    1. the mount appears at the pilot (ServerEntityCreate, entity type 7, no
       faction yet, UseDefaultBirthSequence);
    2. the pilot boards it (NexusForever delays this a world tick so the mount
       exists at the client; our packets arrive in order):
       ServerPathScientistUnitScanParameters, ServerInteractionChange and
       Server089B to the pilot, ServerVehiclePassengerAdd to everyone,
       ServerMovementControl for the mount to the pilot (it now moves the
       mount), ServerEntityFaction (the pilot's) for the mount to everyone,
       and the pilot's entity commands to everyone: SetPlatform(mount) with
       its position and rotation reset (now relative to the mount).

  Dismounting follows a taxi's landing (`Zone.TaxiVehicle.land/1`): the
  pilot's commands off the mount to everyone, its own client included (no
  platform, the default state and movement, standing where the mount was),
  ServerVehiclePassengerRemove, ServerMovementControl back to the pilot, then
  the mount's ServerEntityDestroy: off the platform before the platform goes
  (`Zone.Vehicles`). Sent to the others only, the pilot's own client was still
  on the mount when it went, and the pilot faded out with it until it moved.

  While mounted the client moves the mount (ClientEntityCommand, relayed as the
  mount's movement); the pilot's position follows it.
  """

  alias BezgelorData.Store
  alias BezgelorProtocol.TaxiFlight

  alias BezgelorProtocol.Packets.World.{
    ServerCombatLog,
    ServerEntityCommand,
    ServerEntityCreate,
    ServerEntityFaction,
    ServerMovementControl,
    ServerMovementControlRemove
  }

  alias BezgelorWorld.Zone.Vehicles

  # VehicleSeatType.Pilot, seat 0.
  @pilot 0

  # NexusForever MountEntity: UnitVehicle 411 is a hoverboard.
  @hoverboard_vehicle 411
  # ItemSlot.Mount: the pilot's hoverboard visual.
  @item_slot_mount 65

  # SummonMount also casts the riding skill and mount sprint (NexusForever
  # "FIXME: also cast"): UnitPropertyModifier effects on MountSpeedMultiplier.
  @riding_spells [52539, 80530]
  @mount_speed_multiplier 191

  @combat_result_hit 2

  @type mount :: %{
          guid: non_neg_integer(),
          owner: non_neg_integer(),
          spell4_id: non_neg_integer(),
          creature_id: non_neg_integer(),
          vehicle_id: non_neg_integer(),
          item_display_id: non_neg_integer(),
          display_info: non_neg_integer(),
          position: {float(), float(), float()},
          rotation: {float(), float(), float()},
          faction: non_neg_integer()
        }

  @type outbound :: [{:player | :all | :others, struct()}]

  @doc """
  Spells cast on the pilot when its mount is summoned (NexusForever): the riding skill and mount
  sprint, and the Riding Skill passives the character learned (`learned`, Spell4 ids an AddSpell
  taught it: the Advanced and Expert Riding Licenses' 75441 and 75442) that modify the
  MountSpeedMultiplier.
  """
  def riding_spells(learned \\ []),
    do: @riding_spells ++ Enum.filter(learned, &mount_speed_spell?/1)

  @doc "Is `spell4_id` a spell whose UnitPropertyModifier changes the MountSpeedMultiplier (191)?"
  def mount_speed_spell?(spell4_id) do
    Enum.any?(
      Store.get_spell4_effects(spell4_id),
      &(Map.get(&1, :effectType) == 0x0B and Map.get(&1, :dataBits00) == @mount_speed_multiplier)
    )
  end

  @doc "The MountSpeedMultiplier property the riding spells modify."
  def mount_speed_property, do: @mount_speed_multiplier

  @doc """
  A new mount for `player` (`%{guid, position, rotation, faction}`) from a
  SummonMount effect (`%{spell4_id, creature_id, vehicle_id, item_display_id}`),
  and the packets that summon it and seat the pilot.
  """
  @spec summon(map(), map(), non_neg_integer()) :: {mount(), outbound()}
  def summon(player, effect, mount_guid) do
    creature =
      case Store.get_mount_creature(effect.creature_id) do
        {:ok, c} -> c
        :error -> %{}
      end

    vehicle_id =
      case Map.get(effect, :vehicle_id, 0) do
        id when is_integer(id) and id > 0 -> id
        _ -> Map.get(creature, :unitVehicleId, 0)
      end

    mount = %{
      guid: mount_guid,
      owner: player.guid,
      spell4_id: effect.spell4_id,
      creature_id: effect.creature_id,
      vehicle_id: vehicle_id,
      item_display_id: Map.get(effect, :item_display_id) || 0,
      display_info: Map.get(creature, :displayInfo, 0),
      position: player.position,
      rotation: player.rotation || {0.0, 0.0, 0.0},
      faction: player.faction
    }

    # Created before the pilot boards: no faction, no passengers.
    create = create_packet(%{mount | faction: 0}, [], 0x01)

    {mount, [{:all, create} | board(mount)]}
  end

  # NexusForever VehicleEntity.PassengerAdd for the pilot (Zone.Vehicles), with
  # the pilot's movement control of the mount and its faction.
  defp board(mount) do
    Vehicles.board(mount.guid, mount.owner, @pilot, 0, [
      {:player, %ServerMovementControl{ticket: 1, immediate: true, unit_id: mount.guid}},
      {:all, %ServerEntityFaction{unit_id: mount.guid, faction: mount.faction}}
    ])
  end

  # The pilot's entity commands while it rides: on the mount.
  defp on_mount_command(mount), do: Vehicles.on_vehicle_command(mount.guid, mount.owner)

  @doc """
  The packets that take the pilot off `mount` and remove it (NexusForever
  VehicleEntity.PassengerRemove: the last passenger leaving removes the
  vehicle). With `dismounted_by_damage: true`, a CombatLogMount (dismounted)
  entry tells everyone.

  With `control_back: false` the pilot is not given its own unit to move: a
  taxi flight has taken movement control (TaxiFlight's
  ServerMovementControlRemove) and seats the player next. A client that moves
  its unit ignores the server's SetPlatform onto the taxi, so the taxi would
  fly off without it. That earlier ServerMovementControlRemove reached the
  mount, the unit the client moved then: the client clears the "control
  granted" flag (+0xd54) of its controlled unit only (WildStar64 0x14057a790).
  The mount's destroy makes the pilot's own unit the controlled one again
  (0x1403d965e) with its flag still set from before the ride, and the check
  the client runs after each server command for a unit (0x1405b9140) then
  takes control of it by itself. So a second ServerMovementControlRemove
  follows the destroy, for the pilot's own unit now.
  """
  @spec dismount(mount(), keyword()) :: outbound()
  def dismount(mount, opts \\ []) do
    player = mount.owner

    log =
      if Keyword.get(opts, :dismounted_by_damage, false),
        do: [{:all, combat_log(mount, true)}],
        else: []

    {control, control_taken} =
      if Keyword.get(opts, :control_back, true),
        do:
          {[{:player, %ServerMovementControl{ticket: 1, immediate: true, unit_id: player}}], []},
        else: {[], [{:player, %ServerMovementControlRemove{}}]}

    off_platform =
      {:all,
       %ServerEntityCommand{
         guid: player,
         time: BezgelorCore.EntityClock.now(),
         server_controlled: true,
         commands: TaxiFlight.off_vehicle_commands(mount.position, mount.rotation)
       }}

    Vehicles.off_vehicle(mount.guid, player, off_platform) ++
      control ++ [Vehicles.destroy(mount.guid)] ++ control_taken ++ log
  end

  @doc """
  The packets for a player who arrives while `mount` is out: the mount with its
  pilot (NexusForever's create for a later viewer: Immediate, the pilot's
  faction, the passenger list).
  """
  @spec introduce(mount()) :: [struct()]
  def introduce(mount) do
    [
      create_packet(mount, [%{seat_type: @pilot, seat_position: 0, unit_id: mount.owner}], 0x02),
      # The pilot's own commands (NexusForever's create for the pilot carries
      # them): on the mount.
      on_mount_command(mount)
    ]
  end

  @doc "The mount moved with its pilot."
  @spec moved(mount(), tuple(), tuple() | nil) :: mount()
  def moved(mount, position, rotation),
    do: %{mount | position: position, rotation: rotation || mount.rotation}

  @doc """
  The pilot's item visual while riding, if the effect names one (NexusForever
  MountEntity.PilotDisplayInfo in ItemSlot.Mount: the board of a hoverboard,
  UnitVehicle #{@hoverboard_vehicle}).
  """
  @spec pilot_visual(mount() | nil) :: {non_neg_integer(), non_neg_integer(), 0, 0} | nil
  def pilot_visual(%{item_display_id: display}) when is_integer(display) and display > 0,
    do: {@item_slot_mount, display, 0, 0}

  def pilot_visual(_mount), do: nil

  @doc """
  The riding spells' MountSpeedMultiplier modifiers, as auras the player's
  properties include while mounted (NexusForever applies them for good: its
  modifier removal is a TODO).
  """
  @spec speed_auras(mount() | nil, [non_neg_integer()]) :: [map()]
  def speed_auras(mount, learned \\ [])
  def speed_auras(nil, _learned), do: []

  def speed_auras(_mount, learned) do
    for spell4_id <- riding_spells(learned),
        effect <- Store.get_spell4_effects(spell4_id),
        Map.get(effect, :effectType) == 0x0B,
        do: %{
          spell4_id: spell4_id,
          modifier: BezgelorWorld.Spell.PropertyModifiers.from_effect(effect)
        }
  end

  defp combat_log(mount, dismounted) do
    %ServerCombatLog{
      entry:
        {:mount,
         %{
           dismounted: dismounted,
           cast_data: %{
             caster_id: mount.owner,
             target_id: mount.owner,
             spell4_id: mount.spell4_id,
             combat_result: @combat_result_hit
           }
         }}
    }
  end

  defp create_packet(mount, passengers, flags) do
    ServerEntityCreate.mount(%{
      guid: mount.guid,
      creature_id: mount.creature_id,
      vehicle_id: mount.vehicle_id,
      owner_id: mount.owner,
      display_info: mount.display_info,
      position: mount.position,
      rotation: mount.rotation,
      passengers: passengers,
      faction: mount.faction,
      create_flags: flags
    })
  end
end
