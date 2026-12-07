# Protocol Deviations from NexusForever

This document tracks intentional differences between Bezgelor and the NexusForever C# implementation.

**Last Updated:** 2026-12-05

---

## Overview

Bezgelor is a WildStar server emulator written in Elixir, ported from NexusForever (C#). While we aim for protocol compatibility with the original WildStar client, there are intentional architectural and implementation differences.

---

## Packet Handling

### Opcode Numbering

The opcode values come from NexusForever. `apps/bezgelor_protocol/lib/bezgelor_protocol/opcode/table.ex` is
generated from its `GameMessageOpcode` enum by `tools/gen_opcodes.py`.
`apps/bezgelor_protocol/lib/bezgelor_protocol/opcode.ex` adds aliases and a few messages, found in the client, that
the generated table lacks.

| Server | Port | Protocol |
|--------|------|----------|
| Auth (STS) | 6600 | STS/1.0 text protocol; it does not use game opcodes |
| Realm | 23115 | Game messages |
| World | 24000 | Game messages |

**Notable Opcodes:**

| Opcode | Hex | NexusForever name | Purpose |
|--------|-----|-------------------|---------|
| server_hello | 0x0003 | ServerHello | Initial server greeting (realm and world) |
| client_hello_auth | 0x0592 | ClientHelloAuth | Realm server login |
| client_hello_realm | 0x058F | ClientHelloRealm | World server login |
| client_encrypted | 0x0244 | ClientEncrypted | Encrypted message wrapper (client to server) |
| client_packed_world | 0x038C | ClientPackedWorld | Unencrypted message wrapper (client to server) |
| server_auth_encrypted | 0x0076 | ServerAuthEncrypted | Encrypted message wrapper (realm server) |
| server_realm_encrypted | 0x03DC | ServerRealmEncrypted | Encrypted message wrapper (world server) |
| client_entity_command | 0x0637 | ClientEntityCommand | Player movement |

### Modified Packet Structures

Where the client reads a message differently from the NexusForever model, Bezgelor follows the client and records the
difference in the packet module. This table gives examples; it is not a complete list.

| Packet | Field | Bezgelor | NexusForever | Recorded in |
|--------|-------|----------|--------------|-------------|
| ServerPathUnlockResult | unlocked path mask | 4 bits | 32 bits | `packets/world/server_path_unlock_result.ex` |
| ServerHousingNeighbourUpdate | result | 3 bits | 7 bits | `packets/world/housing_packets.ex` |

### Handler Registration

**NexusForever:** Handlers are discovered via reflection and registered at compile time.

**Bezgelor:** Handlers are registered at runtime in `BezgelorProtocol.PacketRegistry`. The protocol application's own
handlers are its defaults; the world application adds its handlers at startup with
`BezgelorWorld.HandlerRegistration.register_all/0`. This decouples the protocol layer from the world layer.

---

## Authentication

### SRP6 Implementation

Both implementations use WildStar's SRP6 variant with these parameters:

| Parameter | Value |
|-----------|-------|
| Prime (N) | 1024-bit safe prime |
| Generator (g) | 2 |
| Hash | SHA256 |

**Key Differences:**

| Aspect | NexusForever | Bezgelor | Notes |
|--------|--------------|----------|-------|
| Language | C# BigInteger | Elixir :crypto | Functionally equivalent |
| Byte ordering | Manual handling | :binary module | Elixir-native approach |
| Handshake state | In-memory | Held by the STS connection process | One process per connection |

**Implementation:** `apps/bezgelor_crypto/lib/bezgelor_crypto/srp6.ex`

### Session Key Handling

**NexusForever:** Session keys stored in session manager with no TTL.

**Bezgelor:** Tokens and session keys are stored on the account row in the database:

* The STS server stores a game token. The realm server accepts it once, within 120 seconds by default
  (`config :bezgelor_db, :game_token_ttl_seconds`).
* The realm server issues a 16 byte session key and stores it with its creation time. The world server refuses a key
  older than 30 minutes and clears it.

**Implementation:** `apps/bezgelor_db/lib/bezgelor_db/accounts.ex`

### Packet Encryption

The XOR-based packet cipher is implemented identically to NexusForever:

| Aspect | Value |
|--------|-------|
| Key size | 1024-bit (128 bytes) |
| Multiplier | 0xAA7F8EA9 |
| Initial value | 0x718DA9074F2DEB91 |
| Client build | 16042 (default of `config :bezgelor_crypto, :client_build`) |

**Implementation:** `apps/bezgelor_crypto/lib/bezgelor_crypto/packet_crypt.ex`

---

## Game Logic Differences

### Combat Calculations

Spell damage is ported from NexusForever's `DamageCalculator`, with deliberate differences in the rating formula,
physical mitigation, critical severity and several defensive and offensive stats. Each is listed with its reason in the
module documentation.

**Implementation:** `apps/bezgelor_world/lib/bezgelor_world/spell/damage_calculator.ex`

### Entity Management

**NexusForever:** Single-threaded entity management in world server.

**Bezgelor:** Multi-process architecture:
- One GenServer per zone instance
- The zone instance owns its creatures and their AI state
- Spatial grid for O(k) range queries vs O(n)

### Buff Management

**NexusForever:** Central buff manager.

**Bezgelor:** No central buff manager:
- Each unit's auras are held by its zone instance, for players and creatures alike
- `BezgelorWorld.Spell.Auras` holds the shared rules as pure functions

---

## Architectural Differences

### Process Model

| Aspect | NexusForever | Bezgelor |
|--------|--------------|----------|
| Concurrency | Thread pool | Actor model (OTP) |
| State isolation | Shared state + locks | Message passing |
| Fault tolerance | Manual | Supervision trees |
| Connection handling | Thread per connection | Process per connection |

### Data Storage

| Data Type | NexusForever | Bezgelor |
|-----------|--------------|----------|
| Static game data | In-memory dictionaries | ETS tables |
| Player state | Database + cache | Database + GenServer |
| Session state | Session manager | ETS + GenServer |

### Database Access

| Aspect | NexusForever | Bezgelor |
|--------|--------------|----------|
| ORM | Entity Framework | Ecto |
| Queries | LINQ | Ecto.Query |
| Transactions | Manual | Repo.transaction |
| Connection pooling | ADO.NET | DBConnection |

---

## Known Incompatibilities

### Client Version Support

| Client Version | Build | Status |
|----------------|-------|--------|
| Final NA/EU | 16042 | Primary target |
| Korean | Various | Untested |
| China | Various | Untested |

### Features Requiring Client Patches

None currently known. The emulator targets unmodified retail client.

---

## Verification Status

Items verified against original client:

- [x] Basic authentication flow (SRP6)
- [x] Packet encryption/decryption
- [x] Character creation/selection
- [x] World entry
- [x] Movement synchronization
- [x] Chat messaging
- [x] Spell casting
- [ ] Complex combat scenarios
- [ ] Housing system
- [ ] Dungeon instances
- [ ] PvP systems
- [ ] Warplots

Items requiring further verification:

| Feature | Status | Notes |
|---------|--------|-------|
| Encrypted packet inner dispatch | Implemented | Needs client testing |
| Entity interpolation | Basic | May need tuning |
| Spell telegraph sync | Partial | Client-specific timing |
| Guild bank | Implemented | Untested |
| Mail attachments | Implemented | Untested |

---

## Contributing

When implementing new features:

1. Reference NexusForever source for packet structures
2. Test against actual WildStar client
3. Document any intentional deviations here
4. Note incompatibilities or workarounds

### Adding a Deviation Entry

```markdown
### Feature Name

**NexusForever:** [describe C# implementation]

**Bezgelor:** [describe Elixir implementation]

**Reason:** [why the deviation exists]

**Impact:** [client compatibility notes]
```

---

## References

- [NexusForever GitHub](https://github.com/NexusForever/NexusForever)
- [WildStar Protocol Documentation](https://github.com/NexusForever/NexusForever/wiki)
- [SRP6 RFC 2945](https://tools.ietf.org/html/rfc2945)
