"""The boundaries layer: the region's administrative areas and their roads in one SQLite file."""

from __future__ import annotations

import functools
import logging
import sqlite3
from pathlib import Path

import shapely
from shapely.geometry.base import BaseGeometry

from maqs.boundaries.areas import (
    NAME_KEYS,
    encode_outline,
    keep_inside,
    parent_ids,
    read_areas,
    simplified,
)
from maqs.boundaries.coast import cut_at_shore, read_coastline
from maqs.boundaries.roads import (
    length_by_area,
    read_segments,
    require_same_extract,
    road_pieces,
)
from maqs.config import AREA_LEVEL_NAMES
from maqs.context import BuildContext
from maqs.layers import output_name
from maqs.osm import extract
from maqs.sqlite_out import COUNT_TABLES, TABLES, write_sqlite
from maqs.steps.base import Step, StepError, StepOutcome
from maqs.steps.data import metadata_for
from maqs.validate import Expectation, SqliteExpectation

log = logging.getLogger(__name__)


def _clip_polygon(poly: Path) -> BaseGeometry:
    """The .poly as one geometry. A point inside two rings is outside, as osmium reads the file."""
    rings = [shapely.Polygon(ring) for ring in extract.read_poly(poly)]
    return functools.reduce(shapely.symmetric_difference, rings)


class BoundariesStep(Step):
    """The boundaries layer: administrative areas with names, parents, land outlines and roads."""

    name = "boundaries"
    layer = "boundaries"

    def outputs(self, ctx: BuildContext) -> list[Path]:
        """The SQLite file alone; this layer has no overlay."""
        return [ctx.out_dir / output_name(ctx.label, "boundaries", "sqlite")]

    def expectation(self, ctx: BuildContext, output: Path) -> Expectation | SqliteExpectation:
        """The boundaries tables, `areas` and `road_pieces` within their `expect` ranges when
        set."""
        region = ctx.require_region()
        ranges = {t: region.expect[t] for t in ("areas", "road_pieces") if t in region.expect}
        return SqliteExpectation(
            "boundaries", region.id, TABLES["boundaries"], COUNT_TABLES["boundaries"], ranges
        )

    def build(self, ctx: BuildContext) -> StepOutcome:
        """Read the source's areas, cut them at the shore, keep the region's, divide the curvature
        layer's roads among them and write both.

        The step fails without a readable curvature file from the same extract in the output
        directory, and when none of its roads lies in an area: road tables left empty would say
        that the areas have no roads.
        """
        region = ctx.require_region()
        curvature = ctx.out_dir / output_name(ctx.label, "curvature", "sqlite")
        roads = read_segments(curvature)
        pbf = extract.boundaries_pbf(ctx)
        poly = extract.clip_poly(ctx)
        meta = metadata_for(ctx, "boundaries")
        require_same_extract(curvature, meta.osm_timestamp)
        clip = _clip_polygon(poly) if poly is not None else shapely.box(*region.bbox)
        found, anomalies = read_areas(pbf, region.area_levels)
        # Cutting at the shore and measuring are for the areas that can be in the file.
        shapely.prepare(clip)
        near = [a for a in found if shapely.intersects(clip, a.geometry)]
        areas, coast_anomalies = cut_at_shore(near, read_coastline(pbf))
        if poly is not None:
            areas = keep_inside(areas, clip)
        areas.sort(key=lambda a: (AREA_LEVEL_NAMES.index(a.level), a.relation_id))
        log.info("%s: %d of %d areas are in the region", self.name, len(areas), len(found))
        parents = parent_ids(areas)
        simple = simplified(areas)
        pieces = road_pieces(roads, areas)
        if roads and areas and not pieces:
            message = f"{len(roads)} roads and {len(areas)} areas, but no road lies in an area"
            raise StepError(message)
        lengths = length_by_area(pieces, parents)
        log.info("%s: %d roads give %d pieces", self.name, len(roads), len(pieces))

        def fill(conn: sqlite3.Connection) -> None:
            for row_id, (area, drawn) in enumerate(zip(areas, simple, strict=True), start=1):
                west, south, east, north = area.geometry.bounds
                row = (
                    row_id,
                    area.relation_id,
                    area.level,
                    *(area.names[key] for key in NAME_KEYS),
                    parents[area.relation_id],
                    west,
                    south,
                    east,
                    north,
                    encode_outline(area.geometry),
                    encode_outline(drawn),
                )
                conn.execute(f"INSERT INTO areas VALUES ({','.join('?' * len(row))})", row)
                conn.execute(
                    "INSERT INTO areas_rtree VALUES (?, ?, ?, ?, ?)",
                    (row_id, west, east, south, north),
                )
            conn.executemany(
                "INSERT INTO road_pieces VALUES (?, ?, ?, ?, ?)",
                ((p.osm_way_id, p.from_m, p.to_m, p.area_relation_id, p.highway) for p in pieces),
            )
            conn.executemany(
                "INSERT INTO area_roads VALUES (?, ?, ?)",
                ((area_id, highway, metres) for (area_id, highway), metres in lengths.items()),
            )

        write_sqlite(self.outputs(ctx)[0], "boundaries", meta, fill)
        return StepOutcome([], [*anomalies, *coast_anomalies])
