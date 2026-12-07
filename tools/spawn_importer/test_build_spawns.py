"""Tests for build_spawns.py.

    python3 -I -m unittest discover -s tools/spawn_importer

No NexusForever checkout and no committed SQL are needed: small synthetic SQL
files on a temporary directory exercise the pipeline (the creature merge, the
legacy object import and its tutorial skip, the placeholder overlay and the
active-prop patch and the duplicate rule), plus the serializer and the --check comparison.
"""

import io
import json
import os
import shutil
import sys
import tempfile
import unittest
import contextlib
from pathlib import Path

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import build_spawns  # noqa: E402
import add_active_props  # noqa: E402


# Two zones of one world (the merge joins them), one Tutorial file the object
# import must skip, and a second world with a collidable object.
ZONE_A = """\
-- --------------------------------------
-- Zone A
SET @WORLD = 22;
SET @GUID = (SELECT IFNULL(MAX(`id`), 0) FROM `entity`);
INSERT INTO `entity` (`Id`, `Type`, `Creature`, `World`, `Area`, `X`, `Y`, `Z`, `RX`, `RY`, `RZ`, `DisplayInfo`, `OutfitInfo`, `Faction1`, `Faction2`) VALUES
    (@GUID+1, 0, 100, @WORLD, 5, 1.0, 2.0, 3.0, 0.0, 0.0, 0.0, 111, 0, 7, 7);
INSERT INTO `entity` (`Id`, `Type`, `Creature`, `World`, `Area`, `X`, `Y`, `Z`, `RX`, `RY`, `RZ`, `DisplayInfo`, `OutfitInfo`, `Faction1`, `Faction2`) VALUES
    (@GUID+1, 10, 200, @WORLD, 5, 4.0, 5.0, 6.0, 0.0, 0.0, 0.0, 222, 0, 7, 7);
"""

ZONE_B = """\
-- --------------------------------------
-- Zone B
SET @WORLD = 22;
SET @GUID = (SELECT IFNULL(MAX(`id`), 0) FROM `entity`);
INSERT INTO `entity` (`Id`, `Type`, `Creature`, `World`, `Area`, `X`, `Y`, `Z`, `RX`, `RY`, `RZ`, `DisplayInfo`, `OutfitInfo`, `Faction1`, `Faction2`) VALUES
    (@GUID+1, 0, 101, @WORLD, 6, 7.0, 8.0, 9.0, 0.0, 0.0, 0.0, 333, 0, 8, 8);
"""

# The Tutorial capture is imported as creature spawns, never as objects.
TUTORIAL = """\
-- --------------------------------------
-- Tutorial
SET @WORLD = 3460;
SET @GUID = (SELECT IFNULL(MAX(`id`), 0) FROM `entity`);
INSERT INTO `entity` (`Id`, `Type`, `Creature`, `World`, `Area`, `X`, `Y`, `Z`, `RX`, `RY`, `RZ`, `DisplayInfo`, `OutfitInfo`, `Faction1`, `Faction2`) VALUES
    (@GUID+1, 10, 999, @WORLD, 0, 10.0, 11.0, 12.0, 0.0, 0.0, 0.0, 444, 0, 8, 8);
"""

# Carries an ActivePropId; the patch must attach it to the matching spawn.
PROPS = """\
-- --------------------------------------
-- Props
SET @WORLD = 99;
SET @GUID = (SELECT IFNULL(MAX(`id`), 0) FROM `entity`);
INSERT INTO `entity` (`Id`, `Type`, `Creature`, `World`, `Area`, `X`, `Y`, `Z`, `RX`, `RY`, `RZ`, `DisplayInfo`, `OutfitInfo`, `Faction1`, `Faction2`, `ActivePropId`) VALUES
    (@GUID+1, 32, 300, @WORLD, 5, 4.0, 5.0, 6.0, 0.0, 0.0, 0.0, 222, 0, 7, 7, 5501),
    (@GUID+2, 8, 301, @WORLD, 5, 7.0, 8.0, 9.0, 0.0, 0.0, 0.0, 223, 0, 7, 7, 5502);
"""

# The same Simple unit twice in one world (a creature spawn and, from the legacy
# object import, an object spawn), a second Flingatron, and a CollectableUnit that
# only the object import writes.
DUPLICATES = """\
-- --------------------------------------
-- Duplicates
SET @WORLD = 51;
SET @GUID = (SELECT IFNULL(MAX(`id`), 0) FROM `entity`);
INSERT INTO `entity` (`Id`, `Type`, `Creature`, `World`, `Area`, `X`, `Y`, `Z`, `RX`, `RY`, `RZ`, `DisplayInfo`, `OutfitInfo`, `Faction1`, `Faction2`) VALUES
    (@GUID+1, 10, 30840, @WORLD, 1584, 1530.084, -875.4863, -3119.088, 2.290296, 0.0, 0.0, 26772, 0, 219, 219),
    (@GUID+2, 10, 30840, @WORLD, 1584, 1499.479, -887.2398, -3062.958, 1.809005, 0.0, 0.0, 26772, 0, 219, 219),
    (@GUID+3, 8, 12919, @WORLD, 1584, 10.0, 20.0, 30.0, 0.0, 0.0, 0.0, 999, 0, 219, 219);
"""


# A gathering node (HarvestUnit, entity type 5) with its captured health (stat 0) and level (stat
# 10), another stat that is not taken, a collectable unit and a quest object of the HarvestUnit
# type (a Fallen Tree, faction 988) whose stats are not taken.
NODES = """\
-- --------------------------------------
-- Nodes
SET @WORLD = 98;
SET @GUID = (SELECT IFNULL(MAX(`id`), 0) FROM `entity`);
INSERT INTO `entity` (`Id`, `Type`, `Creature`, `World`, `Area`, `X`, `Y`, `Z`, `RX`, `RY`, `RZ`, `DisplayInfo`, `OutfitInfo`, `Faction1`, `Faction2`) VALUES
    (@GUID+1, 5, 18563, @WORLD, 5, 1.0, 1.0, 1.0, 0.0, 0.0, 0.0, 27356, 0, 876, 876),
    (@GUID+2, 8, 302, @WORLD, 5, 2.0, 2.0, 2.0, 0.0, 0.0, 0.0, 223, 0, 7, 7),
    (@GUID+3, 5, 30796, @WORLD, 5, 3.0, 3.0, 3.0, 0.0, 0.0, 0.0, 224, 0, 988, 988);
INSERT INTO `entity_stats` (`Id`, `Stat`, `Value`) VALUES
    (@GUID+1, 0, 1540),
    (@GUID+1, 10, 10),
    (@GUID+1, 15, 0),
    (@GUID+2, 0, 55),
    (@GUID+2, 10, 3),
    (@GUID+3, 0, 416),
    (@GUID+3, 10, 7);
"""


class SyntheticPipeline(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp(prefix="build-spawns-test-"))
        self.addCleanup(shutil.rmtree, self.dir, True)
        (self.dir / "Instance" / "Tutorial").mkdir(parents=True)
        (self.dir / "Zone A.sql").write_text(ZONE_A)
        (self.dir / "Zone B.sql").write_text(ZONE_B)
        (self.dir / "Instance" / "Tutorial" / "Tutorial.sql").write_text(TUTORIAL)
        (self.dir / "Props.sql").write_text(PROPS)
        (self.dir / "Duplicates.sql").write_text(DUPLICATES)
        (self.dir / "Nodes.sql").write_text(NODES)

    def build(self):
        with contextlib.redirect_stderr(io.StringIO()):
            return build_spawns.build(self.dir)

    def test_creature_merge_joins_zones_of_one_world(self):
        data = self.build()
        zone = next(z for z in data["zone_spawns"] if z["world_id"] == 22)
        # Zone A's two entities (a creature and a Simple unit) and Zone B's one.
        self.assertEqual([s["creature_id"] for s in zone["creature_spawns"]], [100, 200, 101])
        self.assertEqual(zone["zone_name"], "Zone A (+1 more)")

    def test_legacy_object_import_takes_non_creature_types_only(self):
        with contextlib.redirect_stderr(io.StringIO()):
            objects = build_spawns.legacy_objects(self.dir)
        # Zone A's entity type 10; the merge keeps type-0 rows as creatures.
        self.assertEqual([s["creature_id"] for s in objects[22]["object_spawns"]], [200])
        self.assertEqual(objects[22]["object_spawns"][0]["entity_type"], 10)
        self.assertEqual(objects[22]["object_spawns"][0]["display_info"], 222)

    def test_an_object_that_repeats_a_creature_spawn_is_dropped(self):
        data = self.build()
        # Zone A's Simple unit 200 is a creature spawn; its object row was the same unit twice.
        zone = next(z for z in data["zone_spawns"] if z["world_id"] == 22)
        self.assertEqual([s["creature_id"] for s in zone["creature_spawns"]], [100, 200, 101])
        self.assertEqual(zone["object_spawns"], [])

    def test_the_duplicate_rule_is_creature_position_and_rotation(self):
        data = self.build()
        zone = next(z for z in data["zone_spawns"] if z["world_id"] == 51)
        # Both Flingatrons stay creature spawns and their object rows go (a unit at the same
        # spot facing another way is a unit of its own: the next test). The CollectableUnit
        # is only an object.
        self.assertEqual([(s["creature_id"], s["rotation"][0]) for s in zone["creature_spawns"]],
                         [(30840, 2.290296), (30840, 1.809005)])
        self.assertEqual([s["creature_id"] for s in zone["object_spawns"]], [12919])

    def test_drop_duplicate_objects_counts_per_world(self):
        spawn = {"creature_id": 1, "position": [0.0, 0.0, 0.0], "rotation": [0.5, 0.0, 0.0]}
        turned = dict(spawn, rotation=[0.6, 0.0, 0.0])
        data = {"zone_spawns": [
            {"world_id": 7, "creature_spawns": [dict(spawn)], "object_spawns": [dict(spawn), turned]},
            {"world_id": 8, "creature_spawns": [], "object_spawns": [dict(spawn)]}]}
        self.assertEqual(build_spawns.drop_duplicate_objects(data), {7: 1})
        self.assertEqual(data["zone_spawns"][0]["object_spawns"], [turned])
        self.assertEqual(data["zone_spawns"][1]["object_spawns"], [spawn])

    def test_resource_spawns_stay_empty(self):
        data = self.build()
        for zone in data["zone_spawns"]:
            self.assertEqual(zone["resource_spawns"], [])

    def test_tutorial_objects_are_skipped_but_creatures_are_kept(self):
        data = self.build()
        zone = next(z for z in data["zone_spawns"] if z["world_id"] == 3460)
        self.assertEqual([s["creature_id"] for s in zone["creature_spawns"]], [999])
        self.assertEqual(zone["object_spawns"], [])

    def test_active_prop_id_is_appended_last(self):
        data = self.build()
        zone = next(z for z in data["zone_spawns"] if z["world_id"] == 99)
        creature = next(s for s in zone["creature_spawns"] if s["creature_id"] == 300)
        self.assertEqual(creature["active_prop_id"], 5501)
        self.assertEqual(list(creature)[-1], "active_prop_id")
        object_spawn = next(s for s in zone["object_spawns"] if "active_prop_id" in s)
        self.assertEqual(object_spawn["active_prop_id"], 5502)
        self.assertEqual(list(object_spawn)[-1], "active_prop_id")

    def test_a_gathering_node_keeps_its_captured_health_and_level(self):
        zone = next(z for z in self.build()["zone_spawns"] if z["world_id"] == 98)
        node, other, tree = zone["object_spawns"]
        self.assertEqual(node["stat_overrides"],
                         [{"stat_id": 0, "value": 1540.0}, {"stat_id": 10, "value": 10.0}])
        self.assertNotIn("stat_overrides", other)
        self.assertNotIn("stat_overrides", tree)

    def test_overlay_adds_placeholder_worlds(self):
        data = self.build()
        ids = [z["world_id"] for z in data["zone_spawns"]]
        self.assertEqual(ids, sorted(ids))
        self.assertEqual(ids, [22, 51, 98, 99, 1537, 1634, 3460])
        placeholder = next(z for z in data["zone_spawns"] if z["world_id"] == 1537)
        self.assertEqual(placeholder["creature_spawns"], [])
        self.assertEqual(placeholder["sub_zones"], ["Cryo Awakening Protocol"])

    def test_source_names_the_world_database(self):
        self.assertEqual(self.build()["source"], build_spawns.SOURCE)


class Serializer(unittest.TestCase):
    def test_indent_two_and_no_trailing_newline(self):
        data = {"source": "x", "zone_spawns": []}
        text = build_spawns.serialize(data)
        self.assertEqual(text, json.dumps(data, indent=2))
        self.assertFalse(text.endswith("\n"))

    def test_two_serializations_are_equal(self):
        data = {"source": "x", "zone_spawns": [{"world_id": 1}]}
        self.assertEqual(build_spawns.serialize(data), build_spawns.serialize(data))


class ValueSplitting(unittest.TestCase):
    def test_splits_on_commas_outside_strings_and_parentheses(self):
        self.assertEqual(build_spawns._split_values("1, 'a,b', 2"), ["1", "'a,b'", "2"])

    def test_keeps_parenthesised_expressions_together(self):
        self.assertEqual(build_spawns._split_values("@GUID+1, 0, (1, 2), 3"),
                         ["@GUID+1", "0", "(1, 2)", "3"])


class SqlDirectory(unittest.TestCase):
    def test_falls_back_to_the_committed_sql(self):
        self.assertEqual(build_spawns.sql_directory("/nonexistent"),
                         build_spawns.DEFAULT_SQL_DIR)

    def test_uses_a_directory_that_holds_sql(self):
        tmp = Path(tempfile.mkdtemp(prefix="build-spawns-nf-"))
        self.addCleanup(shutil.rmtree, tmp, True)
        (tmp / "x.sql").write_text("SET @WORLD = 1;")
        self.assertEqual(build_spawns.sql_directory(tmp), tmp)


class Check(unittest.TestCase):
    def _data(self):
        return {"source": "x", "zone_spawns": [
            {"world_id": 1, "zone_name": "A", "creature_spawns": [], "resource_spawns": [],
             "object_spawns": []}]}

    def test_identical(self):
        tmp = Path(tempfile.mkdtemp(prefix="build-spawns-check-"))
        self.addCleanup(shutil.rmtree, tmp, True)
        path = tmp / "x.json"
        path.write_text(build_spawns.serialize(self._data()))
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertEqual(build_spawns.check(self._data(), path), 0)
        self.assertIn("identical", out.getvalue())

    def test_missing(self):
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertEqual(build_spawns.check(self._data(), "/nonexistent/x.json"), 1)
        self.assertIn("missing", out.getvalue())

    def test_structural_diff_reports_added_and_removed(self):
        old = {"source": "x", "zone_spawns": [
            {"world_id": 1, "zone_name": "A", "creature_spawns": [
                {"creature_id": 1, "entity_type": 0, "position": [0, 0, 0]},
                {"creature_id": 2, "entity_type": 0, "position": [0, 0, 1]}],
             "resource_spawns": [], "object_spawns": []}]}
        new = {"source": "x", "zone_spawns": [
            {"world_id": 1, "zone_name": "A", "creature_spawns": [
                {"creature_id": 1, "entity_type": 0, "position": [0, 0, 0]},
                {"creature_id": 3, "entity_type": 0, "position": [0, 0, 2]}],
             "resource_spawns": [], "object_spawns": []}]}
        messages = build_spawns.structural_diff(new, old)
        self.assertTrue(any("world 1 creature_spawns: +1 -1" in m for m in messages), messages)

    def test_structural_diff_reports_a_world_only_in_one(self):
        old = {"source": "x", "zone_spawns": [
            {"world_id": 1, "zone_name": "A", "creature_spawns": [], "resource_spawns": [],
             "object_spawns": []}]}
        new = {"source": "x", "zone_spawns": [
            {"world_id": 2, "zone_name": "B", "creature_spawns": [], "resource_spawns": [],
             "object_spawns": []}]}
        messages = build_spawns.structural_diff(new, old)
        self.assertTrue(any("world 1: only in the compared file" in m for m in messages), messages)
        self.assertTrue(any("world 2: only in this build" in m for m in messages), messages)


if __name__ == "__main__":
    unittest.main()
