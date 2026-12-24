"""Roads cut at area borders, and the road length of each area."""

import math
import random
import sqlite3
from itertools import pairwise

import pytest
import shapely
from shapely.geometry import LineString, Polygon, box

from maqs.boundaries.areas import Area, parent_ids
from maqs.boundaries.roads import (
    Road,
    RoadPiece,
    length_by_area,
    read_segments,
    require_same_extract,
    road_pieces,
)
from maqs.geometry import M_PER_DEG_LAT, encode_polyline, haversine_m, line_length_m
from maqs.sqlite_out import Metadata, write_sqlite
from maqs.steps.base import StepError

METRE_NORTH = 1 / M_PER_DEG_LAT
STAMP = "2026-12-21T20:21:06Z"


def area(relation_id, geometry, level="municipality"):
    return Area(relation_id, level, {"name": f"Area {relation_id}"}, geometry)


def road(way_id, *points, highway="primary"):
    return Road(way_id, highway, line_length_m(points), encode_polyline(points))


def spans(pieces):
    """Way, from, to and area of each piece, the distances to the centimetre."""
    return [
        (p.osm_way_id, round(p.from_m, 2), round(p.to_m, 2), p.area_relation_id) for p in pieces
    ]


WEST = area(1, box(12.0, 46.0, 12.1, 46.1))
EAST = area(2, box(12.1, 46.0, 12.2, 46.1))
SOUTH = area(3, box(12.0, 45.9, 12.1, 46.0))


def test_a_way_across_a_border_becomes_two_pieces():
    points = [(12.05, 46.05), (12.09, 46.052), (12.13, 46.05), (12.16, 46.06)]
    way = road(7, *points)
    first, second = road_pieces([way], [WEST, EAST])
    assert (first.osm_way_id, first.area_relation_id, first.highway) == (7, 1, "primary")
    assert (second.osm_way_id, second.area_relation_id, second.highway) == (7, 2, "primary")
    assert first.from_m == 0.0
    assert first.to_m == second.from_m
    assert second.to_m == way.length_m
    # The border is a quarter of the way along the second pair of points.
    to_border = haversine_m(*points[:2]) + haversine_m(*points[1:3]) / 4
    assert first.to_m == pytest.approx(to_border, abs=0.05)


def test_a_way_that_comes_back_gets_a_piece_for_each_visit():
    way = road(7, (12.08, 46.02), (12.12, 46.02), (12.12, 46.04), (12.08, 46.04))
    pieces = road_pieces([way], [WEST, EAST])
    assert [p.area_relation_id for p in pieces] == [1, 2, 1]
    assert all(a.to_m == b.from_m for a, b in pairwise(pieces))
    assert (pieces[0].from_m, pieces[-1].to_m) == (0.0, way.length_m)


def test_a_way_inside_one_area_is_one_piece():
    way = road(7, (12.01, 46.01), (12.02, 46.05), (12.09, 46.09))
    assert road_pieces([way], [WEST, EAST]) == [RoadPiece(7, 0.0, way.length_m, 1, "primary")]


@pytest.mark.parametrize("metres", [0.0, 0.5, 2.0, 4.5])
def test_a_way_that_runs_along_a_border_goes_to_one_area(metres):
    # Weaving across the border between the areas, as a road does that is the border on the ground
    # and is drawn a little beside it.
    points = [(12.01 + i / 500, 46.0 + (-1) ** i * metres * METRE_NORTH) for i in range(41)]
    (piece,) = road_pieces([road(7, *points)], [WEST, SOUTH])
    assert (piece.from_m, piece.to_m) == (0.0, line_length_m(points))


@pytest.mark.parametrize("backwards", [False, True], ids=["forwards", "backwards"])
def test_a_way_that_starts_a_hair_across_a_border_goes_to_the_area_it_follows(backwards):
    points = [(12.02, 46.0 - 0.1 * METRE_NORTH)]
    points += [(12.02 + i / 500, 46.0 + 3 * METRE_NORTH) for i in range(6)]
    way = road(7, *(reversed(points) if backwards else points))
    assert road_pieces([way], [WEST, SOUTH]) == [RoadPiece(7, 0.0, way.length_m, 1, "primary")]


def test_an_excursion_over_five_metres_is_cut():
    for metres, owners in ((4.0, [1]), (6.0, [1, 3, 1])):
        out = 46.0 - metres * METRE_NORTH
        way = road(7, (12.02, 46.001), (12.021, out), (12.023, out), (12.024, 46.001))
        pieces = road_pieces([way], [WEST, SOUTH])
        assert [p.area_relation_id for p in pieces] == owners


def test_a_closed_loop_across_a_border_is_cut_twice():
    loop = [(12.09, 46.04), (12.11, 46.04), (12.11, 46.05), (12.09, 46.05), (12.09, 46.04)]
    way = road(7, *loop)
    west, east, back = road_pieces([way], [WEST, EAST])
    assert [p.area_relation_id for p in (west, east, back)] == [1, 2, 1]
    assert (west.from_m, west.to_m, east.to_m) == (0.0, east.from_m, back.from_m)
    assert back.to_m == way.length_m
    # Half of the loop lies on either side of the border.
    assert east.to_m - east.from_m == pytest.approx(way.length_m / 2, abs=0.1)


def test_an_enclave_has_the_roads_inside_it():
    town = box(12.04, 46.04, 12.06, 46.06)
    around = area(1, WEST.geometry.difference(town))
    way = road(7, (12.02, 46.05), (12.08, 46.05))
    inside = road(8, (12.045, 46.05), (12.055, 46.055))
    pieces = road_pieces([way, inside], [around, area(2, town)])
    assert [(p.osm_way_id, p.area_relation_id) for p in pieces] == [(7, 1), (7, 2), (7, 1), (8, 2)]
    third = way.length_m / 3
    assert pieces[1].from_m == pytest.approx(third, abs=0.1)
    assert pieces[1].to_m == pytest.approx(2 * third, abs=0.1)


def test_a_way_that_leaves_a_border_changes_area_where_it_last_crosses():
    weave = [(12.01 + i / 500, 46.0 + (-1) ** i * METRE_NORTH) for i in range(5)]
    way = road(7, *weave, (12.03, 45.95))  # starts just north of the border, ends well south
    pieces = road_pieces([way], [WEST, SOUTH])
    assert [p.area_relation_id for p in pieces] == [1, 3]
    assert pieces[0].to_m == pieces[1].from_m
    assert line_length_m(weave) < pieces[0].to_m < line_length_m(weave) + 2


def test_a_way_that_touches_the_border_at_both_ends_only_is_cut():
    # Two points on the border and nothing but the straight line between them, across a bay of the
    # western area: neither end is far from it, the middle is.
    bay = Polygon([(12.1, 46.02), (12.1, 46.06), (12.05, 46.04)])
    areas = [area(1, WEST.geometry.difference(bay)), area(2, EAST.geometry.union(bay))]
    way = road(7, (12.09, 46.01), (12.1, 46.02), (12.1, 46.06), (12.09, 46.07))
    pieces = road_pieces([way], areas)
    assert [p.area_relation_id for p in pieces] == [1, 2, 1]


def test_a_stretch_shorter_than_a_metre_gets_no_piece_of_its_own():
    half_metre = 0.5 * METRE_NORTH
    starts_beyond = road(7, (12.05, 46.0 - half_metre), (12.05, 46.05))
    clips_a_corner = road(
        8,
        (12.0 - half_metre, 46.1),
        (12.0 + half_metre, 46.1 + 2 * half_metre),
    )
    assert spans(road_pieces([starts_beyond], [WEST, SOUTH])) == [
        (7, 0.0, round(starts_beyond.length_m, 2), 1)
    ]
    assert road_pieces([clips_a_corner], [WEST]) == []


def test_a_way_shorter_than_a_metre_still_counts():
    way = road(7, (12.05, 46.05), (12.05, 46.05 + 0.6 * METRE_NORTH))
    assert spans(road_pieces([way], [WEST])) == [(7, 0.0, round(way.length_m, 2), 1)]


def test_a_way_of_slivers_only_goes_to_one_area_whole():
    way = road(7, (12.05, 46.0 - 0.9 * METRE_NORTH), (12.05, 46.0 + 0.7 * METRE_NORTH))
    (piece,) = road_pieces([way], [WEST, SOUTH])
    assert (piece.from_m, piece.to_m, piece.area_relation_id) == (0.0, way.length_m, 3)


def test_a_way_without_length_has_no_piece():
    assert road_pieces([road(7, (12.05, 46.05), (12.05, 46.05))], [WEST]) == []


def test_a_stretch_outside_every_area_has_no_piece():
    outside = road(7, (12.3, 46.05), (12.4, 46.05))
    bridge = road(8, (12.15, 46.05), (12.25, 46.05), (12.25, 46.15))
    (piece,) = road_pieces([outside, bridge], [WEST, EAST])
    assert (piece.osm_way_id, piece.from_m, piece.area_relation_id) == (8, 0.0, 2)
    assert piece.to_m == pytest.approx(haversine_m((12.15, 46.05), (12.2, 46.05)), abs=0.05)


def test_a_way_that_comes_in_from_outside_belongs_to_the_area_from_its_border():
    way = road(8, (12.25, 46.05), (12.15, 46.05))
    (piece,) = road_pieces([way], [WEST, EAST])
    assert piece.from_m == pytest.approx(way.length_m / 2, abs=0.05)
    assert piece.to_m == way.length_m


def test_a_quay_drawn_just_off_the_shore_stays_with_its_town():
    # East of 12.2 is no area at all, as at sea.
    quay = [(12.2 + 3e-5, 46.05), (12.2 + 3e-5, 46.08)]
    way = road(7, (12.19, 46.04), *quay, (12.19, 46.09))
    assert spans(road_pieces([way], [EAST])) == [(7, 0.0, round(way.length_m, 2), 2)]


def test_a_way_that_ends_on_a_border_ends_at_its_length():
    # `length_m` is that of OSM's seven decimals, the geometry has six. So the distance worked out
    # for the last point can be off by its last digit; it is, for a few of these ways.
    ways = [
        road(i, (12.099, 46.1002 + i / 10_000_000), (12.0990004, 46.0999903), (12.1, 46.0990004))
        for i in range(100)
    ]
    pieces = road_pieces(ways, [WEST, EAST])
    assert [(p.osm_way_id, p.to_m) for p in pieces] == [(w.osm_way_id, w.length_m) for w in ways]


def test_no_areas_or_no_roads_give_no_pieces():
    assert road_pieces([road(7, (12.0, 46.0), (12.1, 46.1))], []) == []
    assert road_pieces([], [WEST]) == []


def country():
    """A region with two overlapping districts and gaps: municipality 30 is under the region
    alone, 20 has ground in no municipality, and part of the region is in no district."""
    return [
        area(10, box(12.0, 46.0, 12.4, 46.1), "region"),
        area(20, box(12.0, 46.0, 12.2, 46.1), "district"),
        area(21, box(12.19, 46.0, 12.3, 46.1), "district"),
        area(30, box(12.3, 46.0, 12.35, 46.1)),
        area(31, box(12.0, 46.0, 12.1, 46.1)),
        area(32, box(12.1, 46.0, 12.15, 46.1)),
        area(33, box(12.25, 46.0, 12.3, 46.1)),
    ]


def test_a_piece_belongs_to_the_smallest_area_and_no_ground_is_shared():
    pieces = road_pieces([road(7, (11.9, 46.05), (12.5, 46.05))], country())
    # From 12.19 to 12.2 the districts overlap, and the smaller one has it.
    assert [p.area_relation_id for p in pieces] == [31, 32, 20, 21, 33, 30, 10]
    assert all(a.to_m == b.from_m for a, b in pairwise(pieces))


def test_a_municipality_as_large_as_its_district_has_its_roads():
    town = box(12.0, 46.0, 12.1, 46.1)
    (piece,) = road_pieces(
        [road(7, (12.01, 46.01), (12.09, 46.01))], [area(1, town, "district"), area(2, town)]
    )
    assert piece.area_relation_id == 2


def test_an_areas_length_is_its_subtree():
    areas = country()
    ways = [
        road(7, (11.9, 46.05), (12.5, 46.05)),
        road(8, (12.02, 46.02), (12.18, 46.03), highway="tertiary"),
        road(9, (12.17, 46.02), (12.17, 46.03), highway="tertiary"),
    ]
    pieces = road_pieces(ways, areas)
    lengths = length_by_area(pieces, parent_ids(areas))

    def own(relation_id, highway):
        """What lies in the area and in no smaller one."""
        return sum(
            p.to_m - p.from_m
            for p in pieces
            if (p.area_relation_id, p.highway) == (relation_id, highway)
        )

    for highway in ("primary", "tertiary"):
        district = lengths[20, highway]
        assert own(20, highway) > 0
        assert district == pytest.approx(
            lengths[31, highway] + lengths[32, highway] + own(20, highway)
        )
    # The region is its districts, the municipality without one, and what is in none of them.
    assert lengths[10, "primary"] == pytest.approx(
        lengths[20, "primary"]
        + lengths[21, "primary"]
        + lengths[30, "primary"]
        + own(10, "primary")
    )
    assert (30, "tertiary") not in lengths


def test_the_sum_over_the_top_areas_matches_the_segments_inside_them():
    rng = random.Random(4)
    tops = {1: box(12.0, 46.0, 12.2, 46.2), 2: box(12.2, 46.0, 12.4, 46.2)}
    areas = [area(i, outline, "region") for i, outline in tops.items()]
    for column in range(8):
        for row in range(4):
            west, south = 12.0 + column / 20, 46.0 + row / 20
            areas.append(area(100 + column * 4 + row, box(west, south, west + 0.05, south + 0.05)))
    ways = []
    lines = []
    for way_id in range(300):
        points = [(rng.uniform(11.95, 12.45), rng.uniform(45.95, 46.25))]
        heading = rng.uniform(0, 2 * math.pi)
        for _ in range(rng.randrange(1, 40)):
            heading += rng.uniform(-0.6, 0.6)
            x, y = points[-1]
            points.append((x + 0.002 * math.cos(heading), y + 0.0015 * math.sin(heading)))
        ways.append(road(way_id, *points))
        lines.append(LineString(points))
    pieces = road_pieces(ways, areas)
    by_id = {w.osm_way_id: w for w in ways}
    assert all(0 <= p.from_m < p.to_m <= by_id[p.osm_way_id].length_m for p in pieces)
    assert all(a.osm_way_id != b.osm_way_id or a.to_m <= b.from_m for a, b in pairwise(pieces))
    lengths = length_by_area(pieces, parent_ids(areas))
    for relation_id, outline in tops.items():
        inside = sum(
            line_length_m(list(part.coords))
            for part in shapely.get_parts([shapely.intersection(line, outline) for line in lines])
            if part.length > 0
        )
        assert inside > 100_000
        assert lengths[relation_id, "primary"] == pytest.approx(inside, rel=0.001)


def test_segments_are_read_from_the_curvature_file(tmp_path):
    path = tmp_path / "x-curvature.v1.sqlite"
    second = road(9, (12.0, 46.0), (12.1, 46.1), highway="tertiary")
    first = road(7, (12.0, 46.0), (12.0, 46.1))

    def fill(conn):
        for row_id, r in enumerate((second, first), start=1):
            conn.execute(
                "INSERT INTO segments (id, osm_way_id, highway, length_m, score, start_node,"
                " end_node, geometry) VALUES (?, ?, ?, ?, 0, 1, 2, ?)",
                (row_id, r.osm_way_id, r.highway, r.length_m, r.geometry),
            )

    write_sqlite(path, "curvature", Metadata("curvature", "x", "2026-12-24", STAMP), fill)
    assert read_segments(path) == [first, second]


@pytest.mark.parametrize("stored", ["2026-12-14T20:21:06Z", None])
def test_a_curvature_file_from_another_extract_stops_the_step(tmp_path, stored):
    path = tmp_path / "x-curvature.v1.sqlite"
    meta = Metadata("curvature", "x", "2026-12-24", stored)
    write_sqlite(path, "curvature", meta, lambda conn: None)
    with pytest.raises(StepError) as error:
        require_same_extract(path, STAMP)
    assert str(error.value) == (
        f"x-curvature.v1.sqlite was made from the OSM data of {stored or 'an unknown time'}, and"
        f" this build reads that of {STAMP}: rebuild them together with"
        " --layers curvature,boundaries --force"
    )


def test_a_curvature_file_from_the_same_extract_is_taken(tmp_path):
    path = tmp_path / "x-curvature.v1.sqlite"
    meta = Metadata("curvature", "x", "2026-12-24", STAMP)
    write_sqlite(path, "curvature", meta, lambda conn: None)
    require_same_extract(path, STAMP)


def test_two_extracts_without_a_date_are_taken_as_the_same(tmp_path):
    path = tmp_path / "x-curvature.v1.sqlite"
    meta = Metadata("curvature", "x", "2026-12-24", None)
    write_sqlite(path, "curvature", meta, lambda conn: None)
    require_same_extract(path, None)


def test_a_missing_or_unreadable_curvature_file_stops_the_step(tmp_path):
    path = tmp_path / "x-curvature.v1.sqlite"
    with pytest.raises(StepError, match=r"x-curvature\.v1\.sqlite is not there: build the curv"):
        read_segments(path)
    assert not path.exists()
    path.write_bytes(b"not a database, though long enough to have a header" * 20)
    with pytest.raises(StepError, match=r"cannot read x-curvature\.v1\.sqlite: .*not a database"):
        read_segments(path)
    path.unlink()
    sqlite3.connect(path).close()
    with pytest.raises(StepError, match=r"cannot read x-curvature\.v1\.sqlite: no such table"):
        read_segments(path)
