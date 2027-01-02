import osmium
import osmium.osm.mutable as mutable
import pytest

from maqs.osm import extract
from maqs.places.step import (
    PLACE_FILTERS,
    PlacesStep,
    parse_ele,
    place_kind,
    rank_score,
    read_places,
)
from maqs.sqlite_out import open_readonly
from maqs.steps.base import run_step
from tests.step_fixtures import stub_tags_filter, stub_tippecanoe


@pytest.mark.parametrize(
    ("tags", "kind"),
    [
        ({"natural": "peak", "name": "Col Visentin"}, "peak"),
        ({"natural": "peak"}, "peak"),  # unnamed peaks are kept
        ({"natural": "volcano"}, "volcano"),
        ({"natural": "saddle"}, "saddle"),
        ({"natural": "saddle", "mountain_pass": "yes"}, "pass"),
        ({"mountain_pass": "yes"}, "pass"),
        ({"tourism": "alpine_hut"}, "alpine_hut"),
        ({"tourism": "wilderness_hut"}, "wilderness_hut"),
        ({"amenity": "shelter"}, "shelter"),
        ({"place": "village", "name": "Nevegal"}, "village"),
        ({"place": "hamlet", "name": "X"}, "hamlet"),
        # one or two households: a name with an exact position says where somebody lives
        ({"place": "isolated_dwelling", "name": "X"}, None),
        ({"place": "farm", "name": "X"}, None),
        ({"place": "isolated_dwelling", "name": "X", "tourism": "alpine_hut"}, "alpine_hut"),
        ({"place": "isolated_dwelling", "name": "X", "natural": "peak"}, "peak"),
        ({"place": "village"}, None),  # unnamed settlements are skipped
        ({"place": "town", "name": "Belluno"}, "town"),
        ({"place": "city", "name": "Treviso"}, "city"),
        ({"place": "town"}, None),
        ({"place": "city"}, None),
        ({"place": "suburb", "name": "Sant'Angelo"}, None),
        ({"highway": "bus_stop"}, None),
    ],
)
def test_listed_kinds_are_kept_settlements_only_when_named_and_single_homes_never(tags, kind):
    assert place_kind(tags) == kind


@pytest.mark.parametrize(
    ("raw", "expected"),
    [
        ("1763", (1763.0, None)),
        ("1763.5 m", (1763.5, None)),
        (" 1,763 ", (1763.0, None)),
        ("1,500 m", (1500.0, None)),
        ("1,5", (1.5, None)),  # a decimal comma
        ("1763m", (1763.0, None)),
        (None, (None, None)),
        ("ca. 1700", (None, "unparsable ele 'ca. 1700'")),
        ("5000 ft", (None, "unparsable ele '5000 ft'")),
    ],
)
def test_ele_is_read_in_metres_and_anything_else_is_reported(raw, expected):
    assert parse_ele(raw) == expected


@pytest.mark.parametrize(
    ("wikidata", "ele", "expected"),
    [
        ("Q123", 1763.0, 2763.0),
        (None, 1763.0, 1763.0),
        ("Q1", None, 1000.0),
        (None, None, 0.0),
        ("", 100.0, 100.0),
    ],
    ids=["wikidata-and-ele", "ele-only", "wikidata-only", "neither", "empty-wikidata"],
)
def test_a_non_empty_wikidata_tag_counts_as_1000_m_of_elevation(wikidata, ele, expected):
    assert rank_score(wikidata, ele) == expected


def test_place_filters_cover_the_kinds_that_are_kept():
    assert PLACE_FILTERS == (
        "n/natural=peak,volcano,saddle",
        "n/mountain_pass=yes",
        "n/tourism=alpine_hut,wilderness_hut",
        "n/amenity=shelter",
        "n/place=city,town,village,hamlet",
    )


def write_places(tmp_path):
    path = tmp_path / "places.osm.pbf"
    with osmium.SimpleWriter(str(path), overwrite=True) as w:
        w.add_node(
            mutable.Node(
                id=1,
                location=(12.25, 46.10),
                tags={
                    "natural": "peak",
                    "name": "Col Visentin",
                    "name:it": "Col Visentin",
                    "name:de": "Visentin",
                    "name:fur": "Cuel Visentin",
                    "name:sl": "Visentin (sl)",
                    "name:fr": "Mont Visentin",
                    "ele": "1763",
                    "wikidata": "Q123",
                },
            )
        )
        w.add_node(
            mutable.Node(
                id=2,
                location=(12.26, 46.11),
                tags={
                    "natural": "saddle",
                    "mountain_pass": "yes",
                    "name": "Forcella",
                    "ele": "1,500 m",
                },
            )
        )
        w.add_node(mutable.Node(id=3, location=(12.27, 46.12), tags={"place": "hamlet"}))
        w.add_node(
            mutable.Node(
                id=4,
                location=(12.28, 46.13),
                tags={
                    "tourism": "alpine_hut",
                    "name": "Rifugio Brigata Cadore",
                    "ele": "ca. 1600",
                },
            )
        )
    return path


def test_place_nodes_become_records_and_other_nodes_are_left_out(tmp_path):
    records = {r.osm_id: r for r in read_places(write_places(tmp_path))}
    assert set(records) == {1, 2, 4}
    peak = records[1]
    assert (peak.kind, peak.name, peak.name_de, peak.ele, peak.wikidata, peak.rank_score) == (
        "peak",
        "Col Visentin",
        "Visentin",
        1763.0,
        "Q123",
        2763.0,
    )
    assert (records[2].kind, records[2].ele, records[2].rank_score) == ("pass", 1500.0, 1500.0)
    assert records[4].ele is None
    assert records[4].rank_score == 0.0
    assert records[4].anomalies[0].kind == "ele"
    assert (peak.lon, peak.lat) == (12.25, 46.10)


def test_build_writes_sqlite_and_overlay(ctx, tmp_path, monkeypatch):
    fixture = write_places(tmp_path)
    monkeypatch.setattr(extract, "region_pbf", lambda c: fixture)
    monkeypatch.setattr(extract, "geofabrik_pbf", lambda c: fixture)
    monkeypatch.setattr(extract, "osm_timestamp", lambda p: "2026-10-06T20:21:06Z")
    filtered = stub_tags_filter(monkeypatch)
    captured = stub_tippecanoe(monkeypatch, min_zoom=8, max_zoom=14)
    result = run_step(PlacesStep(), ctx)
    assert result.status == "built", result.error
    assert filtered["expressions"] == list(PLACE_FILTERS)
    # every point kept at every zoom: no density-based dot dropping below z14
    assert captured["argv"][-2] == "-r1"
    assert captured["argv"][-1].endswith(".geojsonseq")
    assert result.command == captured["argv"]
    assert set(captured["metadata"]) == {"generator", "attribution", "credits"}
    conn = open_readonly(ctx.out_dir / "test-places.v1.sqlite")
    rows = conn.execute(
        "SELECT osm_id, kind, name, ele, rank_score FROM places ORDER BY rank_score DESC"
    ).fetchall()
    assert rows == [
        (1, "peak", "Col Visentin", 1763.0, 2763.0),
        (2, "pass", "Forcella", 1500.0, 1500.0),
        (4, "alpine_hut", "Rifugio Brigata Cadore", None, 0.0),
    ]
    match = conn.execute(
        "SELECT osm_id FROM places p JOIN places_fts f ON f.rowid = p.id "
        "WHERE places_fts MATCH 'visentin'"
    ).fetchall()
    assert match == [(1,)]
    names = conn.execute(
        "SELECT osm_type, name_it, name_de, name_fur, name_sl, name_fr FROM places WHERE osm_id = 1"
    ).fetchone()
    assert names == (
        "node",
        "Col Visentin",
        "Visentin",
        "Cuel Visentin",
        "Visentin (sl)",
        "Mont Visentin",
    )
    # "mont" is a word of the French name alone
    french = conn.execute("SELECT rowid FROM places_fts WHERE places_fts MATCH 'mont'").fetchall()
    assert french == [(1,)]
    inside = conn.execute(
        "SELECT id FROM places_rtree "
        "WHERE min_lon <= 12.25 AND max_lon >= 12.25 AND min_lat <= 46.10 AND max_lat >= 46.10"
    ).fetchall()
    assert inside == [(1,)]
    assert [f["properties"]["kind"] for f in captured["features"]] == [
        "peak",
        "pass",
        "alpine_hut",
    ]
    assert captured["features"][0]["geometry"] == {"type": "Point", "coordinates": [12.25, 46.1]}
    assert {a.kind for a in result.anomalies} == {"ele"}
    assert result.outputs[0].rows == {"places": 3}


def test_read_places_keeps_the_newest_version_of_a_node(tmp_path):
    """osmium merge keeps every version of a node when two extracts were cut at different times
    (ADR 0020); a place is one row, its newest version, and a node whose newest version is no
    place goes."""
    path = tmp_path / "merged.osm.pbf"
    with osmium.SimpleWriter(str(path), overwrite=True) as w:
        w.add_node(
            mutable.Node(
                id=7, version=1, location=(12.3, 46.0), tags={"natural": "peak", "name": "Old"}
            )
        )
        w.add_node(
            mutable.Node(
                id=7, version=3, location=(12.3, 46.0), tags={"natural": "peak", "name": "New"}
            )
        )
        w.add_node(
            mutable.Node(
                id=7, version=2, location=(12.3, 46.0), tags={"natural": "peak", "name": "Mid"}
            )
        )
        w.add_node(
            mutable.Node(
                id=8, version=1, location=(12.4, 46.1), tags={"natural": "peak", "name": "Gone"}
            )
        )
        w.add_node(
            mutable.Node(id=8, version=2, location=(12.4, 46.1), tags={"highway": "bus_stop"})
        )
    records = read_places(path)
    assert [(r.osm_id, r.name) for r in records] == [(7, "New")]
