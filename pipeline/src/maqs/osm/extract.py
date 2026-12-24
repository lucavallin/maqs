"""Geofabrik input and the per-region osmium cuts every data layer reads.

A region names one extract or several, which are merged into one file in the region's cache.
An extract is downloaded once and reused, --force included. To refresh it, delete it and
rebuild with --force, because the merged file and the cuts made from it (including
`.cache/geofabrik/<extract>-hiking.osm.pbf`) are cached by name; `--force --layers
trails,places,curvature,boundaries` does that without asking VersaTiles for the tile layers again.
Hiking relations are completed across the clip boundary with osmium's smart strategy, so
a relation that crosses a region border keeps all its member ways (ADR 0006).
"""

from __future__ import annotations

import itertools
import json
import logging
import math
import os
import tempfile
from collections import defaultdict
from collections.abc import Iterable, Sequence
from pathlib import Path
from typing import Any

from maqs import tools
from maqs.cache import FetchError, download, md5_of, parse_md5_sidecar
from maqs.context import BuildContext
from maqs.steps.tiles import format_bbox

log = logging.getLogger(__name__)

GEOFABRIK_BASE = "https://download.geofabrik.de"

# refuse_overlaps looks along one line of latitude every 0.001 degrees (about 110 m), and calls it
# an overlap from 0.000001 degrees of longitude (about 8 cm) on: a shared border, computed from both
# sides, differs by far less.
SCAN_STEP_DEG = 0.001
OVERLAP_MIN_DEG = 1e-6


def extract_name(extract: str) -> str:
    """A Geofabrik extract id as a file-name stem: outer slashes dropped, inner ones made dashes."""
    return extract.strip("/").replace("/", "-")


def region_extract_ids(ctx: BuildContext) -> tuple[str, ...]:
    """The region's `osm.geofabrik` extract ids; FetchError when it has none."""
    region = ctx.require_region()
    if not region.extracts:
        raise FetchError(
            f"region '{region.id}' has no osm.geofabrik extract; the data layers need one"
        )
    return region.extracts


def _osmium() -> str:
    return str(tools.find_tool("osmium"))


def fetch_extract(cache: Path, extract: str) -> Path:
    """Download `<extract>-latest.osm.pbf` into the cache, md5-verified; reuse when cached."""
    dest = cache / "geofabrik" / f"{extract_name(extract)}-latest.osm.pbf"
    if dest.exists():
        return dest
    dest.parent.mkdir(parents=True, exist_ok=True)
    url = f"{GEOFABRIK_BASE}/{extract}-latest.osm.pbf"
    md5_file = dest.with_suffix(dest.suffix + ".md5")
    download(f"{url}.md5", md5_file)
    expected = parse_md5_sidecar(md5_file.read_text(encoding="utf-8"))
    tmp = dest.with_suffix(dest.suffix + ".unverified")
    download(url, tmp)
    actual = md5_of(tmp)
    if actual != expected:
        tmp.unlink(missing_ok=True)
        md5_file.unlink(missing_ok=True)
        raise FetchError(f"md5 mismatch for {url}: expected {expected}, got {actual}")
    tmp.replace(dest)
    return dest


def geofabrik_pbf(ctx: BuildContext) -> Path:
    """The region's OSM source, each extract downloaded and MD5-checked on first use.

    One extract is the download itself, in the shared cache. Several are merged into
    `<cache>/<region>/source.osm.pbf`; --force merges them again. That file and the cuts made from
    the source are cached by name, so rebuild with --force after changing the region's
    `osm.geofabrik`.
    """
    extract_ids = region_extract_ids(ctx)
    if len(extract_ids) == 1:
        return fetch_extract(ctx.cache, extract_ids[0])
    dst = ctx.cache / ctx.require_region().id / "source.osm.pbf"
    if dst.exists() and not ctx.force:
        return dst
    sources = [fetch_extract(ctx.cache, extract_id) for extract_id in extract_ids]
    timestamp = _shared_timestamp(ctx, dict(zip(extract_ids, sources, strict=True)))
    # osmium merge drops its inputs' headers, and the data layers' osm_timestamp is read from here.
    header = [f"--output-header=osmosis_replication_timestamp={timestamp}"] if timestamp else []
    _run_into([_osmium(), "merge", *header, *map(str, sources)], dst)
    return dst


def _shared_timestamp(ctx: BuildContext, sources: dict[str, Path]) -> str | None:
    """The replication timestamp every extract carries; FetchError when they differ.

    osmium merge keeps every version of an object, so a road on the border of two extracts cut
    at different times would come out twice.
    """
    timestamps = {extract_id: osm_timestamp(pbf) for extract_id, pbf in sources.items()}
    if len(set(timestamps.values())) > 1:
        dates = ", ".join(f"{e} ({t or 'no date'})" for e, t in timestamps.items())
        raise FetchError(
            f"region '{ctx.label}' needs extracts of one date, got {dates}; delete them from"
            f" {ctx.cache / 'geofabrik'} and rebuild with --force to download them together"
        )
    return next(iter(timestamps.values()))


def _run_into(argv: Sequence[str], dst: Path) -> list[str]:
    """Run an osmium command with `-o <partial file> --overwrite` appended, rename the partial file
    to `dst` and return the command as run.

    Callers reuse whatever exists at `dst`, so an interrupted or failed run must never leave a
    truncated file there. The partial file sits next to `dst` under a name of its own,
    `<name>.<random>.tmp.osm.pbf`, so two builds sharing one cache never write into each other's,
    and it keeps the `.osm.pbf` suffix, from which osmium picks the output format.
    """
    dst.parent.mkdir(parents=True, exist_ok=True)
    stem = dst.name.removesuffix(".osm.pbf")
    fd, name = tempfile.mkstemp(dir=dst.parent, prefix=f"{stem}.", suffix=".tmp.osm.pbf")
    os.close(fd)
    tmp = Path(name)
    command = [*argv, "-o", str(tmp), "--overwrite"]
    try:
        tools.run(command)
        tmp.replace(dst)
    finally:
        tmp.unlink(missing_ok=True)
    return command


def tags_filter(src: Path, dst: Path, expressions: Sequence[str]) -> list[str]:
    """`osmium tags-filter` of `src` into `dst`, never half-written; returns the command run."""
    return _run_into([_osmium(), "tags-filter", str(src), *expressions], dst)


def hiking_pbf(ctx: BuildContext) -> Path:
    """The uncut source's `route=hiking` relations with their members, cached beside it."""
    src = geofabrik_pbf(ctx)
    stem = src.name.removesuffix(".osm.pbf").removesuffix("-latest")
    dst = src.with_name(f"{stem}-hiking.osm.pbf")
    if dst.exists() and not ctx.force:
        return dst
    tags_filter(src, dst, ["r/route=hiking"])
    return dst


def _rings(feature: dict[str, Any]) -> list[tuple[list[list[float]], bool]]:
    geometry = feature.get("geometry") or {}
    kind = geometry.get("type")
    polygons: list[list[list[list[float]]]]
    if kind == "Polygon":
        polygons = [geometry["coordinates"]]
    elif kind == "MultiPolygon":
        polygons = geometry["coordinates"]
    else:
        return []
    return [(ring, i > 0) for polygon in polygons for i, ring in enumerate(polygon)]


def write_poly(features: Iterable[dict[str, Any]], path: Path, name: str) -> int:
    """Write an Osmosis .poly: one section per ring, '!' marks inner rings; returns the count."""
    lines = [name]
    count = 0
    for feature in features:
        for ring, inner in _rings(feature):
            count += 1
            lines.append(f"{'!' if inner else ''}ring{count}")
            lines.extend(f"   {lon!r} {lat!r}" for lon, lat in ring)
            lines.append("END")
    if count == 0:
        raise FetchError(f"{path}: the admin relations produced no polygon rings")
    lines.append("END")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return count


def read_poly(path: Path) -> list[tuple[list[tuple[float, float]], bool]]:
    """The rings of a .poly that `write_poly` wrote, each with whether it is an inner one."""
    rings: list[tuple[list[tuple[float, float]], bool]] = []
    ring: list[tuple[float, float]] = []
    for line in path.read_text(encoding="utf-8").splitlines()[1:]:
        if line.startswith(" "):
            lon, lat = line.split()
            ring.append((float(lon), float(lat)))
        elif line != "END":
            ring = []
            rings.append((ring, line.startswith("!")))
    return rings


def refuse_missing(features: Iterable[dict[str, Any]], admin: Sequence[int], region: str) -> None:
    """FetchError naming the `admin` relations that have no area among osmium export's `features`.

    Export leaves out a relation whose outline does not close, without an error. Beside other
    relations, that part of the region would be gone from the clip.
    """
    areas = {feature["properties"]["@id"] for feature in features if _rings(feature)}
    missing = [str(relation) for relation in admin if relation not in areas]
    if missing:
        raise FetchError(
            f"{region}: clip.admin {', '.join(missing)} produced no polygon rings: the extract"
            " lacks the relation or one of its border ways, or the outline is open in"
            " OpenStreetMap"
        )


def refuse_overlaps(features: Sequence[dict[str, Any]]) -> None:
    """FetchError naming two relations whose areas overlap, by the `@id` osmium export gives each.

    All rings of a clip go into one .poly file, and osmium extract takes a point inside two of them
    for one outside: where two relations overlap, the region would lose its data without an error.
    A shared border is no overlap, and neither is a relation that fills another one's hole.

    Along a line of latitude, a relation's rings are crossed on the way into its area and on the way
    out, in turn, so its sorted crossings pair up into the stretches inside it. Two relations
    overlap where their stretches do. An overlap that falls between two lines is not seen.
    """
    if len(features) < 2:
        return
    crossings: dict[int, dict[int, list[float]]] = defaultdict(lambda: defaultdict(list))
    for feature in features:
        relation = feature["properties"]["@id"]
        for ring, _ in _rings(feature):
            for (lon1, lat1), (lon2, lat2) in itertools.pairwise(ring):
                rows = sorted((math.ceil(lat1 / SCAN_STEP_DEG), math.ceil(lat2 / SCAN_STEP_DEG)))
                for row in range(*rows):
                    share = (row * SCAN_STEP_DEG - lat1) / (lat2 - lat1)
                    crossings[row][relation].append(lon1 + share * (lon2 - lon1))
    for row, by_relation in crossings.items():
        stretches: list[tuple[float, float, int]] = []
        for relation, unsorted in by_relation.items():
            lons = sorted(unsorted)
            stretches += [(w, e, relation) for w, e in zip(lons[::2], lons[1::2], strict=True)]
        stretches.sort()
        for (_, end, one), (start, _, other) in itertools.pairwise(stretches):
            if one != other and start < end - OVERLAP_MIN_DEG:
                first, second = sorted((one, other))
                raise FetchError(
                    f"clip.admin relations {first} and {second} overlap near"
                    f" {row * SCAN_STEP_DEG:.3f}, {start:.3f} (lat, lon), and osmium would cut the"
                    " overlap out of the region; drop one of them"
                )


def clip_poly(ctx: BuildContext) -> Path | None:
    """The `.poly` clip from the region's `clip.admin` relations, cached; None without one."""
    region = ctx.require_region()
    admin = (region.clip or {}).get("admin")
    if not admin:
        return None
    poly = ctx.cache / region.id / "clip.poly"
    if poly.exists() and not ctx.force:
        return poly
    src = geofabrik_pbf(ctx)
    admin_pbf = poly.with_name("admin.osm.pbf")
    seq = poly.with_name("admin.geojsonseq")
    poly.parent.mkdir(parents=True, exist_ok=True)
    osmium = _osmium()
    member_missing = False
    try:
        ids = [f"r{i}" for i in admin]
        try:
            tools.run(
                [
                    osmium,
                    "getid",
                    "-r",
                    "-t",
                    str(src),
                    *ids,
                    "-o",
                    str(admin_pbf),
                    "-f",
                    "pbf",
                    "--overwrite",
                ]
            )
        except tools.ToolError as exc:
            # getid writes what it found and exits 1 without a word when the extract lacks a
            # relation or a member of one. Go on: export makes no area of an outline that misses a
            # way or a node, and refuse_missing names its relation. With every area there, what is
            # missing is a label node or a subarea, which the clip doesn't use.
            if exc.returncode != 1 or exc.stderr_tail.strip():
                raise
            member_missing = True
        tools.run(
            [
                osmium,
                "export",
                str(admin_pbf),
                "-f",
                "geojsonseq",
                "--geometry-types=polygon",
                "--attributes=id",
                "-o",
                str(seq),
                "--overwrite",
            ]
        )
        features = [
            json.loads(line.lstrip("\x1e"))
            for line in seq.read_text(encoding="utf-8").splitlines()
            if line.strip("\x1e \n")
        ]
        refuse_missing(features, admin, region.id)
        if member_missing:
            log.warning(
                "%s: clip.admin %s: a member that isn't part of the outline is missing from the"
                " extract, such as a label or a subarea; every outline is complete, so the clip is"
                " too",
                region.id,
                ", ".join(map(str, admin)),
            )
        refuse_overlaps(features)
        write_poly(features, poly, region.id)
    finally:
        admin_pbf.unlink(missing_ok=True)
        seq.unlink(missing_ok=True)
    return poly


def _extent_args(ctx: BuildContext) -> list[str]:
    poly = clip_poly(ctx)
    if poly is not None:
        return ["--polygon", str(poly)]
    return ["--bbox", format_bbox(ctx.require_region().bbox)]


def _cut(ctx: BuildContext, src: Path, dst: Path, strategy: Sequence[str]) -> None:
    _run_into([_osmium(), "extract", *_extent_args(ctx), *strategy, str(src)], dst)


def region_pbf(ctx: BuildContext) -> Path:
    """The region's source cut to its clip, else its box, with complete ways.

    Cached as `<cache>/<region>/region.osm.pbf`; --force rebuilds it.
    """
    dst = ctx.cache / ctx.require_region().id / "region.osm.pbf"
    if dst.exists() and not ctx.force:
        return dst
    _cut(ctx, geofabrik_pbf(ctx), dst, ["-s", "complete_ways"])
    return dst


def region_hiking_pbf(ctx: BuildContext) -> Path:
    """The region's hiking relations, cut with osmium's smart strategy; cached as hiking.osm.pbf.

    A relation that crosses the region's border keeps all its member ways.
    """
    dst = ctx.cache / ctx.require_region().id / "hiking.osm.pbf"
    if dst.exists() and not ctx.force:
        return dst
    _cut(ctx, hiking_pbf(ctx), dst, ["-s", "smart", "-S", "types=route"])
    return dst


def filtered_region_pbf(ctx: BuildContext, name: str, expressions: Sequence[str]) -> Path:
    """The region cut narrowed by `osmium tags-filter`, cached as `<cache>/<region>/<name>.osm.pbf`.

    The cache key is the name alone: after changing the expressions, rebuild with --force.
    """
    dst = ctx.cache / ctx.require_region().id / f"{name}.osm.pbf"
    if dst.exists() and not ctx.force:
        return dst
    tags_filter(region_pbf(ctx), dst, expressions)
    return dst


def boundaries_pbf(ctx: BuildContext) -> Path:
    """The source's administrative relations and coastlines with their members, cached as
    `<cache>/<region>/boundaries.osm.pbf`; --force rebuilds it.

    From the uncut source: an area on the region's border keeps all its border ways.
    """
    dst = ctx.cache / ctx.require_region().id / "boundaries.osm.pbf"
    if dst.exists() and not ctx.force:
        return dst
    expressions = ["r/boundary=administrative", "w/natural=coastline"]
    tags_filter(geofabrik_pbf(ctx), dst, expressions)
    return dst


def places_pbf(ctx: BuildContext, expressions: Sequence[str]) -> Path:
    """The region's places input. With `places.extent: bbox` (ADR 0020): every extract it names,
    its own and the neighbours', tag-filtered, cut to the region's box and merged, so the places
    reach wherever the box's terrain does. osmium merge keeps one copy of a node two extracts
    share at the same version, and every version when they were cut at different times: the
    places step keeps the newest.
    Otherwise the region cut narrowed by the expressions, as every other layer reads it.

    Each step is cached in the region's directory by name, never in the shared Geofabrik cache: a
    change to the expressions needs --force, and a CI cache of the extracts never carries a
    filtered file built with old expressions.
    """
    region = ctx.require_region()
    if region.places_extent != "bbox":
        return filtered_region_pbf(ctx, "places", expressions)
    dst = ctx.cache / region.id / "places-box.osm.pbf"
    if dst.exists() and not ctx.force:
        return dst
    cuts: list[Path] = []
    for extract_id in (*region_extract_ids(ctx), *region.places_neighbours):
        name = extract_name(extract_id)
        filtered = ctx.cache / region.id / f"places-filtered-{name}.osm.pbf"
        if ctx.force or not filtered.exists():
            tags_filter(fetch_extract(ctx.cache, extract_id), filtered, expressions)
        cut = ctx.cache / region.id / f"places-{name}.osm.pbf"
        _run_into([_osmium(), "extract", "--bbox", format_bbox(region.bbox), str(filtered)], cut)
        cuts.append(cut)
    _run_into([_osmium(), "merge", *map(str, cuts)], dst)
    return dst


def osm_timestamp(pbf: Path) -> str | None:
    """The file's `osmosis_replication_timestamp` header, as osmium prints it; None without one."""
    header = "header.option.osmosis_replication_timestamp"
    result = tools.run([_osmium(), "fileinfo", "-g", header, str(pbf)])
    value = (result.stdout or "").strip()
    return value or None
