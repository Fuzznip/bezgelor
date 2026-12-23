#!/usr/bin/env python3
"""Tests of tools/terrain/extract_floors.py on scenes made here; no client is needed.

    python3 -I tools/terrain/test_extract_floors.py
"""
import contextlib
import io
import math
import os
import sys
import tempfile
import unittest
from unittest import mock

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import extract_floors as floors  # noqa: E402
from walk import Scene  # noqa: E402


def plate(x0, z0, x1, z1, y, slope=0.0):
    """Two triangles that look up; `slope`: metres up per metre of x."""
    a, b, c, d = ((x, y + slope * (x - x0), z) for x, z in ((x0, z0), (x0, z1), (x1, z0), (x1, z1)))
    return np.array([[a, b, c], [d, c, b]], float)


def scene(pieces):
    """A scene of [(source id, faces)] of the block from (0, 0)."""
    return Scene(np.concatenate([f for _, f in pieces]), np.concatenate([[i] * len(f) for i, f in pieces]),
                 (0, -2048, 0), (256, 2048, 256))


def answers(world, area, pieces, with_terrain=False):
    """What `read_area` gives for an area whose first block holds `pieces`."""
    names = {i: 'prop' for i, _ in pieces if i}
    found = floors.surfaces(scene(pieces), names, 0, 0, 256, with_terrain)
    cells = {z * 16 + x: data for (x, z), data in floors.pack_cells(*found, 256).items()}
    return area, dict.fromkeys(range(256), b'') | cells, 0.0, []


class Columns(unittest.TestCase):
    def columns(self, pieces, names=None, with_terrain=False):
        found = floors.surfaces(scene(pieces), names or {}, 0, 0, 256, with_terrain)
        out = {}
        for square, height, ground in zip(*found):
            out.setdefault((int(square) % 256, int(square) // 256), []).append((round(float(height), 3), bool(ground)))
        return out

    def test_the_middle_of_each_square_counts(self):
        got = self.columns([(1, plate(2, 3, 4.4, 5.6, -10))])
        self.assertEqual(got, {(x, z): [(-10, False)] for x in (2, 3) for z in (3, 4, 5)})

    def test_a_slope(self):
        got = self.columns([(1, plate(0, 0, 4, 1, 0, slope=.5))])
        self.assertEqual([got[x, 0][0][0] for x in range(4)], [.25, .75, 1.25, 1.75])

    def test_floors_over_one_another_and_the_upper_of_two_close_ones(self):
        got = self.columns([(1, plate(0, 0, 1, 1, 5)), (2, plate(0, 0, 1, 1, -20)), (3, plate(0, 0, 1, 1, 5.4))])
        self.assertEqual(got, {(0, 0): [(-20, False), (5.4, False)]})

    def test_ceilings_and_invisible_volumes_are_no_floors(self):
        ceiling = plate(0, 0, 2, 2, 3)[:, ::-1]
        got = self.columns([(1, ceiling), (2, plate(0, 0, 2, 2, 9))], {2: 'art/prop/collision_cube_000.m3'})
        self.assertEqual(got, {})

    def test_terrain_only_when_asked_for(self):
        pieces = [(0, plate(0, 0, 1, 1, -30)), (1, plate(0, 0, 1, 1, 0))]
        self.assertEqual(self.columns(pieces), {(0, 0): [(0, False)]})
        self.assertEqual(self.columns(pieces, with_terrain=True), {(0, 0): [(-30, True), (0, False)]})

    def test_a_large_face_is_the_same_in_pieces(self):
        faces = np.concatenate([plate(0, 0, 256, 256, 1, slope=.01), plate(3, 3, 90, 70, 8)])
        whole = floors.raster(faces, 0, 0, 256)
        before, floors.CANDIDATES = floors.CANDIDATES, 100
        try:
            pieces = floors.raster(faces, 0, 0, 256)
        finally:
            floors.CANDIDATES = before
        np.testing.assert_array_equal(whole, pieces)
        self.assertGreaterEqual(len(whole[0]), 256 * 256 + 87 * 67)


class Rotation(unittest.TestCase):
    def test_the_two_readings_of_a_quaternion(self):
        mesh = plate(-2, -2, 2, 2, 0)
        half = math.sqrt(.5)
        one, two = floors.readings(mesh, ((1, (5, 0, 0), (0, half, 0, half)),))
        np.testing.assert_allclose(one, two, atol=1e-9)
        # |q|^2 = 1.1: by the plain formula x = 1 - 2 y^2 ... of the longer quaternion.
        y = w = half * math.sqrt(1.1)
        one, two = floors.readings(mesh, ((2, (5, 0, 0), (0, y, 0, w)),))
        matrix = np.array([[1 - 2 * y * y, 0, 2 * y * w], [0, 1, 0], [-2 * y * w, 0, 1 - 2 * y * y]])
        np.testing.assert_allclose(two, mesh @ matrix.T * 2 + (5, 0, 0), atol=1e-9)
        self.assertAlmostEqual(float(np.linalg.norm(one - two, axis=2).max()), .1 * 2 * math.sqrt(2) * math.sqrt(8))


class File(unittest.TestCase):
    AREA = 64, 64

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.out = folder.name
        self.path = os.path.join(self.out, 'Test.bzf')

    @staticmethod
    def wanted(*areas):
        return {area: set(range(256)) for area in areas}

    def make(self, areas, results):
        with contextlib.redirect_stdout(io.StringIO()) as text:
            well = floors.make_map('Test', 1, areas, {self.AREA, (3, 2)}, self.out, results, False)
        return well, text.getvalue()

    def test_written_and_read_back(self):
        pieces = [(1, plate(40, 70, 42, 72, -1004.7)), (2, plate(40, 70, 41, 71, 12.5)), (0, plate(0, 0, 1, 1, 3))]
        well, _ = self.make(self.wanted(self.AREA), lambda tasks: [answers(1, area, pieces, True) for _, area, *_ in tasks])
        self.assertTrue(well)
        found = floors.Floors(self.path)
        self.assertEqual(found.levels(40.9, 70.1), [(-1004.75, False), (12.5, False)])
        self.assertEqual(found.levels(41.0, 71.9), [(-1004.75, False)])
        self.assertEqual(found.levels(.5, .5), [(3.0, True)])
        for x, z in ((42.0, 70.0), (39.9, 70.0), (-1.0, 0.0), (1e6, 0.0)):
            self.assertEqual(found.levels(x, z), [])
        self.assertEqual(os.listdir(self.out), ['Test.bzf'])

    def test_a_later_run_reads_only_new_areas(self):
        first = [(1, plate(0, 0, 1, 1, 7))]
        self.make(self.wanted(self.AREA), lambda tasks: [answers(1, a, first) for _, a, *_ in tasks])
        read = []

        def results(tasks):
            for _, area, *_ in tasks:
                read.append(area)
                yield answers(1, area, [(1, plate(0, 0, 1, 1, 9))])
        self.make(self.wanted(self.AREA, (3, 2)), results)
        self.assertEqual(read, [(3, 2)])
        found = floors.Floors(self.path)
        self.assertEqual(found.levels(.5, .5), [(7.0, False)])
        self.assertEqual(found.levels((3 - 64) * 512 + .5, (2 - 64) * 512 + .5), [(9.0, False)])
        # Nothing new: the file is not touched.
        before = os.stat(self.path)
        self.make(self.wanted(self.AREA), lambda tasks: self.assertEqual(tasks, []) or [])
        self.assertEqual((os.stat(self.path).st_ino, os.stat(self.path).st_mtime_ns),
                         (before.st_ino, before.st_mtime_ns))

    def test_a_later_run_reads_only_new_cells_of_an_area(self):
        self.make({self.AREA: {0, 1}}, lambda tasks: [(self.AREA, {
            0: answers(1, self.AREA, [(1, plate(0, 0, 1, 1, 7))])[1][0], 1: b''}, 0.0, [])])
        read = []

        def results(tasks):
            read.extend(tasks)
            return [(self.AREA, {2: answers(1, self.AREA, [(1, plate(64, 0, 65, 1, 9))])[1][2]}, 0.0, [])]
        self.make({self.AREA: {0, 1, 2}}, results)
        self.assertEqual(read, [(1, self.AREA, {2}, False)])
        found = floors.Floors(self.path)
        self.assertEqual([found.levels(x + .5, .5) for x in (0, 32, 64)], [[(7.0, False)], [], [(9.0, False)]])
        self.assertEqual(set(found.grids()[self.AREA]), {0, 1, 2})

    def test_an_area_the_client_does_not_have_is_empty_and_not_read(self):
        read = []
        areas = self.wanted(self.AREA, (9, 9))
        self.make(areas, lambda tasks: [read.append(a) or answers(1, a, [(1, plate(0, 0, 1, 1, 7))])
                                        for _, a, *_ in tasks])
        self.assertEqual(read, [self.AREA])
        self.assertTrue(self.check([], areas)[0])

    def test_a_stopped_run_goes_on(self):
        def stopped(tasks):
            yield answers(1, (3, 2), [(1, plate(0, 0, 1, 1, 9))])
            raise KeyboardInterrupt
        with self.assertRaises(KeyboardInterrupt):
            self.make(self.wanted(self.AREA, (3, 2)), stopped)
        self.assertFalse(os.path.exists(self.path))
        read = []
        self.make(self.wanted(self.AREA, (3, 2)), lambda tasks: [read.append(a) or answers(1, a, [(1, plate(0, 0, 1, 1, 7))])
                                                      for _, a, *_ in tasks])
        self.assertEqual(read, [self.AREA])
        self.assertEqual(floors.Floors(self.path).levels((3 - 64) * 512 + .5, (2 - 64) * 512 + .5), [(9.0, False)])

    def test_an_area_is_tried_again(self):
        answers_ = [(self.AREA, '[Errno 12]', 0.0, []), (self.AREA, {}, 0.0, [])]
        with mock.patch.object(floors, 'read_once', side_effect=answers_ + answers_[:1]) as once, \
                mock.patch.object(floors.time, 'sleep'):
            self.assertEqual(floors.read_area(None), (self.AREA, {}, 0.0, []))
            self.assertEqual(once.call_count, 2)
        with mock.patch.object(floors, 'read_once', return_value=answers_[0]) as once, \
                mock.patch.object(floors.time, 'sleep'):
            self.assertEqual(floors.read_area(None), answers_[0])
            self.assertEqual(once.call_count, 3)

    def test_an_area_that_cannot_be_read_leaves_the_map_unwritten(self):
        well, text = self.make(self.wanted(self.AREA), lambda tasks: [(self.AREA, 'out of memory', 0.0, [])])
        self.assertFalse(well)
        self.assertIn('4040 could not be read: out of memory', text)
        self.assertFalse(os.path.exists(self.path))

    def check(self, stand, areas=None):
        with contextlib.redirect_stdout(io.StringIO()) as text:
            well = floors.check_map('Test', areas or self.wanted(self.AREA), stand, {1}, self.out)
        return well, text.getvalue()

    def test_the_check(self):
        pieces = [(0, plate(0, 0, 32, 32, 0)), (1, plate(0, 0, 8, 32, 10))]
        self.make(self.wanted(self.AREA), lambda tasks: [answers(1, area, pieces, True) for _, area, *_ in tasks])
        on = [(1, (x + .5, 10.2, z + .5)) for x in range(8) for z in range(10)]
        off = [(1, (x + 8.5, 10.2, z + .5)) for x in range(8) for z in range(20)]
        low = [(1, (.5, 0.0, .5)), (2, (20.5, 10.0, .5))]
        well, text = self.check(on + low)
        self.assertTrue(well, text)
        self.assertIn('of 80 captured ground creatures over the terrain 80 stand', text)
        well, text = self.check(on + off)
        self.assertFalse(well)
        self.assertIn('of 240 captured ground creatures over the terrain 80 stand', text)
        well, text = self.check(on, self.wanted(self.AREA, (1, 1)))
        self.assertFalse(well)
        self.assertIn('256 cells are missing', text)

    def test_the_check_of_a_broken_file(self):
        self.make(self.wanted(self.AREA), lambda tasks: [answers(1, a, [(1, plate(0, 0, 9, 9, 1))]) for _, a, *_ in tasks])
        with open(self.path, 'r+b') as f:
            f.truncate(os.path.getsize(self.path) - 3)
        self.assertFalse(self.check([])[0])
        os.remove(self.path)
        self.assertFalse(self.check([])[0])


class Cells(unittest.TestCase):
    def test_the_cells_round_the_units(self):
        found = [(5, 1, (40.0, 0.0, 300.0)), (6, None, (500.0, 0.0, 300.0)), (7, 3, (0.0, 0.0, 0.0))]
        (name, (world, areas, stand)), = floors.by_map(found, {5: 'A', 6: 'A'}).items()
        self.assertEqual((name, world, stand), ('A', 5, [(1, (40.0, 0.0, 300.0))]))
        rows = range(7, 12)
        self.assertEqual(areas, {(63, 64): {z * 16 + 15 for z in rows},
                                 (64, 64): {z * 16 + x for z in rows for x in (0, 1, 2, 3, 13, 14, 15)},
                                 (65, 64): {z * 16 + x for z in rows for x in (0, 1)}})

    def test_the_points_along_a_path(self):
        self.assertEqual(floors.along([[0, 5, 0], [96, 5, 0], [96, 5, 10]]),
                         [[0, 5, 0], [32, 5, 0], [64, 5, 0], [96, 5, 0], [96, 5, 10]])


if __name__ == '__main__':
    unittest.main()
