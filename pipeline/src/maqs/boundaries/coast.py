"""Cuts areas at the shore.

Many boundary relations reach into the sea, some to the edge of the territorial waters. OSM draws
the coastline (`natural=coastline`) with the land on its left, so the coastlines in the region's own
extract are enough to tell an area's land from its sea. What OSM draws as inland water stays part of
the area: lakes, rivers above their mouth, and a lagoon whose coastline runs along its outer shore.

Two limits. Sea that no coastline in the area touches counts as land, because nothing there tells
the two apart. And a coastline drawn the wrong way round is noticed only by an area in which it
contradicts the rest of the shore or encloses sea. Where one reversed way is an area's whole shore,
that area keeps its sea and loses its land, and only a larger area with more of the shore reports
it.
"""

from __future__ import annotations

from collections.abc import Sequence
from dataclasses import replace
from pathlib import Path

import numpy as np
import osmium
import shapely
from shapely.geometry.base import BaseGeometry

from maqs.boundaries.areas import Area
from maqs.steps.base import Anomaly

# OSM's own grid. Crossings of a border and the coast are rounded to it, so two neighbours cut one
# by one get the same point on the border they share.
GRID_DEG = 1e-7
# A piece of a face's outline within this distance of the coastline lies on it: rounding a crossing
# moves the line by less.
ON_COAST_DEG = 2e-7
# About a metre. A contradiction shorter than this, or in a face narrower than this, is not
# reported: where a border and the coastline are drawn centimetres apart, the sliver between them
# has the coastline within reach on both sides.
MIN_CONTRADICTION_DEG = 1e-5


def read_coastline(pbf: Path) -> list[BaseGeometry]:
    """The file's coastline ways, in their drawing direction. A node without a location is left
    out; the extract cuts the coastline only outside its own area."""
    lines: list[BaseGeometry] = []
    ways_only = osmium.filter.EntityFilter(osmium.osm.WAY)
    for way in osmium.FileProcessor(str(pbf)).with_locations().with_filter(ways_only):
        if way.tags.get("natural") != "coastline":
            continue
        points = [(n.lon, n.lat) for n in way.nodes if n.location.valid()]
        if len(points) > 1:
            lines.append(shapely.LineString(points))
    return lines


def cut_at_shore(
    areas: Sequence[Area], coastline: Sequence[BaseGeometry]
) -> tuple[list[Area], list[Anomaly]]:
    """The areas without their sea, in the order given; one that no coastline meets is untouched.

    An area with no land left is dropped and reported (`no_land`). Where a coastline ends inside an
    area, it encloses nothing there: that part stays as it is and is reported (`open_coast`). A
    shore whose direction can't be right is reported too (`coast_direction`), and the longer side
    of it decides.
    """
    lines = np.array(coastline, dtype=object)
    tree = shapely.STRtree(lines)
    cut: list[Area] = []
    anomalies: list[Anomaly] = []
    for area in areas:
        meeting = lines[tree.query(area.geometry, predicate="intersects")]
        if len(meeting) == 0:
            cut.append(area)
            continue
        land, ends_inside, wrong_way = _land(area.geometry, meeting)
        if ends_inside:
            message = "a coastline ends inside the area, which keeps its sea there"
            anomalies.append(Anomaly("open_coast", f"relation/{area.relation_id}", message))
        if wrong_way:
            message = "a coastline in the area looks drawn the wrong way round; check the outline"
            anomalies.append(Anomaly("coast_direction", f"relation/{area.relation_id}", message))
        if land is None:
            message = "the area is all sea; skipped"
            anomalies.append(Anomaly("no_land", f"relation/{area.relation_id}", message))
        else:
            cut.append(area if land is area.geometry else replace(area, geometry=land))
    return cut, anomalies


def _land(area: BaseGeometry, coastline: np.ndarray) -> tuple[BaseGeometry | None, bool, bool]:
    """The part of `area` left of the coastline, None without any; whether a coastline ends inside
    it; and whether one looks drawn the wrong way round.

    The border and the coastline together divide the area into faces. A coastline forms part of the
    outline of the faces on both sides of it, which tells land from sea; a face it is no part of,
    such as an exclave inland, is land.
    """
    network = shapely.union_all([shapely.boundary(area), *coastline], grid_size=GRID_DEG)
    collected, cuts, dangles, _ = shapely.polygonize_full([network])
    shapely.prepare(area)
    faces = shapely.get_parts(collected)
    faces = faces[shapely.contains(area, shapely.point_on_surface(faces))]
    faces = shapely.orient_polygons(faces)
    left, right, enclosed = _shore(faces, coastline)
    is_land = left >= right
    # A face has the coast on one side only, and sea with coast all around it is an island.
    contradicted = np.minimum(left, right) > MIN_CONTRADICTION_DEG
    width = 2 * shapely.area(faces) / shapely.length(faces)
    wrong_way = (contradicted | (enclosed & ~is_land)) & (width > MIN_CONTRADICTION_DEG)
    loose = shapely.get_parts([cuts, dangles])
    middles = shapely.line_interpolate_point(loose, 0.5, normalized=True)
    ends_inside = bool(shapely.contains_properly(area, middles).any())
    if not is_land.any():
        return None, ends_inside, bool(wrong_way.any())
    land = shapely.coverage_union_all(faces[is_land])
    # The border may have gained the points where the coastline touches it, which the neighbour cut
    # there has too. Without any, the area is as it was.
    if is_land.all() and shapely.get_num_coordinates(land) == shapely.get_num_coordinates(area):
        land = area
    return land, ends_inside, bool(wrong_way.any())


def _shore(faces: np.ndarray, coastline: np.ndarray) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """For each face: how much of its outline has it on the coastline's left and how much on the
    right, in degrees, and whether its outer ring is coast all the way round. Outer rings run
    anticlockwise and inner ones clockwise, so a face is on the left of its own outline."""
    rings, face_of_ring = shapely.get_rings(faces, return_index=True)
    starts, ends, ring = _segments((rings, np.arange(len(rings))))
    coast_starts, coast_ends, _ = _segments((coastline, np.arange(len(coastline))))
    coast = shapely.linestrings(np.stack([coast_starts, coast_ends], axis=1))
    middles = shapely.points((starts + ends) / 2)
    # The nearest only: across a very narrow spit the other shore is within reach as well.
    on, along = shapely.STRtree(coast).query_nearest(middles, max_distance=ON_COAST_DEG)
    own, shore = ends[on] - starts[on], coast_ends[along] - coast_starts[along]
    same_way = np.einsum("ij,ij->i", own, shore) > 0
    length = np.hypot(own[:, 0], own[:, 1])
    face = face_of_ring[ring[on]]
    left = np.bincount(face, weights=length * same_way, minlength=len(faces))
    right = np.bincount(face, weights=length * ~same_way, minlength=len(faces))
    inland = np.ones(len(starts), dtype=bool)
    inland[on] = False
    has_inland = np.bincount(ring[inland], minlength=len(rings)) > 0
    # A polygon's outer ring comes before its inner ones.
    _, outer = np.unique(face_of_ring, return_index=True)
    return left, right, ~has_inland[outer]


def _segments(
    lines_and_owner: tuple[np.ndarray, np.ndarray],
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """The straight pieces of the lines: start points, end points and each piece's owner."""
    lines, owner = lines_and_owner
    points, line = shapely.get_coordinates(lines, return_index=True)
    inside = line[:-1] == line[1:]
    return points[:-1][inside], points[1:][inside], owner[line[:-1][inside]]
