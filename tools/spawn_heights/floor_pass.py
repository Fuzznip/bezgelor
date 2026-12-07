#!/usr/bin/env python3
"""Lower guessed spawns that float above a floor we have evidence for.

A guessed spawn (`provenance: guess` in `instances/*.json` and `designed_spawns.json`) usually got its
height from a WorldLocation2 marker or a copied position. Markers are often drawn above the floor (objective
anchors, quest-direction points), and the client draws a standing unit at the height the server sends, so
such a unit floats (Protogames Academy's Iruki Boldbeard, Stormtalon's Lair's intro units).

This pass changes only the height of guessed spawns, and only where there is floor evidence:

  terrain    the client's terrain height under the unit (`<Map>.bzt`, tools/terrain/extract_terrain.py),
             accepted only where the ground there is the floor: at least 3 WorldLocation2 markers or captured
             units within 50 m stand on the terrain (within 1 m), and they are most (60 %) of those there;
  captured   the median height of the 3 nearest captured units (NexusForever world database) within 30 m,
             accepted when the 3 lie within 3 m of each other (one level).

A unit is left alone when a marker or captured unit within 15 m (not its own anchor, 0.5 m) stands within
1.5 m of its height: something real is at that height (an upper floor, a deck, a ledge), and when it is
more than 30 m above the floor (another level, not a float). Any other unit more than 1.5 m above its
floor is lowered onto it; its old height and the evidence go into a `height` record
(`provenance: derived`). The spawn's own provenance stays `guess` (its x and z are still guessed;
docs/design/provenance.md: a record that mixes classes takes guess). Captured positions are never read
for writing, and spawns of any other provenance are not changed.

Usage:
    python3 -I tools/spawn_heights/floor_pass.py [--data DIR] [--terrain DIR ...] [--world-table World.json]
        [--write] [--report FILE]

Without --write it prints what it would change. --report writes the per-unit table (ids and numbers only).
The terrain files are generated from the client and are not part of the repository; the result of the
pass is (the `height` records), and apps/bezgelor_data/test/bezgelor_data/floor_pass_test.exs checks it.
"""
import argparse, glob, json, math, os, statistics, struct, sys
from collections import defaultdict

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
DATA = os.path.join(ROOT, 'apps', 'bezgelor_data', 'priv', 'data')
XDG = os.environ.get('XDG_DATA_HOME', os.path.expanduser('~/.local/share'))

LIMIT = 1.0          # m above the floor that counts as floating (Iruki Boldbeard, 1.31 m up, was reported)
NEIGHBOUR_R = 30.0   # m, captured neighbours
CONFIRM_R = 50.0     # m, markers and captured units that show the terrain is the floor there
MAX_DROP = 30.0      # m, a larger gap is another level (a platform, a deck), not a float: not changed
LEVEL_R = 15.0       # m, something real at the unit's height
OWN_ANCHOR = 0.5     # m, the marker the unit was placed at
CONFIRM_DY = 1.0
CONFIRM_MIN = 3
CONFIRM_SHARE = 0.6
CAPTURED_SPREAD = 3.0


class Terrain:
    """`<Map>.bzt` heights (BezgelorData.Terrain's format; tools/terrain/check_spawns.py)."""

    def __init__(self, path):
        self.b = open(path, 'rb').read()
        assert self.b[:4] == b'BZTR'

    def _u32(self, off):
        return struct.unpack_from('<I', self.b, off)[0]

    def height(self, x, z):
        tx, tz = x + 64 * 512, z + 64 * 512
        gx, gz = int(tx // 512), int(tz // 512)
        if not (0 <= gx < 128 and 0 <= gz < 128):
            return None
        g = self._u32(8 + (gz * 128 + gx) * 4)
        if not g:
            return None
        cx, cz = int(tx // 32) & 15, int(tz // 32) & 15
        c = self._u32(g + (cz * 16 + cx) * 4)
        if not c:
            return None

        def v(ix, iz):
            return struct.unpack_from('<H', self.b, c + (iz * 17 + ix) * 2)[0] / 8.0 - 2048.0
        vx, vz = int(math.floor(tx / 2)), int(math.floor(tz / 2))
        lx, lz = vx & 15, vz & 15
        sx, sz = tx / 2 - vx, tz / 2 - vz
        p1, p2 = v(lx + 1, lz), v(lx, lz + 1)
        if sx + sz < 1:
            p0 = v(lx, lz)
            h = p0 + (p1 - p0) * sx + (p2 - p0) * sz
        else:
            p3 = v(lx + 1, lz + 1)
            h = p3 + (p2 - p3) * (1 - sx) + (p1 - p3) * (1 - sz)
        # an empty vertex (the hole value) is no ground
        return None if h <= -2047.0 or h > 3000 else h


class Grid:
    def __init__(self, points, cell=32.0):
        self.cell, self.g = cell, defaultdict(list)
        for p in points:
            self.g[(int(p[0] // cell), int(p[2] // cell))].append(p)

    def near(self, x, z, r):
        n = int(math.ceil(r / self.cell))
        cx, cz = int(x // self.cell), int(z // self.cell)
        out = []
        for i in range(cx - n, cx + n + 1):
            for j in range(cz - n, cz + n + 1):
                for p in self.g.get((i, j), ()):
                    d = math.hypot(p[0] - x, p[2] - z)
                    if d <= r:
                        out.append((d, p))
        out.sort(key=lambda t: t[0])
        return out


def load_json(path):
    text = open(path, encoding='utf-8').read()
    return text, json.loads(text)


def write_like(path, text, doc):
    original = json.loads(text)
    for indent in (1, 2, None):
        for ea in (True, False):
            s = json.dumps(original, indent=indent, ensure_ascii=ea)
            for tail in ('\n', ''):
                if s + tail == text:
                    open(path, 'w', encoding='utf-8').write(json.dumps(doc, indent=indent, ensure_ascii=ea) + tail)
                    return
    sys.exit('%s: unknown JSON layout, not written' % path)


def guessed_units(data):
    """(file, doc, spawn dict, world) for every spawn in the covered files."""
    files = {}
    for f in sorted(glob.glob(os.path.join(data, 'instances', '*.json'))):
        text, doc = load_json(f)
        files[f] = (text, doc)
        docs = doc.get('instances', [doc]) if isinstance(doc, dict) else doc
        for d in docs:
            if not isinstance(d, dict):
                continue
            for s in d.get('spawns') or []:
                if isinstance(s, dict) and 'position' in s:
                    yield f, s, s.get('world_id', d.get('world_id'))
    f = os.path.join(data, 'designed_spawns.json')
    text, doc = load_json(f)
    files[f] = (text, doc)
    for s in doc['spawns']:
        yield f, s, s['world_id']
    guessed_units.files = files


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--data', default=DATA)
    ap.add_argument('--terrain', action='append',
                    default=None, help='directory of <Map>.bzt files (repeatable; default $BEZGELOR_TERRAIN_DIR '
                                       'and $XDG_DATA_HOME/bezgelor/terrain)')
    ap.add_argument('--world-table', default=os.path.join(XDG, 'bezgelor', 'public-data', 'World.json'))
    ap.add_argument('--locations', default=os.path.join(XDG, 'bezgelor', 'public-data', 'world_locations.json'))
    ap.add_argument('--write', action='store_true')
    ap.add_argument('--report')
    args = ap.parse_args()
    tdirs = args.terrain or [d for d in (os.environ.get('BEZGELOR_TERRAIN_DIR'), os.path.join(XDG, 'bezgelor', 'terrain')) if d]

    world_rows = json.load(open(args.world_table))
    if isinstance(world_rows, dict):
        world_rows = next(v for v in world_rows.values() if isinstance(v, list))
    maps = {r['ID']: r['assetPath'].replace('\\', '/').split('/')[-1] for r in world_rows}
    terrains = {}

    def terrain(world):
        if world not in terrains:
            terrains[world] = None
            for d in tdirs:
                p = os.path.join(d, '%s.bzt' % maps.get(world, ''))
                if os.path.exists(p):
                    terrains[world] = Terrain(p)
                    break
        return terrains[world]

    captured = defaultdict(list)
    for z in json.load(open(os.path.join(args.data, 'creature_spawns.json')))['zone_spawns']:
        for s in z['creature_spawns']:
            captured[z['world_id']].append(tuple(s['position']))
    markers = defaultdict(list)
    for r in json.load(open(args.locations))['worldlocation2']:
        markers[r['worldId']].append((r['position0'], r['position1'], r['position2']))
    cgrid = {w: Grid(v) for w, v in captured.items()}
    mgrid = {w: Grid(v) for w, v in markers.items()}

    rows, changed = [], set()
    for f, s, w in list(guessed_units(args.data)):
        if s.get('provenance') != 'guess' or w is None:
            continue
        x, y, z = s['position']
        if 'height' in s:  # an earlier pass or a hand fix: judge from the height it had
            y0 = s['height']['was']
        else:
            y0 = y
        near_c = cgrid[w].near(x, z, CONFIRM_R) if w in cgrid else []
        near_m = mgrid[w].near(x, z, CONFIRM_R) if w in mgrid else []
        others = [(d, p) for d, p in near_c + near_m if d > OWN_ANCHOR]
        near_c = [(d, p) for d, p in near_c if d <= NEIGHBOUR_R]
        level = any(d <= LEVEL_R and abs(p[1] - y0) <= 1.5 for d, p in others)
        floor, basis = None, None
        t = terrain(w)
        h = t.height(x, z) if t else None
        if h is not None:
            conf = [(d, p) for d, p in others if t.height(p[0], p[2]) is not None]
            on = [1 for d, p in conf if abs(p[1] - t.height(p[0], p[2])) <= CONFIRM_DY]
            if len(on) >= CONFIRM_MIN and len(on) >= CONFIRM_SHARE * len(conf):
                floor = h
                basis = ('terrain', '%d of %d markers and captured units within %g m stand on the terrain' % (len(on), len(conf), CONFIRM_R))
        if floor is None:
            c3 = [p[1] for d, p in near_c[:3]]
            if len(c3) == 3 and max(c3) - min(c3) <= CAPTURED_SPREAD:
                floor = statistics.median(c3)
                basis = ('captured', 'median height of the 3 nearest captured units (%.2f, %.2f, %.2f) within %g m' % (tuple(sorted(c3)) + (NEIGHBOUR_R,)))
        sid = s.get('id', s.get('creature_id'))
        row = {'file': os.path.relpath(f, args.data), 'id': sid, 'world': w, 'y': y0,
               'floor': None if floor is None else round(floor, 2), 'basis': basis and basis[0], 'level': level}
        rows.append(row)
        row['gap'] = floor is not None and y0 - floor > MAX_DROP
        if floor is None or level or y0 - floor <= LIMIT or row['gap']:
            continue
        new_y = round(floor, 2)
        s['position'] = [x, new_y, z]
        s['height'] = {
            'was': y0,
            'basis': ('Floor-height pass (tools/spawn_heights/floor_pass.py): the unit stood %.2f m above the floor; '
                      '%s: %s.' % (y0 - floor, 'the terrain height under it' if basis[0] == 'terrain' else 'captured neighbours', basis[1])),
            'provenance': 'derived',
        }
        row['new_y'] = new_y
        changed.add(f)

    fixed = [r for r in rows if 'new_y' in r]
    above = [r for r in rows if r['floor'] is not None and r['y'] - r['floor'] > LIMIT]
    print('guessed units %d; with floor evidence %d (terrain %d, captured %d); above it by more than %.1f m: %d; '
          'lowered %d; kept for a level at their height %d; kept for a gap over %g m %d; without evidence %d' % (
              len(rows), sum(r['floor'] is not None for r in rows), sum(r['basis'] == 'terrain' for r in rows),
              sum(r['basis'] == 'captured' for r in rows), LIMIT, len(above), len(fixed),
              sum(r['level'] for r in above), MAX_DROP, sum(r['gap'] and not r['level'] for r in above),
              sum(r['floor'] is None for r in rows)))
    if args.report:
        with open(args.report, 'w') as out:
            json.dump(rows, out, indent=0)
    if args.write:
        for f in sorted(changed):
            text, doc = guessed_units.files[f]
            write_like(f, text, doc)
            print('wrote', os.path.relpath(f, ROOT))


if __name__ == '__main__':
    main()
