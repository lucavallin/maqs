"""Cuts the curvature layer's roads at area borders and adds up the road length of each area.

Every stretch of road goes to one area, the smallest that holds it, so an area's total is that of
the areas below it plus its own ground, and nothing in it counts twice.
"""

from __future__ import annotations

import sqlite3
from collections import defaultdict
from collections.abc import Mapping, Sequence
from contextlib import closing
from dataclasses import dataclass, replace
from pathlib import Path

import numpy as np
import shapely

from maqs.boundaries.areas import Area, metres_per_degree
from maqs.config import AREA_LEVEL_NAMES
from maqs.curvature.score import MERGE_MIN_M
from maqs.geometry import cumulative_m, decode_polyline
from maqs.sqlite_out import open_readonly
from maqs.steps.base import StepError

# A road that is the border on the ground is drawn beside it or crosses it over and over, and the
# curvature layer's vertex merge moves a line by up to MERGE_MIN_M. A way therefore changes area
# only where it goes further than that beyond the border.
BESIDE_BORDER_M = MERGE_MIN_M
# A shorter piece joins its neighbour.
MIN_PIECE_M = 1.0


@dataclass(frozen=True)
class Road:
    """One row of the curvature layer's `segments`: an OSM way with its stored geometry."""

    osm_way_id: int
    highway: str
    length_m: float
    geometry: str


@dataclass(frozen=True)
class RoadPiece:
    """The stretch of a way that lies in one area, in metres along its stored geometry."""

    osm_way_id: int
    from_m: float
    to_m: float
    area_relation_id: int
    highway: str


@dataclass(frozen=True)
class _Stretch:
    """A stretch of a way and the index of its area, None outside every area."""

    from_m: float
    to_m: float
    owner: int | None


def read_segments(path: Path) -> list[Road]:
    """The roads of a finished curvature file, by way id; StepError when it can't be read."""
    if not path.exists():
        raise StepError(f"{path.name} is not there: build the curvature layer first")
    query = "SELECT osm_way_id, highway, length_m, geometry FROM segments ORDER BY osm_way_id"
    return [Road(*row) for row in _rows(path, query)]


def require_same_extract(path: Path, osm_timestamp: str | None) -> None:
    """StepError unless the curvature file was made from OSM data of this time: a road moved or
    split since then would lie in the wrong place, and its way id could be gone."""
    stored = [row[0] for row in _rows(path, "SELECT osm_timestamp FROM metadata")]
    if stored != [osm_timestamp]:
        theirs = (stored[0] if stored else None) or "an unknown time"
        raise StepError(
            f"{path.name} was made from the OSM data of {theirs}, and this build reads that of"
            f" {osm_timestamp or 'an unknown time'}: rebuild them together with"
            " --layers curvature,boundaries --force"
        )


def _rows(path: Path, query: str) -> list[tuple]:
    try:
        with closing(open_readonly(path)) as conn:
            return conn.execute(query).fetchall()
    except sqlite3.DatabaseError as exc:
        raise StepError(f"cannot read {path.name}: {exc}") from exc


def road_pieces(roads: Sequence[Road], areas: Sequence[Area]) -> list[RoadPiece]:
    """The roads cut at area borders, in the order given and along each way.

    A piece belongs to the smallest area that holds it: a municipality before a district, a
    district before a region, and the smaller of two areas of one level. A stretch outside every
    area has no piece. Where a way runs within BESIDE_BORDER_M of the area it is in, it stays in
    it; no piece is shorter than MIN_PIECE_M unless the whole way is.
    """
    # A way whose points are all one has nothing to count.
    roads = [r for r in roads if r.length_m > 0]
    if not roads or not areas:
        return []
    # In metres on a plane, so that a distance means the same in every direction.
    scale = metres_per_degree(areas)
    ground, relation_ids = _ground(areas, scale)
    lines = np.array([shapely.LineString(decode_polyline(r.geometry)) for r in roads])
    lines = shapely.transform(lines, lambda c: c * scale)
    way, owner = shapely.STRtree(ground).query(lines)
    shapely.prepare(ground)
    whole = shapely.covers(ground[owner], lines[way])
    # On a border two areas can cover a way. The first in order has it.
    whole_owner: dict[int, int] = {}
    for w, o in sorted(zip(way[whole].tolist(), owner[whole].tolist(), strict=True)):
        whole_owner.setdefault(w, o)
    meets = ~whole & shapely.intersects(ground[owner], lines[way])
    near: dict[int, list[int]] = defaultdict(list)
    for w, o in zip(way[meets].tolist(), owner[meets].tolist(), strict=True):
        near[w].append(o)
    pieces: list[RoadPiece] = []
    for index, r in enumerate(roads):
        if index in whole_owner:
            stretches = [_Stretch(0.0, r.length_m, whole_owner[index])]
        elif index in near:
            points = shapely.get_coordinates(lines[index])
            distances = _distances(r)
            stretches = _cut(points, distances, ground, sorted(near[index]))
            stretches = _settled(_without_slivers(stretches), points, distances, ground)
        else:
            continue
        pieces.extend(
            RoadPiece(r.osm_way_id, s.from_m, s.to_m, relation_ids[s.owner], r.highway)
            for s in stretches
            if s.owner is not None
        )
    return pieces


def length_by_area(
    pieces: Sequence[RoadPiece], parents: Mapping[int, int | None]
) -> dict[tuple[int, str], float]:
    """Metres of road by area and `highway`, an area's own pieces and those of every area below
    it."""
    lengths: dict[tuple[int, str], float] = defaultdict(float)
    for piece in pieces:
        area: int | None = piece.area_relation_id
        while area is not None:
            lengths[area, piece.highway] += piece.to_m - piece.from_m
            area = parents[area]
    return dict(lengths)


def _ground(areas: Sequence[Area], scale: np.ndarray) -> tuple[np.ndarray, list[int]]:
    """What each area holds and no smaller one does, and its relation id, smallest area first.

    No two grounds overlap. Most districts and regions are left with little or nothing.
    """
    outlines = shapely.transform(np.array([a.geometry for a in areas]), lambda c: c * scale)
    size = shapely.area(outlines)
    order = sorted(
        range(len(areas)),
        key=lambda i: (-AREA_LEVEL_NAMES.index(areas[i].level), size[i], areas[i].relation_id),
    )
    ground = outlines[order]
    shapely.prepare(ground)
    larger, smaller = shapely.STRtree(ground).query(ground, predicate="intersects")
    pairs = smaller < larger
    larger, smaller = larger[pairs], smaller[pairs]
    overlap = ~shapely.touches(ground[larger], ground[smaller])
    taken: dict[int, list[int]] = defaultdict(list)
    for i, j in zip(larger[overlap].tolist(), smaller[overlap].tolist(), strict=True):
        taken[i].append(j)
    left = ground.copy()
    for i, js in taken.items():
        left[i] = shapely.difference(ground[i], shapely.union_all(ground[js]))
    return left, [areas[i].relation_id for i in order]


def _distances(r: Road) -> np.ndarray:
    """Metres along the way to each stored vertex. Rounding the vertices to six decimals changes
    the length by up to half a metre, so the last is `length_m` and none is beyond it."""
    distances = np.minimum(cumulative_m(decode_polyline(r.geometry)), r.length_m)
    distances[-1] = r.length_m
    return distances


def _cut(
    points: np.ndarray, distances: np.ndarray, ground: np.ndarray, near: Sequence[int]
) -> list[_Stretch]:
    """The way's stretches, each with one owner among the grounds `near` it."""
    pairs = shapely.linestrings(np.stack([points[:-1], points[1:]], axis=1))
    # Cutting pair by pair tells where along the way a crossing is, also where the way meets itself.
    breaks = [distances]
    for owner in near:
        crossing = np.flatnonzero(
            shapely.intersects(ground[owner], pairs)
            & ~shapely.contains_properly(ground[owner], pairs)
        )
        inside = shapely.intersection(pairs[crossing], ground[owner])
        ends, pair = shapely.get_coordinates(inside, return_index=True)
        pair = crossing[pair]
        start, along = points[pair], points[pair + 1] - points[pair]
        share = np.einsum("ij,ij->i", ends - start, along) / np.einsum("ij,ij->i", along, along)
        length = distances[pair + 1] - distances[pair]
        # The last digit of the sum can land beyond the far end, and beyond the way's.
        breaks.append(
            np.clip(distances[pair] + share * length, distances[pair], distances[pair + 1])
        )
    cuts = np.unique(np.concatenate(breaks))
    middles = shapely.points(_at((cuts[:-1] + cuts[1:]) / 2, points, distances))
    owners = np.full(len(middles), -1)
    for owner in reversed(near):
        owners[shapely.covers(ground[owner], middles)] = owner
    stretches: list[_Stretch] = []
    for start, end, owner in zip(
        cuts[:-1].tolist(), cuts[1:].tolist(), owners.tolist(), strict=True
    ):
        _append(stretches, _Stretch(start, end, None if owner < 0 else owner))
    return stretches


def _without_slivers(stretches: Sequence[_Stretch]) -> list[_Stretch]:
    """The stretches with each one shorter than MIN_PIECE_M joined to the one before it, or to the
    one after it at the start of the way."""
    long: list[_Stretch] = []
    for stretch in stretches:
        if stretch.to_m - stretch.from_m >= MIN_PIECE_M:
            _append(long, stretch)
        elif long:
            _append(long, replace(stretch, owner=long[-1].owner))
    if not long:
        # A way of a metre or two, or one with nothing but slivers.
        longest = max(stretches, key=lambda s: s.to_m - s.from_m)
        long = [replace(longest, to_m=stretches[-1].to_m)]
    long[0] = replace(long[0], from_m=stretches[0].from_m)
    return long


def _settled(
    stretches: Sequence[_Stretch], points: np.ndarray, distances: np.ndarray, ground: np.ndarray
) -> list[_Stretch]:
    """The stretches without those that only follow a border.

    A stretch that stays within BESIDE_BORDER_M of the area the way is in joins it. When the way
    does leave, it changes area where it last crossed the border, not where it got that far. The
    slivers must be gone: a way that starts a hair inside an area would otherwise stay in it for
    as long as it follows the border on the other side.
    """
    settled: list[_Stretch] = []
    for stretch in stretches:
        inside = settled[-1].owner if settled else None
        if inside is not None and stretch.owner != inside:
            count = 2 + int((stretch.to_m - stretch.from_m) / BESIDE_BORDER_M)
            along = np.linspace(stretch.from_m, stretch.to_m, count)
            samples = shapely.points(_at(along, points, distances))
            if shapely.dwithin(ground[inside], samples, BESIDE_BORDER_M).all():
                stretch = replace(stretch, owner=inside)
        _append(settled, stretch)
    return settled


def _at(along: np.ndarray, points: np.ndarray, distances: np.ndarray) -> np.ndarray:
    """The points at these distances along the way."""
    return np.column_stack([np.interp(along, distances, points[:, axis]) for axis in (0, 1)])


def _append(stretches: list[_Stretch], stretch: _Stretch) -> None:
    """Add a stretch at the end, joined to the last one when that has the same owner."""
    if stretches and stretches[-1].owner == stretch.owner:
        stretches[-1] = replace(stretches[-1], to_m=stretch.to_m)
    else:
        stretches.append(stretch)
