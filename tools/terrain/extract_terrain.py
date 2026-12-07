#!/usr/bin/env python3
"""Terrain heights and WorldZones for the server, from the client's map (.area) files.

Each world map (World.assetPath, e.g. Map\\Eastern) is a grid of 512 m areas,
`Map/<Map>/<Map>.ZZXX.area` (ZZ, XX: grid z and x in hex, 64 = world origin;
checked against the captured spawn heights).
An area holds 16 x 16 cells of 32 m; each cell with a heightmap has 19 x 19
uint16 heights (the 17 x 17 vertices 2 m apart plus a border row and column),
height = value / 8 - 2048 (NexusForever.IO.Area.ChnkCell and
WritableMapFileCell, which read the same files for NexusForever's .nfmap).

Output: one `<Map>.bzt` per map in the terrain directory, read by
`BezgelorData.Terrain`:

    "BZTR" | version u32 = 1 | 128 * 128 u32 grid offsets (index z * 128 + x, 0 = none)
    per grid: 256 u32 cell offsets (index y * 16 + x, 0 = no heightmap)
    per cell: 17 * 17 uint16 raw heights, row by row (z outer, x inner)

All little-endian. Only heights are kept (the client's own terrain, not props or
buildings). The files are generated from the client installation and are not part
of the repository (see docs/research/2026-10-14-flyer-death-fall.md).

Beside it, one `<Map>.bzz` per map with the WorldZone of every point, read by
`BezgelorData.ZoneMap`. A cell's Zone data (flag 0x10000000) holds four WorldZone
ids and its ZoneBound data (flag 0x00010000) 64 x 64 bytes of flags, y outer, x inner;
the zone at a point is NexusForever's MapFileCell.GetWorldZoneId: with bounds, the
flags byte at ((x mod 32) * 2, (z mod 32) * 2) of the cell picks id 2 (0x10), else
id 1 (0x08), else id 0; without bounds, id 0. The file keeps the resolved index of
each 1 m square:

    "BZZN" | version u32 = 1 | 128 * 128 u32 grid offsets (index z * 128 + x, 0 = none)
    per grid: 256 u32 cell offsets (index y * 16 + x, 0 = no zone data)
    per cell: 4 u32 WorldZone ids | u8 varied
              | if varied: 32 * 32 u8 id index of each 1 m square (z outer, x inner)

A cell whose squares all resolve to one id stores that id first and varied = 0.

Usage:
    python3 -I tools/terrain/extract_terrain.py [--maps Eastern,Western] [--out DIR]
        [--patch $XDG_DATA_HOME/bezgelor/client/Patch] [--areas DIR] [--keep] [--zones-only]

Without --maps: every map that has creature spawns in creature_spawns.json, and the maps of the
live events' own worlds (designed_live_events.json), whose spawns are in instance data.
--areas reads already extracted files (DIR/Map/<Map>/*.area) instead of running
the archive extractor ($XDG_DATA_HOME/bezgelor/re/tools/archive_extractor), which only
reads the client archive.
"""
import argparse
import json
import os
import re
import shutil
import struct
import subprocess
import sys

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DATA = os.path.join(REPO, 'apps', 'bezgelor_data', 'priv', 'data')
HOME = os.path.expanduser('~')
DEFAULT_OUT = os.environ.get('BEZGELOR_TERRAIN_DIR', os.path.join(HOME, 'Work', 'wildstar-re', 'terrain'))
DEFAULT_PATCH = os.environ.get('WILDSTAR_PATCH', os.path.join(HOME, 'Work', 'NCSOFT', 'WildStar', 'Patch'))
EXTRACTOR = os.path.join(HOME, 'Work', 'wildstar-re', 'tools', 'archive_extractor', 'bin', 'Release',
                         'net10.0', 'ArchiveExtractor')

GRIDS = 128
CHNK = 0x43484E4B
HEIGHTMAP = 0x00000001
# NexusForever.IO.Area.ChnkCellFlags.
ZONE_BOUND = 0x00010000
ZONE = 0x10000000
# NexusForever.IO.Map.Static.ZoneBoundFlags.
BOUND_ZONE1 = 0x08
BOUND_ZONE2 = 0x10
# Bytes of each cell flag's data (NexusForever.IO.Area.ChnkCell.dataSize).
FLAG_SIZES = [722, 16, 8450, 8450, 8450, 4, 64, 16, 4225, 2178, 4, 578, 1, 4624, 2312, 8450,
              4096, 2312, 2312, 2312, 2312, 1, 16, 16900, 8, 8450, 21316, 4096, 16, 8450, 8450, 2312]
NAME = re.compile(r'^[A-Za-z0-9]+\.([0-9A-Fa-f]{2})([0-9A-Fa-f]{2})\.area$')


def parse_area(data, zones=None):
    """{cell index: 289 raw heights} for one area file; with `zones` (a dict), also
    {cell index: (4 WorldZone ids, 1024 id indexes or None)} into it."""
    magic, = struct.unpack_from('<I', data, 0)
    if magic not in (0x61726561, 0x41524541):
        raise ValueError('not an area file')
    cells = {}
    pos = 8
    while pos + 8 <= len(data):
        cmagic, csize = struct.unpack_from('<II', data, pos)
        pos += 8
        if cmagic == CHNK:
            parse_chnk(data, pos, pos + csize, cells, zones)
        pos += csize
    return cells


def flag_offset(flags, flag):
    """Offset of `flag`'s data after the cell's flags word: the data of each set flag
    follows in bit order (NexusForever ChnkCell.Read)."""
    offset = 0
    for i in range(32):
        bit = 1 << i
        if bit == flag:
            return offset
        if flags & bit:
            offset += FLAG_SIZES[i]
    raise ValueError(flag)


def parse_chnk(data, pos, end, cells, zones=None):
    last = 0
    while pos + 4 <= end:
        info, = struct.unpack_from('<I', data, pos)
        pos += 4
        index = ((info >> 24) & 0xFF) + last
        size = info & 0x00FFFFFF
        last = index + 1
        flags, = struct.unpack_from('<I', data, pos)
        if flags & HEIGHTMAP and index < 256:
            raw = struct.unpack_from('<361H', data, pos + 4)
            # vertices 1..17 of the 19 x 19 (border dropped), z outer, x inner
            cells[index] = [raw[(y + 1) * 19 + (x + 1)] for y in range(17) for x in range(17)]
        if zones is not None and flags & ZONE and index < 256:
            ids = struct.unpack_from('<4I', data, pos + 4 + flag_offset(flags, ZONE))
            squares = None
            if flags & ZONE_BOUND:
                bounds = data[pos + 4 + flag_offset(flags, ZONE_BOUND):][:4096]
                squares = [zone_index(bounds[(z * 2) * 64 + x * 2]) for z in range(32) for x in range(32)]
            zones[index] = (ids, squares)
        pos += size


def zone_index(bound):
    """The WorldZone id index a ZoneBound flags byte picks (NexusForever
    MapFileCell.GetWorldZoneId): 2, else 1, else 0."""
    if bound & BOUND_ZONE2:
        return 2
    if bound & BOUND_ZONE1:
        return 1
    return 0


def write_map(path, grids):
    """grids: {(gx, gz): {cell index: heights}}."""
    header = 8 + GRIDS * GRIDS * 4
    grid_offsets = [0] * (GRIDS * GRIDS)
    body = bytearray()
    for (gx, gz) in sorted(grids):
        cells = grids[(gx, gz)]
        start = header + len(body)
        grid_offsets[gz * GRIDS + gx] = start
        cell_table = [0] * 256
        cell_data = bytearray()
        for index in sorted(cells):
            cell_table[index] = start + 256 * 4 + len(cell_data)
            cell_data += struct.pack('<289H', *cells[index])
        body += struct.pack('<256I', *cell_table) + cell_data
    tmp = path + '.tmp'
    with open(tmp, 'wb') as f:
        f.write(b'BZTR' + struct.pack('<I', 1))
        f.write(struct.pack('<%dI' % (GRIDS * GRIDS), *grid_offsets))
        f.write(body)
    os.replace(tmp, path)


def write_zones(path, grids):
    """grids: {(gx, gz): {cell index: (ids, squares or None)}}."""
    header = 8 + GRIDS * GRIDS * 4
    grid_offsets = [0] * (GRIDS * GRIDS)
    body = bytearray()
    for (gx, gz) in sorted(grids):
        cells = grids[(gx, gz)]
        start = header + len(body)
        grid_offsets[gz * GRIDS + gx] = start
        cell_table = [0] * 256
        cell_data = bytearray()
        for index in sorted(cells):
            ids, squares = cells[index]
            ids = list(ids)
            used = set(squares) if squares else {0}
            if len(used) == 1:
                ids[0] = ids[used.pop()]
                squares = None
            cell_table[index] = start + 256 * 4 + len(cell_data)
            cell_data += struct.pack('<4IB', *ids, 1 if squares else 0)
            if squares:
                cell_data += bytes(squares)
        body += struct.pack('<256I', *cell_table) + cell_data
    tmp = path + '.tmp'
    with open(tmp, 'wb') as f:
        f.write(b'BZZN' + struct.pack('<I', 1))
        f.write(struct.pack('<%dI' % (GRIDS * GRIDS), *grid_offsets))
        f.write(body)
    os.replace(tmp, path)


def maps_with_spawns():
    worlds = json.load(open(os.path.join(DATA, 'World.json')))
    rows = worlds if isinstance(worlds, list) else next(v for v in worlds.values() if isinstance(v, list))
    asset = {r['ID']: r['assetPath'].replace('\\', '/').split('/')[-1] for r in rows if r.get('assetPath')}
    spawns = json.load(open(os.path.join(DATA, 'creature_spawns.json')))
    names = {asset[z['world_id']] for z in spawns['zone_spawns']
             if z['world_id'] in asset and z.get('creature_spawns')}
    return sorted(names | {asset[w] for w in event_worlds() if w in asset})


def event_worlds():
    """The worlds only a live event opens (apps/bezgelor_data/priv/data/designed_live_events.json)."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..',
                        'apps', 'bezgelor_data', 'priv', 'data', 'designed_live_events.json')
    with open(path) as f:
        return [w for e in json.load(f)['events'] for w in e.get('world_ids', [])]


def extract(map_name, patch, work):
    out = os.path.join(work, 'areas')
    env = dict(os.environ)
    env.setdefault('DOTNET_ROOT', os.path.join(HOME, '.local', 'share', 'mise', 'installs', 'dotnet', '10.0.401'))
    subprocess.run([EXTRACTOR, 'extract-dir', os.path.join(patch, 'ClientData.index'), 'Map/' + map_name, out,
                    '--ext=.area'], check=True, env=env, stdout=subprocess.DEVNULL)
    return out


def convert(map_name, areas_root, out_dir, heights=True):
    folder = None
    base = os.path.join(areas_root, 'Map')
    for name in os.listdir(base) if os.path.isdir(base) else []:
        if name.lower() == map_name.lower():
            folder = os.path.join(base, name)
    if folder is None:
        print(f'{map_name}: no area files')
        return None
    grids = {}
    zone_grids = {}
    for fname in sorted(os.listdir(folder)):
        m = NAME.match(fname)
        # low-detail copies (<Map>_Low.XXYY.area) are skipped, as NexusForever does
        if not m or '_low' in fname.lower():
            continue
        gz, gx = int(m.group(1), 16), int(m.group(2), 16)
        if gx >= GRIDS or gz >= GRIDS:
            continue
        zones = {}
        with open(os.path.join(folder, fname), 'rb') as f:
            cells = parse_area(f.read(), zones)
        if cells:
            grids.setdefault((gx, gz), {}).update(cells)
        if zones:
            zone_grids.setdefault((gx, gz), {}).update(zones)
    path = os.path.join(out_dir, map_name + '.bzt')
    if heights:
        write_map(path, grids)
        ncells = sum(len(c) for c in grids.values())
        print(f'{map_name}: {len(grids)} areas, {ncells} cells -> {path} ({os.path.getsize(path) // 1024} KiB)')
    zpath = os.path.join(out_dir, map_name + '.bzz')
    write_zones(zpath, zone_grids)
    nzones = sum(len(c) for c in zone_grids.values())
    varied = sum(1 for c in zone_grids.values() for ids, sq in c.values() if sq and len(set(sq)) > 1)
    print(f'{map_name}: {nzones} zone cells ({varied} with borders) -> {zpath} ({os.path.getsize(zpath) // 1024} KiB)')
    return path


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--maps', help='comma-separated map names (World.assetPath without Map\\)')
    ap.add_argument('--out', default=DEFAULT_OUT)
    ap.add_argument('--patch', default=DEFAULT_PATCH)
    ap.add_argument('--areas', help='already extracted area files (contains Map/<Map>/)')
    ap.add_argument('--keep', action='store_true', help='keep the extracted area files')
    ap.add_argument('--zones-only', action='store_true', help='write only the zone files (.bzz)')
    args = ap.parse_args()
    maps = args.maps.split(',') if args.maps else maps_with_spawns()
    os.makedirs(args.out, exist_ok=True)
    for map_name in maps:
        if args.areas:
            convert(map_name, args.areas, args.out, heights=not args.zones_only)
            continue
        work = os.path.join(args.out, '.work-' + map_name)
        try:
            convert(map_name, extract(map_name, args.patch, work), args.out, heights=not args.zones_only)
        finally:
            if not args.keep:
                shutil.rmtree(work, ignore_errors=True)
    return 0


if __name__ == '__main__':
    sys.exit(main())
