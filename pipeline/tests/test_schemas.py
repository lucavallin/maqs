import copy
import json
from pathlib import Path

import pytest
import yaml

from maqs.config import MAX_ID_LENGTH
from maqs.schemas import SCHEMAS_DIR, SchemaError, load_schema, validate
from maqs.validate import SIZE_CAP

ROOT = Path(__file__).resolve().parents[2]
RELEASE_URL = "https://github.com/lucavallin/maqs/releases/download/data-2026-11"

ENTRY = {
    "layer_schema_version": 1,
    "file": "veneto-trails.v1.sqlite",
    "url": f"{RELEASE_URL}/veneto-trails.v1.sqlite",
    "bytes": 1234,
    "sha256": "a" * 64,
    "data_date": "2026-11-01",
    "osm_timestamp": "2026-10-31T20:21:00Z",
}
OVERLAY = {
    **ENTRY,
    "file": "veneto-trails.v1.pmtiles",
    "role": "overlay",
    "url": ENTRY["url"].replace(".sqlite", ".pmtiles"),
}


def tile_entry(layer: str, ts: str | None = "2026-06-07T23:59:58Z") -> dict:
    name = f"veneto-{layer}.v1.pmtiles"
    return {**ENTRY, "file": name, "osm_timestamp": ts, "url": f"{RELEASE_URL}/{name}"}


MANIFEST = {
    "manifest_version": 1,
    "created_at": "2026-11-01T03:12:44Z",
    "release": "data-2026-11",
    "shortbread_version": "1.0",
    "attribution": [
        {
            "text": "© OpenStreetMap contributors",
            "licence": "ODbL 1.0",
            "url": "https://www.openstreetmap.org/copyright",
            "layers": ["basemap", "trails", "places", "curvature"],
        },
    ],
    "regions": [
        {
            "id": "veneto",
            "name": {"it": "Veneto", "en": "Veneto"},
            "bbox": [10.6231, 44.7923, 13.1021, 46.6806],
            "layers": {
                "basemap": [tile_entry("basemap")],
                "terrain": [tile_entry("terrain", None)],
                "trails": [ENTRY, OVERLAY],
                "places": [
                    {
                        **ENTRY,
                        "file": "veneto-places.v1.sqlite",
                        "url": ENTRY["url"].replace("trails", "places"),
                    }
                ],
                "curvature": [
                    {
                        **ENTRY,
                        "file": "veneto-curvature.v1.sqlite",
                        "url": ENTRY["url"].replace("trails", "curvature"),
                    }
                ],
            },
        }
    ],
    "base": [
        {
            "id": "triveneto",
            "regions": ["triveneto"],
            "max_zoom": 10,
            "layers": {
                "basemap": [
                    {
                        **tile_entry("basemap"),
                        "file": "base-triveneto-basemap.v1.pmtiles",
                        "url": f"{RELEASE_URL}/base-triveneto-basemap.v1.pmtiles",
                    }
                ]
            },
        }
    ],
}

SOURCES = json.loads((ROOT / "config" / "sources.json").read_text(encoding="utf-8"))


def test_schema_files_exist_and_are_draft_2020_12():
    for name in ("manifest", "sources", "regions"):
        schema = load_schema(name)
        assert schema["$schema"] == "https://json-schema.org/draft/2020-12/schema"
        assert (SCHEMAS_DIR / f"{name}.schema.json").exists()


def test_valid_manifest_and_sources_pass():
    validate(MANIFEST, "manifest")
    validate(SOURCES, "sources")


REGIONS = yaml.safe_load((ROOT / "config" / "regions.yaml").read_text(encoding="utf-8"))


def test_the_real_regions_yaml_passes():
    validate(REGIONS, "regions")


def test_an_integer_in_regions_yaml_is_not_a_float():
    # JSON Schema counts 1.0 as an integer; regions.yaml's integers become command arguments.
    with pytest.raises(SchemaError) as exc:
        validate(broken(REGIONS, ["regions", 0, "bbox_border"], 0.0), "regions")
    assert exc.value.path == "/regions/0/bbox_border", exc.value.message
    assert exc.value.parts == ("regions", 0, "bbox_border")


def test_ci_release_tag_is_valid_but_latest_is_not():
    validate(json.loads(json.dumps(MANIFEST).replace("data-2026-11", "data-ci")), "manifest")
    with pytest.raises(SchemaError):
        validate(broken(MANIFEST, ["release"], "latest"), "manifest")


@pytest.mark.parametrize("month", ["01", "09", "10", "12"])
def test_every_month_from_01_to_12_is_a_valid_release(month):
    validate(
        json.loads(json.dumps(MANIFEST).replace("data-2026-11", f"data-2026-{month}")), "manifest"
    )


def broken(doc: dict, path: list, value) -> dict:
    out = copy.deepcopy(doc)
    node = out
    for key in path[:-1]:
        node = node[key]
    if value is ...:
        del node[path[-1]]
    else:
        node[path[-1]] = value
    return out


TRAIL = ["regions", 0, "layers", "trails", 0]
TRAIL_PATH = "/regions/0/layers/trails/0"


@pytest.mark.parametrize(
    ("path", "value", "where"),
    [
        (["manifest_version"], 2, "/manifest_version"),
        (["shortbread_version"], "2.0", "/shortbread_version"),
        (["release"], "latest", "/release"),
        (["created_at"], "2026-11-01", "/created_at"),
        (["attribution"], [], "/attribution"),
        (["regions", 0, "name", "en"], ..., "/regions/0/name"),
        (["regions", 0, "id"], "Veneto", "/regions/0/id"),
        (["regions", 0, "bbox"], [1, 2, 3], "/regions/0/bbox"),
        ([*TRAIL, "sha256"], "xyz", f"{TRAIL_PATH}/sha256"),
        ([*TRAIL, "bytes"], 2_040_109_466, f"{TRAIL_PATH}/bytes"),
        ([*TRAIL, "bytes"], 0, f"{TRAIL_PATH}/bytes"),
        (
            [*TRAIL, "url"],
            "https://github.com/lucavallin/maqs/releases/latest/download/veneto-trails.v1.sqlite",
            f"{TRAIL_PATH}/url",
        ),
        (
            [*TRAIL, "url"],
            "http://github.com/lucavallin/maqs/releases/download/data-2026-11/veneto-trails.v1.sqlite",
            f"{TRAIL_PATH}/url",
        ),
        ([*TRAIL, "file"], "veneto-trails.sqlite", f"{TRAIL_PATH}/file"),
        (["regions", 0, "layers", "trails", 1, "role"], "tiles", "/regions/0/layers/trails/1/role"),
        (["regions", 0, "layers", "roads"], [ENTRY], "/regions/0/layers"),
        (["regions", 0, "extra"], 1, "/regions/0"),
        (["base", 0, "layers", "terrain"], [tile_entry("terrain")], "/base/0/layers"),
        (["regions"], [], "/regions"),
        (["extra"], 1, "/"),
        (["base"], ..., "/"),
        (["attribution", 0, "layers"], ["basemap", "basemap"], "/attribution/0/layers"),
        (["attribution", 0, "layers"], ["roads"], "/attribution/0/layers/0"),
        (["attribution", 0, "layers"], [], "/attribution/0/layers"),
        (["attribution", 0, "url"], "http://www.openstreetmap.org/copyright", "/attribution/0/url"),
        (["attribution", 0, "text"], "", "/attribution/0/text"),
        (["attribution", 0, "licence"], "", "/attribution/0/licence"),
        (["regions", 0, "name", "it"], ..., "/regions/0/name"),
        (["regions", 0, "bbox"], [1, 2, "3", 4], "/regions/0/bbox/2"),
        ([*TRAIL, "sha256"], "A" * 64, f"{TRAIL_PATH}/sha256"),
        ([*TRAIL, "layer_schema_version"], 0, f"{TRAIL_PATH}/layer_schema_version"),
        ([*TRAIL, "data_date"], "2026-11", f"{TRAIL_PATH}/data_date"),
        ([*TRAIL, "osm_timestamp"], "2026-10-31", f"{TRAIL_PATH}/osm_timestamp"),
        ([*TRAIL, "extra"], 1, TRAIL_PATH),
        (["regions", 0, "layers", "trails"], [], "/regions/0/layers/trails"),
        (["base", 0, "max_zoom"], 15, "/base/0/max_zoom"),
        (["base", 0, "regions"], [], "/base/0/regions"),
        (["base", 0, "id"], "Tri_Veneto", "/base/0/id"),
        ([*TRAIL, "file"], "veneto-trails.v0.sqlite", f"{TRAIL_PATH}/file"),
        ([*TRAIL, "file"], "veneto-trails.v01.sqlite", f"{TRAIL_PATH}/file"),
        (["release"], "data-2026-11\n", "/release"),
        (["release"], "data-\u0662\u0660\u0662\u0666-\u0661\u0661", "/release"),
        ([*TRAIL, "sha256"], "a" * 64 + "\n", f"{TRAIL_PATH}/sha256"),
        ([*TRAIL, "url"], ENTRY["url"] + "\n", f"{TRAIL_PATH}/url"),
        ([*TRAIL, "osm_timestamp"], "2026-10-31T20:21:00Z\n", f"{TRAIL_PATH}/osm_timestamp"),
        (["regions", 0, "id"], "veneto\n", "/regions/0/id"),
        (["release"], "data-2026-13", "/release"),
        (["release"], "data-2026-00", "/release"),
        (
            [*TRAIL, "url"],
            "https://github.com.evil.com/lucavallin/maqs/releases/download/data-2026-11/veneto-trails.v1.sqlite",
            f"{TRAIL_PATH}/url",
        ),
        (
            [*TRAIL, "url"],
            "https://github.com/someone/maqs/releases/download/data-2026-11/veneto-trails.v1.sqlite",
            f"{TRAIL_PATH}/url",
        ),
        (
            [*TRAIL, "url"],
            ENTRY["url"].replace("data-2026-11", "data-2026-13"),
            f"{TRAIL_PATH}/url",
        ),
        ([*TRAIL, "url"], f"{RELEASE_URL}/..sqlite", f"{TRAIL_PATH}/url"),
        ([*TRAIL, "url"], f"{RELEASE_URL}/veneto-roads.v1.sqlite", f"{TRAIL_PATH}/url"),
        ([*TRAIL, "sha256"], ..., TRAIL_PATH),
        (["regions", 0, "bbox"], [1, 2, 3, 4, 5], "/regions/0/bbox"),
        (["base", 0, "layers", "basemap"], ..., "/base/0/layers"),
        ([*TRAIL, "layer_schema_version"], 1.5, f"{TRAIL_PATH}/layer_schema_version"),
    ],
)
def test_invalid_manifests_name_the_offending_path(path, value, where):
    with pytest.raises(SchemaError) as exc:
        validate(broken(MANIFEST, path, value), "manifest")
    assert exc.value.path == where, exc.value.message


BASEMAP_TILES = "https://tiles.versatiles.org/tiles/osm"


@pytest.mark.parametrize(
    ("path", "value", "where"),
    [
        (["sources_version"], 2, "/sources_version"),
        (
            ["layers", "basemap", 0, "tiles"],
            f"{BASEMAP_TILES}/{{z}}/{{x}}",
            "/layers/basemap/0/tiles",
        ),
        (
            ["layers", "basemap", 0, "tiles"],
            "http://tiles.versatiles.org/tiles/osm/{z}/{x}/{y}",
            "/layers/basemap/0/tiles",
        ),
        (["layers", "basemap", 0, "schema"], "terrarium", "/layers/basemap/0/schema"),
        (["layers", "terrain", 0, "schema"], "shortbread-1.0", "/layers/terrain/0/schema"),
        (["layers", "terrain", 0, "tile_size"], ..., "/layers/terrain/0"),
        (["layers", "terrain", 0, "max_zoom"], 23, "/layers/terrain/0/max_zoom"),
        (["layers", "basemap", 0, "attribution"], [], "/layers/basemap/0/attribution"),
        (["layers", "basemap"], [], "/layers/basemap"),
        (["layers", "hillshade"], [], "/layers"),
        (["layers", "basemap", 0, "extra"], 1, "/layers/basemap/0"),
        (["layers", "basemap", 0, "provider"], "", "/layers/basemap/0/provider"),
        (["layers", "basemap", 0, "provider"], ..., "/layers/basemap/0"),
        (
            ["layers", "basemap", 0, "tilejson"],
            "http://tiles.versatiles.org/t.json",
            "/layers/basemap/0/tilejson",
        ),
        (["layers", "basemap", 0, "min_zoom"], -1, "/layers/basemap/0/min_zoom"),
        (["layers", "basemap", 0, "format"], "png", "/layers/basemap/0/format"),
        (["layers", "terrain", 0, "format"], "jpg", "/layers/terrain/0/format"),
        (["layers", "terrain", 0, "tile_size"], 1024, "/layers/terrain/0/tile_size"),
        (["layers", "basemap", 0, "tile_size"], 512, "/layers/basemap/0"),
        (["layers", "terrain"], ..., "/layers"),
        (["layers", "terrain"], [], "/layers/terrain"),
        (["layers", "basemap", 0, "id"], "Versatiles_OSM", "/layers/basemap/0/id"),
        (["layers", "basemap", 0, "id"], "versatiles-osm\n", "/layers/basemap/0/id"),
        (["layers", "basemap", 0, "attribution"], [""], "/layers/basemap/0/attribution/0"),
    ],
)
def test_invalid_sources_name_the_offending_path(path, value, where):
    with pytest.raises(SchemaError) as exc:
        validate(broken(SOURCES, path, value), "sources")
    assert exc.value.path == where, exc.value.message


def test_min_zoom_above_max_zoom_is_rejected():
    doc = broken(SOURCES, ["layers", "basemap", 0, "min_zoom"], 15)
    with pytest.raises(SchemaError) as exc:
        validate(doc, "sources")
    assert exc.value.path.startswith("/layers/basemap/0")


URL_PATHS = {"tiles": "/{z}/{x}/{y}", "tilejson": "/tiles.json"}


# What the client refuses: any host but the ones it knows (ADR 0052), and what would turn into one
# only once {z}, {x} and {y} are replaced (ADR 0031).
@pytest.mark.parametrize("field", ["tiles", "tilejson"])
@pytest.mark.parametrize(
    "authority",
    [
        "u:p@t.example",
        "u@t.example",
        "",
        "{z}.t.example",
        "{s}.t.example",
        "t.example:8443",
        "T.example",
        "t .example",
        "t.example",
        "tiles.versatiles.org.t.example",
        "xtiles.versatiles.org",
        "tilesXversatiles.org",
        "tiles.versatiles.org:8443",
        "tiles.versatiles.org@t.example",
        "TILES.versatiles.org",
    ],
    ids=[
        "credentials",
        "user",
        "empty host",
        "{z} in host",
        "{s} in host",
        "port",
        "uppercase",
        "whitespace",
        "another host",
        "known host as a prefix",
        "known host as a suffix",
        "a dot is a dot",
        "known host with a port",
        "known host as a user",
        "known host in uppercase",
    ],
)
def test_a_url_on_another_host_than_the_clients_know_is_rejected(field, authority):
    doc = broken(SOURCES, ["layers", "basemap", 0, field], f"https://{authority}{URL_PATHS[field]}")
    with pytest.raises(SchemaError) as exc:
        validate(doc, "sources")
    assert exc.value.path == f"/layers/basemap/0/{field}", exc.value.message


@pytest.mark.parametrize("host", ["tiles.mapterhorn.com", "vector.openstreetmap.org"])
def test_the_servers_to_fall_back_on_are_accepted(host):
    # A provider can be replaced by an edit of sources.json alone only on these hosts (ADR 0052).
    # `tiles` may go on after {y}, here with a file extension.
    doc = broken(
        SOURCES, ["layers", "terrain", 0, "tiles"], f"https://{host}/v1/{{z}}/{{x}}/{{y}}.webp"
    )
    doc = broken(doc, ["layers", "terrain", 0, "tilejson"], f"https://{host}/tilejson.json")
    validate(doc, "sources")


@pytest.mark.parametrize("rest", ["/tiles.json?v=2", "/#t.json"], ids=["query", "fragment"])
def test_a_tilejson_url_may_have_a_query_or_fragment_after_its_path(rest):
    # ADR 0031 keeps both allowed in `tilejson`, which no client fetches.
    url = f"https://tiles.versatiles.org{rest}"
    validate(broken(SOURCES, ["layers", "terrain", 0, "tilejson"], url), "sources")


@pytest.mark.parametrize("rest", ["?v=2", "#t.json", "?@t.example/tiles.json", ""])
def test_a_tilejson_url_needs_a_path_after_its_host(rest):
    # The client reads the host up to the first `/` (ADR 0052).
    doc = broken(
        SOURCES, ["layers", "terrain", 0, "tilejson"], f"https://tiles.versatiles.org{rest}"
    )
    with pytest.raises(SchemaError) as exc:
        validate(doc, "sources")
    assert exc.value.path == "/layers/terrain/0/tilejson", exc.value.message


@pytest.mark.parametrize(
    "tiles",
    [
        "https://tiles.versatiles.org?z={z}&x={x}&y={y}",
        "https://tiles.versatiles.org#{z}/{x}/{y}",
        "https://tiles.versatiles.org/t?/{z}/{x}/{y}",
        "https://tiles.versatiles.org/{z}/{x}#/{y}",
        "https://tiles.versatiles.org/{z}/{x}/{y}?key=1",
        "https://tiles.versatiles.org/{z}/{x}/{y}.webp#top",
    ],
    ids=[
        "query after the host",
        "fragment after the host",
        "? before {z}",
        "# before {y}",
        "query after {y}",
        "fragment after {y}",
    ],
)
def test_a_tiles_template_with_a_query_or_fragment_is_rejected(tiles):
    # The map's tile gateway takes a request with a query or fragment for no tile, so it would
    # never route such a template's tiles and the map would fetch them online inside an installed
    # region (ADR 0031).
    doc = broken(SOURCES, ["layers", "terrain", 0, "tiles"], tiles)
    with pytest.raises(SchemaError) as exc:
        validate(doc, "sources")
    assert exc.value.path == "/layers/terrain/0/tiles", exc.value.message


@pytest.mark.parametrize(
    "terminator", ["\n", "\r", "\u2028", "\u2029"], ids=["LF", "CR", "LS", "PS"]
)
@pytest.mark.parametrize(
    "template",
    [
        "/{t}{{z}}/{{x}}/{{y}}",
        "/{{z}}/{t}{{x}}/{{y}}",
        "/{{z}}/{{x}}/{t}{{y}}",
        "/{{z}}/{{x}}/{{y}}{t}",
        "/{{z}}/{{x}}/{{y}}{t}.webp",
    ],
    ids=["before {z}", "before {x}", "before {y}", "at the end", "after {y}"],
)
def test_a_tiles_template_with_a_line_terminator_is_rejected(template, terminator):
    # ECMA-262's `.` stops at all four and Python's only at LF (ADR 0024, change 2). After {y}
    # too: the map's tile gateway would never match a tile URL to such a template, since a URL
    # carries the terminator percent-encoded (ADR 0031).
    tiles = BASEMAP_TILES + template.format(t=terminator)
    doc = broken(SOURCES, ["layers", "basemap", 0, "tiles"], tiles)
    with pytest.raises(SchemaError) as exc:
        validate(doc, "sources")
    assert exc.value.path == "/layers/basemap/0/tiles", exc.value.message


@pytest.mark.parametrize(
    "tiles",
    [
        "https://tiles.versatiles.org/{z}/{z}/{x}/{y}",
        "https://tiles.versatiles.org/{z}/{x}/{x}/{y}",
        "https://tiles.versatiles.org/{z}/{x}/{y}/{y}",
        "https://tiles.versatiles.org/{z}/{x}/{y}{z}.webp",
        "https://tiles.versatiles.org/{s}/{z}/{x}/{y}",
        "https://tiles.versatiles.org/{z}/{x}/{y}@{ratio}",
        "https://tiles.versatiles.org/{z}/{x}/{y}}",
        "https://tiles.versatiles.org/{{z}/{x}/{y}",
    ],
    ids=[
        "{z} twice",
        "{x} twice",
        "{y} twice",
        "{z} again after {y}",
        "another placeholder before {z}",
        "another placeholder after {y}",
        "a stray }",
        "a stray {",
    ],
)
def test_a_tiles_template_with_a_repeated_placeholder_or_another_brace_is_rejected(tiles):
    # The map's tile gateway takes a URL whose placeholders repeat for no tile, and matches the
    # rest of a template literally, where a tile URL carries `{` and `}` percent-encoded, so it
    # would never route such a template's tiles (ADR 0031).
    doc = broken(SOURCES, ["layers", "terrain", 0, "tiles"], tiles)
    with pytest.raises(SchemaError) as exc:
        validate(doc, "sources")
    assert exc.value.path == "/layers/terrain/0/tiles", exc.value.message


def schema_patterns(node: object) -> list[str]:
    """Every `pattern` value and `patternProperties` key in a schema, at any depth."""
    if isinstance(node, list):
        return [found for item in node for found in schema_patterns(item)]
    if not isinstance(node, dict):
        return []
    found = [node["pattern"]] if isinstance(node.get("pattern"), str) else []
    if isinstance(node.get("patternProperties"), dict):
        found += list(node["patternProperties"])
    return found + [inner for value in node.values() for inner in schema_patterns(value)]


def has_bare_dot(pattern: str) -> bool:
    """A `.` that is neither escaped nor inside a character class."""
    escaped = in_class = False
    for char in pattern:
        if escaped:
            escaped = False
        elif char == "\\":
            escaped = True
        elif in_class:
            in_class = char != "]"
        elif char == "[":
            in_class = True
        elif char == ".":
            return True
    return False


def test_no_schema_pattern_has_a_bare_dot():
    # A bare `.` matches CR, U+2028 and U+2029 in Python's `re` but not in ECMA-262, which JSON
    # Schema follows, so CI would accept what another validator refuses; spell out a class
    # instead, such as [^\n\r\u2028\u2029] (ADR 0024, change 2, option B).
    assert has_bare_dot("^a.b")
    assert not has_bare_dot(r"^a\.b[.]")
    found = [
        (path.name, pattern)
        for path in sorted(SCHEMAS_DIR.glob("*.schema.json"))
        for pattern in schema_patterns(json.loads(path.read_text(encoding="utf-8")))
    ]
    tiles = load_schema("sources")["$defs"]["common"]["properties"]["tiles"]["pattern"]
    assert ("sources.schema.json", tiles) in found
    assert [(name, pattern) for name, pattern in found if has_bare_dot(pattern)] == []


def with_layers(**changes) -> dict:
    doc = copy.deepcopy(MANIFEST)
    layers = doc["regions"][0]["layers"]
    for key, value in changes.items():
        if value is ...:
            del layers[key]
        else:
            layers[key.replace("_", "-")] = value
    return doc


def test_optional_terrain_hd_layer_is_accepted():
    validate(with_layers(terrain_hd=[tile_entry("terrain-hd")]), "manifest")


def test_required_layers_stay_required_when_terrain_hd_is_present():
    doc = with_layers(terrain_hd=[tile_entry("terrain-hd")], curvature=...)
    with pytest.raises(SchemaError) as exc:
        validate(doc, "manifest")
    assert exc.value.path == "/regions/0/layers"


def test_equal_min_and_max_zoom_is_accepted():
    doc = broken(SOURCES, ["layers", "basemap", 0, "min_zoom"], 14)
    validate(doc, "sources")


def test_the_manifest_schema_caps_bytes_at_the_pipeline_size_cap():
    # The pipeline's bound is exclusive (a file of SIZE_CAP bytes fails validate.py) and the
    # schema's maximum inclusive, so the schema admits one byte more; validate.py runs first.
    entry = load_schema("manifest")["$defs"]["entry"]
    assert entry["properties"]["bytes"]["maximum"] == SIZE_CAP


def test_ids_of_64_characters_are_valid():
    longest = "a" * 64
    doc = broken(MANIFEST, ["regions", 0, "id"], longest)
    doc["base"][0]["id"] = longest
    doc["base"][0]["regions"] = [longest]
    validate(doc, "manifest")


@pytest.mark.parametrize(
    ("path", "where"),
    [
        (["regions", 0, "id"], "/regions/0/id"),
        (["base", 0, "id"], "/base/0/id"),
        (["base", 0, "regions", 0], "/base/0/regions/0"),
    ],
)
def test_ids_of_65_characters_are_refused(path, where):
    # PackID.isValidID refuses them, so every client would reject the whole manifest (ADR 0030).
    with pytest.raises(SchemaError) as exc:
        validate(broken(MANIFEST, path, "a" * 65), "manifest")
    assert exc.value.path == where, exc.value.message


def test_the_manifest_schema_caps_ids_at_the_config_limit():
    assert load_schema("manifest")["$defs"]["id"]["maxLength"] == MAX_ID_LENGTH


# The map's tile gateway matches the rest of a template literally against a tile URL's path, which
# Foundation (and so MapLibre, through NSURL) writes percent-encoded wherever RFC 3986 does not keep
# a character as it is: a space, a non-ASCII letter, a `%` without two hex digits. And it reads a
# placeholder's digits greedily, so a digit or placeholder right after one runs into it. Either
# way it would claim no tile of such a template (ADR 0031).
@pytest.mark.parametrize(
    "tiles",
    [
        "https://tiles.versatiles.org/a b/{z}/{x}/{y}",
        "https://tiles.versatiles.org/café/{z}/{x}/{y}",
        "https://tiles.versatiles.org/́{z}/{x}/{y}",
        "https://tiles.versatiles.org/{z}/{x}/{y}\t",
        'https://tiles.versatiles.org/"{z}"/{x}/{y}',
        "https://tiles.versatiles.org/<{z}>/{x}/{y}",
        "https://tiles.versatiles.org/a|b\\c^d`e/{z}/{x}/{y}",
        "https://tiles.versatiles.org/[{z}]/{x}/{y}",
        "https://tiles.versatiles.org/{z}/{x}/{y}\x7f",
        "https://tiles.versatiles.org/a%zz/{z}/{x}/{y}",
        "https://tiles.versatiles.org/{z}/{x}/{y}%4",
        "https://tiles.versatiles.org/100%/{z}/{x}/{y}",
        "https://tiles.versatiles.org/{z}/{x}/{y}2x.png",
        "https://tiles.versatiles.org/{z}0/{x}/{y}",
        "https://tiles.versatiles.org/{z}{x}/{y}",
        "https://tiles.versatiles.org/{z}/{x}{y}",
    ],
    ids=[
        "space",
        "non-ASCII letter",
        "combining mark after the host's /",
        "tab",
        "double quote",
        "angle brackets",
        "other unsafe ASCII",
        "square brackets",
        "DEL",
        "% without hex digits",
        "% cut short",
        "% at a segment's end",
        "digit after {y}",
        "digit after {z}",
        "{x} right after {z}",
        "{y} right after {x}",
    ],
)
def test_a_tiles_template_the_gateway_cannot_route_is_rejected(tiles):
    doc = broken(SOURCES, ["layers", "basemap", 0, "tiles"], tiles)
    with pytest.raises(SchemaError) as exc:
        validate(doc, "sources")
    assert exc.value.path == "/layers/basemap/0/tiles", exc.value.message


@pytest.mark.parametrize(
    "tiles",
    [
        "https://tiles.versatiles.org/A-Z_a.z~!$&'()*+,;=:@/%2F%7e%41/{z}/{x}/{y}",
        "https://tiles.versatiles.org/{z}-{x}_{y}.webp",
        "https://tiles.versatiles.org/v1/{z}/{x}/{y}@2x.png",
        "https://tiles.versatiles.org/{z}/{x}/{y}%41",
    ],
    ids=["every path character", "one segment", "text after {y}", "an escape after {y}"],
)
def test_a_tiles_template_of_url_path_characters_is_accepted(tiles):
    # Each character RFC 3986 keeps in a path, and % with two hex digits, which Foundation and
    # NSURL keep as written (probed 2026-12-03), so the gateway matches them literally.
    validate(broken(SOURCES, ["layers", "basemap", 0, "tiles"], tiles), "sources")
