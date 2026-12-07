# Live events and the SuperMall-in-the-Sky

## The switch

A live event (a holiday) is a row of `apps/bezgelor_data/priv/data/designed_live_events.json`: an id, the client's LiveEvent
and PublicEvent rows, the worlds only it opens, and vendor and store tags (none read yet). Its open-world units are
in `designed_live_event_spawns.json`. `BezgelorWorld.LiveEvents.active?/1` answers whether it is on, and everything of an event
asks it.

| Layer | Set by | Lasts |
|---|---|---|
| Scheduled | `config :bezgelor_world, :live_events`, `LIVE_EVENTS=winterfest` in a release; none by default | the configuration |
| GM override | `/c holiday <id> on`, `off` or `auto` (permission `events.manage`) | until the server restarts |

A change applies at once. The open worlds put up or take down the event's units; players are sent
ServerPublicEventTriggerUiUpdates (also at login); the instances of a closed event's worlds send their players back to
where they came from, and a character that logged out inside one logs in at that place.

## Winterfest

| | |
|---|---|
| Client rows | LiveEvent 14, PublicEvent 671 (the holiday), World 3094 `Map\ProtostarWinterfest` |
| Cities | Papa Phineas (68648, 68652) and the SuperMall Teleporter (68653, 68654) in Illium's Parade Grounds and Thayd's Shindig Hollow, at WorldLocation2 49200 to 49203 |
| The mall | a private expedition for one to five players, level 10 and up (InstancePortal 181), entered by the teleporter, no group finder queue (`instances/protostar-supermall.json`) |
| Way out | the Mall Exit Portal (68926, InstancePortal 182); `/c leave` works too |
| Standing cast | greeter, Papa Phineas' hologram, shoppers, two gather markers: designed positions |

Terrain: `tools/terrain/extract_terrain.py` includes the maps of the events' own worlds. A server needs
`ProtostarWinterfest.bzt` and `.bzz` beside its other terrain files. Upper floors of the mall are partly props, which
the server cannot see.

ColdCash is CurrencyType 9, a character currency capped at the client's 5,000 (`character_currencies.cold_cash`),
sent with the character's money at login and with each change. `/c currency character add coldcash <amount>` grants
it for testing.

Quests: "To the Lofty Outlet" (9829 Dominion, 9830 Exile; level 10, daily) is given and received by Papa Phineas in
the capital. Its first step is entering the Grand Entrance; the second, "see all there is to see", counts at Papa
Phineas' hologram in the mall (designed). It pays 50 ColdCash.

Not built: the mall's events, its vendor, holiday dailies in the cities, city decoration.

## Not Winterfest

The Galactic Shoppers and Galactic Browsers of Thayd (Creature2 47757 to 47770 and 47784 to 47787) are the targets of
the Thayd challenge "Fortune's Advertising" (ClientChallenge 1003, TargetGroup 7992), not holiday units. They stay
in the world all year.
