"""Where Mapterhorn's elevations come from a survey, not from the 30 m world model (ADR 0049).

Mapterhorn publishes the outline of each of its sources as vector tiles, `coverage.pmtiles`. The
world model covers all land; the surveys, of 20 m and better, lie over it where a country has one.
"""

from __future__ import annotations

import math
from collections.abc import Iterator
from pathlib import Path

import shapely
from shapely.geometry.base import BaseGeometry

from maqs import tools
from maqs.config import Bbox
from maqs.pmtiles_header import PMTilesError
from maqs.pmtiles_reader import PMTilesArchive

COVERAGE_URL = "https://download.mapterhorn.com/coverage.pmtiles"
# One zoom of it, the whole world in 0.5 MB. A unit of a tile is about 100 m at 46 N there.
COVERAGE_ZOOM = 6
WORLD_MODEL = "glo30"
# The cut takes about 40 seconds; a host that hangs counts as down.
CUT_TIMEOUT_S = 600
# North of it a zoom 11 pixel is as small as a zoom 12 one at the equator, under 20 m.
FINER_SOUTH_OF = 60

# Wire types and field numbers of the Mapbox Vector Tile specification 2.1, as far as it is read.
_VARINT, _FIXED64, _BYTES, _FIXED32 = 0, 1, 2, 5
_MOVE_TO, _CLOSE = 1, 7


def fetch_coverage(cache: Path) -> Path:
    """The sources' outlines at `COVERAGE_ZOOM`, cut once; delete the file to refresh it."""
    path = cache / "mapterhorn" / f"coverage-z{COVERAGE_ZOOM}.pmtiles"
    if not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        # versatiles takes the format from the ending.
        part = path.with_name(f"{path.stem}.part{path.suffix}")
        zoom = str(COVERAGE_ZOOM)
        try:
            tools.run(
                [
                    tools.find_tool("versatiles"),
                    "convert",
                    "--min-zoom",
                    zoom,
                    "--max-zoom",
                    zoom,
                    COVERAGE_URL,
                    part,
                ],
                timeout=CUT_TIMEOUT_S,
            )
            part.replace(path)
        finally:
            part.unlink(missing_ok=True)
    return path


def surveyed(coverage: Path, box: Bbox) -> BaseGeometry:
    """The ground a survey covers, in the tiles that touch the box; PMTilesError for a file that
    is not Mapterhorn's coverage."""
    archive = PMTilesArchive(coverage)
    west, south, east, north = box
    parts: list[BaseGeometry] = []
    try:
        for x in range(_column(west), _column(east) + 1):
            for y in range(_row(north), _row(south) + 1):
                tile = archive.tile(COVERAGE_ZOOM, x, y)
                parts += _surveys(tile, x, y) if tile else ()
    except (IndexError, KeyError, UnicodeDecodeError, shapely.errors.GEOSException) as exc:
        raise PMTilesError(
            f"{coverage}: not Mapterhorn's coverage ({type(exc).__name__}: {exc});"
            " delete the file to cut it again"
        ) from exc
    return shapely.union_all(parts)


def finer_ground(coverage: Path, box: Bbox) -> BaseGeometry:
    """The ground in the box where zoom 12 shows more than zoom 11 does: a survey covers it, and it
    lies south of `FINER_SOUTH_OF`."""
    west, south, east, north = box
    if south >= FINER_SOUTH_OF:
        return shapely.MultiPolygon()
    ground = surveyed(coverage, box)
    inside = shapely.intersection(
        ground, shapely.box(west, south, east, min(north, FINER_SOUTH_OF))
    )
    parts = shapely.get_parts(shapely.make_valid(inside)).tolist()
    # A survey that only touches the box leaves a line or a point.
    return shapely.union_all([part for part in parts if part.geom_type == "Polygon"])


def _column(lon: float) -> int:
    side = 1 << COVERAGE_ZOOM
    return min(max(math.floor((lon + 180) / 360 * side), 0), side - 1)


def _row(lat: float) -> int:
    side = 1 << COVERAGE_ZOOM
    y = (1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * side
    return min(max(math.floor(y), 0), side - 1)


def _surveys(tile: bytes, x: int, y: int) -> Iterator[BaseGeometry]:
    """The polygons of every source but the world model, in degrees."""
    for number, layer in _fields(tile):
        if number != 3:
            continue
        keys: list[str] = []
        values: list[str | None] = []
        features: list[dict] = []
        extent = 4096
        for number, value in _fields(layer):
            if number == 2:
                features.append(dict(_fields(value)))
            elif number == 3:
                keys.append(value.decode())
            elif number == 4:
                values.append(next((v.decode() for n, v in _fields(value) if n == 1), None))
            elif number == 5:
                extent = value
        for feature in features:
            pairs = list(_varints(feature.get(2, b"")))
            tags = {keys[k]: values[v] for k, v in zip(pairs[::2], pairs[1::2], strict=True)}
            if tags["source"] != WORLD_MODEL:
                yield _polygon(list(_varints(feature[4])), x, y, extent)


def _polygon(commands: list[int], x: int, y: int, extent: int) -> BaseGeometry:
    """A feature's rings, joined: an outer one runs clockwise on the screen and a hole does not."""
    rings: list[list[tuple[int, int]]] = []
    i = across = down = 0
    while i < len(commands):
        command, count = commands[i] & 7, commands[i] >> 3
        i += 1
        if command == _CLOSE:
            continue
        for _ in range(count):
            across += (commands[i] >> 1) ^ -(commands[i] & 1)
            down += (commands[i + 1] >> 1) ^ -(commands[i + 1] & 1)
            i += 2
            if command == _MOVE_TO:
                rings.append([])
            rings[-1].append((across, down))
    side = 1 << COVERAGE_ZOOM

    def degrees(point: tuple[int, int]) -> tuple[float, float]:
        lon = (x + point[0] / extent) / side * 360 - 180
        lat = math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * (y + point[1] / extent) / side))))
        return lon, lat

    whole: BaseGeometry = shapely.Polygon()
    for ring in rings:
        if len(ring) < 3:
            continue
        shape = shapely.make_valid(shapely.Polygon([degrees(point) for point in ring]))
        # Clockwise stays clockwise in degrees: the tile's y runs down, and north is up.
        outer = not shapely.is_ccw(shapely.LinearRing([degrees(point) for point in ring]))
        whole = whole.union(shape) if outer else whole.difference(shape)
    return whole


def _fields(message: bytes) -> Iterator[tuple[int, int | bytes]]:
    """A protocol buffer message's fields: a number for a varint, bytes for what has a length."""
    i = 0
    while i < len(message):
        key, i = _varint(message, i)
        kind = key & 7
        if kind == _VARINT:
            value, i = _varint(message, i)
            yield key >> 3, value
        elif kind == _BYTES:
            length, i = _varint(message, i)
            if i + length > len(message):
                raise IndexError("a field runs past the end of the tile")
            yield key >> 3, message[i : i + length]
            i += length
        elif kind in (_FIXED64, _FIXED32):
            i += 8 if kind == _FIXED64 else 4
        else:
            raise IndexError(f"wire type {kind} in the tile")


def _varints(packed: bytes) -> Iterator[int]:
    i = 0
    while i < len(packed):
        value, i = _varint(packed, i)
        yield value


def _varint(data: bytes, i: int) -> tuple[int, int]:
    value = shift = 0
    while True:
        byte = data[i]
        i += 1
        value |= (byte & 0x7F) << shift
        if byte < 0x80:
            return value, i
        shift += 7
