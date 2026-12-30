import json

import pytest
from click.testing import CliRunner

from maqs.cli import main
from maqs.config import load_config
from maqs.osm import extract as osm_extract
from maqs.propose import INDEX_URL, ProposeError, propose, read_index
from tests.osm_fixtures import OsmMap, rectangle
from tests.step_fixtures import serve, stub_tags_filter

# One region stands in for those already published: its extracts are the neighbours on offer.
PUBLISHED = """
schema_version: 1
regions:
  - id: nextland
    name: { it: Nextland, en: Nextland }
    bbox: [12.0, 40.0, 14.0, 42.0]
    osm: { geofabrik: europe/nextland }
    places: { extent: bbox, neighbours: [europe/farland, europe/bigland, europe/bigland/south] }
"""


def feature(slug, parent, path, box, name=None):
    west, south, east, north = box
    ring = [[west, south], [east, south], [east, north], [west, north], [west, south]]
    return {
        "type": "Feature",
        "properties": {
            "id": slug,
            "name": name or slug.title(),
            **({"parent": parent} if parent else {}),
            "urls": {"pbf": f"https://download.geofabrik.de/{path}-latest.osm.pbf"},
        },
        "geometry": {"type": "MultiPolygon", "coordinates": [[ring]]},
    }


# Geofabrik's outlines run a little outside the borders they are made for.
INDEX = {
    "type": "FeatureCollection",
    "features": [
        feature("europe", None, "europe", (0, 30, 40, 60)),
        feature("bigland", "europe", "europe/bigland", (9.9, 39.9, 12.1, 42.1)),
        feature("south", "bigland", "europe/bigland/south", (9.9, 39.9, 12.1, 41.1), "South"),
        feature("nextland", "europe", "europe/nextland", (11.9, 39.9, 14.1, 42.1)),
        feature("farland", "europe", "europe/farland", (30, 50, 32, 52)),
        feature("us/bigland", "us", "north-america/us/bigland", (9.9, 39.9, 12.1, 42.1)),
        feature("edge", "europe", "europe/edge", (-180, -20, 180, -10)),
    ],
}


@pytest.fixture
def index(tmp_path):
    path = tmp_path / "index.json"
    path.write_text(json.dumps(INDEX), encoding="utf-8")
    return read_index(path)


@pytest.fixture
def config_path(tmp_path):
    path = tmp_path / "config" / "regions.yaml"
    path.parent.mkdir()
    path.write_text(PUBLISHED, encoding="utf-8")
    return path


@pytest.fixture
def proposed(tmp_path, index, config_path):
    """Propose a region for a drawn map; the entry comes back as the loader reads it, with the
    comments printed above it."""

    def run(osm, extract="europe/bigland", **options):
        borders = osm.write(tmp_path / "borders.osm.pbf")
        text = propose(extract, index, borders, load_config(config_path), **options)
        both = tmp_path / "both.yaml"
        both.write_text(PUBLISHED + text, encoding="utf-8")
        comments = " ".join(
            line.strip("# ") for line in text.splitlines() if line.lstrip().startswith("#")
        )
        return load_config(both).regions[-1], comments

    return run


def bigland(**tags):
    """A country whose border closes, with its names."""
    osm = OsmMap()
    names = {"name": "Großland", "name:it": "Granterra", "name:en": "Bigland", **tags}
    osm.area(1, rectangle(10.00004, 40, 12, 41.99996), level=2, **names)
    return osm


def split(osm, first_id, level, count, *, west=10.0, east=12.0):
    """`count` equal strips of `level` from west to east, as high as the country."""
    step = (east - west) / count
    for i in range(count):
        strip = rectangle(west + i * step, 40, west + (i + 1) * step, 42)
        osm.area(first_id + i, strip, level=level)


def test_a_country_is_one_relation_with_its_names_and_its_bounds_rounded_outward(proposed):
    region, comments = proposed(bigland())
    assert region.id == "bigland"
    assert region.name == {"it": "Granterra", "en": "Bigland"}
    assert region.bbox == (10.0, 40.0, 12.0, 42.0)
    assert region.extracts == ("europe/bigland",)
    assert region.clip == {"admin": [1]}
    assert region.places_extent == "bbox"
    assert region.expect == {}
    assert "no expect yet" in comments


def test_a_name_missing_in_a_language_is_the_local_one(proposed):
    region, _ = proposed(bigland(**{"name:it": "", "name:en": "Bigland, the: big"}))
    assert region.name == {"it": "Großland", "en": "Bigland, the: big"}


def test_the_id_is_geofabriks_own_so_two_places_of_one_name_differ(proposed):
    region, _ = proposed(bigland(), "north-america/us/bigland")
    assert region.id == "us-bigland"


def test_a_country_whose_border_is_not_all_in_the_extract_is_its_next_level_down(proposed):
    osm = bigland()
    split(osm, 40, 4, 2)
    osm.drop_edge((10.00004, 40), (12, 40))
    region, comments = proposed(osm)
    assert region.clip == {"admin": [40, 41]}
    assert region.name == {"it": "Bigland", "en": "Bigland"}
    assert "write the names by hand" in comments


def test_a_neighbours_small_area_inside_geofabriks_wider_outline_is_not_the_region(proposed):
    osm = OsmMap()
    split(osm, 40, 4, 2)
    osm.area(80, rectangle(12.0, 41, 12.05, 41.05), level=8)
    region, comments = proposed(osm)
    assert region.clip == {"admin": [40, 41]}
    assert "lies in none" not in comments


def test_land_that_no_relation_holds_is_said(proposed):
    osm = OsmMap()
    split(osm, 40, 4, 1, east=11.86)
    osm.area(80, rectangle(11.86, 40, 12, 42), level=8)
    _, comments = proposed(osm)
    assert "7% of the areas in the extract lies in none of these relations" in comments


@pytest.mark.parametrize(
    ("levels", "expected"),
    [
        # Levels 4, 6 and 8 as in most of Europe need no `areas`.
        ({4: 2, 6: 4, 8: 8}, {4: "region", 6: "district", 8: "municipality"}),
        ({4: 2, 6: 4}, {4: "region", 6: "municipality"}),
        ({4: 2, 6: 3, 7: 6}, {4: "region", 6: "district", 7: "municipality"}),
        ({4: 2, 5: 3, 7: 6}, {4: "region", 7: "municipality"}),
        ({4: 2}, {4: "region"}),
    ],
)
def test_the_deepest_level_that_covers_the_land_is_the_municipality(proposed, levels, expected):
    osm = bigland()
    for level, count in levels.items():
        split(osm, level * 100, level, count)
    region, _ = proposed(osm)
    assert region.area_levels == expected


@pytest.mark.parametrize(("east", "level"), [(11.72, 8), (11.68, 6)])
def test_a_level_counts_from_85_percent_of_the_land(proposed, east, level):
    osm = bigland()
    split(osm, 600, 6, 4)
    split(osm, 800, 8, 8, east=east)
    region, _ = proposed(osm)
    assert region.area_levels[level] == "municipality"


def test_the_sea_inside_a_border_is_not_land_that_a_level_must_cover(proposed):
    osm = bigland()
    # The coast runs south along 11 degrees, with the land on its left, to the east.
    osm.coast((11, 42.5), (11, 39.5))
    split(osm, 800, 8, 4, west=11)
    region, _ = proposed(osm)
    assert region.area_levels[8] == "municipality"


def test_two_levels_that_could_be_the_municipality_are_both_named(proposed):
    osm = bigland()
    split(osm, 700, 7, 3)
    split(osm, 800, 8, 9)
    _, comments = proposed(osm)
    assert "level 7: 3 areas, 100% of the land" in comments
    assert "level 8: 9 areas, 100% of the land" in comments
    assert "check which one is the municipality" in comments


def test_neighbours_are_the_configured_extracts_whose_outline_meets_the_box(proposed):
    # Not farland, which is elsewhere, nor bigland's own parts.
    region, _ = proposed(bigland())
    assert region.places_neighbours == ("europe/nextland",)


def test_a_build_report_gives_the_expected_counts(proposed, tmp_path):
    def step(name, **counts):
        # The map overlay of a layer has no counts and comes after the file that has them.
        outputs = [{"layer": name, "rows": counts}, {"layer": name}]
        return {"name": name, "outputs": outputs}

    report = tmp_path / "build-report.json"
    steps = [
        step("trails", trails=1964),
        step("places", places=24617),
        step("curvature", segments=129258, corners=228423),
        step("boundaries", areas=7, road_pieces=0, area_roads=3),
    ]
    report.write_text(json.dumps({"region": "bigland", "steps": steps}), encoding="utf-8")
    region, comments = proposed(bigland(), report=report)
    ranges = {key: (row.min, row.max) for key, row in region.expect.items()}
    assert ranges == {
        "trails": (1200, 3900),
        "places": (15000, 49000),
        "curvature_segments": (78000, 260000),
        "areas": (4, 14),
        "road_pieces": (0, 0),
    }
    assert "no expect yet" not in comments


def test_a_report_of_another_region_is_refused(proposed, tmp_path):
    report = tmp_path / "build-report.json"
    report.write_text(json.dumps({"region": "nextland", "steps": []}), encoding="utf-8")
    with pytest.raises(ProposeError, match="is of 'nextland', not of 'bigland'"):
        proposed(bigland(), report=report)


def test_chosen_relations_make_a_region_of_a_part_of_the_extract(proposed):
    osm = bigland()
    split(osm, 40, 4, 2)
    osm.area(
        70, rectangle(10, 40, 11, 41), level=7, **{"name": "Süd-Est/Ovest d'Où", "name:en": "SE"}
    )
    region, _ = proposed(osm, admin=(70,))
    assert region.id == "sued-est-ovest-d-ou"
    assert region.name["en"] == "SE"
    assert region.bbox == (10.0, 40.0, 11.0, 41.0)
    assert region.clip == {"admin": [70]}


def test_a_chosen_relation_without_a_latin_name_takes_its_id_from_the_english_one(proposed):
    osm = bigland()
    osm.area(70, rectangle(10, 40, 11, 41), level=4, **{"name": "Југ", "name:en": "South"})
    region, _ = proposed(osm, admin=(70,))
    assert region.id == "south"


def test_a_chosen_relation_that_does_not_close_is_refused(proposed):
    osm = bigland()
    osm.area(70, rectangle(10, 40, 11, 41), level=4, closed=False)
    with pytest.raises(ProposeError, match="70 has no complete border in europe/bigland"):
        proposed(osm, admin=(1, 70))


def test_an_extract_without_a_complete_border_is_refused(proposed):
    osm = OsmMap()
    osm.area(1, rectangle(10, 40, 12, 42), level=2, closed=False)
    with pytest.raises(ProposeError, match="no administrative border"):
        proposed(osm)


def test_a_region_over_the_antimeridian_is_refused(proposed):
    osm = OsmMap()
    osm.area(1, rectangle(-180, -18, -178, -16), rectangle(177, -18, 180, -16), level=2)
    with pytest.raises(ProposeError, match="antimeridian"):
        proposed(osm, "europe/edge")


@pytest.mark.parametrize(
    ("extract", "message"),
    [("europe/atlantis", "Geofabrik has no extract"), ("europe", "a whole continent")],
)
def test_an_extract_that_cannot_be_a_region_is_refused(proposed, extract, message):
    with pytest.raises(ProposeError, match=message):
        proposed(bigland(), extract)


@pytest.mark.parametrize("text", ["not json", '{"features": [{}]}', "[]"])
def test_an_index_of_another_shape_is_refused(tmp_path, text):
    path = tmp_path / "index.json"
    path.write_text(text, encoding="utf-8")
    with pytest.raises(ProposeError, match="Geofabrik's index"):
        read_index(path)


def seed_cache(tmp_path):
    folder = tmp_path / ".cache" / "geofabrik"
    folder.mkdir(parents=True)
    return bigland().write(folder / "europe-bigland-latest.osm.pbf").parent


def run_cli(config_path, *args):
    return CliRunner().invoke(main, ["--config", str(config_path), "propose", *args])


def test_the_command_prints_the_entry_from_the_cached_extract(tmp_path, config_path, monkeypatch):
    folder = seed_cache(tmp_path)
    seen = stub_tags_filter(monkeypatch)
    requests = serve(monkeypatch, files={INDEX_URL: json.dumps(INDEX).encode()})
    first = run_cli(config_path, "--extract", "europe/bigland")
    second = run_cli(config_path, "--extract", "europe/bigland")
    assert first.exit_code == 0, first.output
    assert "  - id: bigland\n" in first.stdout
    assert first.stdout == second.stdout
    assert seen["expressions"] == list(osm_extract.BOUNDARY_OBJECTS)
    # Geofabrik is asked for the index once, and the borders cut from the extract aren't kept.
    assert [request.full_url for request in requests] == [INDEX_URL]
    assert sorted(p.name for p in folder.iterdir()) == [
        "europe-bigland-latest.osm.pbf",
        "index-v1.json",
    ]
    assert [p.name for p in (tmp_path / ".cache").iterdir()] == ["geofabrik"]


def test_the_command_refuses_an_unknown_extract_before_it_downloads_one(
    tmp_path, config_path, monkeypatch
):
    requests = serve(monkeypatch, files={INDEX_URL: json.dumps(INDEX).encode()})
    result = run_cli(config_path, "--extract", "europe/atlantis")
    assert result.exit_code == 1
    assert "Geofabrik has no extract 'europe/atlantis'" in result.output
    assert [request.full_url for request in requests] == [INDEX_URL]


def test_the_command_says_what_failed_when_the_index_cannot_be_fetched(config_path, monkeypatch):
    serve(monkeypatch)
    result = run_cli(config_path, "--extract", "europe/bigland")
    assert result.exit_code == 1
    assert "index-v1.json failed" in result.output
