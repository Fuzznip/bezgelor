#!/usr/bin/env python3
"""Build apps/bezgelor_data/priv/data/talking_heads.json: when each instance's
communicator talking heads play (BezgelorWorld.TalkingHeads).

The client data says WHAT the lines are and WHERE they belong: CommunicatorMessages
rows with Flags & 1 (server-started) carry the instance's WorldZone, or a speaker
that is one of its "Comm Call" units, and a faction prerequisite (18 Dominion, 19
Exile). It does not say WHEN: retail's server scripts sent them. The moment of each
line below is read from its text ("You gave Bosun Octog a good thrashing!" plays when
Octog dies) and from the order of the rows; every trigger cites the lines it plays.
A trigger whose moment the text names (a boss by name, a place by name, the end of
the run) is `derived`; one placed by the order of the rows or the shape of the
instance is a `guess`.

The Ultimate Protogames announcer's death commentary is not a CommunicatorMessages
row: it is a bank of LocalizedText lines (656103-656110, "Oh! Another one for the
holo-crypt!") that no client table references, so the server sent it; it is played
here with ServerStoryTextCommunicator and the announcer's portrait.

Usage: python3 -I tools/talking_heads/build.py [--out DIR]

The client tables are read from apps/bezgelor_data/priv/data (CommunicatorMessages.json,
texts.json); --out changes only where talking_heads.json is written (default: the
same directory).
"""
import argparse
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DATA = os.path.join(ROOT, 'apps', 'bezgelor_data', 'priv', 'data')

# Phineas A. Rotostar, the Ultimate Protogames announcer (Creature2 65788, the speaker
# of its CommunicatorMessages rows 7327-7371).
UP_ANNOUNCER = 65788
UP_DEATH_BANK = [656103, 656104, 656105, 656106, 656107, 656108, 656109, 656110]

# (world_id, instance, trigger, played, provenance, reasoning)
# trigger: {"on": ...} as BezgelorWorld.TalkingHeads reads it.
# played: {"messages": [ids]} or {"random_text_ids": [...], "creature_id": n}
CURATED = [
    # --- Protogames Academy (world 3173): Phineas A. Rotostar (68342, "w3173 Announcer"), zone 4505.
    (3173, 'protogames-academy', {'on': 'unit_death', 'creature_ids': [67475, 71082]}, {'messages': [7438]}, 'guess',
     'After Invulnotron, the first assessment; the group is then moved to the next room ("time to evacuate").'),
    (3173, 'protogames-academy', {'on': 'objective', 'objective_id': 4496, 'status': 'active'}, {'messages': [7439]}, 'derived',
     "Gromka the Flamewitch's assessment begins: interrupts plus telegraphs, as the line says."),
    (3173, 'protogames-academy', {'on': 'unit_death', 'creature_ids': [67594, 71319]}, {'messages': [7440]}, 'derived',
     'Gromka (the only "her" of the first three bosses) is down.'),
    (3173, 'protogames-academy', {'on': 'objective', 'objective_id': 4495, 'status': 'active'}, {'messages': [7441]}, 'guess',
     "Iruki Boldbeard's assessment begins: interrupts and red telegraphs again ('know the drill by now')."),
    (3173, 'protogames-academy', {'on': 'unit_death', 'creature_ids': [67663, 71538]}, {'messages': [7442]}, 'guess',
     'Iruki is down; the line is also in the Ultimate Protogames "positive outcome" bank (656137).'),
    (3173, 'protogames-academy', {'on': 'unit_death', 'creature_ids': [67668, 71203]}, {'messages': [7443]}, 'guess',
     'Seek-N-Slaughter is down: "additional enemies" are its Bomb-O-Tron adds.'),
    (3173, 'protogames-academy', {'on': 'objective', 'objective_id': 4498, 'status': 'active'}, {'messages': [7444]}, 'guess',
     "Icebox Mk. 2's assessment begins: managing threat while the Frost Machine moves the group around (a tester's "
     "review of reference videos, 2026-12-09; it was played as Seek-N-Slaughter's objective opened)."),
    (3173, 'protogames-academy', {'on': 'unit_death', 'creature_ids': [67757, 71205]}, {'messages': [7446]}, 'guess',
     'Icebox Mk. 2 is down: "will they finally meet their match with this one foe?" introduces Super-Invulnotron, the next '
     'assessment (a tester\'s review of reference videos, 2026-12-05; it was played as Wrathbone\'s objective opened).'),
    (3173, 'protogames-academy', {'on': 'unit_death', 'creature_ids': [68096, 71209]}, {'messages': [7447]}, 'guess',
     'Super-Invulnotron, the last test of the Intermediate Survival Seminar, is down.'),
    (3173, 'protogames-academy', {'on': 'unit_death', 'creature_ids': [67944, 71226]}, {'messages': [7448]}, 'derived',
     'Wrathbone is down: "You passed your final review" (the Mandatory Review Zone).'),

    # --- Ultimate Protogames (world 2980): Phineas A. Rotostar (65788), zone 4330. Intro rows carry a
    # 5 s delay, outro rows none; each room's main objective (routes.rooms) names the event.
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2674, 'status': 'active'}, {'messages': [7329]}, 'derived',
     'Master the Elements begins: "battle the elements in a race against the clock".'),
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2674, 'status': 'succeeded'}, {'messages': [7330]}, 'derived',
     'Master the Elements done: "What a colorful finish, and with time to spare!"'),
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2670, 'status': 'active'}, {'messages': [7331]}, 'derived',
     'The Blitzsquirg (Squirgnasium) begins.'),
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2670, 'status': 'succeeded'}, {'messages': [7332]}, 'derived',
     '"That squirg slaughterfest was fantastic for ratings!"'),
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2677, 'status': 'active'}, {'messages': [7333]}, 'derived',
     'Cosmic Kick Marauders (H.M.S. Phineas) begins: "see what they\'re up to".'),
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2677, 'status': 'succeeded'}, {'messages': [7334]}, 'derived',
     '"100% of our non-marauder viewers are fully satisfied".'),
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2678, 'status': 'active'}, {'messages': [7335]}, 'derived',
     '"Welcome to the Prototentiary!"'),
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2678, 'status': 'succeeded'}, {'messages': [7336]}, 'derived',
     '"Now that\'s a prison break, Protostar-style!"'),
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2671, 'status': 'active'}, {'messages': [7337]}, 'derived',
     'Slimy Feast (Employee Cafeteria) begins: "So is our next challenger!"'),
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2671, 'status': 'succeeded'}, {'messages': [7338]}, 'derived',
     '"If you still have an appetite at home..."'),
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2680, 'status': 'active'}, {'messages': [7339]}, 'derived',
     "Refreshment's Last Stand: \"Protostar's Bev-O-Rage machine\"."),
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2680, 'status': 'succeeded'}, {'messages': [7340]}, 'derived',
     '"With Protostar brand Bev-O-Rage, there\'s a scare in every gulp!"'),
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2675, 'status': 'active'}, {'messages': [7341]}, 'derived',
     '"Welcome Hut-Hut, Protostar\'s very own axe man".'),
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2675, 'status': 'succeeded'}, {'messages': [7342]}, 'derived',
     '"Who knew a gorganoth could talk?" (Hut-Hut).'),
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2672, 'status': 'active'}, {'messages': [7345]}, 'guess',
     'Pest Control (Petting Zoo) begins: "the most profitable slaughter-filled event yet".'),
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2672, 'status': 'succeeded'}, {'messages': [7346]}, 'guess',
     'Pest Control done: "a future place on the Protostar Extermination Squad".'),
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2676, 'status': 'active'}, {'messages': [7347]}, 'derived',
     'Destruct-O-Derby (Waste Management) begins: "recycle immensely efficient killing machines".'),
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2676, 'status': 'succeeded'}, {'messages': [7348]}, 'derived',
     '"a missile-firing pile of junk on your front lawn".'),
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2673, 'status': 'active'}, {'messages': [7349]}, 'derived',
     'Clear the Lost and Found begins: "Crate what\'s already there?"'),
    (2980, 'ultimate-protogames', {'on': 'objective', 'objective_id': 2673, 'status': 'succeeded'}, {'messages': [7350]}, 'derived',
     '"It\'s no wonder these crates were sent to the Lost and Found Department!"'),
    (2980, 'ultimate-protogames', {'on': 'event_finish', 'event_id': 594, 'result': 'success', 'medal': 1}, {'messages': [7353]}, 'derived',
     'The run ends with Bronze: "Worthy of Bronze distinction."'),
    (2980, 'ultimate-protogames', {'on': 'event_finish', 'event_id': 594, 'result': 'success', 'medal': 2}, {'messages': [7370]}, 'derived',
     'The run ends with Silver: "worthy of a Silver medal!"'),
    (2980, 'ultimate-protogames', {'on': 'event_finish', 'event_id': 594, 'result': 'success', 'medal': 3}, {'messages': [7371]}, 'derived',
     'The run ends with Gold: "won the figurative Gold!"'),
    (2980, 'ultimate-protogames', {'on': 'player_death'}, {'random_text_ids': UP_DEATH_BANK, 'creature_id': UP_ANNOUNCER}, 'derived',
     'The announcer\'s death commentary: LocalizedText 656103-656110 ("Oh! Another one for the holo-crypt!", "Tonight, on '
     'Ultimate Protogames: You\'re dead! Momentarily."), the death bank among the show\'s banks 656103-656148 (challenge '
     'start, multiplier, failure, positive and negative outcome); no client table references them, so the server sent them. '
     'Played on each death with the announcer\'s portrait (ServerStoryTextCommunicator); the delivery is a guess.'),

    # --- Ruins of Kel Voreth (world 1336): Toric Antevian (Dominion, 39831) and Avra Darkos (Exile, 39809).
    (1336, 'ruins-of-kel-voreth', {'on': 'enter'}, {'messages': [3940, 3953]}, 'derived',
     '"You stand inside Kel Voreth" / "Gaze upon the grandeur of Kel Voreth".'),
    (1336, 'ruins-of-kel-voreth', {'on': 'zone', 'world_zone_id': 1662}, {'messages': [3941, 3954]}, 'derived',
     'Entering The Blood Pit (WorldZone 1662): "There\'s the only way in - The Blood Pit".'),
    (1336, 'ruins-of-kel-voreth', {'on': 'unit_death', 'creature_ids': [32534, 32535]}, {'messages': [3942, 3955]}, 'derived',
     'Grond the Corpsemaker is down: "So much for Grond" / "Glad you didn\'t end up in the beast\'s belly".'),
    (1336, 'ruins-of-kel-voreth', {'on': 'zone', 'world_zone_id': 1660}, {'messages': [3943, 3956]}, 'derived',
     'Entering Digsite: Scar (WorldZone 1660): "the Osun have unearthed an exo-lab".'),
    (1336, 'ruins-of-kel-voreth', {'on': 'zone', 'world_zone_id': 4789}, {'messages': [3944, 3957]}, 'guess',
     'Deeper in the digsite (WorldZone 4789): the exo-lab\'s defense systems and phase blasters.'),
    (1336, 'ruins-of-kel-voreth', {'on': 'objective', 'objective_id': 459, 'status': 'succeeded'}, {'messages': [3946, 3958]}, 'guess',
     'After the Exo-Lab defenses: the war construct controlling the Eldan constructs (Slavemaster Drokk\'s fight) is next.'),
    (1336, 'ruins-of-kel-voreth', {'on': 'unit_death', 'creature_ids': [32536, 32539]}, {'messages': [3947, 3959]}, 'derived',
     'Slavemaster Drokk is down: "Now comes the hard part ... exanite" (8 s delay in the rows).'),
    (1336, 'ruins-of-kel-voreth', {'on': 'zone', 'world_zone_id': 1661}, {'messages': [3948, 3960]}, 'derived',
     'Entering The Exanite Forges (WorldZone 1661): the fortress\'s craftsmanship.'),
    (1336, 'ruins-of-kel-voreth', {'on': 'zone', 'world_zone_id': 4790}, {'messages': [3949, 3961]}, 'guess',
     'The Exanite Forge (WorldZone 4790): "their forges must be destroyed".'),
    (1336, 'ruins-of-kel-voreth', {'on': 'objective', 'objective_id': 461, 'status': 'succeeded'}, {'messages': [3950, 3962]}, 'guess',
     'The forges destroyed: "Battlesworn warriors and Darkwitches ahead".'),
    (1336, 'ruins-of-kel-voreth', {'on': 'objective', 'objective_id': 447, 'status': 'succeeded'}, {'messages': [3951, 3963]}, 'guess',
     'The Battlesworn and Darkwitches killed: "There he is. The forgemaster."'),
    (1336, 'ruins-of-kel-voreth', {'on': 'unit_death', 'creature_ids': [32531, 32533]}, {'messages': [3952, 3964]}, 'derived',
     'Forgemaster Trogun is down: "Well done! ... this will turn the tide" (10 s delay in the rows).'),

    # --- Stormtalon's Lair (world 382, one WorldZone 271): Belle Walker (Exile) and Axis Pheydra (Dominion).
    (382, 'stormtalons-lair', {'on': 'enter'}, {'messages': [3705, 3706, 3707, 3710, 3711, 3712]}, 'derived',
     'The briefing: "Are you here to rescue me?" / "The Royal Collegium has called for investigation", the ritual, and '
     '(15 s delay) the Pell warrior siphoning primal energy: Blade-Wind the Invoker, the first boss.'),
    (382, 'stormtalons-lair', {'on': 'unit_death', 'creature_ids': [17160, 33405]}, {'messages': [6753, 6758, 3708, 3713]}, 'derived',
     'Blade-Wind, "Stormtalon\'s champion", is down; then the massive elemental guarding the next chamber (Aethros).'),
    (382, 'stormtalons-lair', {'on': 'unit_death', 'creature_ids': [17166, 32703]}, {'messages': [3735, 3737]}, 'guess',
     'Aethros is down: "that lil\' scrap was intense ... the worst is yet to come" (10 s delay).'),
    (382, 'stormtalons-lair', {'on': 'unit_death', 'creature_ids': [17163, 33406]}, {'messages': [3709, 3714]}, 'derived',
     'Stormtalon is down: "You killed that critter before the Pell set it loose on Nexus!"'),
    (382, 'stormtalons-lair', {'on': 'near', 'position': [-95.88, -9.16, 157.33], 'radius': 30.0}, {'messages': [3726, 3727]}, 'guess',
     'Near the Thundercall Data Altar (objective 555, WorldLocation2 position): the Eldan terminals and the key.'),
    (382, 'stormtalons-lair', {'on': 'objective', 'objective_id': 556, 'status': 'succeeded'}, {'messages': [3728, 3729]}, 'derived',
     'Arcanist Breeze-Binder\'s encryption key found: "You found the encryption key. Excellent!"'),
    (382, 'stormtalons-lair', {'on': 'near', 'position': [-191.59, -32.25, 153.13], 'radius': 30.0}, {'messages': [6755, 6760]}, 'guess',
     'Near the Thundercall Sacrificial Prisoners (objective 464): "the Thundercall have taken some of our people".'),

    # --- Skullcano (world 1263): Dorian Walker (Exile, 25779), Artemis Zin (Dominion, 25781), Chief Kaskalak (25815).
    (1263, 'skullcano', {'on': 'enter'}, {'messages': [2509, 2510]}, 'derived',
     'The briefing: "The Lopp that live on this here island need our help" / "The Dominion received a distress call".'),
    (1263, 'skullcano', {'on': 'unit_death', 'creature_ids': [24493, 24898]}, {'messages': [2511]}, 'derived',
     'Stew-Shaman Tugga is down: "Stew-Shaman Tugga take dirt nap? My people rejoice!"'),
    (1263, 'skullcano', {'on': 'objective', 'objective_id': 335, 'status': 'succeeded'}, {'messages': [2512]}, 'derived',
     'The captured Lopp freed: "You save Lopp from Moodies!"'),
    (1263, 'skullcano', {'on': 'objective', 'objective_id': 333, 'status': 'succeeded'}, {'messages': [2513]}, 'derived',
     'The shiny objects gathered: "Amazing bright shinies!"'),
    (1263, 'skullcano', {'on': 'zone', 'world_zone_id': 1270}, {'messages': [2514, 2515]}, 'derived',
     'Entering the Molten Cavern (WorldZone 1270): the temperature spikes, "Look for Chief Kaskalak".'),
    (1263, 'skullcano', {'on': 'zone', 'world_zone_id': 1267}, {'messages': [2516, 2517, 2524, 2525]}, 'guess',
     'Entering the Molten Chasm (WorldZone 1267): lava flows ahead, and primal fire samples (its essences, objective 337).'),
    (1263, 'skullcano', {'on': 'zone', 'world_zone_id': 1272}, {'messages': [2518, 2519]}, 'derived',
     'Entering the Redmoon Entrenchment (WorldZone 1272): "You should be lookin\' at the Redmoon camp".'),
    (1263, 'skullcano', {'on': 'objective', 'objective_id': 336, 'status': 'succeeded'}, {'messages': [2521]}, 'derived',
     'The Redmoon prisoners freed: "Was good of you to let \'em go".'),
    (1263, 'skullcano', {'on': 'zone', 'world_zone_id': 1692}, {'messages': [2522, 2523]}, 'guess',
     'The Golden Cavern Storehouse (WorldZone 1692): alloy samples from the cave.'),
    (1263, 'skullcano', {'on': 'zone', 'world_zone_id': 1271}, {'messages': [2529, 2530]}, 'guess',
     'Redmoon Central Shipping (WorldZone 1271): the cluster missile launch panels (objective 365).'),
    (1263, 'skullcano', {'on': 'unit_death', 'creature_ids': [24486, 24894]}, {'messages': [2526, 2527]}, 'derived',
     'Bosun Octog is down: "You gave Bosun Octog a good thrashing!"'),
    (1263, 'skullcano', {'on': 'unit_death', 'creature_ids': [24489, 24895]}, {'messages': [2531, 2532, 3980, 3981]}, 'derived',
     'Mordechai Redmoon is down: "Good job takin\' Mordechai out", then "Look at all this gold! ... that\'s a wrap".'),
]


def load(name, key):
    with open(os.path.join(DATA, name)) as f:
        return json.load(f)[key]


def main(out_dir):
    rows = {r['ID']: r for r in load('CommunicatorMessages.json', 'communicatormessages')}
    texts = load('texts.json', 'texts')
    text = lambda i: (texts.get(str(i)) or '').strip()

    triggers = []
    problems = []
    for n, (world_id, slug, trig, play, provenance, why) in enumerate(CURATED, 1):
        lines = []
        for mid in play.get('messages', []):
            r = rows.get(mid)
            if r is None or not (r.get('flags', 0) & 1):
                problems.append('%s: row %s missing or not server-started' % (slug, mid))
                continue
            lines.append('%d "%s"' % (mid, text(r.get('localizedTextIdMessage'))[:90]))
        for tid in play.get('random_text_ids', []):
            if not text(tid):
                problems.append('%s: text %s missing' % (slug, tid))
            lines.append('%d "%s"' % (tid, text(tid)[:60]))
        rec = {'id': '%s-%d' % (slug, n), 'world_id': world_id, 'instance': slug}
        rec.update(trig)
        rec['play'] = play
        rec['provenance'] = provenance
        rec['basis'] = '%s Lines: %s. Source: CommunicatorMessages / LocalizedText (client tables).' % (why, '; '.join(lines))
        triggers.append(rec)

    if problems:
        print('\n'.join(problems), file=sys.stderr)
        sys.exit(1)

    doc = {
        '_comment': 'Generated by tools/talking_heads/build.py: when the communicator talking heads of instances play '
                    '(BezgelorWorld.TalkingHeads). Research: docs/research/2026-10-14-death-and-flavour.md.',
        'triggers': triggers,
    }
    path = os.path.join(out_dir, 'talking_heads.json')
    with open(path, 'w') as f:
        json.dump(doc, f, indent=1, ensure_ascii=False)
        f.write('\n')
    print('wrote %d triggers to %s' % (len(triggers), os.path.relpath(path, ROOT)))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--out', default=DATA, help='output directory (default: apps/bezgelor_data/priv/data)')
    args = parser.parse_args()
    main(os.path.abspath(args.out))
