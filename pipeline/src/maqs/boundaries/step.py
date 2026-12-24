"""The boundaries layer: the region's administrative areas in one SQLite file."""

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
from maqs.config import AREA_LEVEL_NAMES
from maqs.context import BuildContext
from maqs.layers import output_name
from maqs.osm import extract
from maqs.sqlite_out import COUNT_TABLES, TABLES, write_sqlite
from maqs.steps.base import Step, StepOutcome
from maqs.steps.data import metadata_for
from maqs.validate import Expectation, SqliteExpectation

log = logging.getLogger(__name__)


def _clip_polygon(poly: Path) -> BaseGeometry:
    """The .poly as one geometry. A point inside two rings is outside, as osmium reads the file."""
    rings = [shapely.Polygon(ring) for ring, _ in extract.read_poly(poly)]
    return functools.reduce(shapely.symmetric_difference, rings)


class BoundariesStep(Step):
    """The boundaries layer: administrative areas with names, parents and land outlines."""

    name = "boundaries"
    layer = "boundaries"

    def outputs(self, ctx: BuildContext) -> list[Path]:
        """The SQLite file alone; this layer has no overlay."""
        return [ctx.out_dir / output_name(ctx.label, "boundaries", "sqlite")]

    def expectation(self, ctx: BuildContext, output: Path) -> Expectation | SqliteExpectation:
        """The boundaries tables, `areas` within `expect.areas` when set."""
        region = ctx.require_region()
        areas_range = region.expect.get("areas")
        ranges = {} if areas_range is None else {"areas": areas_range}
        return SqliteExpectation(
            "boundaries", region.id, TABLES["boundaries"], COUNT_TABLES["boundaries"], ranges
        )

    def build(self, ctx: BuildContext) -> StepOutcome:
        """Read the source's areas, cut them at the shore, keep the region's and write them."""
        region = ctx.require_region()
        pbf = extract.boundaries_pbf(ctx)
        poly = extract.clip_poly(ctx)
        meta = metadata_for(ctx, "boundaries")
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

        write_sqlite(self.outputs(ctx)[0], "boundaries", meta, fill)
        return StepOutcome([], [*anomalies, *coast_anomalies])
