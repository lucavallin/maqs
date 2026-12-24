"""Cuts areas at the shore.

Many boundary relations reach into the sea, some to the edge of the territorial waters. OSM draws
the coastline (`natural=coastline`) with the land on its left, so the coastlines in the region's own
extract are enough to tell an area's land from its sea. What OSM draws as inland water stays part of
the area: lakes, rivers above their mouth, and a lagoon whose coastline runs along its outer shore.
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
    area, it encloses nothing there: that part stays as it is and is reported (`open_coast`).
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
        land, ends_inside = _land(area.geometry, meeting)
        if ends_inside:
            message = "a coastline ends inside the area, which keeps its sea there"
            anomalies.append(Anomaly("open_coast", f"relation/{area.relation_id}", message))
        if land is None:
            message = "the area is all sea; skipped"
            anomalies.append(Anomaly("no_land", f"relation/{area.relation_id}", message))
        else:
            cut.append(area if land is area.geometry else replace(area, geometry=land))
    return cut, anomalies


def _land(area: BaseGeometry, coastline: np.ndarray) -> tuple[BaseGeometry | None, bool]:
    """The part of `area` left of the coastline, None without any, and whether a coastline ends
    inside it.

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
    is_land = _left_of_coast(faces, coastline) >= 0
    loose = shapely.get_parts([cuts, dangles])
    middles = shapely.line_interpolate_point(loose, 0.5, normalized=True)
    ends_inside = bool(shapely.contains_properly(area, middles).any())
    if not is_land.any():
        return None, ends_inside
    land = shapely.coverage_union_all(faces[is_land])
    # The border may have gained the points where the coastline touches it, which the neighbour cut
    # there has too. Without any, the area is as it was.
    if is_land.all() and shapely.get_num_coordinates(land) == shapely.get_num_coordinates(area):
        return area, ends_inside
    return land, ends_inside


def _left_of_coast(faces: np.ndarray, coastline: np.ndarray) -> np.ndarray:
    """For each face, how much of its outline has it on the coastline's left, less how much has it
    on the right, in degrees; 0 for a face without a coast. Outer rings run anticlockwise and inner
    ones clockwise, so the face is on the left of its own outline."""
    starts, ends, face = _segments(shapely.get_rings(faces, return_index=True))
    coast_starts, coast_ends, _ = _segments((coastline, np.arange(len(coastline))))
    coast = shapely.linestrings(np.stack([coast_starts, coast_ends], axis=1))
    middles = shapely.points((starts + ends) / 2)
    on, along = shapely.STRtree(coast).query(middles, predicate="dwithin", distance=ON_COAST_DEG)
    own, shore = ends[on] - starts[on], coast_ends[along] - coast_starts[along]
    same_way = np.sign(np.einsum("ij,ij->i", own, shore))
    weight = same_way * np.hypot(own[:, 0], own[:, 1])
    return np.bincount(face[on], weights=weight, minlength=len(faces))


def _segments(
    lines_and_owner: tuple[np.ndarray, np.ndarray],
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """The straight pieces of the lines: start points, end points and each piece's owner."""
    lines, owner = lines_and_owner
    points, line = shapely.get_coordinates(lines, return_index=True)
    inside = line[:-1] == line[1:]
    return points[:-1][inside], points[1:][inside], owner[line[:-1][inside]]
