# WildStar client protocol reference

*A Bezgelor community resource.* Bezgelor is a WildStar server emulator written in Elixir. While building
it we needed a protocol reference we could check, so we derived one from the retail client and are
publishing it for everyone working on WildStar emulation: NexusForever, Bezgelor, and whatever comes next.

**Built on NexusForever.** This work stands on the years the
[NexusForever](https://github.com/NexusForever/NexusForever) project spent mapping WildStar's network
protocol. Their message models, opcode names and field semantics made it possible: nearly every name in
these pages is theirs, and their models line up with the client's layouts exactly for 771 of the
914 message directions we compared. Without them we would have had nothing to compare the
client against. We are grateful for that work, and this reference is meant as a thank-you and a
companion to it, not a replacement.

This reference describes the wire layout of all **1132 game messages** the retail client
registers (766 server→client, 401 client→server, 35 of them registered in both
directions). For each message it gives every field in wire order, with its width in bits, how arrays,
optional blocks and unions are encoded, and which earlier field controls them. Field names come from
NexusForever where its models line up with the client. 938 messages have a name;
194 do not, and they are documented anyway, with hints.

- [Message index](index.md): every message by family, with direction and confidence.
- Family pages in [families/](families/): field tables and structure pseudocode.
- [Shared structures](structs.md): nested structures referenced from the field tables.
- [Layout notes](layout-notes.md): the places where the client's layouts differ from NexusForever's
  current models, offered back in case they are useful.
- [Unnamed messages](unknown-messages.md): the 194 ids nobody has named yet, with layouts and hints.
- [messages.json](messages.json): everything above in machine-readable form, for code generators.

Generated 2026-10-11.

## Provenance

The layouts are **derived from the client's own message serializers**. WildStar registers each message
id with a size function, a writer (pack) for messages it sends, and a reader (unpack) for messages it
receives (client build 16042, `WildStar64.exe`). A generator decompiled each of those functions, plus
every function they call to (de)serialize nested structures, and turned them into field lists: the order
of the bit-stream reads or writes, the width of each, the loops and the field that bounds them, the
pointer tables that select union cases and the field that indexes them.

Each extracted layout was then **checked against the client itself**: the client's own reader or writer
was run under a CPU emulator (Unicorn), fed data shaped exactly as the layout predicts, and required to
read or write that sequence and nothing else. More on this under [Verification](#verification).

Names are joined from [NexusForever](https://github.com/NexusForever/NexusForever)'s message models by
aligning their `Write`/`Read` methods with the client layout. Where NexusForever's widths or structure
differ from what the client's serializer does, the layout shown here is the client's, because that is
the side we could verify mechanically, and the difference is recorded in
[layout-notes.md](layout-notes.md) in case it is useful to NexusForever and others.

**No client code or data is included here.** These pages contain only facts about the wire format
(field order, widths, encodings) and the names the community has already given those fields. No
decompiled code, disassembly, binary excerpts or game data tables are reproduced.

## Conventions

### Bit packing

A message payload is a **bit stream**. Fields are written one after another with **no padding or
alignment between them**: a 3-bit field is followed immediately by the next field's first bit, even in
the middle of a byte. Within the stream:

- Bits fill each byte from the **least significant bit** (bit 0) to the most significant (bit 7), then
  continue in the next byte.
- A value of *N* bits is written **least significant bit first**. So multi-byte values come out
  little-endian, and an 8-, 16-, 32- or 64-bit value that happens to start on a byte boundary is plain
  little-endian bytes.
- The last byte is padded with zero bits. Nothing else is padded unless a table says *aligned* or
  *(align)*. Only the encrypted/packed wrapper messages do that.

Worked example: a 3-bit value 5, a 14-bit value 0x1234, then the wide string `"Hi"`:

| Bits (stream position) | Field | Value | Bits, LSB first |
|---|---|---|---|
| 0-2 | 3-bit field | 5 | `1 0 1` |
| 3-16 | 14-bit field | 0x1234 | `0 0 1 0 1 1 0 0 0 1 0 0 1 0` |
| 17 | string "extended length" flag | 0 | `0` |
| 18-24 | string length, 7 bits | 2 | `0 1 0 0 0 0 0` |
| 25-40 | `'H'`, 16 bits | 0x0048 | `0 0 0 1 0 0 1 0 0 0 0 0 0 0 0 0` |
| 41-56 | `'i'`, 16 bits | 0x0069 | `1 0 0 1 0 1 1 0 0 0 0 0 0 0 0 0` |
| 57-63 | padding | 0 | |

Resulting bytes: `a5 91 08 90 00 d2 00 00`. For example, byte 0 holds stream bits 0-7 = `1 0 1 | 0 0 1 0 1`
(bit 0 first), which is `0b10100101` = `0xa5`.

### Encodings

| Type (in the tables) | Bits | Encoding |
|---|---|---|
| `uint` | as given | Unsigned integer, the given number of bits. Signed values are sent as their two's-complement bits truncated to the width. The client's in-memory type is kept in `messages.json` (`client_type`). |
| `bool` | 1 | Client→server only: the client sends `value != 0` as one bit. |
| `float` | 32 | IEEE-754 single precision, as a 32-bit value. |
| `wstring` | 1+7/15+16·n | One flag bit; if 0 the length *n* follows in 7 bits, if 1 in 15 bits; then *n* UTF-16LE code units of 16 bits each. No terminator. |
| `string` | 1+7/15+8·n | Same as `wstring` with 8-bit characters. |
| `wstring_z` | 16+16·(n+1) | Client→server only: a 16-bit count that **includes** a terminating NUL, then that many 16-bit units, the last being 0. (NexusForever: `WriteStringFixed`/`ReadWideStringFixed`.) |
| `bytes` | 8·n | *n* raw bytes, still bit-packed (each byte is 8 bits at the current bit position). An array of integers read as raw bytes has the same wire format as the integers written one by one. |
| `bytes (aligned)` | 0-7 + 8·n | The stream first skips to the next byte boundary, then copies *n* bytes. |
| `array` | var | The element fields repeated *count* times. *count* is an earlier field (named in the Notes column) or a constant. A count field is just a `uint` of the given width: its width limits the array length. |
| `union` | var | One of several layouts, chosen by the value of an earlier field (the *discriminant*). The cases are listed under the table. A value with no case is rejected by the client. |
| `optional` | var | A block present only when an earlier field passes the test given (for example `!= 0`), with an *otherwise* block in some cases. |
| struct link | var or fixed | A nested structure from [structs.md](structs.md), written inline. There is no length prefix or alignment. |

Packed (16-bit) floats and the like have no separate primitive in the client's serializer: they are
plain `uint` fields that game code converts.

## Framing and encryption

This reference covers message *payloads*. The framing around them is documented in NexusForever
(`NexusForever.Network/Packet`, `GameSession`) and Bezgelor (`BezgelorProtocol.Framing`,
`BezgelorCrypto.PacketCrypt`). In brief:

- **TCP frame:** `u32 size` (little-endian; counts the whole frame including this 6-byte header),
  `u16 opcode` (the message id), then the payload bit stream, which starts on a byte boundary and is
  zero-padded to a whole byte.
- **Encrypted wrappers:** after the handshake, most traffic travels inside wrapper messages:
  `ServerAuthEncrypted` (0x0076, from the auth/realm server), `ServerRealmEncrypted` (0x03DC, from the
  world server), `ClientEncrypted` (0x0244), and the unencrypted `ClientPacked` (0x025C) and
  `ClientPackedWorld` (0x038C, which has a 5-bit value first). Their payload is **byte-aligned**: a
  `u32` length that counts itself (so payload = length − 4 bytes) followed by the data. Once decrypted,
  the data is again `u16 opcode` + payload bit stream. The client actually reads the length by peeking
  it and copying the whole length-prefixed buffer; the wire result is the same.
- **Network messages:** ids 0x0000 (ping), 0x0001 (pong) and 0x0002 belong to the
  client's network layer, not the game message table, and are not in this reference. They always
  travel bare, never inside a wrapper, on the realm and the world connection. The ping and the pong
  carry one byte, a number below 20; the server answers each ping at once with a pong carrying the
  same number. The client sends its next ping only after that pong, at most every 500 ms, and
  measures its round-trip time from it.
- **Cipher:** a custom stream cipher keyed from the client build (auth/realm) or the session key
  (world). See NexusForever's `PacketEncryption` or Bezgelor's `BezgelorCrypto.PacketCrypt`.

## Reading the tables

Each message section gives a table per direction:

| Column | Meaning |
|---|---|
| `#` | Field index in wire order. Nested items are numbered `5.0`, `5.1` (elements of array 5), `7.then.0` (inside optional block 7), and so on. |
| Name | NexusForever's name when the fields line up exactly; otherwise a placeholder such as `Field3`, `Entries`, `Variant` or `Optional`, or the structure name. Placeholders are not claims about meaning. |
| Type | See [Encodings](#encodings). Structure names link to [structs.md](structs.md). |
| Bits | Wire width. `var` means it depends on the data. For structures with a fixed size, the total. |
| Notes | What controls arrays, unions and optional blocks, and **NF model: n bits** where NexusForever's current model declares a different width for this field. |

Unions with structure cases are followed by a case table (value → structure). Messages with nested
structure also get a collapsible pseudocode summary that reads like the client's parser, for example:

```
Guid = read_bits(32)
Type = read_bits(6)
switch Type:  # EntityModel
    case 0, 8, 10, 11, 13, 32: read_EntityModel_1()
...
repeat StatsCount times:  # Stats[]
    Stat = read_bits(5)
```

All counts, discriminants and conditions refer to fields **earlier in the same structure** (or an
enclosing one). The client never reads ahead.

## Confidence levels

| Level | Message directions | Meaning |
|---|---|---|
| oracle-verified | 110 | Emulator-verified **and** Bezgelor's real encoder for the message produces bytes the client's parser accepts with no bits left over and rejects when truncated (Bezgelor's `client_oracle` test suite runs the client's own unpack function on encoded packets). |
| emulator-verified | 1049 | Extracted from the decompiled serializer and replayed through the client's own reader/writer under emulation. Every union case and both sides of every condition were exercised. |
| hand-documented | 6 | Wrapper messages whose serializer is not a field list (byte-aligned blobs). Written by hand from the decompiled code, matching NexusForever/Bezgelor behaviour. |
| decompile-derived | 0 | Extracted but not verified. |
| not parsed | 2 | The generator could not interpret the serializer; no layout is given. |
| NF-only | 2 | Opcodes NexusForever defines that this client build does not register (listed in the index only). |

"Verified" is about **wire shape**: order, widths, which field drives which array, case or condition,
and (for the reader) where each field lands in the client's structure. It does not verify names or
meanings, value ranges, or whether a server ever sends a given case.

### Verification

For a server→client message, the client's unpack function runs under emulation with its bit-reader
primitives hooked. The layout is turned into a plan: the exact sequence of reads it predicts, with
array counts set to 2, each union case selected in turn, and each optional block both present and
absent. Each hooked read must match the next planned read (same primitive, same width) and is answered
with the planned value. A layout passes when the client consumes the whole plan and returns success,
for every variant. A second pass fills every plain field with a distinct value. If the client branched
on a field the layout treats as plain, its read sequence would diverge. The decoded structure is also
compared with the served values to check field offsets.

For a client→server message, a source structure is built in emulator memory from the layout, the
client's pack function runs with its writer forced onto the slow path, and every write (width and
value) is recorded and compared with the prediction.

As an independent check of the extractor, the 453 server→client messages whose reader is
a flat list of reads were also extracted with a plain text match on the decompiled code. All
453 agree field for field with the generated layouts.

The verifier was itself checked by mutating correct layouts (one width off by one, two offsets
swapped, a field's width changed): each mutation was detected.

What emulation assumes: the semantics of the client's few bit-stream primitives (read/write *N* bits,
string, raw bytes). Those are documented above and confirmed end to end by Bezgelor's oracle tests,
which feed real encoded bytes to the unmodified client parser.

## Coverage

Counted honestly, per (de)serializer function:

- **880 distinct functions** analysed (message readers/writers plus every nested-structure
  function they call): **875 parsed completely**, 0 partially, 2 failed,
  3 documented by hand instead.
- **1167 message directions** (1132 messages): 110 oracle-verified,
  1049 emulator-verified, 6 hand-documented, 0 decompile-derived only,
  2 not parsed. Verification took 2710 emulated runs in total.
- The 2 unparsed ids (0x30101 and 0x30201, registered with flag 3 and ids above 0xFFFF)
  use a different, non-bit-packed reader that the generator does not interpret. They are listed but
  not described.
- **NexusForever join:** 914 message directions have a NexusForever model with a matching
  method. 771 line up exactly, 55 differ only in field widths, 69 are
  shaped differently, and 19 use constructs the generator could not read in the NexusForever source
  (no comparison is made for those).
- 213 server→client and 74 client→server nested structures.

## Where the client's layouts differ from NexusForever's models (highlights)

Offered back in case they are useful. Some examples:

- [ServerGroupActionResult](families/groups.md#0x0443) (S→C): the client reads `Result` as 6 bits; NexusForever's model writes 32 (explicit width).
- [ServerResurrectionState](families/combat.md#0x0100) (S→C): the client reads `RezType` as 8 bits; NexusForever's model writes 64 (implicit default).
- [ServerPathUnlockResult](families/paths.md#0x06be) (S→C): the client reads `UnlockedPathMask` as 4 bits; NexusForever's model writes 64 (implicit default).
- [ServerCharacterCreate](families/login-realm.md#0x00dc) (S→C): the client reads `Result` as 6 bits; NexusForever's model writes 3 (explicit width).
- [ServerPublicEventLocationUpdate](families/public-events.md#0x0131) (S→C): the client reads `ObjectId` as 32 bits; NexusForever's model writes 14 (explicit width).
- [ServerPublicEventObjectiveNotificationMode](families/public-events.md#0x0133) (S→C): the client reads `ObjectiveId` as 15 bits; NexusForever's model writes 14 (explicit width).
- [ServerPublicEventMapRegionUpdate](families/public-events.md#0x0138) (S→C): the client reads `WorldSocketId` as 14 bits; NexusForever's model writes 15 (explicit width).
- [ServerPveRatingUpdate](families/matching-pvp.md#0x013c) (S→C): the client reads `PveRatings[] › Type` as 32 bits; NexusForever's model writes 3 (explicit width).
- [ServerCharacterRenameResult](families/login-realm.md#0x014b) (S→C): the client reads `Result` as 6 bits; NexusForever's model writes 3 (explicit width).
- [ClientNonSpellActionSetChanges](families/abilities-spells.md#0x016a) (C→S): the client writes `SpecIndex` as 3 bits; NexusForever's model reads 4 (explicit width).
- [ServerSpellVisualListAdd](families/abilities-spells.md#0x0261) (S→C): the client reads `SpellVisualList[] › VisualEffectId` as 17 bits; NexusForever's model writes 11 (explicit width).
- [ServerSpellVisualListAdd](families/abilities-spells.md#0x0261) (S→C): the client reads `SpellVisualList[] › VisualEffectIdSound` as 17 bits; NexusForever's model writes 11 (explicit width).
- [ServerSpellVisualListAdd](families/abilities-spells.md#0x0261) (S→C): the client reads `SpellVisualList[] › Spell4VisualId` as 17 bits; NexusForever's model writes 11 (explicit width).
- [ServerSpellVisualAdd](families/abilities-spells.md#0x0263) (S→C): the client reads `VisualEffectId` as 17 bits; NexusForever's model writes 11 (explicit width).
- ... and 45 more width differences.
- [ClientAuctionCancel](families/marketplace.md#0x0094) (C→S): the client sends `Item2Id` (18 bits) before `AuctionId` (64 bits); NexusForever's model has them the other way round.
- [ServerP2PTradeUpdateMoney](families/trading.md#0x0198) (S→C): the client sends `UnitId` (32 bits) before `Credits` (64 bits); NexusForever's model has them the other way round.
- 69 message directions are shaped differently, for example [ServerLogoutUpdate](layout-notes.md#0x0092-s2c), [ServerBuybackItemUpdated](layout-notes.md#0x00ba-s2c), [ServerBuybackItems](layout-notes.md#0x00bc-s2c), [ServerHideInstanceGameModeDialog](layout-notes.md#0x00d3-s2c), [ServerPublicEventEnd](layout-notes.md#0x00d6-s2c), [ClientGuildHolomarkUpdate](layout-notes.md#0x010c-c2s), [ServerItemAdd](layout-notes.md#0x0111-s2c), [ServerPublicEventStart](layout-notes.md#0x0112-s2c), [ServerPublicEventStatsUpdate](layout-notes.md#0x0130-s2c), [ServerPublicEventObjectiveUpdate](layout-notes.md#0x0132-s2c).

The full list, with side-by-side wire sequences for structural differences, is in
[layout-notes.md](layout-notes.md).

### Contributing back

These findings are offered to the NexusForever community. Anyone is welcome to take them upstream. We
have not opened any issues or pull requests ourselves.

## Families

| Family | Messages |
|---|---|
| [Login & Realm](families/login-realm.md) | 60 |
| [Entities](families/entities.md) | 50 |
| [Abilities & Spells](families/abilities-spells.md) | 74 |
| [Combat](families/combat.md) | 14 |
| [Items](families/items.md) | 20 |
| [Loot](families/loot.md) | 14 |
| [Quests & Story](families/quests-story.md) | 43 |
| [Paths](families/paths.md) | 61 |
| [Achievements](families/achievements.md) | 4 |
| [Reputation](families/reputation.md) | 3 |
| [Groups](families/groups.md) | 32 |
| [Chat](families/chat.md) | 34 |
| [Friendship](families/friendship.md) | 48 |
| [Guilds](families/guilds.md) | 58 |
| [Housing](families/housing.md) | 46 |
| [Mail](families/mail.md) | 13 |
| [Trading](families/trading.md) | 13 |
| [Marketplace](families/marketplace.md) | 24 |
| [Storefront](families/storefront.md) | 7 |
| [Account](families/account.md) | 47 |
| [Tradeskills](families/tradeskills.md) | 22 |
| [Costumes](families/costumes.md) | 10 |
| [Pets](families/pets.md) | 12 |
| [Matching & PvP](families/matching-pvp.md) | 59 |
| [Public Events](families/public-events.md) | 28 |
| [Instances](families/instances.md) | 14 |
| [Rewards](families/rewards.md) | 24 |
| [World & Map](families/world-map.md) | 20 |
| [Cinematics](families/cinematics.md) | 40 |
| [Social & Info](families/social-info.md) | 16 |
| [Options & UI](families/options-ui.md) | 15 |
| [Support](families/support.md) | 8 |
| [Miscellaneous](families/miscellaneous.md) | 5 |
| [Unidentified](families/unidentified.md) | 194 |

Families follow NexusForever's model folders where a model exists and name keywords otherwise.
Unnamed ids are grouped under *Unidentified*.

## Regenerating

The generator lives in [`tools/community/protocol/`](../../../tools/community/protocol/) in the Bezgelor
repository. It needs a local reverse-engineering workspace (a Ghidra project of the retail client and
its message table), the retail client binary (for emulation), and NexusForever and Bezgelor checkouts.
None of these are redistributed. Paths are configured by environment variables. See the generator's
own README.

## Credits

- The [NexusForever](https://github.com/NexusForever/NexusForever) team and contributors, whose message
  models, names and years of protocol work this reference builds on. Thank you.
- Bezgelor contributors.
- Everyone who has kept WildStar alive since the servers went dark.

Corrections are welcome. A difference you can show with a capture or a client test is especially
valuable.
