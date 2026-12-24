"""Administrative boundary relations as areas: read, chosen by the region's clip, put in a tree,
simplified and encoded."""

from __future__ import annotations

import math
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path

import numpy as np
import osmium
import shapely
from shapely.geometry.base import BaseGeometry

from maqs.config import AREA_LEVEL_NAMES
from maqs.geometry import M_PER_DEG_LAT, M_PER_DEG_LON_EQUATOR, encode_polyline
from maqs.steps.base import Anomaly

# In the order of the `areas` table's name columns.
NAME_KEYS = ("name", "name:it", "name:de", "name:fr", "name:fur", "name:sl", "name:en")

# How much of an area must lie inside another one, or inside the clip, to count as held by it. Not
# all of it: the relations of different levels do not always share every border way.
HELD_SHARE = 0.99

SIMPLIFY_TOLERANCE_M = 50.0


@dataclass(frozen=True)
class Area:
    """One administrative area: its relation id, level name, names by OSM key, and outline."""

    relation_id: int
    level: str
    names: Mapping[str, str | None]
    geometry: BaseGeometry


@dataclass(frozen=True)
class _Relation:
    level: str
    names: dict[str, str | None]
    way_ids: tuple[int, ...]


def _level(tags: osmium.osm.TagList, by_admin_level: Mapping[str, str]) -> str | None:
    """The level name of an administrative boundary, or None for anything else."""
    if tags.get("boundary") != "administrative":
        return None
    return by_admin_level.get(tags.get("admin_level", ""))


def read_areas(pbf: Path, levels: Mapping[int, str]) -> tuple[list[Area], list[Anomaly]]:
    """Every administrative relation whose `admin_level` is in `levels`, as an area.

    osmium builds an outline only from a complete set of border ways that closes. A relation
    without one is skipped and reported: `incomplete` when the file lacks some of its ways, as it
    does for a neighbour across the extract's edge, `open_outline` when they are all there and OSM
    itself is broken. A relation without a name is skipped too.
    """
    by_admin_level = {str(admin_level): level for admin_level, level in levels.items()}
    way_ids: set[int] = set()
    relations: dict[int, _Relation] = {}
    outlines: dict[int, BaseGeometry] = {}
    factory = osmium.geom.WKBFactory()
    for obj in osmium.FileProcessor(str(pbf)).with_areas():
        if isinstance(obj, osmium.osm.Way):
            way_ids.add(obj.id)
        elif isinstance(obj, osmium.osm.Relation):
            level = _level(obj.tags, by_admin_level)
            # osmium makes areas of these two types only; a `multilinestring` is one shared border.
            if level is None or obj.tags.get("type") not in ("boundary", "multipolygon"):
                continue
            relations[obj.id] = _Relation(
                level,
                {key: obj.tags.get(key) or None for key in NAME_KEYS},
                tuple(m.ref for m in obj.members if m.type == "w"),
            )
        elif (
            # Areas can come before their relations, so they are told by their own copy of the tags.
            isinstance(obj, osmium.osm.Area)
            and not obj.from_way()
            and _level(obj.tags, by_admin_level) is not None
            # A relation whose outline is open can come out as an area without rings.
            and obj.num_rings()[0] > 0
        ):
            outlines[obj.orig_id()] = shapely.from_wkb(factory.create_multipolygon(obj))
    areas: list[Area] = []
    anomalies: list[Anomaly] = []
    for relation_id, relation in relations.items():
        if relation_id not in outlines:
            missing = sum(way not in way_ids for way in relation.way_ids)
            kind = "incomplete" if missing else "open_outline"
            message = (
                f"{missing} of {len(relation.way_ids)} border ways are not in the extract; skipped"
                if missing
                else "the border ways do not close; skipped"
            )
            anomalies.append(Anomaly(kind, f"relation/{relation_id}", message))
        elif relation.names["name"] is None:
            message = f"a {relation.level} without a name; skipped"
            anomalies.append(Anomaly("unnamed", f"relation/{relation_id}", message))
        else:
            areas.append(Area(relation_id, relation.level, relation.names, outlines[relation_id]))
    return areas, anomalies


def _share_inside(geometry: BaseGeometry, holder: BaseGeometry) -> float:
    if shapely.covers(holder, geometry):
        return 1.0
    return shapely.area(shapely.intersection(geometry, holder)) / shapely.area(geometry)


def keep_inside(areas: Sequence[Area], clip: BaseGeometry) -> list[Area]:
    """The areas with at least 99 % of their outline inside the region's clip, each still whole."""
    shapely.prepare(clip)
    return [a for a in areas if _share_inside(a.geometry, clip) >= HELD_SHARE]


def parent_ids(areas: Sequence[Area]) -> dict[int, int | None]:
    """Each area's parent: the smallest area of a larger level that holds it, or None."""
    rank = {level: i for i, level in enumerate(AREA_LEVEL_NAMES)}
    geometries = np.array([a.geometry for a in areas], dtype=object)
    size = shapely.area(geometries)
    shapely.prepare(geometries)
    holders: dict[int, list[int]] = {}
    pairs = shapely.STRtree(geometries).query(geometries, predicate="intersects")
    for child, holder in pairs.T.tolist():
        if rank[areas[holder].level] < rank[areas[child].level]:
            holders.setdefault(child, []).append(holder)
    parents: dict[int, int | None] = {a.relation_id: None for a in areas}
    for child, candidates in holders.items():
        for holder in sorted(candidates, key=lambda i: (size[i], areas[i].relation_id)):
            if _share_inside(geometries[child], geometries[holder]) >= HELD_SHARE:
                parents[areas[child].relation_id] = areas[holder].relation_id
                break
    return parents


def metres_per_degree(areas: Sequence[Area]) -> np.ndarray:
    """Metres per degree of longitude and of latitude, on a plane that is true at the areas' middle
    latitude: a few per cent off at the edges of a large region, the same for everything there."""
    _, south, _, north = shapely.total_bounds([a.geometry for a in areas])
    middle = math.radians((south + north) / 2)
    return np.array([M_PER_DEG_LON_EQUATOR * math.cos(middle), M_PER_DEG_LAT])


def simplified(areas: Sequence[Area]) -> list[BaseGeometry]:
    """Each area's outline for drawing, in the order given.

    The areas of one level are simplified together, so two neighbours keep one common border. The
    tolerance is in metres, on one plane for both sides of every border (`metres_per_degree`).
    """
    out: list[BaseGeometry] = [a.geometry for a in areas]
    if not areas:
        return out
    scale = metres_per_degree(areas)
    for level in {a.level for a in areas}:
        own = [i for i, a in enumerate(areas) if a.level == level]
        metres = shapely.transform([out[i] for i in own], lambda c: c * scale)
        simple = shapely.coverage_simplify(metres, SIMPLIFY_TOLERANCE_M)
        for i, geometry in zip(own, shapely.transform(simple, lambda c: c / scale), strict=True):
            out[i] = geometry
    return out


def encode_outline(geometry: BaseGeometry) -> str:
    """The outline as polyline6 rings: `;` between the rings of a polygon, the outer one first,
    and `,` between polygons. Every ring is closed."""
    return ",".join(
        ";".join(
            encode_polyline(shapely.get_coordinates(ring).tolist())
            for ring in (polygon.exterior, *polygon.interiors)
        )
        for polygon in shapely.get_parts(geometry)
    )
