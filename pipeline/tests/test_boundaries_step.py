"""The boundaries step end to end, on synthetic files and without osmium."""

import dataclasses

import pytest
import shapely

from maqs.boundaries.step import BoundariesStep
from maqs.config import RowRange
from maqs.context import BuildContext
from maqs.geometry import decode_polyline, encode_polyline, line_length_m
from maqs.osm import extract
from maqs.sqlite_out import Metadata, open_readonly, write_sqlite
from maqs.steps.base import run_step
from tests.osm_fixtures import OsmMap, rectangle
from tests.step_fixtures import stub_tags_filter

STAMP = "2026-12-21T20:21:06Z"


def polygons(text):
    return shapely.union_all(
        [
            shapely.Polygon(rings[0], rings[1:])
            for rings in ([decode_polyline(r) for r in p.split(";")] for p in text.split(","))
        ]
    )


def write_curvature(path, roads, stamp=STAMP):
    """A curvature file with these ways: (way id, highway, points)."""

    def fill(conn):
        for row_id, (way_id, highway, points) in enumerate(roads, start=1):
            conn.execute(
                "INSERT INTO segments (id, osm_way_id, highway, length_m, score, start_node,"
                " end_node, geometry) VALUES (?, ?, ?, ?, 0, 1, 2, ?)",
                (row_id, way_id, highway, line_length_m(points), encode_polyline(points)),
            )

    write_sqlite(path, "curvature", Metadata("curvature", "test", "2026-12-24", stamp), fill)


@pytest.fixture
def build(ctx, tmp_path, monkeypatch):
    """Runs the step for a region over a drawn map and the curvature layer's `roads`; `clip` is the
    region's clip, as a ring. With `error` the step must fail with that message."""
    seen = stub_tags_filter(monkeypatch)

    def run(
        osm,
        *,
        bbox=(12.0, 46.0, 12.4, 46.4),
        clip=None,
        roads=(),
        curvature_stamp=STAMP,
        expect=None,
        error=None,
    ):
        pbf = osm.write(tmp_path / "source.osm.pbf", timestamp=STAMP)
        monkeypatch.setattr(extract, "geofabrik_pbf", lambda c: pbf)
        monkeypatch.setattr(extract, "osm_timestamp", lambda p: STAMP)
        poly = None
        if clip is not None:
            poly = tmp_path / "clip.poly"
            ring = {"type": "Polygon", "coordinates": [[*clip, clip[0]]]}
            extract.write_poly([{"geometry": ring}], poly, "x")
        monkeypatch.setattr(extract, "clip_poly", lambda c: poly)
        region = dataclasses.replace(ctx.config.region("test"), bbox=bbox, expect=expect or {})
        own = BuildContext(ctx.config, ctx.dist, ctx.cache, force=True, region=region)
        write_curvature(own.out_dir / "test-curvature.v1.sqlite", roads, curvature_stamp)
        result = run_step(BoundariesStep(), own)
        if error is not None:
            assert (result.status, result.error) == ("failed", error)
            # A file with a wrong count stays, to look into; `run_step` doesn't report it as built.
            assert expect or not (own.out_dir / "test-boundaries.v1.sqlite").exists()
            return None
        assert result.status == "built", result.error
        assert seen["expressions"] == ["r/boundary=administrative", "w/natural=coastline"]
        return result, open_readonly(own.out_dir / "test-boundaries.v1.sqlite")

    return run


def nested():
    osm = OsmMap()
    osm.area(10, rectangle(12.0, 46.0, 12.4, 46.4), level=4, name="Land")
    osm.area(20, rectangle(12.0, 46.0, 12.2, 46.4), level=6, name="Kreis")
    bolzano = {"name": "Bolzano - Bozen", "name:it": "Bolzano", "name:de": "Bözen"}
    osm.area(30, rectangle(12.0, 46.0, 12.1, 46.1), **bolzano)
    osm.area(31, rectangle(12.1, 46.0, 12.2, 46.1), name="Prato")
    return osm


def test_the_step_writes_every_area_with_its_parent(build):
    result, conn = build(nested())
    assert result.outputs[0].rows == {"areas": 4, "road_pieces": 0, "area_roads": 0}
    rows = conn.execute(
        "SELECT id, osm_relation_id, level, name, name_it, name_de, name_fr, name_fur, name_sl,"
        " name_en, parent_relation_id FROM areas ORDER BY id"
    ).fetchall()
    nothing = (None, None, None, None)
    assert rows == [
        (1, 10, "region", "Land", None, None, *nothing, None),
        (2, 20, "district", "Kreis", None, None, *nothing, 10),
        (3, 30, "municipality", "Bolzano - Bozen", "Bolzano", "Bözen", *nothing, 20),
        (4, 31, "municipality", "Prato", None, None, *nothing, 20),
    ]
    assert conn.execute(
        "SELECT region, layer, schema_version, osm_timestamp FROM metadata"
    ).fetchall() == [("test", "boundaries", 1, STAMP)]


def test_the_outlines_box_and_search_index_belong_to_the_row(build):
    _, conn = build(nested())
    row = conn.execute(
        "SELECT min_lon, min_lat, max_lon, max_lat, outline, outline_simple FROM areas WHERE id = 3"
    ).fetchone()
    assert row[:4] == (12.0, 46.0, 12.1, 46.1)
    assert polygons(row[4]).equals(shapely.box(12.0, 46.0, 12.1, 46.1))
    assert polygons(row[5]).equals(shapely.box(12.0, 46.0, 12.1, 46.1))
    point = (
        "SELECT id FROM areas_rtree WHERE min_lon<=? AND max_lon>=? AND min_lat<=? AND max_lat>=?"
    )
    assert conn.execute(point + " ORDER BY id", (12.05, 12.05, 46.3, 46.3)).fetchall() == [
        (1,),
        (2,),
    ]
    match = "SELECT rowid FROM areas_fts WHERE areas_fts MATCH ?"
    assert conn.execute(match, ('"bozen"',)).fetchall() == [(3,)]
    assert conn.execute(match, ('name_de : "bozen"',)).fetchall() == [(3,)]


def test_a_region_with_a_clip_holds_the_areas_inside_it(build):
    osm = nested()
    _, conn = build(osm, clip=rectangle(12.0, 46.0, 12.2, 46.4))
    held = conn.execute("SELECT osm_relation_id, parent_relation_id FROM areas ORDER BY id")
    # The region reaches beyond the clip, so the district is at the top of this file.
    assert held.fetchall() == [(20, None), (30, 20), (31, 20)]


def test_a_region_without_a_clip_holds_every_area_that_meets_its_box(build):
    _, conn = build(nested(), bbox=(12.12, 46.05, 12.18, 46.2))
    held = conn.execute("SELECT osm_relation_id FROM areas ORDER BY id").fetchall()
    assert held == [(10,), (20,), (31,)]


def test_the_sea_is_no_part_of_an_area_and_does_not_count_for_the_clip(build):
    osm = OsmMap()
    osm.area(1, rectangle(12.0, 46.0, 12.1, 46.3))  # two thirds of it sea, outside the clip
    osm.coast((12.4, 46.1), (12.05, 46.1), (11.9, 46.1))
    _, conn = build(osm, clip=rectangle(11.9, 45.9, 12.2, 46.1))
    ((outline,),) = conn.execute("SELECT outline FROM areas").fetchall()
    assert polygons(outline).equals(shapely.box(12.0, 46.0, 12.1, 46.1))


def test_a_skipped_relation_is_in_the_report_and_fails_nothing(build):
    osm = nested()
    osm.area(40, rectangle(12.3, 46.0, 12.4, 46.1))
    osm.drop_edge((12.4, 46.0), (12.4, 46.1))
    result, conn = build(osm)
    assert result.anomaly_kinds == {"incomplete": 1}
    assert result.anomalies[0].id == "relation/40"
    assert conn.execute("SELECT count(*) FROM areas WHERE osm_relation_id = 40").fetchone() == (0,)


def test_the_step_writes_the_roads_of_every_area(build):
    across = [(12.05, 46.05), (12.15, 46.05), (12.15, 46.2)]
    lane = [(12.02, 46.02), (12.03, 46.02)]
    beyond = [(12.5, 46.05), (12.6, 46.05)]
    roads = [(9, "primary", across), (5, "tertiary", lane), (6, "tertiary", beyond)]
    result, conn = build(nested(), roads=roads)
    pieces = conn.execute("SELECT * FROM road_pieces ORDER BY rowid").fetchall()
    (lane_piece, west, east, north) = pieces
    assert lane_piece == (5, 0.0, line_length_m(lane), 30, "tertiary")
    # Along the way: Bolzano, Prato, and the district's ground north of both.
    assert [(p[0], p[3]) for p in (west, east, north)] == [(9, 30), (9, 31), (9, 20)]
    assert {p[4] for p in (west, east, north)} == {"primary"}
    assert west[1] == 0.0
    assert (west[2], east[2], north[2]) == (east[1], north[1], line_length_m(across))
    lengths = {(a, h): m for a, h, m in conn.execute("SELECT * FROM area_roads")}
    assert lengths == {
        (30, "primary"): west[2],
        (31, "primary"): east[2] - east[1],
        (20, "primary"): pytest.approx(line_length_m(across)),
        (10, "primary"): pytest.approx(line_length_m(across)),
        (30, "tertiary"): lane_piece[2],
        (20, "tertiary"): lane_piece[2],
        (10, "tertiary"): lane_piece[2],
    }
    assert result.outputs[0].rows == {"areas": 4, "road_pieces": 4, "area_roads": 7}


def test_the_road_totals_are_the_sum_of_the_pieces_by_area_and_class(build):
    roads = [
        (9, "primary", [(12.05, 46.05), (12.15, 46.05), (12.15, 46.2)]),
        (5, "tertiary", [(12.02, 46.02), (12.03, 46.02)]),
        (6, "tertiary", [(12.06, 46.02), (12.16, 46.02)]),
    ]
    _, conn = build(nested(), roads=roads)
    # Every area with itself and all areas below it.
    summed = conn.execute(
        "WITH RECURSIVE below(area, member) AS ("
        " SELECT osm_relation_id, osm_relation_id FROM areas UNION ALL"
        " SELECT area, osm_relation_id FROM below JOIN areas ON parent_relation_id = member)"
        " SELECT area, highway, sum(to_m - from_m) FROM below"
        " JOIN road_pieces ON area_relation_id = member GROUP BY area, highway"
    )
    totals = {(a, h): m for a, h, m in conn.execute("SELECT * FROM area_roads")}
    assert {h for _, h in totals} == {"primary", "tertiary"}
    assert {(a, h): m for a, h, m in summed} == pytest.approx(totals)


def test_the_step_fails_without_the_curvature_layer(ctx):
    result = run_step(BoundariesStep(), ctx)
    assert result.status == "failed"
    assert result.error == "test-curvature.v1.sqlite is not there: build the curvature layer first"
    assert list(ctx.out_dir.iterdir()) == []


def test_the_step_fails_on_a_curvature_file_from_another_extract(build):
    message = (
        "test-curvature.v1.sqlite was made from the OSM data of 2026-11-30T20:21:06Z, and this"
        f" build reads that of {STAMP}: rebuild them together with"
        " --layers curvature,boundaries --force"
    )
    build(nested(), curvature_stamp="2026-11-30T20:21:06Z", error=message)


def test_the_step_fails_when_no_road_lies_in_any_area(build):
    beyond = [(9, "primary", [(12.5, 46.05), (12.6, 46.05)])]
    build(nested(), roads=beyond, error="1 roads and 4 areas, but no road lies in an area")
    # Without areas there is nothing to lie in.
    result, _ = build(nested(), clip=rectangle(12.3, 46.1, 12.35, 46.2), roads=beyond)
    assert result.outputs[0].rows == {"areas": 0, "road_pieces": 0, "area_roads": 0}


def test_the_step_fails_when_a_count_is_outside_its_range(build):
    roads = [
        (way, "primary", [(12.0, 46.0 + way / 100), (12.4, 46.0 + way / 100)]) for way in (1, 2)
    ]
    result, _ = build(nested(), roads=roads, expect={"road_pieces": RowRange(1, 9)})
    count = result.outputs[0].rows["road_pieces"]
    for low, high in ((count + 1, 99), (1, count - 1)):
        message = f"test-boundaries.v1.sqlite: road_pieces has {count} rows, expected {low}..{high}"
        build(nested(), roads=roads, expect={"road_pieces": RowRange(low, high)}, error=message)


def test_outputs_and_expectation(ctx):
    step = BoundariesStep()
    (sqlite,) = step.outputs(ctx)
    assert sqlite == ctx.dist / "test" / "test-boundaries.v1.sqlite"
    expected = step.expectation(ctx, sqlite)
    assert (expected.layer, expected.region) == ("boundaries", "test")
    assert expected.count_tables == ("areas", "road_pieces", "area_roads")
    areas = {"areas", "areas_rtree", "areas_fts"}
    assert expected.tables == {"metadata", "road_pieces", "area_roads"} | areas
    assert expected.row_ranges == {}
    region = dataclasses.replace(
        ctx.config.region("test"), expect={"areas": RowRange(1, 9), "road_pieces": RowRange(2, 8)}
    )
    ranged = BuildContext(ctx.config, ctx.dist, ctx.cache, force=False, region=region)
    assert step.expectation(ranged, sqlite).row_ranges == {
        "areas": RowRange(1, 9),
        "road_pieces": RowRange(2, 8),
    }


def test_a_region_without_areas_gives_an_empty_layer(build):
    result, conn = build(nested(), clip=rectangle(12.3, 46.1, 12.35, 46.2))
    assert result.outputs[0].rows == {"areas": 0, "road_pieces": 0, "area_roads": 0}
    assert conn.execute("SELECT count(*) FROM areas_rtree").fetchone() == (0,)
