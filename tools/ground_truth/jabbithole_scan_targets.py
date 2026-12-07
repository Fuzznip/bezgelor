#!/usr/bin/env python3
"""
Scientist scan targets from Jabbithole's database (writes
apps/bezgelor_data/priv/data/scan_targets_reference.json).

Usage:
    python3 -I tools/ground_truth/jabbithole_scan_targets.py JABBITHOLE_SQL [--data-dir DIR] [--out FILE]
    python3 -I tools/ground_truth/jabbithole_scan_targets.py JABBITHOLE_SQL --check

JABBITHOLE_SQL is the PostgreSQL dump of Jabbithole's database (the "data reloaded" users' copy,
jabbithole-data-reloaded-users-free.sql, about 650 MB); only its path_missions,
path_mission_creatures and creatures tables are read. --data-dir is the extracted client tables
(BEZGELOR_DATA_DIR: creatures_part*.json, texts.json); the captured spawns come from
apps/bezgelor_data/priv/data/creature_spawns.json.

The client tables link no creature to a Scientist scan mission, so
tools/tbl_extractor/path_mission_targets.py derives them (creatures tagged "M<mission>") or guesses
them (creatures near the mission whose name holds a word of its title). Jabbithole recorded, from
players' addons, which creatures each mission counted (path_mission_creatures; a mission's game_id is
its PathMission id). Jabbithole identifies a creature by name and world, not by Creature2 id, so each
is matched to the Creature2 rows of that name (English LocalizedText) captured in that world; a name
that only one Creature2 row has is taken even when no capture has it. A name with no Creature2 row,
or several none of which is captured in that world, is left out: the file holds ids only, no names.
The run says how many were left out.

`BezgelorData.Paths.scan_targets/1` adds these creatures to the derived ones: a mission keeps every
target it had (provenance: reference, the ids derived by name).
"""
import argparse
import collections
import glob
import json
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DATA = ROOT / "apps/bezgelor_data/priv/data"
OUT = DATA / "scan_targets_reference.json"
TABLES = ("path_missions", "path_mission_creatures", "creatures")


def read_dump(path):
    """The rows of TABLES from a pg_dump's COPY blocks: {table: [dict]}."""
    tables = {t: [] for t in TABLES}
    table, cols = None, None
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            if table is None:
                m = re.match(r"COPY (\w+) \((.*)\) FROM stdin;", line)
                if m and m.group(1) in tables:
                    table, cols = m.group(1), [c.strip() for c in m.group(2).split(",")]
                continue
            if line.startswith("\\."):
                table = None
                continue
            tables[table].append(dict(zip(cols, line.rstrip("\n").split("\t"))))
    return tables


def client(data_dir):
    texts = json.load(open(os.path.join(data_dir, "texts.json")))
    texts = texts.get("texts", texts)
    by_name = collections.defaultdict(set)
    for f in sorted(glob.glob(os.path.join(data_dir, "creatures_part*.json"))):
        d = json.load(open(f))
        rows = d if isinstance(d, list) else next(v for v in d.values() if isinstance(v, list))
        for r in rows:
            name = texts.get(str(r.get("localizedTextIdName") or 0), "").strip().lower()
            if name:
                by_name[name].add(r["ID"])
    return by_name


def build(dump, data_dir):
    by_name = client(data_dir)
    spawned = collections.defaultdict(set)
    for zone in json.load(open(DATA / "creature_spawns.json"))["zone_spawns"]:
        for s in zone["creature_spawns"]:
            spawned[zone["world_id"]].add(s["creature_id"])
    scans = json.load(open(DATA / "path_mission_targets.json"))["scans"]

    missions = {r["id"]: int(r["game_id"]) for r in dump["path_missions"]}
    creatures = {r["id"]: r for r in dump["creatures"]}
    listed = collections.defaultdict(set)
    for r in dump["path_mission_creatures"]:
        if r.get("enabled") == "t" and r["path_mission_id"] in missions:
            listed[missions[r["path_mission_id"]]].add(r["creature_id"])

    out, left_out = {}, set()
    for mission in sorted(int(k) for k in scans):
        found = set()
        for jid in listed.get(mission, ()):
            c = creatures.get(jid)
            if not c:
                continue
            name = c["name"].strip()
            world = int(c["worldid"]) if c.get("worldid", "\\N").isdigit() else None
            rows = by_name.get(name.lower(), set())
            here = {cid for cid in rows if world is not None and cid in spawned[world]}
            if here:
                found |= here
            elif len(rows) == 1:
                found |= rows
            else:
                left_out.add((name, world))
        if found:
            out[str(mission)] = {"creatures": sorted(found)}
    if left_out:
        print(f"{len(left_out)} creature names matched no id and are left out", file=sys.stderr)
    return {
        "_comment": ("Scientist scan targets recorded by Jabbithole (path_mission_creatures), matched to Creature2 by "
                     "name and world; written by tools/ground_truth/jabbithole_scan_targets.py, do not edit. Added to "
                     "path_mission_targets.json's scans by BezgelorData.Paths.scan_targets/1."),
        "provenance": "reference",
        "missions": out,
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("dump")
    ap.add_argument("--data-dir", default=os.environ.get("BEZGELOR_DATA_DIR",
                    os.path.expanduser("~/.local/share/bezgelor/data")))
    ap.add_argument("--out", default=str(OUT))
    ap.add_argument("--check", action="store_true", help="fail when the committed file is stale")
    a = ap.parse_args()
    result = build(read_dump(a.dump), a.data_dir)
    text = json.dumps(result, indent=1, ensure_ascii=False) + "\n"
    if a.check:
        if open(a.out).read() != text:
            sys.exit(f"{a.out} is stale: run tools/ground_truth/jabbithole_scan_targets.py")
        print(f"{a.out} is current")
        return
    open(a.out, "w").write(text)
    m = result["missions"]
    print(f"wrote {a.out}: {len(m)} missions, {sum(len(v['creatures']) for v in m.values())} creatures")


if __name__ == "__main__":
    main()
