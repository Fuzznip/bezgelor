#!/usr/bin/env python3
"""Rebuild apps/bezgelor_data/priv/data/creature_spawns.json in one run.

The file is captured world data from NexusForever's WorldDatabase (credited in
tools/spawn_importer/README.md). This tool reproduces the committed file
byte-for-byte from the committed SQL under tools/spawn_importer/nexusforever_sql
(revision 7397e7f), in the order the data was actually built:

  1. the creature merge (`nexusforever_converter.py`): every `entity` row whose
     type is a unit model (NonPlayer 0, Simple 10, AiTurret 13, SimpleCollidable
     32) becomes a creature spawn, merged by world;
  2. the legacy object import: every other `entity` row becomes an object spawn.
     This is restored from the old `tools/tbl_extractor/extract_spawns.py`
     (commit 843a6d81, file since deleted) as a function. It skips
     `Instance/Tutorial`: the New Player Experience (world 3460) was captured
     after the object import and is imported as creature spawns instead, so the
     objects it holds are not duplicated there;
  3. the active-prop patch (`add_active_props.py`): each spawn gets
     `active_prop_id` from the SQL entity with the same world, creature, type and
     position, appended after the other keys;
  4. the placeholder worlds 1537 and 1634 from `overlay.json`;
  5. the duplicate rule (`drop_duplicate_objects`): an object spawn with the
     same creature, position and rotation as a creature spawn of its world is
     that unit twice, and goes. The legacy object import took every entity of
     a type other than NonPlayer (0), so each Simple (10), AiTurret (13) and
     SimpleCollidable (32) entity, which the creature merge already writes,
     came out a second time as an object (19,161 rows in 7397e7f, such as the
     seven Firestorm Flingatrons 30840 of Point Firestorm);
  6. the node stats: each gathering node (HarvestUnit, entity type 5, of a
     harvesting faction) gets
     `stat_overrides` with its captured Health (stat 0) and Level (stat 10).
     The legacy object import read neither. A few captures hold less health
     than their neighbours of the same kind (a node being mined at the time);
     they are kept as captured.

Why `resource_spawns` is empty in the committed file, and stays empty here:
commit 9055054c imported the 5,015 HarvestUnit (entity type 5) captures into
`resource_spawns` with a `node_type_id` schema of their own. The next
regeneration (231eb02d) dropped that block, and a4a1c176 left resource spawns
"unchanged until their entity models exist" (the 5,015 rows stayed as the
entity-type-5 object spawns the legacy object import writes; commit 4308fc28
later gave that HarvestUnit object model its reader). The committed file
therefore has no `resource_spawns`, and neither does this tool: the nodes are
the entity-type-5 rows of `object_spawns`.

Usage (from the repository root):

    python3 -I tools/spawn_importer/build_spawns.py [--out FILE] [--check [FILE]]

It reads the committed SQL (the pinned revision). `--nf-dir DIR` reads the
WorldDatabase `.sql` files under DIR instead, for a re-import from a newer
revision; it is never taken from the environment, because a NexusForever
checkout at another revision would silently give a different file. Python 3.8+
standard library only. Two runs give the same bytes.
"""

import argparse
import json
import os
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
DEFAULT_SQL_DIR = HERE / "nexusforever_sql"
DEFAULT_OUT = REPO / "apps/bezgelor_data/priv/data/creature_spawns.json"
OVERLAY = HERE / "overlay.json"

sys.path.insert(0, str(HERE))
from nexusforever_converter import EntityType, SQLParser, convert_to_bezgelor_format  # noqa: E402
import add_active_props  # noqa: E402

# The WorldDatabase revision the committed SQL files were taken from (each
# converted file header says "NexusForever.WorldDatabase"). Bumping it and
# refreshing tools/spawn_importer/nexusforever_sql is what a re-import means.
SOURCE = "NexusForever.WorldDatabase (7397e7f)"

# The world_id fallback of the old importer, for a SQL file with no `SET @WORLD`.
ZONE_WORLD_IDS = {
    "Algoroc": 51, "Auroria": 22, "Blighthaven": 1061, "Celestion": 51,
    "CrimsonIsle": 870, "Deradune": 426, "Ellevar": 1387, "EverstarGrove": 990,
    "Galeras": 93, "Illium": 1519, "LevianBay": 1387, "Malgrave": 1303,
    "NorthernWilds": 426, "SouthernGrimvault": 1580, "Thayd": 1159,
    "TheDefile": 2072, "WesternGrimvault": 1377, "Whitevale": 426,
    "Wilderrun": 1519,
}

# The entity_stats a gathering node keeps: Health (0) and Level (10). A node is a HarvestUnit of
# a harvesting faction (mining, farming, tree, relic); quest objects of the same type keep theirs.
NODE_STATS = (0, 10)
NODE_FACTIONS = (876, 994, 995, 996)

# The SQL under this directory was captured after the object import; its entities
# are the converter's creature spawns now, so the legacy importer skips it.
OBJECT_IMPORT_SKIP = ("Tutorial",)

ENTITY_INSERT_RE = re.compile(
    r"INSERT INTO `entity`[^(]*\([^)]+\)\s*VALUES\s*((?:\([^)]+\),?\s*)+)",
    re.IGNORECASE | re.DOTALL,
)
VALUE_TUPLE_RE = re.compile(r"\(([^)]+)\)")


def sql_directory(nf_dir):
    """Where the WorldDatabase `.sql` files are.

    `nf_dir` (or the committed directory) if it holds any, else the committed
    tools/spawn_importer/nexusforever_sql.
    """
    if nf_dir:
        path = Path(os.path.expanduser(nf_dir))
        if path.is_dir() and any(path.rglob("*.sql")):
            return path
    return DEFAULT_SQL_DIR


def sql_files(sql_dir):
    return sorted(Path(sql_dir).rglob("*.sql"))


# ----------------------------------------------------------------- the merge

def merge_creatures(sql_dir):
    """The creature merge, by world: {world_id: zone dict} in file order."""
    merged = {}
    for sql in sql_files(sql_dir):
        entities, splines, stats = SQLParser.parse_sql_file(sql)
        if not entities:
            continue
        for zone in convert_to_bezgelor_format(entities, splines, stats, sql.stem)["zone_spawns"]:
            world_id = zone["world_id"]
            if world_id not in merged:
                merged[world_id] = zone
            else:
                for key in ("creature_spawns", "resource_spawns", "object_spawns"):
                    merged[world_id][key].extend(zone[key])
    return merged


# ------------------------------------------------------- the legacy importer

def _split_values(values):
    """Split one SQL tuple's values on commas outside strings and parentheses."""
    parts = []
    current = ""
    in_string = False
    paren_depth = 0
    for char in values + ",":
        if char == "'" and not in_string:
            in_string = True
            current += char
        elif char == "'" and in_string:
            in_string = False
            current += char
        elif char == "(" and not in_string:
            paren_depth += 1
            current += char
        elif char == ")" and not in_string:
            paren_depth -= 1
            current += char
        elif char == "," and not in_string and paren_depth == 0:
            parts.append(current.strip())
            current = ""
        else:
            current += char
    return parts


def _legacy_spawns_in_file(path):
    """Every `entity` row of one SQL file, in file order (the old importer's fields)."""
    content = path.read_text(encoding="utf-8")
    world_match = re.search(r"SET\s+@WORLD\s*=\s*(\d+)", content)
    world_id = int(world_match.group(1)) if world_match else ZONE_WORLD_IDS.get(path.stem, 0)

    spawns = []
    for match in ENTITY_INSERT_RE.finditer(content):
        for values_match in VALUE_TUPLE_RE.finditer(match.group(1)):
            parts = _split_values(values_match.group(1))
            if len(parts) < 12:
                continue
            try:
                entity_type = int(parts[1]) if parts[1].isdigit() else 0
                creature_id = int(parts[2]) if parts[2].isdigit() else 0
                if creature_id <= 0:
                    continue
                spawns.append({
                    "creature_id": creature_id,
                    "position": [float(parts[5]), float(parts[6]), float(parts[7])],
                    "rotation": [float(parts[8]), float(parts[9]), float(parts[10])],
                    "display_info": int(parts[11]) if parts[11].isdigit() else 0,
                    "entity_type": entity_type,
                })
            except (ValueError, IndexError):
                continue
    return world_id, spawns


def legacy_objects(sql_dir):
    """The legacy object import, by world: {world_id: {zone_name, object_spawns}}.

    Restores `extract_spawns.py` (843a6d81): every entity with a creature id and
    a type other than 0 is an object spawn, grouped by world; a world's name
    records the sub-zones merged into it. The tutorial SQL is skipped (see
    OBJECT_IMPORT_SKIP).
    """
    by_world = {}
    for sql in sql_files(sql_dir):
        if any(part in OBJECT_IMPORT_SKIP for part in sql.parts):
            continue
        world_id, spawns = _legacy_spawns_in_file(sql)
        if world_id == 0:
            continue
        entry = by_world.setdefault(world_id, {"sub_zones": [], "object_spawns": []})
        entry["sub_zones"].append(sql.stem)
        entry["object_spawns"].extend(s for s in spawns if s["entity_type"] != 0)

    for entry in by_world.values():
        extra = len(entry["sub_zones"]) - 1
        entry["zone_name"] = entry["sub_zones"][0] + (f" (+{extra} more)" if extra else "")
    return by_world


# ------------------------------------------------------------ assembler

def _overlay():
    if not OVERLAY.exists():
        return {}
    return {zone["world_id"]: zone for zone in json.loads(OVERLAY.read_text())["zone_spawns"]}


def _active_props(sql_dir):
    """{spawn_key: [active_prop_id, ...]} in file order (0 where there was none)."""
    props = {}
    for sql in sql_files(sql_dir):
        entities, _, _ = SQLParser.parse_sql_file(sql)
        for entity in entities:
            key = add_active_props.spawn_key(
                entity.world_id, entity.creature_id, entity.entity_type, entity.position)
            props.setdefault(key, []).append(entity.active_prop_id or 0)
    return props


def _node_stats(sql_dir):
    """The captured health and level of each gathering node, {spawn_key: [stats, ...]} in file order."""
    nodes = {}
    for sql in sql_files(sql_dir):
        entities, _, stats = SQLParser.parse_sql_file(sql)
        by_entity = {}
        for stat in stats:
            if stat.stat_id in NODE_STATS:
                by_entity.setdefault(stat.entity_id, []).append({"stat_id": stat.stat_id, "value": stat.value})
        for entity in entities:
            if entity.entity_type != EntityType.HARVEST_UNIT or entity.faction1 not in NODE_FACTIONS:
                continue
            key = add_active_props.spawn_key(
                entity.world_id, entity.creature_id, entity.entity_type, entity.position)
            nodes.setdefault(key, []).append(sorted(by_entity.get(entity.id, []), key=lambda s: s["stat_id"]))
    return nodes


def add_node_stats(data, nodes):
    """Give each gathering node object spawn its captured `stat_overrides` (health and level)."""
    seen = {}
    for zone in data["zone_spawns"]:
        for spawn in zone.get("object_spawns", []):
            if spawn.get("entity_type") != EntityType.HARVEST_UNIT:
                continue
            key = add_active_props.spawn_key(
                zone["world_id"], spawn["creature_id"], spawn["entity_type"], spawn["position"])
            captures = nodes.get(key)
            if not captures:
                continue
            i = seen.get(key, 0)
            seen[key] = i + 1
            stats = captures[min(i, len(captures) - 1)]
            if stats:
                spawn["stat_overrides"] = stats


def _identity(spawn):
    """What makes two rows of one world the same unit: creature, position and rotation."""
    return (spawn.get("creature_id"), tuple(spawn.get("position", ())), tuple(spawn.get("rotation", ())))


def drop_duplicate_objects(data):
    """Drop the object spawns that repeat a creature spawn of their world (step 5).

    Same creature, position and rotation, compared exactly: both rows come from
    one SQL entity. Returns the number dropped per world, {world_id: count}.
    """
    dropped = {}
    for zone in data["zone_spawns"]:
        creatures = {_identity(s) for s in zone.get("creature_spawns", [])}
        objects = zone.get("object_spawns", [])
        kept = [s for s in objects if _identity(s) not in creatures]
        if len(kept) != len(objects):
            dropped[zone["world_id"]] = len(objects) - len(kept)
            zone["object_spawns"] = kept
    return dropped


def build(sql_dir, dropped=None):
    """The whole pipeline: merge, legacy objects, placeholders, active props, duplicates.

    `dropped`, a dict, receives the duplicate object spawns dropped per world.
    """
    creatures = merge_creatures(sql_dir)
    objects = legacy_objects(sql_dir)
    overlay = _overlay()

    zone_spawns = []
    for world_id in sorted(set(creatures) | set(objects) | set(overlay)):
        if world_id in overlay:
            # A placeholder world: copied in key order from the overlay.
            zone_spawns.append(dict(overlay[world_id]))
            continue

        creature_spawns = []
        if world_id in creatures:
            for spawn in creatures[world_id]["creature_spawns"]:
                spawn.pop("active_prop_id", None)  # re-added by the patch step, last
                creature_spawns.append(spawn)

        if world_id in objects:
            zone_name = objects[world_id]["zone_name"]
            object_spawns = objects[world_id]["object_spawns"]
        else:
            zone_name = creatures[world_id]["zone_name"]
            object_spawns = []

        zone_spawns.append({
            "world_id": world_id,
            "zone_name": zone_name,
            "creature_spawns": creature_spawns,
            "resource_spawns": [],  # the HarvestUnit rows live in object_spawns (see module doc)
            "object_spawns": object_spawns,
        })

    data = {"source": SOURCE, "zone_spawns": zone_spawns}
    add_active_props.patch(data, _active_props(sql_dir))
    (dropped if dropped is not None else {}).update(drop_duplicate_objects(data))
    add_node_stats(data, _node_stats(sql_dir))
    return data


def serialize(data):
    """The committed file's exact bytes: indent 2, no trailing newline."""
    return json.dumps(data, indent=2)


# ------------------------------------------------------------------ checking

def structural_diff(new, old):
    """A short per-world, per-kind summary of what differs (for --check output)."""
    messages = []
    new_zones = {z["world_id"]: z for z in new["zone_spawns"]}
    old_zones = {z["world_id"]: z for z in old["zone_spawns"]}
    for world_id in sorted(set(new_zones) | set(old_zones)):
        a, b = new_zones.get(world_id), old_zones.get(world_id)
        if a is None:
            messages.append("world %d: only in the compared file" % world_id)
            continue
        if b is None:
            messages.append("world %d: only in this build" % world_id)
            continue
        for kind in ("creature_spawns", "resource_spawns", "object_spawns"):
            added = removed = changed = 0
            old_by_id = {}
            for spawn in b[kind]:
                old_by_id.setdefault(_spawn_index_key(spawn), []).append(spawn)
            for spawn in a[kind]:
                candidates = old_by_id.get(_spawn_index_key(spawn))
                if not candidates:
                    added += 1
                elif candidates[0] != spawn:
                    changed += 1
                else:
                    candidates.pop(0)
            removed = sum(len(v) for v in old_by_id.values())
            if added or removed or changed:
                messages.append("world %d %s: +%d -%d changed %d" % (world_id, kind, added, removed, changed))
    return messages or ["JSON is equal but the bytes differ"]


def _spawn_index_key(spawn):
    return (spawn.get("creature_id"), spawn.get("entity_type"), tuple(spawn.get("position", ())))


def check(data, against):
    against = Path(against)
    if not against.exists():
        print("missing   %s" % against)
        return 1
    if serialize(data).encode("utf-8") == against.read_bytes():
        print("identical %s" % against)
        return 0
    try:
        old = json.loads(against.read_text())
    except (ValueError, UnicodeDecodeError):
        print("differs   %s: not JSON" % against)
        return 1
    print("differs   %s" % against)
    for line in structural_diff(data, old):
        print("  " + line)
    return 1


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--nf-dir", default=None,
                        help="WorldDatabase SQL dir for a re-import "
                             "(default: the committed tools/spawn_importer/nexusforever_sql)")
    parser.add_argument("--out", default=str(DEFAULT_OUT),
                        help="output JSON (default: the committed creature_spawns.json)")
    parser.add_argument("--check", nargs="?", const=str(DEFAULT_OUT), default=None,
                        help="compare the result with this file (default: the committed file) "
                             "and exit 1 on any difference")
    args = parser.parse_args()

    sql_dir = sql_directory(args.nf_dir)
    dropped = {}
    data = build(sql_dir, dropped)

    if args.check is not None:
        return check(data, args.check)

    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(serialize(data), encoding="utf-8")
    creatures = sum(len(z["creature_spawns"]) for z in data["zone_spawns"])
    objects = sum(len(z["object_spawns"]) for z in data["zone_spawns"])
    print("wrote %s (%d worlds, %d creatures, %d objects)"
          % (out, len(data["zone_spawns"]), creatures, objects))
    print("dropped %d object spawns that repeat a creature spawn (%s)"
          % (sum(dropped.values()), ", ".join("world %d: %d" % kv for kv in sorted(dropped.items()))))
    return 0


if __name__ == "__main__":
    sys.exit(main())
