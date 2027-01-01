import re
from pathlib import Path

import pytest

from maqs.config import (
    DEFAULT_EXCLUDE_SURFACES,
    DEFAULT_HIGHWAYS,
    ConfigError,
    RowRange,
    load_config,
    union_bbox,
)

REAL = Path(__file__).resolve().parents[2] / "config" / "regions.yaml"


def write(tmp_path: Path, text: str) -> Path:
    p = tmp_path / "regions.yaml"
    p.write_text(text, encoding="utf-8")
    return p


MINIMAL = """
schema_version: 1
hd_max_zoom: 13
base_packs: []
regions:
  - id: a
    name: { it: A, en: A }
    bbox: [10.0, 45.0, 11.0, 46.0]
"""


def test_loads_the_real_config():
    cfg = load_config(REAL)
    assert cfg.schema_version == 1
    assert cfg.region("test").fixture is True
    assert cfg.region("veneto").osm == {"geofabrik": "europe/italy/nord-est"}
    assert cfg.region("veneto").clip == {"admin": [43648]}
    assert next(p for p in cfg.base_packs if p.id == "triveneto").regions == ("triveneto",)
    # the regions' own extract, then the neighbours their places reach into (ADR 0020)
    assert cfg.geofabrik_extracts() == [
        "europe/italy/nord-est",
        "europe/austria",
        "europe/slovenia",
        "europe/switzerland",
        "europe/italy/nord-ovest",
        "europe/croatia",
        "europe/france/rhone-alpes",
        "europe/france/provence-alpes-cote-d-azur",
        "europe/italy/centro",
        "europe/liechtenstein",
        "europe/germany/bayern",
        "europe/germany/baden-wuerttemberg",
        "europe/germany/rheinland-pfalz",
    ]
    assert "test" not in cfg.region_ids(include_fixtures=False)
    assert "test" in cfg.region_ids(include_fixtures=True)


# The regions of ADR 0009, of ADR 0037 and of ADR 0048, in that order. A released id is permanent.
LAUNCH_REGIONS = ["triveneto", "veneto", "friuli-venezia-giulia", "trentino-alto-adige"]
NEW_REGIONS = [
    "lombardia",
    "piemonte-valle-d-aosta",
    "liguria",
    "emilia-romagna",
    "toscana",
    "austria-west",
    "austria-east",
    "switzerland",
    "slovenia",
    "bayern",
    "baden-wuerttemberg",
    "rheinland-pfalz",
    "rhone-alpes",
    "provence-alpes-cote-d-azur",
    "croatia",
]


def test_the_published_regions():
    cfg = load_config(REAL)
    assert cfg.region_ids(include_fixtures=False) == LAUNCH_REGIONS + NEW_REGIONS
    own_extracts = {extract for region in cfg.regions for extract in region.extracts}
    for region in map(cfg.region, NEW_REGIONS):
        assert region.clip and region.clip["admin"], region.id
        assert region.places_extent == "bbox", region.id
        # a neighbour nothing else is cut from would be one more download (ADR 0037)
        strangers = set(region.places_neighbours) - own_extracts
        assert not strangers, region.id


def test_minimal_config(tmp_path):
    cfg = load_config(write(tmp_path, MINIMAL))
    r = cfg.region("a")
    assert r.bbox == (10.0, 45.0, 11.0, 46.0)
    assert r.fixture is False and r.osm is None and r.clip is None and r.hd_max_zoom is None
    assert r.bbox_border == 1


def test_real_config_builds_the_test_fixture_without_a_tile_border():
    cfg = load_config(REAL)
    assert cfg.region("test").bbox_border == 0
    assert cfg.region("veneto").bbox_border == 1


def test_only_croatia_ends_its_terrain_at_zoom_11():
    """ADR 0049: every region published before the rule keeps its zoom 12, and so its file."""
    regions = load_config(REAL).regions
    assert {r.id for r in regions if r.terrain_max_zoom != 12} == {"croatia"}


def test_explicit_bbox_border(tmp_path):
    text = MINIMAL.replace(
        "bbox: [10.0, 45.0, 11.0, 46.0]", "bbox: [10.0, 45.0, 11.0, 46.0]\n    bbox_border: 0"
    )
    assert load_config(write(tmp_path, text)).region("a").bbox_border == 0


@pytest.mark.parametrize(
    "value, message",
    [
        ("-1", "-1 is less than the minimum of 0"),
        ("1.5", "1.5 is not of type 'integer'"),
        ("'1'", "'1' is not of type 'integer'"),
        ("true", "True is not of type 'integer'"),
    ],
)
def test_rejects_bad_bbox_border(tmp_path, value, message):
    text = MINIMAL.replace(
        "bbox: [10.0, 45.0, 11.0, 46.0]",
        f"bbox: [10.0, 45.0, 11.0, 46.0]\n    bbox_border: {value}",
    )
    with pytest.raises(ConfigError) as exc:
        load_config(write(tmp_path, text))
    assert str(exc.value) == f"region 'a': bbox_border: {message}"


def test_union_bbox():
    assert union_bbox([(10, 45, 11, 46), (10.5, 44, 12, 45.5)]) == (10, 44, 12, 46)


def test_base_pack_bbox_is_the_union_of_its_regions(tmp_path):
    text = (
        MINIMAL
        + """
  - id: b
    name: { it: B, en: B }
    bbox: [12.0, 44.0, 13.0, 45.0]
"""
    )
    text = text.replace(
        "base_packs: []", "base_packs:\n  - { id: ab, regions: [a, b], max_zoom: 10 }"
    )
    cfg = load_config(write(tmp_path, text))
    pack = next(p for p in cfg.base_packs if p.id == "ab")
    assert cfg.base_pack_bbox(pack) == (10.0, 44.0, 13.0, 46.0)


@pytest.mark.parametrize(
    "bbox, message",
    [
        ("[11.0, 45.0, 10.0, 46.0]", "lon_min must be < lon_max"),
        ("[10.0, 46.0, 11.0, 45.0]", "lat_min must be < lat_max"),
        ("[-181.0, 45.0, 11.0, 46.0]", r"bbox\[0\]: -181.0 is less than the minimum of -180"),
        ("[10.0, 45.0, 11.0, 91.0]", r"bbox\[3\]: 91.0 is greater than the maximum of 90"),
        ("[10.0, 45.0, 11.0]", r"bbox: \[10.0, 45.0, 11.0\] is too short"),
    ],
)
def test_rejects_bad_bbox(tmp_path, bbox, message):
    with pytest.raises(ConfigError, match=message) as exc:
        load_config(write(tmp_path, MINIMAL.replace("[10.0, 45.0, 11.0, 46.0]", bbox)))
    assert "region 'a'" in str(exc.value)


def test_rejects_bad_id(tmp_path):
    with pytest.raises(ConfigError, match="id 'Bad_Id' must match"):
        load_config(write(tmp_path, MINIMAL.replace("id: a", "id: Bad_Id")))


def test_rejects_an_id_with_a_trailing_newline(tmp_path):
    # Python's $ also matches just before a final newline; the manifest schema would refuse the id
    # only at release time, and PackID.isValidID on every client.
    with pytest.raises(ConfigError, match=r"id 'a\\n' must match"):
        load_config(write(tmp_path, MINIMAL.replace("id: a", 'id: "a\\n"')))


LONGEST_ID = "a" * 64


def test_accepts_a_region_and_a_base_pack_id_of_64_characters(tmp_path):
    text = MINIMAL.replace("id: a", f"id: {LONGEST_ID}").replace(
        "base_packs: []", f"base_packs:\n  - {{ id: {LONGEST_ID}, regions: [{LONGEST_ID}] }}"
    )
    cfg = load_config(write(tmp_path, text))
    assert cfg.region(LONGEST_ID).id == LONGEST_ID
    assert cfg.base_packs[0].id == LONGEST_ID


def test_rejects_a_region_id_of_65_characters(tmp_path):
    # PackID.isValidID refuses it, so every client would reject the whole manifest (ADR 0030).
    with pytest.raises(ConfigError, match="region id 'a{65}' must have at most 64 characters"):
        load_config(write(tmp_path, MINIMAL.replace("id: a", f"id: {'a' * 65}")))


def test_rejects_a_base_pack_id_of_65_characters(tmp_path):
    text = ONE_PACK.replace("id: p", f"id: {'p' * 65}")
    with pytest.raises(ConfigError, match="base pack id 'p{65}' must have at most 64 characters"):
        load_config(write(tmp_path, text))


def test_rejects_duplicate_id(tmp_path):
    text = (
        MINIMAL
        + """
  - id: a
    name: { it: A, en: A }
    bbox: [10.0, 45.0, 11.0, 46.0]
"""
    )
    with pytest.raises(ConfigError, match="duplicate region id 'a'"):
        load_config(write(tmp_path, text))


def test_rejects_base_pack_with_unknown_or_fixture_region(tmp_path):
    text = MINIMAL.replace(
        "base_packs: []", "base_packs:\n  - { id: x, regions: [nope], max_zoom: 10 }"
    )
    with pytest.raises(ConfigError, match="base pack 'x' names unknown region 'nope'"):
        load_config(write(tmp_path, text))
    text = MINIMAL.replace(
        "base_packs: []", "base_packs:\n  - { id: x, regions: [a], max_zoom: 10 }"
    )
    text = text.replace(
        "bbox: [10.0, 45.0, 11.0, 46.0]", "bbox: [10.0, 45.0, 11.0, 46.0]\n    fixture: true"
    )
    with pytest.raises(ConfigError, match="base pack 'x' names fixture region 'a'"):
        load_config(write(tmp_path, text))


def test_rejects_unknown_schema_version(tmp_path):
    with pytest.raises(ConfigError, match="schema_version 2 is not supported"):
        load_config(write(tmp_path, MINIMAL.replace("schema_version: 1", "schema_version: 2")))


def test_unknown_region_raises_key_error(tmp_path):
    cfg = load_config(write(tmp_path, MINIMAL))
    with pytest.raises(KeyError):
        cfg.region("zzz")


ONE_PACK = MINIMAL.replace(
    "base_packs: []", "base_packs:\n  - { id: p, regions: [a], max_zoom: 10 }"
)


BORDERLESS = "bbox: [10.0, 45.0, 11.0, 46.0]"


def _region_with(line: str) -> str:
    return MINIMAL.replace(BORDERLESS, f"{BORDERLESS}\n    {line}")


@pytest.mark.parametrize(
    "text, message",
    [
        pytest.param("schema_version: 1\nregions: [\n", "invalid YAML", id="unclosed-list"),
        pytest.param("regions: { a: b: c }\n", "invalid YAML", id="bad-mapping"),
        pytest.param(
            MINIMAL.replace("base_packs: []", "base_packs: 5"),
            "base_packs: 5 is not of type 'array'",
            id="base-packs-int",
        ),
        pytest.param(
            MINIMAL.replace("base_packs: []", "base_packs: { id: p }"),
            "base_packs: {'id': 'p'} is not of type 'array'",
            id="base-packs-mapping",
        ),
        pytest.param(
            "schema_version: 1\nregions: 5\n",
            "regions: 5 is not of type 'array'",
            id="regions-int",
        ),
        pytest.param(
            "schema_version: 1\nregions: { id: a }\n",
            "regions: {'id': 'a'} is not of type 'array'",
            id="regions-mapping",
        ),
        pytest.param(
            MINIMAL + "  - just-a-string\n",
            "regions[1]: 'just-a-string' is not of type 'object'",
            id="region-string",
        ),
        pytest.param(
            MINIMAL + "  - [1, 2]\n",
            "regions[1]: [1, 2] is not of type 'object'",
            id="region-list",
        ),
        pytest.param(
            MINIMAL.replace("base_packs: []", "base_packs:\n  - triveneto"),
            "base_packs[0]: 'triveneto' is not of type 'object'",
            id="base-pack-string",
        ),
        pytest.param(
            ONE_PACK.replace("regions: [a]", "regions: [[a]]"),
            "base pack 'p': regions[0]: ['a'] is not of type 'string'",
            id="pack-member-list",
        ),
        pytest.param(
            ONE_PACK.replace("regions: [a]", "regions: [{ a: 1 }]"),
            "base pack 'p': regions[0]: {'a': 1} is not of type 'string'",
            id="pack-member-mapping",
        ),
        pytest.param(
            ONE_PACK.replace("regions: [a]", "regions: [1]"),
            "base pack 'p': regions[0]: 1 is not of type 'string'",
            id="pack-member-int",
        ),
        pytest.param(
            _region_with("fixture: 1"),
            "region 'a': fixture: 1 is not of type 'boolean'",
            id="fixture-int",
        ),
        pytest.param(
            _region_with("fixture: 'false'"),
            "region 'a': fixture: 'false' is not of type 'boolean'",
            id="fixture-string",
        ),
        pytest.param(
            ONE_PACK.replace("max_zoom: 10", "max_zoom: true"),
            "base pack 'p': max_zoom: True is not of type 'integer'",
            id="pack-max-zoom-true",
        ),
        pytest.param(
            ONE_PACK.replace("max_zoom: 10", "max_zoom: false"),
            "base pack 'p': max_zoom: False is not of type 'integer'",
            id="pack-max-zoom-false",
        ),
        pytest.param(
            MINIMAL.replace("hd_max_zoom: 13", "hd_max_zoom: true"),
            "hd_max_zoom: True is not of type 'integer'",
            id="hd-max-zoom-true",
        ),
        pytest.param(
            _region_with("hd_max_zoom: true"),
            "region 'a': hd_max_zoom: True is not of type 'integer'",
            id="region-hd-max-zoom-true",
        ),
        pytest.param(
            _region_with("terrain_max_zoom: 13"),
            "region 'a': terrain_max_zoom: 13 is not one of [11, 12]",
            id="region-terrain-max-zoom-13",
        ),
        pytest.param(
            MINIMAL.replace("id: a", "id: all"),
            "region id 'all' is reserved",
            id="region-all",
        ),
        pytest.param(
            MINIMAL.replace("id: a", "id: base"),
            "region id 'base' is reserved",
            id="region-base",
        ),
        pytest.param(
            ONE_PACK.replace("id: p", "id: all"),
            "base pack id 'all' is reserved",
            id="pack-all",
        ),
        pytest.param(
            ONE_PACK.replace("id: p", "id: base"),
            "base pack id 'base' is reserved",
            id="pack-base",
        ),
        pytest.param(
            _region_with("osm: europe/italy/nord-est"),
            "region 'a': osm: 'europe/italy/nord-est' is not of type 'object'",
            id="osm-string",
        ),
        pytest.param(
            _region_with("osm: {}"),
            "region 'a': osm: 'geofabrik' is a required property",
            id="osm-without-geofabrik",
        ),
        pytest.param(
            _region_with("osm: { geofabrik: '' }"),
            "region 'a': osm.geofabrik: '' should be non-empty",
            id="osm-geofabrik-empty",
        ),
        pytest.param(
            _region_with("osm: { geofabrik: 5 }"),
            "region 'a': osm.geofabrik: 5 is not of type 'string', 'array'",
            id="osm-geofabrik-int",
        ),
        pytest.param(
            _region_with("osm: { geofabrik: [] }"),
            "region 'a': osm.geofabrik: [] should be non-empty",
            id="osm-geofabrik-empty-list",
        ),
        pytest.param(
            _region_with("osm: { geofabrik: [europe/austria, ''] }"),
            "region 'a': osm.geofabrik[1]: '' should be non-empty",
            id="osm-geofabrik-list-empty-name",
        ),
        pytest.param(
            _region_with("osm: { geofabrik: [europe/austria, europe/austria] }"),
            "region 'a': osm.geofabrik: ['europe/austria', 'europe/austria']"
            " has non-unique elements",
            id="osm-geofabrik-list-twice",
        ),
        pytest.param(
            _region_with("clip: [43648]"),
            "region 'a': clip: [43648] is not of type 'object'",
            id="clip-list",
        ),
        pytest.param(
            _region_with("clip: { admin: [] }"),
            "region 'a': clip.admin: [] should be non-empty",
            id="clip-admin-empty",
        ),
        pytest.param(
            _region_with("clip: { admin: 43648 }"),
            "region 'a': clip.admin: 43648 is not of type 'array'",
            id="clip-admin-int",
        ),
        pytest.param(
            _region_with("clip: { admin: ['43648'] }"),
            "region 'a': clip.admin[0]: '43648' is not of type 'integer'",
            id="clip-admin-string",
        ),
        pytest.param(
            _region_with("clip: { admin: [0] }"),
            "region 'a': clip.admin[0]: 0 is less than the minimum of 1",
            id="clip-admin-zero",
        ),
        pytest.param(
            _region_with("clip: { admin: [43648, -1] }"),
            "region 'a': clip.admin[1]: -1 is less than the minimum of 1",
            id="clip-admin-negative",
        ),
        pytest.param(
            _region_with("clip: { admin: [true] }"),
            "region 'a': clip.admin[0]: True is not of type 'integer'",
            id="clip-admin-true",
        ),
        pytest.param(
            MINIMAL.replace("{ it: A, en: A }", "{ it: , en: A }"),
            "region 'a': name.it: None is not of type 'string'",
            id="name-null",
        ),
        pytest.param(
            MINIMAL.replace("{ it: A, en: A }", "{ it: '', en: A }"),
            "region 'a': name.it: '' should be non-empty",
            id="name-empty",
        ),
        pytest.param(
            MINIMAL.replace("{ it: A, en: A }", "{ it: A, en: 5 }"),
            "region 'a': name.en: 5 is not of type 'string'",
            id="name-int",
        ),
        pytest.param(
            MINIMAL.replace("{ it: A, en: A }", "{ it: [A], en: A }"),
            "region 'a': name.it: ['A'] is not of type 'string'",
            id="name-list",
        ),
    ],
)
def test_malformed_config_is_a_config_error(tmp_path, text, message):
    # The messages hold brackets and parentheses, so they are matched as text, not as patterns.
    with pytest.raises(ConfigError, match=re.escape(message)):
        load_config(write(tmp_path, text))


def test_a_clip_without_admin_relations_still_loads(tmp_path):
    # `clip: {}` names no admin relations, so the data layers are cut by the bbox, as with no clip.
    assert load_config(write(tmp_path, _region_with("clip: {}"))).region("a").clip == {}


def test_invalid_yaml_names_the_file(tmp_path):
    path = write(tmp_path, "regions: [\n")
    with pytest.raises(ConfigError) as exc:
        load_config(path)
    assert str(exc.value).startswith(f"{path}: invalid YAML: ")


def test_fixture_accepts_real_booleans(tmp_path):
    cfg = load_config(write(tmp_path, _region_with("fixture: true")))
    assert cfg.region("a").fixture is True


BBOX_LINE = "bbox: [10.0, 45.0, 11.0, 46.0]"


def with_region_key(extra: str) -> str:
    return MINIMAL.replace(BBOX_LINE, f"{BBOX_LINE}\n    {extra}")


def test_curvature_defaults_when_absent(tmp_path):
    cfg = load_config(write(tmp_path, MINIMAL))
    assert cfg.curvature.highways == DEFAULT_HIGHWAYS
    assert cfg.curvature.exclude_surfaces == DEFAULT_EXCLUDE_SURFACES
    assert "motorway" in DEFAULT_HIGHWAYS and "residential" not in DEFAULT_HIGHWAYS


def test_curvature_lists_from_config(tmp_path):
    text = MINIMAL + "curvature:\n  highways: [primary, secondary]\n  exclude_surfaces: [gravel]\n"
    cfg = load_config(write(tmp_path, text))
    assert cfg.curvature.highways == ("primary", "secondary")
    assert cfg.curvature.exclude_surfaces == ("gravel",)


def test_curvature_rejects_non_string_lists(tmp_path):
    with pytest.raises(ConfigError) as exc:
        load_config(write(tmp_path, MINIMAL + "curvature:\n  highways: [1, 2]\n"))
    assert str(exc.value) == "curvature.highways[0]: 1 is not of type 'string'"


def test_trail_sources_default_and_explicit(tmp_path):
    cfg = load_config(write(tmp_path, MINIMAL))
    assert cfg.region("a").trail_sources == ("osm",)
    text = with_region_key("trails: { sources: [osm] }")
    assert load_config(write(tmp_path, text)).region("a").trail_sources == ("osm",)


def test_trail_sources_rejects_unknown_and_empty(tmp_path):
    bad = with_region_key("trails: { sources: [avs] }")
    with pytest.raises(ConfigError) as exc:
        load_config(write(tmp_path, bad))
    assert str(exc.value) == "region 'a': trails.sources[0]: 'avs' is not one of ['osm']"
    empty = with_region_key("trails: { sources: [] }")
    with pytest.raises(ConfigError) as exc:
        load_config(write(tmp_path, empty))
    assert str(exc.value) == "region 'a': trails.sources: [] should be non-empty"


def test_expect_ranges(tmp_path):
    text = with_region_key(
        "expect: { trails: [10, 20], curvature_segments: [1, 5], road_pieces: [2, 6] }"
    )
    r = load_config(write(tmp_path, text)).region("a")
    assert r.expect == {
        "trails": RowRange(10, 20),
        "curvature_segments": RowRange(1, 5),
        "road_pieces": RowRange(2, 6),
    }
    assert load_config(write(tmp_path, MINIMAL)).region("a").expect == {}


@pytest.mark.parametrize(
    "expect, message",
    [
        (
            "{ lava: [1, 2] }",
            "expect: Additional properties are not allowed ('lava' was unexpected)",
        ),
        ("{ trails: [5] }", "expect.trails: [5] is too short"),
        ("{ trails: [5, 2] }", "expect.trails: min must be <= max"),
        ("{ trails: [-1, 2] }", "expect.trails[0]: -1 is less than the minimum of 0"),
        ("{ trails: [true, 2] }", "expect.trails[0]: True is not of type 'integer'"),
    ],
)
def test_expect_rejects_bad_shapes(tmp_path, expect, message):
    with pytest.raises(ConfigError) as exc:
        load_config(write(tmp_path, with_region_key(f"expect: {expect}")))
    assert str(exc.value) == f"region 'a': {message}"


def test_real_config_expects_a_count_of_every_layer_of_every_region():
    regions = [r for r in load_config(REAL).regions if not r.fixture]
    assert len(regions) == 19
    layers = {"trails", "places", "curvature_segments", "areas", "road_pieces"}
    assert {r.id: set(r.expect) for r in regions} == {r.id: layers for r in regions}


def test_real_config_has_veneto_expectations():
    cfg = load_config(REAL)
    assert cfg.region("veneto").expect["trails"] == RowRange(1500, 3000)
    assert cfg.region("veneto").expect["places"] == RowRange(14700, 49000)
    assert cfg.region("test").expect == {}


def test_places_follow_the_clip_by_default(tmp_path):
    r = load_config(write(tmp_path, MINIMAL)).region("a")
    assert r.places_extent == "clip" and r.places_neighbours == ()


def test_a_region_names_one_or_several_extracts(tmp_path):
    def extracts(geofabrik):
        text = _region_with(f"osm: {{ geofabrik: {geofabrik} }}")
        return load_config(write(tmp_path, text)).region("a").extracts

    assert extracts("europe/switzerland") == ("europe/switzerland",)
    assert extracts("[europe/switzerland, europe/liechtenstein]") == (
        "europe/switzerland",
        "europe/liechtenstein",
    )
    with pytest.raises(ConfigError):
        extracts("[]")
    assert load_config(write(tmp_path, MINIMAL)).region("a").extracts == ()


def test_a_build_needs_every_extract_a_region_names(tmp_path):
    text = with_region_key(
        "osm: { geofabrik: [europe/switzerland, europe/liechtenstein] }\n"
        "    places: { extent: bbox, neighbours: [europe/austria] }"
    )
    assert load_config(write(tmp_path, text)).geofabrik_extracts() == [
        "europe/switzerland",
        "europe/liechtenstein",
        "europe/austria",
    ]


def test_places_can_cover_the_box_from_the_neighbouring_extracts(tmp_path):
    text = with_region_key(
        "osm: { geofabrik: europe/italy/nord-est }\n"
        "    places: { extent: bbox, neighbours: [europe/austria, europe/slovenia] }"
    )
    cfg = load_config(write(tmp_path, text))
    r = cfg.region("a")
    assert r.places_extent == "bbox"
    assert r.places_neighbours == ("europe/austria", "europe/slovenia")
    assert cfg.geofabrik_extracts() == [
        "europe/italy/nord-est",
        "europe/austria",
        "europe/slovenia",
    ]


@pytest.mark.parametrize(
    "extra, message",
    [
        ("places: { extent: polygon }", "places.extent: 'polygon' is not one of ['clip', 'bbox']"),
        ("places: { neighbours: [europe/austria] }", "places.neighbours need extent: bbox"),
        (
            "places: { extent: bbox, neighbours: [1] }",
            "places.neighbours[0]: 1 is not of type 'string'",
        ),
        ("places: { extent: bbox }", "places with extent: bbox need osm.geofabrik"),
        ("places: [bbox]", "places: ['bbox'] is not of type 'object'"),
    ],
)
def test_rejects_bad_places(tmp_path, extra, message):
    with pytest.raises(ConfigError) as exc:
        load_config(write(tmp_path, with_region_key(extra)))
    assert str(exc.value) == f"region 'a': {message}"


def test_real_config_carries_places_across_the_borders():
    cfg = load_config(REAL)
    triveneto = cfg.region("triveneto")
    assert triveneto.places_extent == "bbox"
    assert "europe/austria" in triveneto.places_neighbours
    assert cfg.region("test").places_extent == "clip"
    assert "europe/austria" in cfg.geofabrik_extracts()


# config/schemas/regions.schema.json refuses what load_config used to ignore or coerce (ADR 0024,
# change 3); each error names the region or base pack it is in.


def test_rejects_a_misspelled_region_key(tmp_path):
    with pytest.raises(ConfigError) as exc:
        load_config(write(tmp_path, _region_with("bbox_bordr: 0")))
    assert str(exc.value) == (
        "region 'a': Additional properties are not allowed ('bbox_bordr' was unexpected)"
    )


def test_rejects_a_misspelled_top_level_key(tmp_path):
    with pytest.raises(ConfigError) as exc:
        load_config(write(tmp_path, MINIMAL.replace("hd_max_zoom: 13", "hd_max_zom: 14")))
    assert str(exc.value) == (
        "top level: Additional properties are not allowed ('hd_max_zom' was unexpected)"
    )


@pytest.mark.parametrize(
    "text, message",
    [
        pytest.param(
            ONE_PACK.replace("max_zoom: 10", "max_zom: 10"),
            "base pack 'p': Additional properties are not allowed ('max_zom' was unexpected)",
            id="base-pack-key",
        ),
        pytest.param(
            _region_with("osm: { geofabrik: europe/italy/nord-est, extract: x }"),
            "region 'a': osm: Additional properties are not allowed ('extract' was unexpected)",
            id="osm-key",
        ),
        pytest.param(
            _region_with("clip: { admins: [43648] }"),
            "region 'a': clip: Additional properties are not allowed ('admins' was unexpected)",
            id="clip-key",
        ),
        pytest.param(
            _region_with("places: { extend: bbox }"),
            "region 'a': places: Additional properties are not allowed ('extend' was unexpected)",
            id="places-key",
        ),
        pytest.param(
            _region_with("trails: { sources: [osm], priority: 1 }"),
            "region 'a': trails: Additional properties are not allowed ('priority' was unexpected)",
            id="trails-key",
        ),
        pytest.param(
            MINIMAL + "curvature:\n  highway: [primary]\n",
            "curvature: Additional properties are not allowed ('highway' was unexpected)",
            id="curvature-key",
        ),
        pytest.param(
            _region_with("osm:"),
            "region 'a': osm: None is not of type 'object'",
            id="osm-null",
        ),
        pytest.param(
            MINIMAL.replace("base_packs: []", "base_packs:"),
            "base_packs: None is not of type 'array'",
            id="base-packs-null",
        ),
        pytest.param(
            MINIMAL.replace("[10.0, 45.0, 11.0, 46.0]", "['10.0', 45.0, 11.0, 46.0]"),
            "region 'a': bbox[0]: '10.0' is not of type 'number'",
            id="bbox-string",
        ),
        pytest.param(
            MINIMAL.replace("[10.0, 45.0, 11.0, 46.0]", "[10.0, true, 11.0, 46.0]"),
            "region 'a': bbox[1]: True is not of type 'number'",
            id="bbox-boolean",
        ),
        pytest.param(
            _region_with("bbox_border: 1.0"),
            "region 'a': bbox_border: 1.0 is not of type 'integer'",
            id="integer-as-float",
        ),
        pytest.param(
            _region_with("clip: { admin: [43648.0] }"),
            "region 'a': clip.admin[0]: 43648.0 is not of type 'integer'",
            id="relation-id-as-float",
        ),
        pytest.param(
            MINIMAL.replace("  - id: a\n    name:", "  - name:"),
            "regions[0]: 'id' is a required property",
            id="region-without-id",
        ),
    ],
)
def test_the_schema_refuses(tmp_path, text, message):
    with pytest.raises(ConfigError) as exc:
        load_config(write(tmp_path, text))
    assert str(exc.value) == message
