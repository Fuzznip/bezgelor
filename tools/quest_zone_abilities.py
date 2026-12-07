#!/usr/bin/env python3
"""Quest abilities a zone calls for (`apps/bezgelor_data/priv/data/quest_zone_abilities.json`).

Some objectives are done with a spell the player is never given by any table. "Call a Greenbough
Guardian in Point Firestorm to destroy Firestorm Flingatron catapults" (Greenbough Guardian 6672,
QuestObjective 10392) is an Unknown10 objective on the Firestorm Flingatrons (30840): units with
nothing to press, cast at or fight. Retail's text: "He asks that you use a spirit stone near the
flingatrons" (the quest pushes the virtual item 942 "Spirit Stone", "Calls a Greenbough guardian to
your aid."). The spell is Spell4 34493 "Call of the Guardian" ("Q6672- Summoning Witchgiant": a
2 s cast whose only effect is a RavelSignal, a server script), with a player tooltip ("Calls a
Greenbough Guardian to destroy Dominion Catapults") and the cast prerequisite 22289 InSubZone 2840
Point Firestorm ("You must be near a Catapult in Point Firestorm"), the WorldZone of the objective's
map marker (WorldLocation2 23816). No item, unit, objective, action bar set or other spell names it.

The rule (derived; docs/design/designed-values.md, "Quest abilities"): a Spell4 is the ability of a
quest's objective when

  * its description names the quest ("Q6672 ..."), the designers' tag for a quest's spells;
  * the player sees it: it has an action bar tooltip;
  * no client table grants it: no Item2 ItemSpecial casts it, no Creature2 has it as an activate
    spell, no SpellSuccess objective names it, no ActionBarShortcutSet holds it, no AddSpell or
    Proxy effect of another spell reaches it;
  * all its effects are RavelSignals (0x51): what it does is the server's script;
  * its cast prerequisite (`prerequisiteIdCasterCast`) has an InSubZone (26) condition on the
    WorldZone of one of the objective's map markers (or a zone that holds it).

A second rule links a spell to the SucceedCSI objectives it is cast at. "Create a projection of the
Dominion Corporal" (Dominion Reserves 6440, QuestObjectives 9915-9917) is a SucceedCSI (12) on units
that have no activate spell (a right-click on them does nothing: BezgelorWorld.Quest.ClientActivation),
and the only way to act on them is Spell4 19649 "Target Projection Creator" ("Q6440_Create Projection",
tooltip, no table grants it). Its Spell4Base `targetGroupIdCastGroup` is TargetGroup 3243, the three
creatures of the three objectives. The rule: a quest-tagged, tooltip-bearing, ungranted Spell4 whose
cast group holds the creatures of a SucceedCSI objective of that quest (the objective's own
`targetGroupIdRewardPane` group, or its `data` creature) is the ability of that objective; the reach
is the spell's `targetMaxRange` (the client lets the player target a unit that far away).

A third rule links a spell to the ActivateTargetGroup objective whose TargetGroup is its cast group.
"Round up some Rowsdowers" (Rowsdower at Stake 7000, QuestObjective 12751) is ActivateTargetGroup
(23) on TargetGroup 4015: Rowsdower 32882, the scan rowsdowers 33411 and 45892, none with an
activate spell, and the quest's Rowsdower 33385, whose activation the client offers only to the
Dominion (prerequisiteIdAnimState 18, BaseFaction 166) while every holder of the quest is an Exile.
Spell4 36312 "Q7000 - Rowsdower Roundup" (tooltip "Round up a rowsdower.", 2 s, 15 m, an Activate
effect on its target) has Spell4Base `targetGroupIdCastGroup` 4015, the objective's own group, and
no table grants it. The rule: a quest-tagged, tooltip-bearing, ungranted Spell4 whose cast group is
the `data` TargetGroup of an ActivateTargetGroup objective of that quest is that objective's
ability, whether or not a member of the group can also be pressed (the designers made the spell for
the group); the reach is the spell's `targetMaxRange`. It finds this one link in all quests.

A fourth rule links a spell to the units its sibling Proxy flies at. "Kick Ball at Stormseeker Totem"
(Hearts To Grow 6594, QuestObjectives 10326, 10259, 10547, 10549: ActivateEntity, data 0, the
TargetGroups of the Darkwood Festers, the Stormseeker Totem, the Primal Water Vessel and the Elder
Brood-Mother) names units with nothing to press: the totem has no activate spell. The quest's spells
are Spell4 34698 "Kick Ball - Q6594 - ..." (tooltip "Kick the Ball!", only a RavelSignal, no cast
prerequisite, granted by no table) and Spell4 34445 "Kick Ball Proxy - Q6594 - ..." (no tooltip, a
missile, targetMaxRange 20 m), whose Spell4Base `targetGroupIdAoeGroup` is TargetGroup 3498: the
Broodlings, the Brood-Mother, the vessel, the Festers and the totem. Retail's script fired the Proxy
at a unit of that group near the player. The rule: a tooltip-bearing, ungranted Spell4 tagged with a
quest anywhere in its description ("... - Q6594 - ...") whose effects are all RavelSignals, with a
sibling spell of the same tag and no tooltip whose AoE group holds the creatures of one of that
quest's objectives (its own TargetGroup's, or its `data` creature), is the ability of that objective;
the reach is the sibling's targetMaxRange. The units are only aimed at, not used up
(`spends_unit: false`): the server leaves them in the player's view.

A fifth rule links a spell whose RavelSignals each wait on the caster standing near a place. "Dig at
the ..." steps of Sylvan Test of Spirit (7023, QuestObjectives 12826-12828) are SucceedCSI on the Dig
Spots 33216, 33224 and 33225, none with an activate spell. Spell4 38040 "Q7023 Dig" (tooltip, a 5 s
cast) sits only in ActionBarShortcutSet 333, the bar of the quest's Spirit Vind disguise (36424,
which nothing casts and the server does not model). Its four effects are RavelSignals behind caster
prerequisites of type 16 (the caster's distance to a WorldLocation2): "within 5 m of" 25525, 25526,
25527 (the Dig Spots' places) and "beyond 5 m of all three". The rule: a quest-tagged,
tooltip-bearing Spell4 granted by no table but an action bar set, whose effects are all RavelSignals
and at least one of them waits on a "within N m of a WorldLocation2" prerequisite, is the ability
of each SucceedCSI objective of that quest whose unit has no activate spell; the reach is the
largest such N.

The server then puts it on the quest tracker for that objective while the objective is unfinished,
as for SpellSuccess objectives (`BezgelorWorld.Quest.Abilities`); what a cast does is designed there.

The reach (`radius`, derived): how near one of the objective's units a cast must be. The client's
own check is only the InSubZone prerequisite: the spell targets its caster (Spell4TargetMechanics
1, targetType 0 Self), so its targetMaxRange (5 m for 34493, the value of 16,635 Spell4 rows)
never measures the distance to a unit. What shows the player where to stand is the ring the unit
wears while the objective is open: Creature2 30840 spell4VisualGroupIdAttached 21239 -> Spell4Visual
49510 -> VisualEffect 45913, the model PRP_Quest_SymbolicItems_AOIRing_000.m3 at modelScale 0.5
(under prerequisite 36660, quest 6672 in progress). The ring mesh is 19.9 m in radius (the bounds
of its submeshes in the .m3: x and z within +-19.915), so the ring on the ground is 19.9 x 0.5 x
the visual's and the creature's model scales (1.0) = 9.95 m. An objective whose unit wears no
known ring gets no radius (the server's default applies).

    python3 -I tools/quest_zone_abilities.py [--client-db DIR] [--out FILE] [--check]

`--client-db` defaults to $WILDSTAR_DB, else $XDG_DATA_HOME/bezgelor/client-data/DB. `--check` exits
1 when the committed file would change (2 without the client tables). The file holds ids and the
derived radius only.
"""
import argparse
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, 'apps', 'bezgelor_data', 'priv', 'data', 'quest_zone_abilities.json')
DATA_HOME = os.path.join(os.environ.get('XDG_DATA_HOME') or os.path.expanduser('~/.local/share'), 'bezgelor')
sys.path.insert(0, os.path.join(ROOT, 'tools', 'tbl_extractor'))

from tbl_extractor import TblExtractor  # noqa: E402

# "Q6672- Summoning Witchgiant", "[TEST] Q123 ...": the quest a spell was made for.
QUEST_TAG = re.compile(r'^\s*Q(\d{3,5})(?!\d)')
# "Kick Ball - Q6594 - Ellevar Tract 1.2 - BB5": the tag between dashes (the fourth rule).
QUEST_TAG_INNER = re.compile(r'\s-\s*Q(\d{3,5})\s*-\s')
RAVEL_SIGNAL = 0x51
# Effects that give a spell to the player or cast it from another: AddSpell, the Proxy family.
GRANTING_EFFECTS = {0x39, 0x13, 0x19, 0x1A, 0x5E, 0x60}
IN_SUB_ZONE = 26
# Prerequisite type 16: the unit's distance to WorldLocation2 `objectId`, compared with `value` (metres).
DISTANCE_TO_LOCATION = 16
LESS_OR_EQUAL = 6
SUCCEED_CSI = 12
ACTIVATE_TARGET_GROUP = 23
SPELL_SUCCESS = {11, 13, 35, 36}
OBJECTIVE_KEYS = ['objective0'] + ['objective0%d' % i for i in range(1, 6)]

# Rings the designers drew around a quest unit: the model's radius in metres at scale 1, measured
# from the model's own bounds (in the client's archive): every submesh of AOIRing_000 lies within
# +-19.915 in x and z.
RING_MODELS = {
    'art\\prop\\constructed\\quest\\symbolicitems\\prp_quest_symbolicitems_aoiring_000.m3': 19.9,
}


def load(db, name):
    return TblExtractor(os.path.join(db, name + '.tbl')).extract()


def by_id(rows):
    key = next(iter(rows[0]))
    return {r[key]: r for r in rows}


def granted_spells(db, effects, action_bars=True):
    granted = set()
    for c in load(db, 'Creature2'):
        granted.update(c.get('spell4IdActivate%02d' % i) for i in range(4))
    for s in load(db, 'ItemSpecial'):
        granted.add(s.get('spell4IdOnActivate'))
    for o in load(db, 'QuestObjective'):
        if o['type'] in SPELL_SUCCESS:
            granted.add(o['data'])
    for a in load(db, 'ActionBarShortcutSet') if action_bars else []:
        granted.update(a.get('objectId%02d' % i) for i in range(12))
    for e in effects:
        if e['effectType'] in GRANTING_EFFECTS:
            granted.add(e['dataBits00'])
    granted.discard(0)
    granted.discard(None)
    return granted


def within(zone, root, parents):
    for _ in range(32):
        if zone == root:
            return True
        zone = parents.get(zone, 0)
        if not zone:
            return False
    return False


def ring_radius(creature, groups, visuals, effects):
    """The radius of the ring Creature2 `creature` wears (see the docstring), with how: (m, basis) or None."""
    group = groups.get((creature or {}).get('spell4VisualGroupIdAttached') or 0)
    if not group:
        return None
    for i in range(32):
        visual = visuals.get(group.get('spell4VisualIdVisual%02d' % i) or 0)
        effect = effects.get((visual or {}).get('visualEffectId') or 0)
        model = RING_MODELS.get(((effect or {}).get('modelAssetPath') or '').lower())
        if model:
            scale = effect['modelScale'] * (visual.get('modelScale') or 1.0) * (creature.get('modelScale') or 1.0)
            return round(model * scale, 2), (
                'Creature2 %d wears VisualEffect %d (spell4VisualGroupIdAttached %d, Spell4Visual %d): %s, a %.1f m '
                'ring at scale 1, drawn at %g' % (creature['ID'], effect['ID'], group['ID'], visual['ID'],
                                                   effect['modelAssetPath'].split('\\')[-1], model, scale))
    return None


def group_creatures(groups, group_id):
    """The creatures of TargetGroup `group_id` (type 1 holds Creature2 ids in data0..6)."""
    group = groups.get(group_id or 0)
    if not group or group.get('type') != 1:
        return set()
    return {group['data%d' % i] for i in range(7) if group.get('data%d' % i)}


def cast_group_abilities(spell, base, quest, objectives, groups, with_activate):
    """Ability entries for a spell cast at the units of SucceedCSI objectives (the second rule) or at
    the TargetGroup of an ActivateTargetGroup objective that is its own cast group (the third rule)."""
    cast_group = group_creatures(groups, base.get('targetGroupIdCastGroup'))
    found = []
    for key in OBJECTIVE_KEYS:
        objective = objectives.get(quest[key] or 0)
        if objective and objective['type'] == ACTIVATE_TARGET_GROUP and cast_group and \
                objective['data'] == base['targetGroupIdCastGroup']:
            found.append({
                'quest_id': quest['ID'],
                'objective_id': objective['ID'],
                'spell4_id': spell['ID'],
                'provenance': 'derived',
                'basis': ('Spell4 %d is tagged Q%d, has a player tooltip and is granted by no table; its cast '
                          'group is TargetGroup %d, the group ActivateTargetGroup objective %d names' %
                          (spell['ID'], quest['ID'], base['targetGroupIdCastGroup'], objective['ID'])),
                'radius': float(spell.get('targetMaxRange') or 0) or None,
                'radius_basis': 'Spell4 %d targetMaxRange' % spell['ID'],
            })
            continue
        # The second rule holds only where no unit of the group can be pressed.
        if not objective or objective['type'] != SUCCEED_CSI or cast_group & with_activate:
            continue
        units = group_creatures(groups, objective.get('targetGroupIdRewardPane')) or {objective['data']}
        if units and units <= cast_group:
            found.append({
                'quest_id': quest['ID'],
                'objective_id': objective['ID'],
                'spell4_id': spell['ID'],
                'provenance': 'derived',
                'basis': ('Spell4 %d is tagged Q%d, has a player tooltip and is granted by no table; its cast '
                          'group (TargetGroup %d) holds the creatures of SucceedCSI objective %d, which have no '
                          'activate spell' % (spell['ID'], quest['ID'], base['targetGroupIdCastGroup'], objective['ID'])),
                'radius': float(spell.get('targetMaxRange') or 0) or None,
                'radius_basis': 'Spell4 %d targetMaxRange' % spell['ID'],
            })
    return [{k: v for k, v in a.items() if v is not None} for a in found]


def quest_tag(spell):
    """The quest a spell is tagged with, at the start or between dashes, or None."""
    description = spell.get('description') or ''
    m = QUEST_TAG.match(description) or QUEST_TAG_INNER.search(description)
    return int(m.group(1)) if m else None


def proxy_group_abilities(spells, bases, effects_of, granted, quests, objectives, groups):
    """Ability entries for a spell whose sibling Proxy flies at an objective's units (the fourth rule)."""
    tagged = {}
    for spell in spells:
        quest_id = quest_tag(spell)
        if quest_id in quests:
            tagged.setdefault(quest_id, []).append(spell)
    found = []
    for quest_id, siblings in sorted(tagged.items()):
        quest = quests[quest_id]
        for spell in siblings:
            own = effects_of.get(spell['ID'], [])
            base = bases.get(spell.get('spell4BaseIdBaseSpell') or 0) or {}
            if (not spell.get('localizedTextIdActionBarTooltip') or spell['ID'] in granted or not own
                    or any(e['effectType'] != RAVEL_SIGNAL for e in own) or spell.get('prerequisiteIdCasterCast')
                    or base.get('targetGroupIdCastGroup')):
                continue
            for proxy in siblings:
                proxy_base = bases.get(proxy.get('spell4BaseIdBaseSpell') or 0) or {}
                aoe = group_creatures(groups, proxy_base.get('targetGroupIdAoeGroup'))
                if proxy is spell or proxy.get('localizedTextIdActionBarTooltip') or not aoe:
                    continue
                for key in OBJECTIVE_KEYS:
                    objective = objectives.get(quest[key] or 0)
                    if not objective:
                        continue
                    units = (group_creatures(groups, objective.get('targetGroupIdRewardPane'))
                             or ({objective['data']} if objective['data'] else set()))
                    if units and units <= aoe:
                        found.append({
                            'quest_id': quest_id,
                            'objective_id': objective['ID'],
                            'spell4_id': spell['ID'],
                            'provenance': 'derived',
                            'basis': ('Spell4 %d is tagged Q%d, has a player tooltip, is granted by no table and only '
                                      'sends RavelSignals; its sibling Spell4 %d (Q%d, no tooltip) aims at '
                                      'TargetGroup %d, which holds the units of objective %d'
                                      % (spell['ID'], quest_id, proxy['ID'], quest_id,
                                         proxy_base['targetGroupIdAoeGroup'], objective['ID'])),
                            'radius': float(proxy.get('targetMaxRange') or 0) or None,
                            'radius_basis': 'Spell4 %d targetMaxRange' % proxy['ID'],
                            'spends_unit': False,
                        })
    return [{k: v for k, v in a.items() if v is not None} for a in found]


def place_gated_abilities(spells, effects_of, granted, granted_off_bar, quests, objectives, prerequisites,
                          with_activate):
    """Ability entries for a spell whose RavelSignals wait on the caster being near a place (the fifth rule)."""
    found = []
    for spell in spells:
        m = QUEST_TAG.match(spell.get('description') or '')
        quest = quests.get(int(m.group(1))) if m else None
        own = effects_of.get(spell['ID'], [])
        # Granted by an action bar set and by nothing else.
        if (not quest or not spell.get('localizedTextIdActionBarTooltip') or spell['ID'] not in granted
                or spell['ID'] in granted_off_bar or not own
                or any(e['effectType'] != RAVEL_SIGNAL for e in own)):
            continue
        reaches = []
        for e in own:
            prerequisite = prerequisites.get(e.get('prerequisiteIdCasterApply') or 0) or {}
            reaches.extend(prerequisite['value%d' % i] for i in range(3)
                           if prerequisite.get('prerequisiteTypeId%d' % i) == DISTANCE_TO_LOCATION
                           and prerequisite.get('prerequisiteComparisonId%d' % i) == LESS_OR_EQUAL
                           and prerequisite.get('value%d' % i))
        if not reaches:
            continue
        for key in OBJECTIVE_KEYS:
            objective = objectives.get(quest[key] or 0)
            if not objective or objective['type'] != SUCCEED_CSI or not objective['data'] \
                    or objective['data'] in with_activate:
                continue
            found.append({
                'quest_id': quest['ID'],
                'objective_id': objective['ID'],
                'spell4_id': spell['ID'],
                'provenance': 'derived',
                'basis': ('Spell4 %d is tagged Q%d, has a player tooltip, is granted only by an action bar set and '
                          'only sends RavelSignals, behind caster prerequisites "within %g m of" a WorldLocation2 '
                          '(type 16); SucceedCSI objective %d\'s unit has no activate spell'
                          % (spell['ID'], quest['ID'], max(reaches), objective['ID'])),
                'radius': float(max(reaches)),
                'radius_basis': 'the largest "within" distance of Spell4 %d\'s RavelSignal prerequisites' % spell['ID'],
            })
    return found


def build(db):
    effects = load(db, 'Spell4Effects')
    creatures = by_id(load(db, 'Creature2'))
    visual_groups = by_id(load(db, 'Spell4VisualGroup'))
    visuals = by_id(load(db, 'Spell4Visual'))
    visual_effects = by_id(load(db, 'VisualEffect'))
    effects_of = {}
    for e in effects:
        effects_of.setdefault(e['spellId'], []).append(e)
    granted = granted_spells(db, effects)
    # An action bar set is no player grant for the cast-group rule: Create Projection (6440) sits in
    # ActionBarShortcutSet 271 with its Dismount, the bar of the probe the player rides, which no
    # table sets on the player and the server does not model.
    granted_off_bar = granted_spells(db, effects, action_bars=False)
    quests = by_id(load(db, 'Quest2'))
    objectives = by_id(load(db, 'QuestObjective'))
    prerequisites = by_id(load(db, 'Prerequisite'))
    locations = by_id(load(db, 'WorldLocation2'))
    parents = {z['ID']: z['parentZoneId'] for z in load(db, 'WorldZone')}
    groups = by_id(load(db, 'TargetGroup'))
    bases = by_id(load(db, 'Spell4Base'))
    with_activate = set()
    for c in creatures.values():
        if any(c.get('spell4IdActivate%02d' % i) for i in range(4)):
            with_activate.add(c['ID'])

    abilities = []
    for spell in load(db, 'Spell4'):
        m = QUEST_TAG.match(spell.get('description') or '')
        quest = quests.get(int(m.group(1))) if m else None
        if not quest or not spell.get('localizedTextIdActionBarTooltip'):
            continue
        base = bases.get(spell.get('spell4BaseIdBaseSpell') or 0) or {}
        if spell['ID'] in (granted_off_bar if base.get('targetGroupIdCastGroup') else granted):
            continue
        if base.get('targetGroupIdCastGroup'):
            abilities.extend(cast_group_abilities(spell, base, quest, objectives, groups, with_activate))
            continue
        own = effects_of.get(spell['ID'], [])
        if not own or any(e['effectType'] != RAVEL_SIGNAL for e in own):
            continue
        prerequisite = prerequisites.get(spell.get('prerequisiteIdCasterCast') or 0) or {}
        zones = [prerequisite['value%d' % i] for i in range(3)
                 if prerequisite.get('prerequisiteTypeId%d' % i) == IN_SUB_ZONE]
        if not zones:
            continue
        for key in OBJECTIVE_KEYS:
            objective = objectives.get(quest[key] or 0)
            if not objective:
                continue
            markers = [objective['worldLocationsIdIndicator%02d' % i] for i in range(4)]
            marker_zones = [locations[w]['worldZoneId'] for w in markers if w in locations]
            hits = sorted({z for z in zones for mz in marker_zones if within(mz, z, parents)})
            if hits:
                ability = {
                    'quest_id': quest['ID'],
                    'objective_id': objective['ID'],
                    'spell4_id': spell['ID'],
                    'provenance': 'derived',
                    'basis': ('Spell4 %d is tagged Q%d, has a player tooltip, is granted by no table and only '
                              'sends RavelSignals; its cast prerequisite %d is InSubZone %s, the WorldZone of '
                              'objective %d\'s map marker' % (spell['ID'], quest['ID'], prerequisite['ID'],
                                                              ', '.join(map(str, hits)), objective['ID'])),
                }
                ring = ring_radius(creatures.get(objective['data']), visual_groups, visuals, visual_effects)
                if ring:
                    ability['radius'] = ring[0]
                    ability['radius_basis'] = ring[1]
                abilities.append(ability)

    linked = {a['objective_id'] for a in abilities}
    abilities.extend(a for a in proxy_group_abilities(load(db, 'Spell4'), bases, effects_of, granted, quests,
                                                      objectives, groups)
                     if a['objective_id'] not in linked)
    linked = {a['objective_id'] for a in abilities}
    abilities.extend(a for a in place_gated_abilities(load(db, 'Spell4'), effects_of, granted, granted_off_bar,
                                                      quests, objectives, prerequisites, with_activate)
                     if a['objective_id'] not in linked)
    abilities.sort(key=lambda a: (a['quest_id'], a['objective_id'], a['spell4_id']))
    return {
        '_comment': ('Quest abilities a zone calls for: generated by tools/quest_zone_abilities.py from the '
                     'client tables (the rule is in its docstring). Each entry puts `spell4_id` on the quest '
                     'tracker for `objective_id` while it is unfinished; a cast counts for the nearest of the '
                     'objective\'s units within `radius` metres (the ring that unit wears); what a cast does '
                     'is designed (docs/design/designed-values.md, "Quest abilities").'),
        'abilities': abilities,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--client-db', default=os.environ.get('WILDSTAR_DB') or os.path.join(DATA_HOME, 'client-data', 'DB'))
    parser.add_argument('--out', default=OUT)
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args()

    if not os.path.exists(os.path.join(args.client_db, 'Spell4.tbl')):
        print('no client tables in %s' % args.client_db, file=sys.stderr)
        sys.exit(2)

    text = json.dumps(build(args.client_db), indent=1) + '\n'
    if args.check:
        current = open(args.out, encoding='utf8').read() if os.path.exists(args.out) else ''
        if current != text:
            print('%s is stale: run tools/quest_zone_abilities.py' % os.path.relpath(args.out, ROOT), file=sys.stderr)
            sys.exit(1)
        return
    with open(args.out, 'w', encoding='utf8') as f:
        f.write(text)
    print('wrote %s' % os.path.relpath(args.out, ROOT))


if __name__ == '__main__':
    main()
