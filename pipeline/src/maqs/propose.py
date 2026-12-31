"""Proposes a region's entry for config/regions.yaml from the data (ADR 0048).

Geofabrik's index gives the extract's id, name and outline, and the extract's own administrative
borders give everything else. The rules are the ones the published regions were made with by hand.
"""

from __future__ import annotations

import json
import math
import re
import tempfile
import unicodedata
import urllib.parse
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import osmium
import shapely
import yaml
from shapely.geometry.base import BaseGeometry

from maqs.boundaries.areas import Area, read_areas
from maqs.boundaries.coast import cut_at_shore, read_coastline
from maqs.cache import download
from maqs.config import DEFAULT_AREA_LEVELS, Bbox, Config
from maqs.osm import extract as osm_extract
from maqs.surveys import fetch_coverage, surveyed

INDEX_URL = f"{osm_extract.GEOFABRIK_BASE}/index-v1.json"

# A country is level 2 and a village may be 8; what lies below 8 is a part of a town.
LEVELS = range(2, 9)
# The levels a municipality can have; 4 is always the regions.
LOCAL_LEVELS = range(5, 9)
# Geofabrik draws an outline a little outside the border it stands for, in fewer points and across
# the sea, so a relation belongs to the extract with most of its area inside, not with all of it.
IN_OUTLINE_SHARE = 0.9
# The level whose relations make the region holds this much of what the extract's areas hold. The
# rest are the neighbours' small areas inside the wider outline.
REGION_SHARE = 0.9
# From this share on, what the chosen relations leave out is said.
LEFT_OUT_SHARE = 0.01
# A level is what the region's people live in when it covers this much of the land.
MUNICIPALITY_SHARE = 0.85
# From this much on, a level is worth a look: in Serbia the cities are one level (34 % of the land)
# and the other municipalities the next (74 %), and an entry can name both as the municipality.
PARTLY_SHARE = 0.25
# Of the levels that cover it, the municipality is one Wikidata knows: where the areas of a deeper
# level mostly are not there, they are its settlements.
WIKIDATA_SHARE = 0.5
# Zoom 12 of the terrain is worth its size where a survey better than the 30 m world model has at
# least this much of the land, south of this latitude: north of it a zoom 11 pixel is as small as a
# zoom 12 one at the equator (ADR 0049).
SURVEYED_SHARE = 0.5
SURVEYED_NORTH = 60
COARSE_TERRAIN_MAX_ZOOM = 11
# `expect` around a build's counts, as for the published regions.
EXPECT_FACTORS = (0.6, 2.0)
# regions.yaml's key in `expect` -> the layer and table of the build report's count.
EXPECT_TABLES = {
    "trails": ("trails", "trails"),
    "places": ("places", "places"),
    "curvature_segments": ("curvature", "segments"),
    "areas": ("boundaries", "areas"),
    "road_pieces": ("boundaries", "road_pieces"),
}
# Letters that Unicode does not take apart into a Latin letter and a mark, and German's umlauts,
# which are written out (`baden-wuerttemberg`).
_SPELLED_OUT = str.maketrans(
    {"ä": "ae", "ö": "oe", "ü": "ue", "ß": "ss", "æ": "ae", "ø": "o", "đ": "d", "ł": "l"}
)


class ProposeError(ValueError):
    """No entry can be proposed; the message says why."""


@dataclass(frozen=True)
class Extract:
    """One extract of Geofabrik's index: its id there, its name, its ISO codes and its outline."""

    slug: str
    name: str
    parent: str | None
    codes: tuple[str, ...]
    outline: BaseGeometry


def fetch_index(cache: Path) -> Path:
    """Geofabrik's index of its extracts, 3.5 MB, downloaded once; delete it to refresh it."""
    path = cache / "geofabrik" / "index-v1.json"
    if not path.exists():
        download(INDEX_URL, path)
    return path


def read_index(path: Path) -> dict[str, Extract]:
    """The index by the extract id regions.yaml uses, such as `europe/italy/nord-est`."""
    extracts: dict[str, Extract] = {}
    try:
        for feature in json.loads(path.read_text(encoding="utf-8"))["features"]:
            properties = feature["properties"]
            extracts[_extract_id(properties["urls"]["pbf"])] = Extract(
                properties["id"],
                properties["name"],
                properties.get("parent"),
                (*properties.get("iso3166-1:alpha2", ()), *properties.get("iso3166-2", ())),
                shapely.make_valid(shapely.from_geojson(json.dumps(feature["geometry"]))),
            )
    except (ValueError, KeyError, TypeError, shapely.errors.GEOSException) as exc:
        raise ProposeError(
            f"{path}: Geofabrik's index is not as expected ({type(exc).__name__}: {exc});"
            " delete the file to download it again"
        ) from exc
    return extracts


def _extract_id(pbf_url: str) -> str:
    """The extract's path on the server: the index names the file in the extract's own folder or
    beside it, `europe/croatia/croatia-latest.osm.pbf` or `europe/croatia-latest.osm.pbf`."""
    path = urllib.parse.urlsplit(pbf_url).path.strip("/").removesuffix("-latest.osm.pbf")
    folder, _, name = path.rpartition("/")
    return folder if folder.rpartition("/")[2] == name else path


def find_extract(index: Mapping[str, Extract], extract_id: str) -> Extract:
    """The extract with this id, when it can be a region."""
    if extract_id not in index:
        raise ProposeError(
            f"Geofabrik has no extract '{extract_id}'; the ids are the paths under"
            f" {osm_extract.GEOFABRIK_BASE}, such as europe/croatia"
        )
    found = index[extract_id]
    if found.parent is None:
        raise ProposeError(f"'{extract_id}' is a whole continent; name one of its extracts")
    return found


def propose_from_cache(
    extract_id: str,
    cache: Path,
    config: Config,
    *,
    admin: Sequence[int] = (),
    report: Path | None = None,
) -> str:
    """`propose` with Geofabrik's index, Mapterhorn's coverage and the extract, each downloaded when
    the cache lacks it."""
    index = read_index(fetch_index(cache))
    find_extract(index, extract_id)
    coverage = fetch_coverage(cache)
    pbf = osm_extract.fetch_extract(cache, extract_id)
    with tempfile.TemporaryDirectory(dir=cache, prefix="propose-") as folder:
        borders = Path(folder) / "borders.osm.pbf"
        osm_extract.tags_filter(pbf, borders, osm_extract.BOUNDARY_OBJECTS)
        return propose(extract_id, index, borders, coverage, config, admin=admin, report=report)


def propose(
    extract_id: str,
    index: Mapping[str, Extract],
    borders: Path,
    coverage: Path,
    config: Config,
    *,
    admin: Sequence[int] = (),
    report: Path | None = None,
) -> str:
    """The region's entry as text for regions.yaml, with what a person must look at as comments.

    `borders` holds the extract's administrative relations and coastlines, and `coverage` the
    outlines of Mapterhorn's sources. The region is the whole
    extract, or the relations `admin` names. `report` is the build report `expect` is read from.
    """
    found = find_extract(index, extract_id)
    areas, _ = read_areas(borders, {level: str(level) for level in LEVELS})
    tags = _read_tags(borders)
    notes: list[str] = []
    if admin:
        chosen = _named(areas, admin, extract_id)
    else:
        chosen, left_out = _relations(areas, found.outline, extract_id)
        if left_out >= LEFT_OUT_SHARE:
            notes.append(
                f"{left_out:.0%} of the areas in the extract lies in none of these relations:"
                " a border is incomplete in the extract, and that land would be missing"
            )
    named = tags[chosen[0].relation_id] if len(chosen) == 1 else _by_code(tags, found.codes)
    if named is not None:
        name = {
            language: named.get(f"name:{language}") or named["name"] for language in ("it", "en")
        }
    else:
        name = {"it": found.name, "en": found.name}
        notes.append(f"{len(chosen)} relations have no name together: write the names by hand")
    if named is not None and len(chosen) > 1 and found.name.casefold() not in _names(named):
        # `ireland-and-northern-ireland` has Ireland's code and holds more than Ireland.
        name = {"it": found.name, "en": found.name}
        notes.append(
            # Anybody can write a name in OpenStreetMap, so it goes into a comment escaped.
            f"the extract has the code of {json.dumps(named['name'])} and another name, so it may"
            " hold more than that: write the names by hand"
        )
    region_id = found.slug.replace("/", "-")
    if len(admin) == 1:
        region_id = _slug(chosen[0].names["name"] or "") or _slug(name["en"]) or region_id
    bbox = _bbox(chosen)
    on_land, _ = cut_at_shore(chosen, read_coastline(borders))
    land = shapely.union_all([area.geometry for area in on_land or chosen])
    levels, level_notes = _area_levels(areas, chosen, tags, land)
    surveys = shapely.intersection(
        surveyed(coverage, bbox), shapely.box(-180, -90, 180, SURVEYED_NORTH)
    )
    survey_share = _share(land, surveys)
    expect = _expect(report, region_id) if report else None
    if not expect:
        notes.append("no expect yet: build the region, look at it, and propose again with --report")
    neighbours = _neighbours(extract_id, index, bbox, config)

    # YAML reads some ids as something else: `no` is false and `123` a number.
    lines = [f"- {_flow({'id': region_id})[2:-2]}", f"  name: {_flow(name)}"]
    lines.append(f"  bbox: [{', '.join(f'{degrees:.4f}' for degrees in bbox)}]")
    lines.append(f"  osm: {_flow({'geofabrik': extract_id})}")
    lines.append(f"  clip: {_flow({'admin': [area.relation_id for area in chosen]})}")
    lines.append(f"  places: {_flow({'extent': 'bbox', 'neighbours': neighbours})}")
    if survey_share < SURVEYED_SHARE:
        lines.append(
            f"  # {survey_share:.0%} of the land has a better survey than the 30 m world model and"
            f" lies south of {SURVEYED_NORTH} N"
        )
        lines.append(f"  terrain_max_zoom: {COARSE_TERRAIN_MAX_ZOOM}")
    lines += [_comment(note) for note in level_notes]
    if levels != DEFAULT_AREA_LEVELS:
        lines.append(f"  areas: {_flow(levels)}")
    lines += [_comment(note) for note in notes]
    if expect:
        lines.append(f"  expect: {_flow(expect)}")
    return "".join(f"  {line}\n" for line in lines)


def _read_tags(borders: Path) -> dict[int, dict[str, str]]:
    """The tags of every administrative relation, whether its border is complete or not."""
    relations = osmium.FileProcessor(str(borders), osmium.osm.RELATION)
    administrative = osmium.filter.TagFilter(("boundary", "administrative"))
    return {r.id: dict(r.tags) for r in relations.with_filter(administrative)}


def _by_code(
    tags: Mapping[int, Mapping[str, str]], codes: Sequence[str]
) -> Mapping[str, str] | None:
    """The tags of the country or state with the extract's ISO code: its own border may be
    incomplete, and its name is still its name. None for an extract of several, or of none."""
    if len(codes) != 1:
        return None
    keys = ("ISO3166-1:alpha2", "ISO3166-1", "ISO3166-2")
    found = [t for t in tags.values() if "name" in t and codes[0] in map(t.get, keys)]
    return min(found, key=lambda t: t.get("admin_level", ""), default=None)


def _names(tags: Mapping[str, str]) -> set[str]:
    """The names a relation has in any language, for a comparison."""
    return {value.casefold() for key, value in tags.items() if re.fullmatch(r"name(:.+)?", key)}


def _named(areas: Sequence[Area], admin: Sequence[int], extract_id: str) -> list[Area]:
    by_id = {area.relation_id: area for area in areas}
    if missing := [str(relation) for relation in admin if relation not in by_id]:
        raise ProposeError(f"relation {', '.join(missing)} has no complete border in {extract_id}")
    return [by_id[relation] for relation in admin]


def _relations(
    areas: Sequence[Area], outline: BaseGeometry, extract_id: str
) -> tuple[list[Area], float]:
    """The relations that make up the extract, and the share of its areas' land in none of them.

    They are the largest ones that together hold nearly everything: the country, or where its
    border isn't complete in the extract, its regions, or their districts.
    """
    shapely.prepare(outline)
    inside = [a for a in areas if _share(a.geometry, outline) >= IN_OUTLINE_SHARE]
    if not inside:
        raise ProposeError(f"no administrative border is complete in {extract_id}")
    everything = shapely.area(shapely.union_all([a.geometry for a in inside]))
    for level in LEVELS:
        chosen = [a for a in inside if a.level == str(level)]
        held = shapely.area(shapely.union_all([a.geometry for a in chosen]))
        if held / everything >= REGION_SHARE:
            return chosen, 1 - held / everything
    raise ProposeError(
        f"no one admin_level holds {REGION_SHARE:.0%} of {extract_id}; name the relations with"
        " --admin"
    )


def _share(geometry: BaseGeometry, holder: BaseGeometry) -> float:
    return shapely.area(shapely.intersection(geometry, holder)) / shapely.area(geometry)


def _bbox(areas: Sequence[Area]) -> Bbox:
    """The areas' bounds, rounded outward to four decimals (ADR 0037)."""
    west, south, east, north = shapely.total_bounds([a.geometry for a in areas]).tolist()
    if east - west > 180:
        raise ProposeError("the region lies on both sides of the antimeridian, which no box can")
    return (
        _outward(west, math.floor),
        _outward(south, math.floor),
        _outward(east, math.ceil),
        _outward(north, math.ceil),
    )


def _outward(degrees: float, direction: Callable[[float], int]) -> float:
    # OSM's own seven decimals first: 40.0 stored as 40.00000000000001 must not become 40.0001.
    return direction(round(degrees * 1e4, 3)) / 1e4


def _area_levels(
    areas: Sequence[Area],
    chosen: Sequence[Area],
    tags: Mapping[int, Mapping[str, str]],
    land: BaseGeometry,
) -> tuple[dict[int, str], list[str]]:
    """The region's `areas`, and what each level covers when there is more than one to choose from.

    Of those, the municipality is the deepest whose areas Wikidata mostly knows, else the deepest.
    Where it is 8, the default levels hold; where it is 7, 6 is the district when it covers the
    land too.
    """
    whole = shapely.union_all([a.geometry for a in chosen])
    shapely.prepare(whole)
    known: dict[int, float] = {}
    notes: list[str] = []
    for level in LOCAL_LEVELS:
        # By a point of each, as cutting thousands of areas one by one takes minutes.
        parts = [
            a
            for a in areas
            if a.level == str(level) and shapely.contains(whole, a.geometry.representative_point())
        ]
        share = _share(land, shapely.union_all([a.geometry for a in parts])) if parts else 0.0
        if share < PARTLY_SHARE:
            continue
        on_wikidata = sum("wikidata" in tags[a.relation_id] for a in parts) / len(parts)
        notes.append(
            f"level {level}: {len(parts):,} areas, {share:.0%} of the land,"
            f" {on_wikidata:.0%} of them on Wikidata"
        )
        if share >= MUNICIPALITY_SHARE:
            known[level] = on_wikidata
    if not known:
        return {4: "region"}, [*notes, "no level below the regions covers the land"]
    municipality = max(
        (level for level in known if known[level] >= WIKIDATA_SHARE), default=max(known)
    )
    if len(notes) > 1:
        notes.append(f"check that level {municipality} is the municipality")
    else:
        notes = []
    if DEFAULT_AREA_LEVELS.get(municipality) == "municipality":
        return dict(DEFAULT_AREA_LEVELS), notes
    levels = {4: "region", municipality: "municipality"}
    if municipality > 6 and 6 in known:
        levels = {4: "region", 6: "district", municipality: "municipality"}
    return levels, notes


def _neighbours(
    extract_id: str, index: Mapping[str, Extract], bbox: Bbox, config: Config
) -> list[str]:
    """The extracts another region needs anyway whose outline meets the box (ADRs 0020, 0037)."""
    box = shapely.box(*bbox)
    return [
        other
        for other in config.geofabrik_extracts()
        if other in index
        and not f"{other}/".startswith(f"{extract_id}/")
        and not f"{extract_id}/".startswith(f"{other}/")
        and shapely.intersects(index[other].outline, box)
    ]


def _expect(report: Path, region_id: str) -> dict[str, list[int]]:
    """`expect` around the counts of a build report of this region."""
    try:
        document: dict[str, Any] = json.loads(report.read_text(encoding="utf-8"))
        outputs = [output for step in document["steps"] for output in step["outputs"]]
        rows = {output["layer"]: output["rows"] for output in outputs if "rows" in output}
        built = document["region"]
    except (OSError, ValueError, KeyError, TypeError) as exc:
        raise ProposeError(f"{report} is no build report: {type(exc).__name__}: {exc}") from exc
    if built != region_id:
        raise ProposeError(f"{report} is of '{built}', not of '{region_id}'")
    return {
        key: [_two_digits(rows[layer][table] * factor) for factor in EXPECT_FACTORS]
        for key, (layer, table) in EXPECT_TABLES.items()
        if layer in rows
    }


def _two_digits(value: float) -> int:
    return int(float(f"{value:.1e}"))


def _slug(name: str) -> str:
    """The name in the letters of a region id, empty when it has none of them."""
    letters = unicodedata.normalize("NFKD", name.lower().translate(_SPELLED_OUT))
    plain = "".join(c for c in letters if not unicodedata.combining(c))
    return re.sub(r"[^a-z0-9]+", "-", plain).strip("-")


def _comment(note: str) -> str:
    """The note as one comment line: what follows a line break would be read as YAML."""
    return f"  # {' '.join(note.split())}"


def _flow(value: Mapping[Any, Any]) -> str:
    """A mapping on one line, as regions.yaml writes them; YAML quotes what needs it. A name with
    a line break or a character nobody sees is escaped, as YAML would print it as it is."""
    plain = all(str(text).isprintable() for text in value.values())
    text = yaml.safe_dump(
        dict(value),
        default_flow_style=True,
        default_style=None if plain else '"',
        sort_keys=False,
        allow_unicode=plain,
        width=math.inf,
    )
    return f"{{ {text.strip()[1:-1]} }}"
