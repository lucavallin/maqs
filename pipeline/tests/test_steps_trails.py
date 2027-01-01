import dataclasses

import pytest

from maqs.context import BuildContext
from maqs.geometry import decode_polyline
from maqs.osm import extract
from maqs.pmtiles_reader import zxy_to_tile_id
from maqs.sqlite_out import TRAILS_ATTRIBUTION, open_readonly
from maqs.steps.base import run_step
from maqs.trails.step import TrailsStep
from maqs.validate import SqliteExpectation
from tests.helpers import write_pmtiles
from tests.osm_fixtures import write_osm
from tests.step_fixtures import stub_tippecanoe
from tests.test_terrain_sampler import terrarium_tile

P = {
    1: (12.250, 46.100),
    2: (12.251, 46.101),
    3: (12.252, 46.102),
    4: (12.253, 46.103),
    5: (12.260, 46.110),
}


@pytest.fixture
def hiking(tmp_path):
    return write_osm(
        tmp_path / "hiking.osm.pbf",
        {k: P[k] for k in P},
        {10: ([1, 2, 3], {"highway": "path"}), 11: ([3, 4, 5], {"highway": "path"})},
        {
            100: (
                [("w", 10, ""), ("w", 11, "")],
                {
                    "type": "route",
                    "route": "hiking",
                    "ref": "501",
                    "name": "Alta Via",
                    "cai_scale": "E",
                },
            ),
            101: (
                [("w", 10, ""), ("w", 99, "")],
                {"type": "route", "route": "hiking", "ref": "502"},
            ),
        },
    )


@pytest.fixture
def stubs(ctx, hiking, monkeypatch):
    monkeypatch.setattr(extract, "region_hiking_pbf", lambda c: hiking)
    monkeypatch.setattr(extract, "geofabrik_pbf", lambda c: hiking)
    monkeypatch.setattr(extract, "osm_timestamp", lambda p: "2026-10-06T20:21:06Z")
    return stub_tippecanoe(monkeypatch, min_zoom=6, max_zoom=14)


def test_outputs_are_the_versioned_index_and_overlay_with_their_expectations(ctx):
    step = TrailsStep()
    sqlite, pmtiles = step.outputs(ctx)
    assert sqlite == ctx.dist / "test" / "test-trails.v1.sqlite"
    assert pmtiles == ctx.dist / "test" / "test-trails.v1.pmtiles"
    e = step.expectation(ctx, sqlite)
    assert isinstance(e, SqliteExpectation)
    assert e.layer == "trails"
    assert e.region == "test"
    assert e.row_ranges == {}
    e2 = step.expectation(ctx, pmtiles)
    assert (e2.min_zoom, e2.max_zoom) == (6, 14)
    assert e2.tile_types == frozenset({"mvt"})


def test_expectation_carries_the_region_row_range(ctx):
    cfg = ctx.config
    veneto = BuildContext(
        config=cfg, dist=ctx.dist, cache=ctx.cache, force=False, region=cfg.region("veneto")
    )
    e = TrailsStep().expectation(veneto, veneto.out_dir / "veneto-trails.v1.sqlite")
    assert e.row_ranges["trails"].min == 1500


def test_build_writes_sqlite_overlay_and_anomalies(ctx, stubs):
    result = run_step(TrailsStep(), ctx)
    assert result.status == "built", result.error
    assert result.command == stubs["argv"]
    assert set(stubs["metadata"]) == {"generator", "attribution", "credits"}
    credit = result.outputs[0].attribution
    assert credit == f"{TRAILS_ATTRIBUTION}\n\n{stubs['metadata']['credits']}"
    assert "TINITALY" in credit  # a height model of the box, with its producer's credit
    assert stubs["argv"][:2] == ["/usr/bin/tippecanoe", "-o"]
    assert "-l" in stubs["argv"]
    assert "-Z6" in stubs["argv"]
    assert "-z14" in stubs["argv"]
    assert not any(a.startswith("-r") for a in stubs["argv"])  # trails keep tippecanoe's default
    conn = open_readonly(ctx.out_dir / "test-trails.v1.sqlite")
    rows = conn.execute(
        "SELECT id, ref, name, difficulty, geometry_status, length_m, ascent_m, geometry "
        "FROM trails ORDER BY id"
    ).fetchall()
    assert [(r[1], r[3], r[4]) for r in rows] == [
        ("501", 2, "ordered"),
        ("502", None, "incomplete"),
    ]
    assert decode_polyline(rows[0][7])[0] == pytest.approx(P[1], abs=1e-6)
    assert rows[0][5] > 1000
    assert rows[0][6] is None  # no terrain archive in this build
    assert conn.execute(
        "SELECT rowid FROM trails_fts WHERE trails_fts MATCH 'alta'"
    ).fetchall() == [(1,)]
    assert conn.execute("SELECT count(*) FROM trails_rtree").fetchone() == (2,)
    kinds = {a.kind for a in result.anomalies}
    assert {"missing_member", "terrain_missing"} <= kinds
    assert [f["properties"]["ref"] for f in stubs["features"]] == ["501", "502"]
    assert stubs["features"][0]["geometry"]["type"] == "LineString"
    assert stubs["features"][0]["properties"]["id"] == 1
    assert result.outputs[0].rows == {"trails": 2}
    assert result.outputs[1].tile_type == "mvt"


def test_build_computes_ascent_from_the_terrain_archive(ctx, stubs):
    ctx.out_dir.mkdir(parents=True)
    tile = terrarium_tile(lambda px, py: 1000.0 + 2.0 * px)  # 2 m per pixel eastwards
    write_pmtiles(
        ctx.out_dir / "test-terrain.v1.pmtiles",
        tile_type=4,
        min_zoom=0,
        max_zoom=12,
        tile_compression=1,
        tile=tile,
        tile_id=zxy_to_tile_id(12, 2187, 1455),
    )
    result = run_step(TrailsStep(), ctx)
    assert result.status == "built", result.error
    conn = open_readonly(ctx.out_dir / "test-trails.v1.sqlite")
    ascent, descent = conn.execute(
        "SELECT ascent_m, descent_m FROM trails WHERE ref = '501'"
    ).fetchone()
    # the trail runs east, uphill on this tile
    assert ascent is not None
    assert ascent > 0
    assert descent == 0.0
    kinds = {a.kind for a in result.anomalies}
    assert not kinds & {"terrain_missing", "terrain_gap", "terrain_no_coverage"}


def test_each_rtree_box_is_its_trail_bbox_in_rtree_column_order(ctx, stubs):
    result = run_step(TrailsStep(), ctx)
    assert result.status == "built", result.error
    conn = open_readonly(ctx.out_dir / "test-trails.v1.sqlite")
    box = "SELECT min_lon, max_lon, min_lat, max_lat FROM {} WHERE id = 1"
    stored = conn.execute(box.format("trails")).fetchone()
    # the R*Tree keeps 32-bit floats, rounded outwards
    assert conn.execute(box.format("trails_rtree")).fetchone() == pytest.approx(stored, abs=1e-4)


def test_secondary_rows_point_at_their_winner(ctx, stubs):
    cfg = ctx.config
    # pretend the region lists the osm source twice: the second copy must become secondary rows
    region = dataclasses.replace(cfg.region("test"), trail_sources=("osm", "osm"))
    ctx2 = BuildContext(config=cfg, dist=ctx.dist, cache=ctx.cache, force=False, region=region)
    result = run_step(TrailsStep(), ctx2)
    assert result.status == "built", result.error
    conn = open_readonly(ctx2.out_dir / "test-trails.v1.sqlite")
    assert conn.execute(
        "SELECT count(*) FROM trails WHERE secondary_of IS NOT NULL"
    ).fetchone() == (2,)
    assert conn.execute("SELECT secondary_of FROM trails WHERE id = 3").fetchone() == (1,)
    assert len(stubs["features"]) == 2  # overlays carry primaries only


def test_build_stores_null_ascent_when_no_sample_has_a_terrain_tile(ctx, stubs):
    ctx.out_dir.mkdir(parents=True)
    tile = terrarium_tile(lambda px, py: 1000.0)
    write_pmtiles(
        ctx.out_dir / "test-terrain.v1.pmtiles",
        tile_type=4,
        min_zoom=0,
        max_zoom=12,
        tile_compression=1,
        tile=tile,
        tile_id=zxy_to_tile_id(12, 0, 0),
    )  # far from the trail
    result = run_step(TrailsStep(), ctx)
    assert result.status == "built", result.error
    conn = open_readonly(ctx.out_dir / "test-trails.v1.sqlite")
    assert conn.execute("SELECT ascent_m, descent_m FROM trails WHERE ref = '501'").fetchone() == (
        None,
        None,
    )
    no_coverage = [a for a in result.anomalies if a.kind == "terrain_no_coverage"]
    assert [a.id for a in no_coverage] == ["relation/100", "relation/101"]
    assert "samples without a terrain tile" in no_coverage[0].message
    assert "terrain_missing" not in {a.kind for a in result.anomalies}


EAST = (12.31, 46.11)  # z12 tile 2188/1455, which the fixture archive lacks


def _terrain_archive(ctx):
    ctx.out_dir.mkdir(parents=True, exist_ok=True)
    tile = terrarium_tile(lambda px, py: 1000.0 + 2.0 * px)
    write_pmtiles(
        ctx.out_dir / "test-terrain.v1.pmtiles",
        tile_type=4,
        min_zoom=0,
        max_zoom=12,
        tile_compression=1,
        tile=tile,
        tile_id=zxy_to_tile_id(12, 2187, 1455),
    )


def _use_pbf(monkeypatch, tmp_path, nodes, ways, relations):
    pbf = write_osm(tmp_path / "other.osm.pbf", nodes, ways, relations)
    monkeypatch.setattr(extract, "region_hiking_pbf", lambda c: pbf)


def _route(ref):
    return {"type": "route", "route": "hiking", "ref": ref}


def _covered_values(ctx, stubs, monkeypatch, tmp_path):
    """Ascent and descent of the trail confined to the covered tile (baseline for (b))."""
    _use_pbf(
        monkeypatch,
        tmp_path,
        {1: P[1], 2: P[2], 3: P[3]},
        {10: ([1, 2, 3], {"highway": "path"})},
        {100: ([("w", 10, "")], _route("1"))},
    )
    result = run_step(TrailsStep(), ctx)
    assert result.status == "built", result.error
    conn = open_readonly(ctx.out_dir / "test-trails.v1.sqlite")
    return conn.execute("SELECT ascent_m, descent_m FROM trails").fetchone()


def test_partial_coverage_keeps_values_and_records_a_gap(ctx, stubs, monkeypatch, tmp_path):
    _terrain_archive(ctx)
    _use_pbf(
        monkeypatch,
        tmp_path,
        {1: P[1], 5: P[5], 6: EAST},
        {10: ([1, 5, 6], {"highway": "path"})},
        {100: ([("w", 10, "")], _route("700"))},
    )
    result = run_step(TrailsStep(), ctx)
    assert result.status == "built", result.error
    conn = open_readonly(ctx.out_dir / "test-trails.v1.sqlite")
    ascent, descent = conn.execute("SELECT ascent_m, descent_m FROM trails").fetchone()
    assert ascent is not None
    assert ascent > 0
    assert descent is not None
    gaps = [a for a in result.anomalies if a.kind == "terrain_gap"]
    assert [a.id for a in gaps] == ["relation/100"]
    assert "terrain_no_coverage" not in {a.kind for a in result.anomalies}


def test_only_covered_legs_contribute_to_ascent(ctx, stubs, monkeypatch, tmp_path):
    _terrain_archive(ctx)
    expected = _covered_values(ctx, stubs, monkeypatch, tmp_path)
    ctx.force = True
    _use_pbf(
        monkeypatch,
        tmp_path,
        {1: P[1], 2: P[2], 3: P[3], 7: EAST, 8: (12.312, 46.112)},
        {10: ([1, 2, 3], {"highway": "path"}), 11: ([7, 8], {"highway": "path"})},
        {100: ([("w", 10, ""), ("w", 11, "")], _route("1"))},
    )
    result = run_step(TrailsStep(), ctx)
    assert result.status == "built", result.error
    conn = open_readonly(ctx.out_dir / "test-trails.v1.sqlite")
    assert conn.execute("SELECT ascent_m, descent_m FROM trails").fetchone() == expected
    legs = stubs["features"][0]["geometry"]["coordinates"]
    assert len(legs) == 2
    stored = conn.execute("SELECT geometry FROM trails").fetchone()[0].split(";")
    assert len(stored) == 2
    for encoded, leg in zip(stored, legs, strict=True):
        decoded = decode_polyline(encoded)
        assert len(decoded) == len(leg)
        for got, want in zip(decoded, leg, strict=True):
            assert got == pytest.approx(tuple(want), abs=1e-6)
    assert [a.kind for a in result.anomalies if a.kind.startswith("terrain")] == ["terrain_gap"]


def test_unreadable_terrain_archive_leaves_columns_null_and_the_build_going(ctx, stubs):
    ctx.out_dir.mkdir(parents=True)
    (ctx.out_dir / "test-terrain.v1.pmtiles").write_bytes(b"x" * 17)
    result = run_step(TrailsStep(), ctx)
    assert result.status == "built", result.error
    conn = open_readonly(ctx.out_dir / "test-trails.v1.sqlite")
    assert conn.execute("SELECT ascent_m, descent_m FROM trails").fetchall() == [
        (None, None),
        (None, None),
    ]
    unreadable = [a for a in result.anomalies if a.kind == "terrain_unreadable"]
    assert len(unreadable) == 1
    assert unreadable[0].id == "test-terrain.v1.pmtiles"
    assert (ctx.out_dir / "test-trails.v1.pmtiles").exists()


def test_a_trail_without_geometry_has_no_box_no_rtree_row_no_feature_and_no_ascent(
    ctx, stubs, monkeypatch, tmp_path
):
    _terrain_archive(ctx)
    _use_pbf(
        monkeypatch,
        tmp_path,
        {1: P[1], 2: P[2], 3: P[3]},
        {10: ([1, 2, 3], {"highway": "path"})},
        {100: ([("w", 10, "")], _route("1")), 101: ([("w", 99, "")], _route("2"))},
    )
    result = run_step(TrailsStep(), ctx)
    assert result.status == "built", result.error
    conn = open_readonly(ctx.out_dir / "test-trails.v1.sqlite")
    assert conn.execute(
        "SELECT geometry, min_lon, min_lat, max_lon, max_lat, geometry_status, ascent_m "
        "FROM trails WHERE id = 2"
    ).fetchone() == ("", None, None, None, None, "incomplete", None)
    assert conn.execute("SELECT id FROM trails_rtree").fetchall() == [(1,)]
    assert [f["properties"]["id"] for f in stubs["features"]] == [1]
    no_coverage = [a for a in result.anomalies if a.kind == "terrain_no_coverage"]
    assert no_coverage == []


def test_a_tile_that_cannot_be_read_nulls_ascent_from_that_trail_on(ctx, stubs):
    ctx.out_dir.mkdir(parents=True)
    write_pmtiles(
        ctx.out_dir / "test-terrain.v1.pmtiles",
        tile_type=4,
        min_zoom=0,
        max_zoom=12,
        tile_compression=1,
        tile=b"not an image",
        tile_id=zxy_to_tile_id(12, 2187, 1455),
    )  # the archive opens; the tile under both trails does not decode
    result = run_step(TrailsStep(), ctx)
    assert result.status == "built", result.error
    conn = open_readonly(ctx.out_dir / "test-trails.v1.sqlite")
    assert conn.execute("SELECT ascent_m, descent_m FROM trails ORDER BY id").fetchall() == [
        (None, None),
        (None, None),
    ]
    unreadable = [a for a in result.anomalies if a.kind == "terrain_unreadable"]
    assert [a.id for a in unreadable] == ["test-terrain.v1.pmtiles"]  # once, not per trail
    assert "terrain tile is not a readable image" in unreadable[0].message
    assert (ctx.out_dir / "test-trails.v1.pmtiles").exists()
