"""The steps with the real tools: a cut of a synthetic archive, wherever versatiles is installed,
and the test region against the live VersaTiles archives, with --run-network. The smoke job runs
both."""

import dataclasses
import json
import math
import shutil
from pathlib import Path

import pytest
from click.testing import CliRunner

from maqs.cli import main
from maqs.pmtiles_header import read_header
from maqs.pmtiles_reader import PMTilesArchive, zxy_to_tile_id
from maqs.sqlite_out import open_readonly
from maqs.steps.base import run_step
from maqs.steps.tiles import BasemapStep
from tests.helpers import write_pmtiles
from tests.step_fixtures import region_ctx

REAL = Path(__file__).resolve().parents[2] / "config" / "regions.yaml"
# The repo's .cache/ (CI restores .cache/geofabrik), so the nord-est extract is downloaded once.
CACHE = REAL.parent.parent / ".cache"


def tile_row(lat: float, z: int) -> int:
    return int((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * (1 << z))


def tiles_around(lon: float, lat: float, reach: int) -> list[tuple[int, bytes]]:
    """One tiny MVT tile for each tile up to `reach` tiles away from the point, z0-14."""
    ids = set()
    for z in range(15):
        n = 1 << z
        x0, y0 = int((lon + 180) / 360 * n), tile_row(lat, z)
        for x in range(max(0, x0 - reach), min(n, x0 + reach + 1)):
            for y in range(max(0, y0 - reach), min(n, y0 + reach + 1)):
                ids.add(zxy_to_tile_id(z, x, y))
    return [(tile_id, b"\x1a\x00") for tile_id in sorted(ids)]


@pytest.mark.skipif(shutil.which("versatiles") is None, reason="needs versatiles")
@pytest.mark.parametrize("border", [0, 1])
def test_a_real_cut_has_the_region_s_box_with_and_without_a_border(tmp_path, monkeypatch, border):
    """versatiles 5.16.0 gives a cut with a border bounds of 0-90 E and 0-66.5 N, and an app that
    has such a file installed asks it for every tile in there. The source is a local file, so
    nothing reaches the network."""
    source = write_pmtiles(
        tmp_path / "source.pmtiles",
        tiles=tiles_around(12.25, 46.1, reach=5),
        max_zoom=14,
        bbox=(-180.0, -85.0, 180.0, 85.0),
    )
    monkeypatch.setattr(BasemapStep, "source", str(source))
    monkeypatch.setattr(BasemapStep, "build_key", lambda self, ctx: None)
    ctx = region_ctx(tmp_path)
    ctx.region = dataclasses.replace(ctx.region, bbox_border=border)
    result = run_step(BasemapStep(), ctx)
    assert result.status == "built", result.error
    out = BasemapStep().outputs(ctx)[0]
    assert read_header(out).bbox == ctx.region.bbox
    # The tile west of the box's own, at 46.1 N: the ring is still in the file, only not claimed.
    west = int((12.21 + 180) / 360 * (1 << 14)) - 1
    assert (PMTilesArchive(out).tile(14, west, tile_row(46.1, 14)) is not None) == (border == 1)


@pytest.mark.network
def test_test_region_builds_end_to_end(tmp_path):
    result = CliRunner().invoke(
        main,
        [
            "--config",
            str(REAL),
            "build",
            "--region",
            "test",
            "--dist",
            str(tmp_path),
            "--cache",
            str(CACHE),
        ],
    )
    assert result.exit_code == 0, result.output
    report = json.loads((tmp_path / "test" / "build-report.json").read_text(encoding="utf-8"))
    assert report["validation"]["ok"] is True
    by_name = {s["name"]: s for s in report["steps"]}
    assert set(by_name) == {"basemap", "landcover", "terrain", "trails", "places", "curvature"}
    basemap, terrain = by_name["basemap"]["outputs"][0], by_name["terrain"]["outputs"][0]
    assert basemap["compression"] == "gzip" and basemap["max_zoom"] == 14 and basemap["tiles"] > 20
    landcover = by_name["landcover"]["outputs"][0]
    assert landcover["compression"] == "gzip" and landcover["tile_type"] == "mvt"
    assert (landcover["min_zoom"], landcover["max_zoom"]) == (0, 10)
    assert terrain["tile_type"] == "webp" and terrain["max_zoom"] == 12
    assert basemap["bytes"] + terrain["bytes"] < 5_000_000
    trails_db, trails_overlay = by_name["trails"]["outputs"]
    assert trails_overlay["tile_type"] == "mvt" and trails_overlay["min_zoom"] == 6
    # Ranges are ~60-200 % of the live counts (10 trails, 22 places, 136 segments, 623 corners).
    assert 6 <= trails_db["rows"]["trails"] <= 20
    # Terrain is built first in the same run, so trails must have sampled it.
    trails_kinds = by_name["trails"]["anomaly_kinds"]
    assert not {"terrain_missing", "terrain_unreadable"} & set(trails_kinds), trails_kinds
    conn = open_readonly(tmp_path / "test" / "test-trails.v1.sqlite")
    try:
        query = "SELECT count(*) FROM trails WHERE ascent_m IS NOT NULL"
        with_ascent = conn.execute(query).fetchone()[0]
    finally:
        conn.close()
    assert with_ascent >= 8  # all 10 live trails had an ascent on 2026-10-15
    assert 15 <= by_name["places"]["outputs"][0]["rows"]["places"] <= 45
    curvature_rows = by_name["curvature"]["outputs"][0]["rows"]
    assert 80 <= curvature_rows["segments"] <= 280
    assert 400 <= curvature_rows["corners"] <= 1250
    for name in (
        "test-trails.v1.sqlite",
        "test-trails.v1.pmtiles",
        "test-places.v1.sqlite",
        "test-places.v1.pmtiles",
        "test-curvature.v1.sqlite",
    ):
        assert (tmp_path / "test" / name).exists()
