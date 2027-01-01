"""Loads and validates config/regions.yaml.

A region is the smallest unit a pack is cut at. Base packs are named lists of regions
bundled inside apps. Nothing here is Italy-specific: a region anywhere is one entry.
"""

from __future__ import annotations

import re
from collections.abc import Iterable
from dataclasses import dataclass, field
from pathlib import Path

import yaml

from maqs.schemas import SchemaError, validate

Bbox = tuple[float, float, float, float]

ID_RE = re.compile(r"^[a-z0-9]+(-[a-z0-9]+)*$")
# The client's twin is PackID.isValidID (Sources/MaqsCore): a longer region or base-pack id makes
# every client reject the whole manifest (ADR 0030). ID_RE allows ASCII only, so len() counts what
# Swift counts.
MAX_ID_LENGTH = 64
# `maqs build --region` keywords; a region or base pack with one of these ids could not be named.
RESERVED_IDS = frozenset({"all", "base"})
SUPPORTED_SCHEMA_VERSION = 1
DEFAULT_CONFIG_PATH = Path("config/regions.yaml")
DEFAULT_HIGHWAYS: tuple[str, ...] = (
    "motorway",
    "trunk",
    "primary",
    "secondary",
    "tertiary",
    "unclassified",
    "motorway_link",
    "trunk_link",
    "primary_link",
    "secondary_link",
    "tertiary_link",
)
DEFAULT_EXCLUDE_SURFACES: tuple[str, ...] = (
    "gravel",
    "dirt",
    "ground",
    "grass",
    "sand",
    "unpaved",
    "compacted",
    "fine_gravel",
    "mud",
    "earth",
    "wood",
    "pebblestone",
)

# The administrative areas of the boundaries layer, largest first.
AREA_LEVEL_NAMES: tuple[str, ...] = ("region", "district", "municipality")
# OSM's `admin_level` for each, unless a region's `areas` says otherwise. A country without one of
# the levels has no such areas.
DEFAULT_AREA_LEVELS: dict[int, str] = {4: "region", 6: "district", 8: "municipality"}
MAX_ADMIN_LEVEL = 12
DEFAULT_TERRAIN_MAX_ZOOM = 12


class ConfigError(ValueError):
    """The configuration file is invalid; the message says what and where."""


@dataclass(frozen=True)
class CurvatureConfig:
    """The road classes the curvature layer reads and the surfaces it leaves out."""

    highways: tuple[str, ...]
    exclude_surfaces: tuple[str, ...]


@dataclass(frozen=True)
class RowRange:
    """An inclusive row-count range from a region's `expect`; a count outside fails validation."""

    min: int
    max: int


@dataclass(frozen=True)
class Region:
    """One checked regions.yaml entry: the smallest unit a pack is cut, built and released at."""

    id: str
    name: dict[str, str]
    bbox: Bbox
    osm: dict[str, str | list[str]] | None
    clip: dict | None
    fixture: bool
    hd_max_zoom: int | None
    bbox_border: int
    trail_sources: tuple[str, ...]
    expect: dict[str, RowRange]
    # "clip": the places follow the region's cut (its admin polygons, else its box). "bbox": every
    # place in the box, where its terrain is, from its own extract and the neighbours (ADR 0020).
    places_extent: str = "clip"
    places_neighbours: tuple[str, ...] = ()
    # OSM admin_level -> one of AREA_LEVEL_NAMES.
    area_levels: dict[int, str] = field(default_factory=lambda: dict(DEFAULT_AREA_LEVELS))
    # 11 where zoom 12 would only enlarge the 30 m world model, and north of 60 N (ADR 0049).
    terrain_max_zoom: int = DEFAULT_TERRAIN_MAX_ZOOM

    @property
    def extracts(self) -> tuple[str, ...]:
        """The Geofabrik extracts the region is cut from, in file order; empty without `osm`."""
        named = (self.osm or {}).get("geofabrik", [])
        return (named,) if isinstance(named, str) else tuple(named)


@dataclass(frozen=True)
class BasePack:
    """Regions whose basemap is cut as one file up to `max_zoom`, for apps to bundle."""

    id: str
    regions: tuple[str, ...]
    max_zoom: int


@dataclass(frozen=True)
class Config:
    """The whole of regions.yaml, as `load_config` parsed and checked it."""

    schema_version: int
    hd_max_zoom: int
    base_packs: tuple[BasePack, ...]
    regions: tuple[Region, ...]
    curvature: CurvatureConfig

    def region(self, region_id: str) -> Region:
        """The region with this id; KeyError for an unknown one."""
        for r in self.regions:
            if r.id == region_id:
                return r
        raise KeyError(region_id)

    def base_pack_bbox(self, pack: BasePack) -> Bbox:
        """The smallest box that holds every region of the pack."""
        return union_bbox(self.region(rid).bbox for rid in pack.regions)

    def geofabrik_extracts(self) -> list[str]:
        """Every Geofabrik extract a build needs, each once: the regions' own, then their places'
        neighbours."""
        seen: list[str] = []
        for r in self.regions:
            for extract in (*r.extracts, *r.places_neighbours):
                if extract not in seen:
                    seen.append(extract)
        return seen

    def region_ids(self, include_fixtures: bool) -> list[str]:
        """Region ids in file order; fixture regions only with `include_fixtures`."""
        return [r.id for r in self.regions if include_fixtures or not r.fixture]


def union_bbox(bboxes: Iterable[Bbox]) -> Bbox:
    """The smallest box that holds every box; ConfigError for none."""
    boxes = list(bboxes)
    if not boxes:
        raise ConfigError("union of zero bboxes")
    return (
        min(b[0] for b in boxes),
        min(b[1] for b in boxes),
        max(b[2] for b in boxes),
        max(b[3] for b in boxes),
    )


def _parse_bbox(raw: list, where: str) -> Bbox:
    # The schema checked four numbers in range; their order is checked here.
    lon_min, lat_min, lon_max, lat_max = (float(v) for v in raw)
    if lon_min >= lon_max:
        raise ConfigError(
            f"{where}: lon_min must be < lon_max (antimeridian-crossing boxes are not supported)"
        )
    if lat_min >= lat_max:
        raise ConfigError(f"{where}: lat_min must be < lat_max")
    return (lon_min, lat_min, lon_max, lat_max)


def _check_id(kind: str, value: str) -> str:
    # fullmatch: with match, the pattern's $ would accept one trailing newline.
    if not ID_RE.fullmatch(value):
        raise ConfigError(f"{kind} id {value!r} must match {ID_RE.pattern}")
    if len(value) > MAX_ID_LENGTH:
        raise ConfigError(f"{kind} id {value!r} must have at most {MAX_ID_LENGTH} characters")
    if value in RESERVED_IDS:
        raise ConfigError(f"{kind} id '{value}' is reserved")
    return value


def _parse_curvature(raw: dict | None) -> CurvatureConfig:
    raw = raw or {}
    return CurvatureConfig(
        tuple(raw.get("highways", DEFAULT_HIGHWAYS)),
        tuple(raw.get("exclude_surfaces", DEFAULT_EXCLUDE_SURFACES)),
    )


def _parse_expect(raw: dict | None, where: str) -> dict[str, RowRange]:
    out: dict[str, RowRange] = {}
    for key, (low, high) in (raw or {}).items():
        if low > high:
            raise ConfigError(f"{where}: expect.{key}: min must be <= max")
        out[key] = RowRange(low, high)
    return out


def _parse_region(raw: dict) -> Region:
    rid = _check_id("region", raw["id"])
    where = f"region '{rid}'"
    osm = raw.get("osm")
    places_extent, places_neighbours = _parse_places(raw.get("places"), osm, where)
    return Region(
        id=rid,
        name=raw["name"],
        bbox=_parse_bbox(raw["bbox"], where),
        osm=osm,
        # No admin key (`clip: {}`) cuts by the bbox, like no clip at all.
        clip=raw.get("clip"),
        fixture=raw.get("fixture", False),
        hd_max_zoom=raw.get("hd_max_zoom"),
        bbox_border=raw.get("bbox_border", 1),
        trail_sources=tuple(raw["trails"]["sources"]) if "trails" in raw else ("osm",),
        expect=_parse_expect(raw.get("expect"), where),
        places_extent=places_extent,
        places_neighbours=places_neighbours,
        area_levels=_parse_areas(raw.get("areas"), where),
        terrain_max_zoom=raw.get("terrain_max_zoom", DEFAULT_TERRAIN_MAX_ZOOM),
    )


def _parse_areas(raw: dict | None, where: str) -> dict[int, str]:
    # The schema checked the names. It cannot check the keys: JSON's are text, YAML's are not.
    if raw is None:
        return dict(DEFAULT_AREA_LEVELS)
    for key in raw:
        if type(key) is not int or not 1 <= key <= MAX_ADMIN_LEVEL:
            raise ConfigError(
                f"{where}: areas: {key!r} is not an admin_level:"
                f" write a whole number from 1 to {MAX_ADMIN_LEVEL}"
            )
    return dict(raw)


def _parse_places(raw: dict | None, osm: dict | None, where: str) -> tuple[str, tuple[str, ...]]:
    raw = raw or {}
    extent = raw.get("extent", "clip")
    neighbours = raw.get("neighbours", [])
    if neighbours and extent != "bbox":
        raise ConfigError(f"{where}: places.neighbours need extent: bbox")
    if extent == "bbox" and osm is None:
        raise ConfigError(f"{where}: places with extent: bbox need osm.geofabrik")
    return extent, tuple(neighbours)


def _parse_base_pack(raw: dict, regions: dict[str, Region]) -> BasePack:
    pid = _check_id("base pack", raw["id"])
    for n in raw["regions"]:
        if n not in regions:
            raise ConfigError(f"base pack '{pid}' names unknown region '{n}'")
        if regions[n].fixture:
            raise ConfigError(f"base pack '{pid}' names fixture region '{n}'")
    return BasePack(id=pid, regions=tuple(raw["regions"]), max_zoom=raw.get("max_zoom", 10))


_ENTRY_KINDS = {"regions": "region", "base_packs": "base pack"}


def _schema_error(data: dict, exc: SchemaError) -> ConfigError:
    """The schema's complaint, located by the region or base pack it is in and the key path."""
    parts = list(exc.parts)
    location: list[str] = []
    if len(parts) >= 2 and parts[0] in _ENTRY_KINDS:
        key, index = parts[0], parts[1]
        entry = data[key][index]
        entry_id = entry.get("id") if isinstance(entry, dict) else None
        named = isinstance(entry_id, str)
        location.append(f"{_ENTRY_KINDS[key]} '{entry_id}'" if named else f"{key}[{index}]")
        parts = parts[2:]
    field = "".join(f"[{p}]" if isinstance(p, int) else f".{p}" for p in parts).removeprefix(".")
    if field:
        location.append(field)
    return ConfigError(f"{': '.join(location or ['top level'])}: {exc.message}")


def load_config(path: Path) -> Config:
    """Parse and check regions.yaml; the first problem raises ConfigError saying what and where."""
    try:
        data = yaml.safe_load(path.read_text(encoding="utf-8"))
    except yaml.YAMLError as exc:
        raise ConfigError(f"{path}: invalid YAML: {exc}") from exc
    if not isinstance(data, dict):
        raise ConfigError(f"{path}: top level must be a mapping")
    # The schema describes this version, so a file of another one is refused for its version.
    version = data.get("schema_version")
    if version != SUPPORTED_SCHEMA_VERSION:
        raise ConfigError(
            f"schema_version {version} is not supported (expected {SUPPORTED_SCHEMA_VERSION})"
        )
    # The schema owns shape, enums and ranges; what follows reads a file of the right shape.
    try:
        validate(data, "regions")
    except SchemaError as exc:
        raise _schema_error(data, exc) from exc
    regions: dict[str, Region] = {}
    for raw in data["regions"]:
        region = _parse_region(raw)
        if region.id in regions:
            raise ConfigError(f"duplicate region id '{region.id}'")
        regions[region.id] = region
    packs = tuple(_parse_base_pack(raw, regions) for raw in data.get("base_packs", []))
    if len({p.id for p in packs}) != len(packs):
        raise ConfigError("duplicate base pack id")
    return Config(
        schema_version=version,
        hd_max_zoom=data.get("hd_max_zoom", 13),
        base_packs=packs,
        regions=tuple(regions.values()),
        curvature=_parse_curvature(data.get("curvature")),
    )
