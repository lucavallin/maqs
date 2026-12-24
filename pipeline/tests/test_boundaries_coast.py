"""The outline of an area stops at the shore. OSM draws a coastline with the land on its left."""

import shapely
from shapely.geometry import Polygon, box

from maqs.boundaries.areas import Area
from maqs.boundaries.coast import cut_at_shore, read_coastline
from tests.osm_fixtures import OsmMap


def area(relation_id, geometry):
    return Area(relation_id, "municipality", {"name": f"Area {relation_id}"}, geometry)


def coast(tmp_path, *lines, lakes=()):
    osm = OsmMap()
    for line in lines:
        osm.coast(*line)
    for lake in lakes:
        osm.water(*lake)
    return read_coastline(osm.write(tmp_path / "coast.osm.pbf"))


# An area from 46.0 to 46.1; the shore runs west along 46.04, so the land is south of it.
COASTAL = box(12.0, 46.0, 12.1, 46.1)
SHORE = [(12.3, 46.04), (12.05, 46.04), (11.8, 46.04)]


def same(one, other):
    return shapely.symmetric_difference(one, other).area < 1e-12


def test_the_sea_part_is_cut_off(tmp_path):
    cut, anomalies = cut_at_shore([area(1, COASTAL)], coast(tmp_path, SHORE))
    assert same(cut[0].geometry, box(12.0, 46.0, 12.1, 46.04))
    assert (cut[0].relation_id, cut[0].names) == (1, {"name": "Area 1"})
    assert anomalies == []


def test_the_land_is_left_of_the_coastline_whichever_side_that_is(tmp_path):
    cut, _ = cut_at_shore([area(1, COASTAL)], coast(tmp_path, SHORE[::-1]))
    assert same(cut[0].geometry, box(12.0, 46.04, 12.1, 46.1))


def test_an_island_stays(tmp_path):
    island = [(12.02, 46.06), (12.04, 46.06), (12.04, 46.08), (12.02, 46.08), (12.02, 46.06)]
    cut, anomalies = cut_at_shore([area(1, COASTAL)], coast(tmp_path, SHORE, island))
    land = shapely.union(box(12.0, 46.0, 12.1, 46.04), box(12.02, 46.06, 12.04, 46.08))
    assert same(cut[0].geometry, land)
    assert len(cut[0].geometry.geoms) == 2
    assert anomalies == []


def test_a_harbour_basin_is_sea(tmp_path):
    # The shore turns inland around a basin and back; the area's border runs straight across it.
    shore = [
        (12.3, 46.1),
        (12.06, 46.1),
        (12.06, 46.05),
        (12.04, 46.05),
        (12.04, 46.1),
        (11.8, 46.1),
    ]
    cut, anomalies = cut_at_shore([area(1, COASTAL)], coast(tmp_path, shore))
    assert same(cut[0].geometry, COASTAL.difference(box(12.04, 46.05, 12.06, 46.1)))
    assert anomalies == []


def test_an_inland_area_is_untouched(tmp_path):
    inland = area(2, box(12.0, 45.8, 12.1, 45.9))
    cut, anomalies = cut_at_shore([area(1, COASTAL), inland], coast(tmp_path, SHORE))
    assert cut[1] is inland
    assert anomalies == []


def test_an_area_whose_border_is_the_shore_is_untouched(tmp_path):
    on_the_shore = area(1, box(12.05, 45.9, 12.3, 46.04))
    cut, anomalies = cut_at_shore([on_the_shore], coast(tmp_path, SHORE))
    assert cut[0] is on_the_shore
    assert anomalies == []


def test_an_exclave_inland_stays(tmp_path):
    exclave = box(12.0, 45.0, 12.1, 45.1)
    both = area(1, shapely.MultiPolygon([COASTAL, exclave]))
    cut, _ = cut_at_shore([both], coast(tmp_path, SHORE))
    assert same(cut[0].geometry, shapely.union(box(12.0, 46.0, 12.1, 46.04), exclave))


def test_an_enclave_stays_a_hole(tmp_path):
    hole = box(12.04, 46.01, 12.06, 46.02)
    holed = area(1, Polygon(COASTAL.exterior, [hole.exterior]))
    cut, _ = cut_at_shore([holed], coast(tmp_path, SHORE))
    assert same(cut[0].geometry, box(12.0, 46.0, 12.1, 46.04).difference(hole))


def test_a_lake_shore_is_not_a_coast(tmp_path):
    lake = [(12.02, 46.02), (12.08, 46.02), (12.08, 46.03), (12.02, 46.03), (12.02, 46.02)]
    coastline = coast(tmp_path, lakes=[lake])
    assert coastline == []
    one = area(1, COASTAL)
    assert cut_at_shore([one], coastline) == ([one], [])


def test_neighbours_cut_at_a_slanting_shore_still_share_their_border(tmp_path):
    # The shore crosses the shared border between nodes, where no node is.
    shore = [(12.31, 46.0613), (12.0507, 46.0371), (11.8, 46.0157)]
    west, east = box(12.0, 46.0, 12.1, 46.1), box(12.1, 46.0, 12.2, 46.1)
    both = shapely.box(12.0, 46.0, 12.2, 46.1)
    cut, _ = cut_at_shore([area(1, west), area(2, east), area(3, both)], coast(tmp_path, shore))
    pair = [cut[0].geometry, cut[1].geometry]
    assert shapely.coverage_is_valid(pair)
    # The crossing is rounded to OSM's grid, so the two shores differ by a centimetre at most.
    difference = shapely.symmetric_difference(shapely.union_all(pair), cut[2].geometry)
    assert difference.area < 1e-8
    assert shapely.length(shapely.intersection(*pair)) > 0.04


def test_a_coastline_that_ends_inside_an_area_leaves_it_whole_and_is_reported(tmp_path):
    one = area(1, COASTAL)
    cut, anomalies = cut_at_shore([one], coast(tmp_path, SHORE[:2]))
    assert same(cut[0].geometry, COASTAL)
    assert [(a.kind, a.id) for a in anomalies] == [("open_coast", "relation/1")]


def test_an_area_without_land_is_dropped_and_reported(tmp_path):
    at_sea = area(1, box(12.0, 46.04, 12.05, 46.1))
    cut, anomalies = cut_at_shore([at_sea], coast(tmp_path, SHORE))
    assert cut == []
    assert [(a.kind, a.id) for a in anomalies] == [("no_land", "relation/1")]


REVERSED_ISLAND = [(12.02, 46.06), (12.02, 46.08), (12.04, 46.08), (12.04, 46.06), (12.02, 46.06)]


def test_a_shore_with_one_way_reversed_is_reported(tmp_path):
    # Two ways meet inside the area; the shorter one is drawn with the sea on its left.
    right_way, wrong_way = [(12.3, 46.04), (12.03, 46.04)], [(11.8, 46.04), (12.03, 46.04)]
    cut, anomalies = cut_at_shore([area(1, COASTAL)], coast(tmp_path, right_way, wrong_way))
    assert [(a.kind, a.id) for a in anomalies] == [("coast_direction", "relation/1")]
    assert "Area" not in anomalies[0].message
    # The longer way decides.
    assert same(cut[0].geometry, box(12.0, 46.0, 12.1, 46.04))


def test_a_reversed_island_beside_a_correct_shore_is_reported(tmp_path):
    _, anomalies = cut_at_shore([area(1, COASTAL)], coast(tmp_path, SHORE, REVERSED_ISLAND))
    assert [(a.kind, a.id) for a in anomalies] == [("coast_direction", "relation/1")]


def test_a_reversed_island_alone_is_reported(tmp_path):
    # Nothing contradicts it, but the sea inside a closed coastline is an island drawn backwards.
    _, anomalies = cut_at_shore([area(1, COASTAL)], coast(tmp_path, REVERSED_ISLAND))
    assert [(a.kind, a.id) for a in anomalies] == [("coast_direction", "relation/1")]


def test_a_narrow_spit_does_not_contradict_itself(tmp_path):
    # Its two shores are 1e-7 degrees apart, so each lies within reach of the other one's middle.
    spit = [(12.05, 46.04), (12.05, 46.07), (12.0499999, 46.07), (12.0499999, 46.04)]
    _, anomalies = cut_at_shore([area(1, COASTAL)], coast(tmp_path, [SHORE[0], *spit, SHORE[2]]))
    assert anomalies == []


def test_a_border_drawn_beside_the_shore_does_not_contradict_it(tmp_path):
    # The border strays 3e-7 degrees out to sea: both sides of that sliver are within reach of the
    # shore, and only one of them is the shore.
    border = [(12.1, 46.04), (12.05, 46.0400003), (12.0, 46.04)]
    one = area(1, Polygon([(12.0, 46.0), (12.1, 46.0), *border]))
    _, anomalies = cut_at_shore([one], coast(tmp_path, SHORE))
    assert anomalies == []
