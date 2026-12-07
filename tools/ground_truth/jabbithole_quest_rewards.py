#!/usr/bin/env python3
"""
Quest reward items: the client's Quest2Reward rows against Jabbithole's database, by game version.

Usage:
    python3 -I tools/ground_truth/jabbithole_quest_rewards.py JABBITHOLE_SQL

JABBITHOLE_SQL is the PostgreSQL dump of Jabbithole's database (the "data reloaded" users' copy,
jabbithole-data-reloaded-users-free.sql, about 650 MB); its quests and quest_reward_items tables are read.
Quest2Reward comes from the extracted client tables (BEZGELOR_DATA_DIR, quest_rewards.json).

Each Jabbithole reward row names the Quest2Reward row it was seen as (game_reward_id), the item
(game_id_item) and the game version it was last seen in (last_seen_in; 7 is Drop 5, the version of the
archived pages, and 8 the one after it). A row is:

  * `same`: our Quest2Reward row of that id rewards that item for that quest;
  * `changed`: our row of that id rewards another item;
  * `gone`: our client has no row of that id.

The script prints the counts by version, and the item ids on each side of the quests that differ. It writes
nothing: issue #239 and the engineering note "Quest reward items and the game version" quote its output.
"""
import collections
import json
import os
import re
import statistics
import sys


def read_dump(path, tables):
    out = {t: [] for t in tables}
    table, cols = None, None
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            if table is None:
                m = re.match(r"COPY (\w+) \((.*)\) FROM stdin;", line)
                if m and m.group(1) in out:
                    table, cols = m.group(1), [c.strip() for c in m.group(2).split(",")]
                continue
            if line.startswith("\\."):
                table = None
                continue
            out[table].append(dict(zip(cols, line.rstrip("\n").split("\t"))))
    return out


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    dump = read_dump(sys.argv[1], ("quests", "quest_reward_items"))
    data_dir = os.environ.get("BEZGELOR_DATA_DIR", os.path.expanduser("~/.local/share/bezgelor/data"))
    d = json.load(open(os.path.join(data_dir, "quest_rewards.json")))
    rows = d if isinstance(d, list) else next(v for v in d.values() if isinstance(v, list))
    ours_by_id = {r["ID"]: r for r in rows}
    ours = collections.defaultdict(set)
    for r in rows:
        if r["quest2RewardTypeId"] == 1:  # an item
            ours[r["quest2Id"]].add(r["objectId"])

    quest_ids = {q["id"]: int(q["game_id"]) for q in dump["quests"] if q.get("game_id", "").isdigit()}
    by_version = collections.defaultdict(collections.Counter)
    theirs = collections.defaultdict(set)
    for r in dump["quest_reward_items"]:
        if r["enabled"] != "t" or r["quest_id"] not in quest_ids or not r["game_id_item"].isdigit():
            continue
        quest, item = quest_ids[r["quest_id"]], int(r["game_id_item"])
        theirs[quest].add(item)
        if r["game_reward_id"].isdigit():
            o = ours_by_id.get(int(r["game_reward_id"]))
            kind = "same" if o and o["quest2Id"] == quest and o["objectId"] == item else "changed" if o else "gone"
            by_version[r["last_seen_in"]][kind] += 1

    print("Reward rows by the version Jabbithole last saw them in (7 = Drop 5, 8 = the version after it):")
    print("| version | rows | same | changed | gone | same share |")
    print("|---|---:|---:|---:|---:|---:|")
    for v in sorted(by_version, key=lambda x: int(x) if x.isdigit() else -1):
        c = by_version[v]
        n = sum(c.values())
        print(f"| {v} | {n} | {c['same']} | {c['changed']} | {c['gone']} | {100 * c['same'] / n:.0f}% |")

    same = sum(1 for q, items in theirs.items() if items == ours.get(q, set()))
    only_ours, only_theirs = [], []
    for q, items in theirs.items():
        only_ours += list(ours.get(q, set()) - items)
        only_theirs += list(items - ours.get(q, set()))
    print(f"\nQuests with reward items in Jabbithole: {len(theirs)}; the same item list as our client: {same}.")
    print(f"Items only our client rewards: {len(only_ours)}, median Item2 id {statistics.median(only_ours):.0f}.")
    print(f"Items only Jabbithole saw rewarded: {len(only_theirs)}, median Item2 id {statistics.median(only_theirs):.0f}.")


if __name__ == "__main__":
    main()
