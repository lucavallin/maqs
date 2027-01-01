import json

import pytest
import yaml
from click.testing import CliRunner

from maqs.cli import main
from maqs.config import load_config
from maqs.osm import extract as osm_extract
from maqs.propose import INDEX_URL, ProposeError, _comment, propose, read_index
from tests.helpers import write_coverage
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


def feature(slug, parent, path, box, name=None, **codes):
    west, south, east, north = box
    ring = [[west, south], [east, south], [east, north], [west, north], [west, south]]
    return {
        "type": "Feature",
        "properties": {
            "id": slug,
            "name": name or slug.title(),
            **({"parent": parent} if parent else {}),
            **codes,
            "urls": {"pbf": f"https://download.geofabrik.de/{path}-latest.osm.pbf"},
        },
        "geometry": {"type": "MultiPolygon", "coordinates": [[ring]]},
    }


# Geofabrik's outlines run a little outside the borders they are made for.
INDEX = {
    "type": "FeatureCollection",
    "features": [
        feature("europe", None, "europe", (0, 30, 40, 60)),
        feature(
            "bigland",
            "europe",
            "europe/bigland",
            (9.9, 39.9, 12.1, 42.1),
            **{"iso3166-1:alpha2": ["BL"]},
        ),
        feature("south", "bigland", "europe/bigland/south", (9.9, 39.9, 12.1, 41.1), "South"),
        feature("nextland", "europe", "europe/nextland", (11.9, 39.9, 14.1, 42.1)),
        feature("farland", "europe", "europe/farland", (30, 50, 32, 52)),
        feature("northland", "europe", "europe/northland", (30.9, 57.9, 32.1, 62.7)),
        feature("us/bigland", "us", "north-america/us/bigland", (9.9, 39.9, 12.1, 42.1)),
        feature("edge", "europe", "europe/edge", (-180, -20, 180, -10)),
    ],
}


# The ground with a better survey than the world model, by source.
EVERYWHERE = {"survey": (0, 30, 40, 70)}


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

    def run(osm, extract="europe/bigland", surveys=EVERYWHERE, **options):
        borders = osm.write(tmp_path / "borders.osm.pbf")
        coverage = write_coverage(tmp_path / "coverage.pmtiles", **surveys)
        text = propose(extract, index, borders, coverage, load_config(config_path), **options)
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
    osm.area(1, rectangle(10.00006, 40, 12, 41.99994), level=2, **names)
    return osm


def split(osm, first_id, level, count, *, west=10.0, east=12.0, wikidata=0):
    """`count` equal strips of `level` from west to east, as high as the country, the first
    `wikidata` of them with that tag."""
    step = (east - west) / count
    for i in range(count):
        strip = rectangle(west + i * step, 40, west + (i + 1) * step, 42)
        osm.area(first_id + i, strip, level=level, **({"wikidata": "Q1"} if i < wikidata else {}))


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


@pytest.mark.parametrize(
    ("codes", "name"),
    [
        ({"ISO3166-1": "BL"}, {"it": "Granterra", "en": "Bigland"}),
        ({"ISO3166-1:alpha2": "BL"}, {"it": "Granterra", "en": "Bigland"}),
        # Another country's relation, such as a neighbour's, says nothing about this one.
        ({"ISO3166-1": "NL"}, {"it": "Bigland", "en": "Bigland"}),
    ],
)
def test_a_country_whose_border_does_not_close_keeps_its_relations_names(proposed, codes, name):
    osm = bigland(**{"name:en": "Bigland", **codes})
    split(osm, 40, 4, 2)
    osm.drop_edge((10.00006, 40), (12, 40))
    region, comments = proposed(osm)
    assert region.clip == {"admin": [40, 41]}
    assert region.name == name
    assert ("write the names by hand" in comments) == (name["it"] == "Bigland")


def test_an_extract_of_more_than_the_country_whose_code_it_has_is_not_named_after_it(proposed):
    # Ireland and Northern Ireland are one extract, with Ireland's code alone.
    osm = bigland(**{"name:en": "Little Bigland", "ISO3166-1": "BL"})
    split(osm, 40, 4, 2)
    osm.drop_edge((10.00006, 40), (12, 40))
    region, comments = proposed(osm)
    assert region.name == {"it": "Bigland", "en": "Bigland"}
    assert r'the code of "Gro\u00dfland" and another name' in comments
    assert "write the names by hand" in comments


# What a line break of YAML, or a character that turns the text round, could smuggle into an entry.
BREAKS = ["\n", "\r", "\r\n", "\x85", "\u2028", "\u2029", "\u202e"]


@pytest.mark.parametrize("character", BREAKS)
@pytest.mark.parametrize("closed", [True, False])
# YAML quotes a break with spaces after it in another way than a bare one.
@pytest.mark.parametrize("name", ["Bad|    areas: {}|  - id: evil", "Bad|evil:|x"])
def test_a_name_cannot_write_yaml_into_the_entry(
    tmp_path, index, config_path, name, closed, character
):
    evil = name.replace("|", character)
    osm = bigland(**{"name": evil, "name:it": evil, "name:en": evil, "ISO3166-1": "BL"})
    split(osm, 40, 4, 2)
    if not closed:
        osm.drop_edge((10.00006, 40), (12, 40))
    borders = osm.write(tmp_path / "borders.osm.pbf")
    coverage = write_coverage(tmp_path / "coverage.pmtiles", **EVERYWHERE)
    text = propose("europe/bigland", index, borders, coverage, load_config(config_path))
    (entry,) = yaml.safe_load(text)
    keys = ["id", "name", "bbox", "osm", "clip", "places", "areas"]
    assert list(entry) == keys
    # As the name of the one relation it is a value; of a country that doesn't close, a comment.
    assert entry["name"]["en"] == (evil if closed else "Bigland")
    assert ("the code of" in text) != closed
    printed = text.splitlines()
    assert all(line.isprintable() for line in printed)
    assert len([line for line in printed if not line.startswith("    # ")]) == len(keys)


@pytest.mark.parametrize("character", BREAKS[:-1])
def test_a_note_is_one_line_whatever_it_says(character):
    text = _comment(f"a note{character}areas: {{}}{character}")
    assert text == "  # a note areas: {}"
    assert yaml.safe_load(text) is None


def test_a_country_whose_border_is_not_all_in_the_extract_is_its_next_level_down(proposed):
    osm = bigland()
    split(osm, 40, 4, 2)
    osm.drop_edge((10.00006, 40), (12, 40))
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


@pytest.mark.parametrize(("east", "inside"), [(12.30, True), (12.36, False)])
def test_a_relation_belongs_to_the_extract_with_90_percent_in_its_outline(proposed, east, inside):
    osm = OsmMap()
    osm.area(1, rectangle(10, 40, east, 42), level=2)
    osm.area(80, rectangle(10, 40, 12, 42), level=4)
    region, _ = proposed(osm)
    assert region.clip == {"admin": [1 if inside else 80]}


@pytest.mark.parametrize(("east", "level"), [(11.82, 4), (11.78, 6)])
def test_a_level_makes_the_region_with_90_percent_of_the_areas_land(proposed, east, level):
    osm = OsmMap()
    split(osm, 4, 4, 1, east=east)
    split(osm, 6, 6, 1)
    region, _ = proposed(osm)
    assert region.clip == {"admin": [level]}


@pytest.mark.parametrize(("east", "said"), [(11.978, True), (11.982, False)])
def test_land_in_no_relation_is_said_from_1_percent_on(proposed, east, said):
    osm = OsmMap()
    split(osm, 4, 4, 1, east=east)
    split(osm, 6, 6, 1)
    _, comments = proposed(osm)
    assert ("lies in none of these relations" in comments) == said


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


@pytest.mark.parametrize(
    ("known", "level"),
    [
        # Croatia: the settlements of level 8 have no wikidata tag, the municipalities do.
        ({6: 0, 7: 3, 8: 1}, 7),
        # The Alps: both do, and the deepest is the municipality.
        ({6: 3, 7: 3, 8: 20}, 8),
        # Half is enough, and one less is not.
        ({6: 3, 7: 3, 8: 10}, 8),
        ({6: 3, 7: 0, 8: 9}, 6),
        # Nobody tagged anything: the deepest.
        ({6: 0, 7: 0, 8: 0}, 8),
    ],
)
def test_the_municipality_is_the_deepest_level_that_half_its_areas_have_on_wikidata(
    proposed, known, level
):
    osm = bigland()
    for deeper, count in {6: 3, 7: 3, 8: 20}.items():
        split(osm, deeper * 100, deeper, count, wikidata=known[deeper])
    region, _ = proposed(osm)
    assert max(region.area_levels) == level
    assert region.area_levels[level] == "municipality"


def test_a_level_on_wikidata_that_leaves_land_out_is_not_the_municipality(proposed):
    osm = bigland()
    split(osm, 600, 6, 4)
    split(osm, 800, 8, 4, east=11.5, wikidata=4)
    region, _ = proposed(osm)
    assert region.area_levels == {4: "region", 6: "municipality"}


@pytest.mark.parametrize(
    ("surveys", "zoom"),
    [
        ({}, 11),
        ({"half": (10, 40, 11.02, 42)}, 12),
        ({"half": (10, 40, 10.98, 42)}, 11),
        # Two surveys over the same ground are not twice the ground.
        ({"one": (10, 40, 10.6, 42), "same": (10, 40, 10.6, 42)}, 11),
        ({"one": (10, 40, 10.6, 42), "other": (11, 40, 11.6, 42)}, 12),
    ],
)
def test_the_terrain_ends_at_zoom_11_without_a_survey_of_half_the_land(proposed, surveys, zoom):
    region, comments = proposed(bigland(), surveys=surveys)
    assert region.terrain_max_zoom == zoom
    assert ("has a better survey than the 30 m world model" in comments) == (zoom == 11)


def test_a_survey_at_sea_does_not_count_for_the_land(proposed):
    osm = bigland()
    # The coast runs north through the country with the land on its left, to the west.
    osm.coast((11, 39), (11, 43))
    region, comments = proposed(osm, surveys={"sea": (10.9, 40, 12, 42)})
    assert region.terrain_max_zoom == 11
    assert comments.startswith("10% of the land has a better survey")


@pytest.mark.parametrize(("north", "zoom"), [(61.8, 12), (62.6, 11)])
def test_the_terrain_ends_at_zoom_11_north_of_60(proposed, north, zoom):
    osm = OsmMap()
    osm.area(1, rectangle(31, 58, 32, north), level=2, name="Northland")
    region, _ = proposed(osm, "europe/northland")
    assert region.terrain_max_zoom == zoom


def test_every_level_that_covers_the_land_is_named_when_there_are_two(proposed):
    osm = bigland()
    split(osm, 600, 6, 3)
    split(osm, 800, 8, 8, wikidata=6)
    _, comments = proposed(osm)
    assert "level 6: 3 areas, 100% of the land, 0% of them on Wikidata" in comments
    assert "level 8: 8 areas, 100% of the land, 75% of them on Wikidata" in comments
    assert "check that level 8 is the municipality" in comments


def test_two_levels_that_share_the_land_are_both_shown(proposed):
    # Serbia: the cities are level 7 and the other municipalities level 8. A person joins them.
    osm = bigland()
    split(osm, 600, 6, 3)
    split(osm, 700, 7, 2, east=10.68, wikidata=2)
    split(osm, 800, 8, 5, west=10.52, wikidata=5)
    region, comments = proposed(osm)
    assert region.area_levels == {4: "region", 6: "municipality"}
    assert "level 7: 2 areas, 34% of the land, 100% of them on Wikidata" in comments
    assert "level 8: 5 areas, 74% of the land, 100% of them on Wikidata" in comments
    assert "check that level 6 is the municipality" in comments


@pytest.mark.parametrize(("east", "asked"), [(10.52, True), (10.48, False)])
def test_a_deeper_level_on_a_quarter_of_the_land_asks_for_a_check(proposed, east, asked):
    osm = bigland()
    split(osm, 600, 6, 3)
    split(osm, 800, 8, 4, east=east)
    region, comments = proposed(osm)
    assert region.area_levels == {4: "region", 6: "municipality"}
    assert ("level 8: 4 areas, 26% of the land" in comments) == asked
    assert ("check that level 6 is the municipality" in comments) == asked


def test_one_level_that_covers_the_land_needs_no_check(proposed):
    osm = bigland()
    split(osm, 800, 8, 8)
    _, comments = proposed(osm)
    assert "level 8" not in comments


def test_a_neighbours_areas_in_the_wider_outline_are_not_counted(proposed):
    osm = bigland()
    split(osm, 700, 7, 4, wikidata=4)
    split(osm, 800, 8, 4)
    # Six next door, inside Geofabrik's outline, that would make level 8 known.
    for i in range(6):
        south = 40 + i * 0.1
        box = rectangle(12.0, south, 12.05, south + 0.1)
        osm.area(900 + i, box, level=8, wikidata="Q2")
    region, comments = proposed(osm)
    assert region.area_levels == {4: "region", 7: "municipality"}
    assert "level 8: 4 areas, 100% of the land, 0% of them on Wikidata" in comments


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


@pytest.mark.parametrize("name", ["No", "123", "1e3", "Null"])
def test_an_id_that_yaml_reads_as_something_else_is_quoted(proposed, name):
    osm = bigland()
    osm.area(70, rectangle(10, 40, 11, 41), level=4, name=name)
    region, _ = proposed(osm, admin=(70,))
    assert region.id == name.lower()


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
    coverage = tmp_path / ".cache" / "mapterhorn" / "coverage-z6.pmtiles"
    coverage.parent.mkdir(parents=True)
    write_coverage(coverage, **EVERYWHERE)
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
    assert sorted(p.name for p in (tmp_path / ".cache").iterdir()) == ["geofabrik", "mapterhorn"]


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
