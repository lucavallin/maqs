"""From OSM relations to areas: levels, the clip, parents and the simplified outlines."""

import pytest
import shapely
from shapely.geometry import Polygon, box

from maqs.boundaries.areas import (
    Area,
    encode_outline,
    keep_inside,
    parent_ids,
    read_areas,
    simplified,
)
from maqs.config import DEFAULT_AREA_LEVELS, ConfigError, load_config
from maqs.geometry import decode_polyline
from maqs.steps.base import Anomaly
from tests.osm_fixtures import OsmMap, rectangle
from tests.test_config import MINIMAL, write


def area(relation_id, geometry, level="municipality"):
    return Area(relation_id, level, {"name": f"Area {relation_id}"}, geometry)


def levels(areas):
    return {a.relation_id: a.level for a in areas}


def test_levels_follow_the_admin_level(tmp_path):
    osm = OsmMap()
    for relation_id, level in ((1, 2), (2, 4), (3, 6), (4, 7), (5, 8), (6, 9)):
        osm.area(relation_id, rectangle(12.0, 46.0, 12.0 + relation_id / 10, 46.1), level=level)
    pbf = osm.write(tmp_path / "admin.osm.pbf")
    areas, anomalies = read_areas(pbf, DEFAULT_AREA_LEVELS)
    assert levels(areas) == {2: "region", 3: "district", 5: "municipality"}
    assert anomalies == []
    areas, _ = read_areas(pbf, {4: "region", 7: "district"})
    assert levels(areas) == {2: "region", 4: "district"}


def test_only_named_administrative_boundaries_are_areas(tmp_path):
    osm = OsmMap()
    ring = rectangle(12.0, 46.0, 12.1, 46.1)
    osm.area(1, ring, **{"name": "Bozen - Bolzano", "name:it": "Bolzano", "name:de": "Bozen"})
    osm.area(2, ring, boundary="religious_administration")
    osm.area(3, ring, type="multilinestring")  # one shared border of two areas, never an area
    osm.area(4, ring, name="")
    areas, anomalies = read_areas(osm.write(tmp_path / "admin.osm.pbf"), DEFAULT_AREA_LEVELS)
    assert [a.relation_id for a in areas] == [1]
    assert areas[0].names == {
        "name": "Bozen - Bolzano",
        "name:it": "Bolzano",
        "name:de": "Bozen",
        "name:fr": None,
        "name:fur": None,
        "name:sl": None,
        "name:en": None,
    }
    assert anomalies == [Anomaly("unnamed", "relation/4", "a municipality without a name; skipped")]


def test_a_regions_areas_default_to_three_levels(tmp_path):
    cfg = load_config(write(tmp_path, MINIMAL))
    assert cfg.region("a").area_levels == {4: "region", 6: "district", 8: "municipality"}


def test_areas_in_the_config_override_the_levels(tmp_path):
    cfg = load_config(write(tmp_path, MINIMAL + "    areas: { 5: region, 7: municipality }\n"))
    assert cfg.region("a").area_levels == {5: "region", 7: "municipality"}


@pytest.mark.parametrize(
    "areas, message",
    [
        pytest.param(
            "{ 6: county }",
            "region 'a': areas[6]: 'county' is not one of ['region', 'district', 'municipality']",
            id="unknown-level",
        ),
        pytest.param(
            '{ "6": district }',
            "region 'a': areas: '6' is not an admin_level: write a whole number from 1 to 12",
            id="text",
        ),
        pytest.param(
            "{ true: district }",
            "region 'a': areas: True is not an admin_level: write a whole number from 1 to 12",
            id="boolean",
        ),
        pytest.param(
            "{ 13: district }",
            "region 'a': areas: 13 is not an admin_level: write a whole number from 1 to 12",
            id="out-of-range",
        ),
        pytest.param("{}", "region 'a': areas: {} should be non-empty", id="empty"),
    ],
)
def test_a_wrong_areas_entry_is_a_config_error(tmp_path, areas, message):
    with pytest.raises(ConfigError) as exc:
        load_config(write(tmp_path, MINIMAL + f"    areas: {areas}\n"))
    assert str(exc.value) == message


def test_an_area_inside_the_clip_is_kept_whole_and_a_neighbour_is_not():
    # The clip's border is drawn a little differently: it cuts 0.5 % off the first area and takes
    # as much of its neighbour.
    clip = box(12.0, 46.0, 12.1, 46.0995)
    inside, neighbour = box(12.0, 46.0, 12.1, 46.1), box(12.1, 46.0, 12.2, 46.1)
    across = box(12.0, 46.0, 12.1, 46.102)  # 97.5 % inside
    kept = keep_inside([area(1, inside), area(2, neighbour), area(3, across)], clip)
    assert [(a.relation_id, a.geometry) for a in kept] == [(1, inside)]


def test_the_parent_is_the_smallest_larger_area_that_holds_it():
    state = area(1, box(12.0, 46.0, 13.0, 47.0), "region")
    outer = area(2, box(12.0, 46.0, 12.6, 47.0), "district")
    inner = area(3, box(12.0, 46.0, 12.2, 46.2), "district")  # one inside the other, as in OSM
    town = area(4, box(12.0, 46.0, 12.1, 46.1))
    far_town = area(5, box(12.8, 46.8, 12.9, 46.9))  # in no district
    abroad = area(6, box(14.0, 46.0, 14.1, 46.1))
    straddling = area(7, box(12.55, 46.5, 12.65, 46.6))  # across the district's border
    parents = parent_ids([town, far_town, abroad, straddling, inner, outer, state])
    assert parents == {1: None, 2: 1, 3: 1, 4: 3, 5: 1, 6: None, 7: 1}


def test_a_district_that_is_its_own_municipality_is_the_parent():
    same = box(12.0, 46.0, 12.1, 46.1)
    assert parent_ids([area(1, same), area(2, same, "district")]) == {1: 2, 2: None}


def test_a_relation_that_does_not_close_is_reported_and_skipped(tmp_path):
    osm = OsmMap()
    osm.area(1, rectangle(12.0, 46.0, 12.1, 46.1))
    osm.area(2, rectangle(12.2, 46.0, 12.3, 46.1))
    osm.drop_edge((12.3, 46.0), (12.3, 46.1))
    osm.area(3, rectangle(12.4, 46.0, 12.5, 46.1), closed=False)
    areas, anomalies = read_areas(osm.write(tmp_path / "admin.osm.pbf"), DEFAULT_AREA_LEVELS)
    assert [a.relation_id for a in areas] == [1]
    assert anomalies == [
        Anomaly("incomplete", "relation/2", "1 of 4 border ways are not in the extract; skipped"),
        Anomaly("open_outline", "relation/3", "the border ways do not close; skipped"),
    ]


def zigzag(steps=200):
    """A border from south to north that wobbles by about 20 m, with one 400 m corner."""
    line = [(12.1 + (0.0002 if i % 2 else 0.0), 46.0 + 0.1 * i / steps) for i in range(steps + 1)]
    line[steps // 2] = (12.105, 46.05)
    return line


def test_simplified_neighbours_still_share_their_border():
    border = zigzag()
    west = Polygon([(12.0, 46.0), *border, (12.0, 46.1)])
    east = Polygon([*border, (12.2, 46.1), (12.2, 46.0)])
    simple_west, simple_east = simplified([area(1, west), area(2, east)])
    count = shapely.get_num_coordinates
    assert count(simple_west) < count(west) / 3
    assert shapely.intersection(simple_west, simple_east).area == 0.0
    joined = shapely.union(simple_west, simple_east)
    assert joined.geom_type == "Polygon" and not joined.interiors
    shared = shapely.intersection(simple_west, simple_east)
    assert shapely.length(shared) >= 0.1
    corner = shapely.Point(12.105, 46.05)  # no wobble
    assert shapely.distance(shapely.extract_unique_points(simple_west), corner) < 1e-9


def test_simplified_outlines_stay_close_in_metres():
    # The same wobble along both axes: a tolerance in degrees would treat them differently.
    border = zigzag()
    west = Polygon([(12.0, 46.0), *border, (12.0, 46.1)])
    (simple,) = simplified([area(1, west)])
    scaled = [shapely.transform(g, lambda c: c * [77_000, 110_574]) for g in (west, simple)]
    assert shapely.hausdorff_distance(*scaled) < 100


def test_an_area_is_simplified_with_its_own_level_only():
    # Two towns meet on a wobble of the district's border. That point ends a border of theirs, so
    # they must keep it, and the district must not.
    border = zigzag()
    meeting = 51
    district = area(1, Polygon([(12.0, 46.0), *border, (12.0, 46.1)]), "district")
    split = [border[meeting], (12.0, border[meeting][1])]
    south = area(2, Polygon([(12.0, 46.0), *border[:meeting], *split]))
    north = area(3, Polygon([split[1], *border[meeting:], (12.0, 46.1)]))
    alone = simplified([district])[0]
    together, simple_south, _ = simplified([district, south, north])
    point = shapely.Point(border[meeting])
    assert shapely.distance(shapely.extract_unique_points(simple_south), point) < 1e-9
    assert shapely.distance(shapely.extract_unique_points(alone), point) > 1e-4
    assert shapely.equals_exact(together, alone, tolerance=1e-9)


def test_an_outline_is_closed_polyline6_rings():
    holed = Polygon(rectangle(12.0, 46.0, 12.3, 46.3), [rectangle(12.1, 46.1, 12.2, 46.2)])
    text = encode_outline(shapely.MultiPolygon([holed, box(13.0, 46.0, 13.1, 46.1)]))
    polygons = [[decode_polyline(ring) for ring in p.split(";")] for p in text.split(",")]
    assert [len(p) for p in polygons] == [2, 1]
    assert all(ring[0] == ring[-1] and len(ring) == 5 for p in polygons for ring in p)
    assert Polygon(polygons[0][0], polygons[0][1:]).equals(holed)
    assert encode_outline(holed) == text.split(",")[0]


def test_every_area_of_a_large_file_is_read(tmp_path):
    # osmium hands over the first areas of a large file before it reaches the first relation.
    osm, count = OsmMap(), 10_000
    for i in range(count):
        west, south = round(5 + 0.1 * (i % 100), 7), round(0.1 * (i // 100), 7)
        osm.area(i + 1, rectangle(west, south, round(west + 0.05, 7), round(south + 0.05, 7)))
    areas, anomalies = read_areas(osm.write(tmp_path / "admin.osm.pbf"), DEFAULT_AREA_LEVELS)
    assert (len(areas), anomalies) == (count, [])
