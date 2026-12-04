# Protogames Academy to Level 2 (2026-10-12)

Wave E. The dungeon's research is `docs/dungeons/protogames-academy.md`; this note is what was built from it, with
the basis of each choice and a client test checklist. Every placement, ability and number in the data carries a label
(derived from the client tables, reference from a public source, guess) and a basis; the choices are in
`docs/design/designed-values.md` ("Protogames Academy"). The generator is `tools/research/protogames_academy.py` (it
patches `protogames-academy.json` and writes event 667 into `public_event_dungeons.json`; both files are already in
`provenance.json`), and `docs/community/wildstar-delta.md` and `docs/community/instance-testing.md` are regenerated.

## Level reached

| Part | Level | What stops it there |
|---|---|---|
| Entry (portal 67845 in four capitals, `!instance enter 3173`), start, exit portals (start and last room), no lockout, group instances | 1 | the portal positions are the Algoroc capture; the exit positions are guesses |
| The gauntlet (one boss at a time, the group moved between assessments: the Launcher inside the first room, a carry with the loading screen to the Seminar and the Review Zone) | 2 | where the Launcher stands and how the throw looks rest on a player's recollection and guesses; the teleporter of objectives 4500 / 4501 is in no table; the gather objectives are not run; timers are ours |
| Invulnotron | 2 | the client's tether and weapon-pickup actions are timers |
| Gromka the Flamewitch | 2 | the totems aim in bursts instead of rotating; the dash replaces the Teleport effect |
| Iruki Boldbeard | 2 | the safe bubble's place and the 25% steps are guesses |
| Seek-N-Slaughter | 2 | the veteran Short Fuse channel |
| Icebox Mk. 2 | 2 (the fight is a guess) | no guide covers him; the machine does not spin |
| Super-Invulnotron | 2 (the fight is a guess) | no guide covers him; the generator / shield link is ours |
| Wrathbone | 2 | veteran Elemental Storm's rocks; the shard flight is simplified |
| Trash | n/a | the Academy has none |
| Loot (F5, group boss tier) | 1 | no dungeon tables in the client; Jabbithole's drop lists are noted for #227 |
| Medals (points: bronze / silver / gold, challenges, 23-minute bonus) | 2 | thresholds are a guess; 4930-4933 not built (no points) |

## Sources used (new this pass)

* Archived Jabbithole creature pages, snapshot 2015-04-17 (Drop 4 and 5; fetched once each through the Wayback
  Machine, one request every few seconds, nothing stored): level 10, rank Prime, eliteness Group and **health** of every
  boss (Invulnotron 49,350; Gromka 65,690; Iruki 65,690; Seek-N-Slaughter 105,000; Borerbot, the client's Icebox Mk. 2, 105,000;
  Super-Invulnotron 110,000; Wrathbone 130,690), the ability names of each (Invulnotron: Shield and Destroy x4; Gromka: Flamethrower, Flame Wave,
  Fire Bolt, Shield and Destroy; Iruki: Energy Bolt, Meteor Fire, Annihilate, Shield and Destroy; Seek-N-Slaughter: Punch, Bash,
  Homing Missile, Barrage; Wrathbone: Magma Rock, Smack, Meteor Strike, Ground and Pound, Flame Breath, Magma Shard, Detonate),
  the "Specialist" holo NPCs of the Seminar, the public event's objective texts and the drop lists (a list of five to nine items per boss;
  shares of recorded drops, not rates: the caveat of the ground-truth note). The walkthrough's 110k for Wrathbone is a copy of
  the Super-Invulnotron line; Jabbithole's 130,690 is used.
* wsguides, "Protogames Academy (Level 10)": the cycle, its interrupt counts and variants, Gromka's stages, Iruki's Annihilate
  and Meteor Fire, Seek-N-Slaughter's text. Unfinished after the fourth boss.
* The patch notes of 2015-03-03 and 2015-09-29 (Gromka's totems and waves, Wrathbone's leap) and 2016-03-30 (Invulnotron: 4
  interrupts, more than one chance), as Wayback copies of the Fandom pages.
* Dulfy and the Fandom boss pages: no archived Dulfy guide for this dungeon was found (a web search and the Wayback index returned nothing); the Fandom
  page for the dungeon is a stub.

## What the tables gave, and what they did not

Creature2 links to no spell, so a boss's kit is the Spell4 rows whose developer text names the encounter. Casts, telegraphs,
the Shielded armor spells (76103: 3; 76202: 3; 76301: 2), the Moments of Opportunity (76107, 76204, 76303, 77002), the four donut casts
of Annihilate (19, 16, 13, 10 s), Ground and Pound's armor (81837) are the spells' own. The walkthrough gives the mechanics of the first
four bosses; the last three are built from spell names. Every ability and phase carries its label.

## Engine additions (small, additive)

* ability `while_casting` (`EncounterSpec`, `Encounter`): an ability that fires while the boss is in the middle of a long cast (the
  meteors of Wrathbone's 30 s Meteor Storm). Without it a busy boss waits, as before.
* Everything else is data (`script.module`, `tuning`, `hazard`, `extra`, per-difficulty values, `set_phase_after`, phased spawns, the `points`
  medal rule, `instance.completed`, all of main's engine) and the modules below.

## The scripts

`Scripts.ProtogamesAcademy` (map script, once per instance): starts event 667 and completes the initiation, moves the group and spawns
the next boss (`Scripts.Expedition.phase_actions/3`, the spawns' `phase`), fails and counts the challenges, the timer bonus and the end.
`...Cycle` is the interrupt-armor cycle (shield, armor, Shield and Destroy, Moment of Opportunity, failure) shared by `...Invulnotron`,
`...Gromka` (stages, dash, totem aim) and `...Iruki` (Annihilate); `...SeekNSlaughter` (Barrage armor), `...SuperInvulnotron` and
`...Generator`, `...Wrathbone` (Ground and Pound, rocks and shards, the swarm, destruction) and the small creature scripts `...FlameWave`,
`...Shrapnel`, `...Flameling` and `...Launcher` (the first room's Launcher, Creature2 67539: it stands in the middle of the room from the boss's death, telegraph 76175, and throws who steps in with the Launch 77524 until everybody is over). Icebox Mk. 2 and the kits (Fire Totem, Bomb-O-Tron, Frost Machine, Melee Mech, Botherbot, Energized Generator,
Flameling) are data only (`encounters[]` and `trash[]` of the instance JSON).

Telemetry and game events: `encounter.phase`, `encounter.defeated`, `encounter.reset`, `encounter.mechanic` (shield up / interrupted / failed,
annihilate, barrage, ground_and_pound, challenge N), `instance.completed`, and the existing `instance.entered` / `instance.left`.

## Tests

* `apps/bezgelor_world/test/bezgelor_world/script/protogames_academy_test.exs` (42): the data (labels, spells belong to their encounter,
  creatures exist, difficulty resolution, health, Level 1 facts), the medal rule, and zone tests with the client oracle on every packet for each
  boss (the cycle and its three outcomes, tether and disarm, Gromka's stages, dash, totems and waves, Iruki's Annihilate inside and outside the
  bubble, Barrage, bombs, Frost Machine and probes, the generator and the shield, Ground and Pound, rocks and shards, the swarm and its end,
  the storm, Inevitable Destruction) and the map script (the event, the gauntlet, transfers, the challenges, the veteran counts, the timer bonus and
  the end).
* `apps/bezgelor_world/test/e2e/protogames_session_test.exs`: a headless client enters, finds only Invulnotron, pulls him (the spell start),
  goes through his four phases (tether and disarm auras on the real player), kills him (objective 4342, loot on the floor, Gromka's objective opens,
  no lockout).

## Open questions (need the client)

1. Do the Annihilate ring and its hole read right (a ring telegraph around an anchor 38 m away)? Can a group reach it in 10 s?
2. Do the Flame Waves read as moving bands (a unit that walks and casts every half second)? Does Gromka's dash look like a teleport?
3. Is the Super-Invulnotron cycle (shield, generator, Moment of Opportunity) anything like retail?
4. Do the length of the tether (4 s) and the disarm (5 s) feel right, and does a failed Shield and Destroy (60% then death) feel fair?

## Client test checklist

See the client-test issue #223 (steps for every boss).

## Issues

Client test: #223. Leftovers (enhancement): #224 veteran mechanics and challenges 4930-4933, #225 tether and disarm actions, the
teleporters, the Start Button, Phineas and the rookie, #226 the unguided fights (Icebox Mk. 2, Super-Invulnotron), #227 Level 3
(positions, simulation, loot pools).
