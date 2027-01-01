"""Assemble manifest.json from the per-region build reports (docs/data-format.md)."""

from __future__ import annotations

import copy
import json
import logging
import re
from collections.abc import Collection, Iterator, Mapping, Sequence
from datetime import UTC, datetime
from pathlib import Path

from maqs.config import BasePack, Config, Region
from maqs.context import BASE_TARGET
from maqs.layers import DETAIL_ROLE, STANDARD_LAYERS
from maqs.report import STAMP_FORMAT, report_path
from maqs.schemas import SchemaError, validate

log = logging.getLogger(__name__)

MANIFEST_VERSION = 1
SHORTBREAD_VERSION = "1.1"
REPO = "lucavallin/maqs"
CI_RELEASE = "data-ci"
RELEASE_TAG = re.compile(r"data-[0-9]{4}-(0[1-9]|1[0-2])")
VERSIONED_KEYS = frozenset({"layer", "layer_schema_version", "data_date"})
OVERLAY_LAYERS = frozenset({"trails", "places"})

# Display strings verbatim from DATA_LICENSE.md (a test keeps them in sync).
ATTRIBUTION: tuple[dict, ...] = (
    {
        "text": "© OpenStreetMap contributors",
        "licence": "ODbL 1.0",
        "url": "https://www.openstreetmap.org/copyright",
        "layers": ["basemap", "landcover", "trails", "places", "curvature", "boundaries"],
    },
    {
        "text": "ESA WorldCover 2021 (CC BY 4.0)",
        "licence": "CC BY 4.0",
        "url": "https://esa-worldcover.org/en/data-access",
        # The basemap keeps the credit while basemaps cut from `osm-landcover`, with WorldCover
        # inside, can still be installed (ADR 0021); on a newer basemap it over-credits, harmlessly.
        "layers": ["basemap", "landcover"],
    },
    {
        "text": "© Mapterhorn",
        "licence": "multiple open licences, listed at url",
        "url": "https://mapterhorn.com/attribution",
        "layers": ["terrain", "terrain-hd"],
    },
)


class ManifestError(ValueError):
    """The dist directory does not hold a complete, successful build."""


def asset_url(release: str, file: str) -> str:
    """The asset's download URL pinned to the `release` tag; a manifest never names `latest`."""
    return f"https://github.com/{REPO}/releases/download/{release}/{file}"


def _check_report_shape(report: object, label: str) -> dict:
    """The shape `report.py` writes, for the fields the manifest reads.

    Reports come from other jobs' artifacts, so a malformed one stops the release with a
    `ManifestError` rather than a traceback. The types of `bytes`, `sha256` and `data_date` are
    left to the manifest schema, checked before anything is written.
    """
    where = f"{label}: build-report.json"
    if not isinstance(report, dict):
        raise ManifestError(f"{where}: expected a JSON object")
    if not isinstance(report.get("region"), str):
        raise ManifestError(f"{where}: region must be a string")
    validation = report.get("validation")
    if not isinstance(validation, dict) or not isinstance(validation.get("ok"), bool):
        raise ManifestError(f"{where}: validation needs a boolean ok")
    failures = validation.get("failures", [])
    if not isinstance(failures, list) or not all(isinstance(f, str) for f in failures):
        raise ManifestError(f"{where}: validation.failures must be a list of strings")
    steps = report.get("steps")
    if not isinstance(steps, list):
        raise ManifestError(f"{where}: steps must be a list")
    for i, step in enumerate(steps):
        if not (
            isinstance(step, dict)
            and isinstance(step.get("name"), str)
            and isinstance(step.get("status"), str)
            and isinstance(step.get("outputs"), list)
        ):
            raise ManifestError(
                f"{where}: steps[{i}] needs a string name and status and a list of outputs"
            )
        for j, output in enumerate(step["outputs"]):
            if not isinstance(output, dict):
                raise ManifestError(f"{where}: steps[{i}].outputs[{j}] must be an object")
            if not output.keys() >= VERSIONED_KEYS:
                raise ManifestError(f"{where} predates the versioned outputs; rebuild with --force")
            version = output["layer_schema_version"]
            if not (
                isinstance(output.get("file"), str)
                and isinstance(output["layer"], str)
                and isinstance(version, int)
                and not isinstance(version, bool)
                and output.keys() >= {"bytes", "sha256"}
            ):
                raise ManifestError(
                    f"{where}: steps[{i}].outputs[{j}] needs a string file and layer, an integer"
                    " layer_schema_version, bytes and sha256"
                )
    return report


def read_report(dist: Path, label: str) -> dict:
    """The build report in `dist/<label>/`; ManifestError unless it is a passing build of `label`.

    It must parse, have the shape `report.py` writes, name `label` as its region, have passed
    validation and list only files named `<label>-…`.
    """
    path = report_path(dist / label)
    if not path.exists():
        raise ManifestError(f"{label}: build-report.json not found")
    try:
        loaded = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise ManifestError(f"{label}: build-report.json: {exc}") from exc
    report = _check_report_shape(loaded, label)
    if report["region"] != label:
        raise ManifestError(f"{label}: build-report.json belongs to '{report['region']}'")
    if not report["validation"]["ok"]:
        failures = "; ".join(report["validation"].get("failures", [])) or "unknown"
        raise ManifestError(f"{label}: build failed: {failures}")
    for step in report["steps"]:
        for output in step["outputs"]:
            if not output["file"].startswith(f"{label}-"):
                raise ManifestError(
                    f"{label}: output {output['file']} does not belong to this region"
                )
    return report


def entry_from_output(output: dict, release: str) -> dict:
    """The manifest's file entry for one report output, its URL pinned to `release`.

    A trails or places PMTiles file is marked `role: overlay` and a layer's finer part
    `role: detail`. A file with a build key keeps it for the next release's build to compare
    (`maqs.reuse`).
    """
    entry = {
        "layer_schema_version": output["layer_schema_version"],
        "file": output["file"],
        "url": asset_url(release, output["file"]),
        "bytes": output["bytes"],
        "sha256": output["sha256"],
        "data_date": output["data_date"],
        "osm_timestamp": output.get("source_data_date"),
    }
    if output["layer"] in OVERLAY_LAYERS and output["file"].endswith(".pmtiles"):
        entry["role"] = "overlay"
    elif f"-{output['layer']}-{DETAIL_ROLE}.v" in output["file"]:
        entry["role"] = DETAIL_ROLE
    if output.get("build_key") is not None:
        entry["build_key"] = output["build_key"]
    return entry


def _sort_entries(entries: list[dict]) -> list[dict]:
    return sorted(entries, key=lambda e: (-e["layer_schema_version"], "role" in e))


def _region_layers(report: dict, release: str, *, required: Sequence[str]) -> dict[str, list[dict]]:
    label = report["region"]
    layers: dict[str, list[dict]] = {}
    for step in report["steps"]:
        if step["status"] == "failed":
            continue
        for output in step["outputs"]:
            layers.setdefault(output["layer"], []).append(entry_from_output(output, release))
    for name in required:
        if not layers.get(name):
            raise ManifestError(f"{label}: layer {name} missing")
    return {name: _sort_entries(entries) for name, entries in layers.items()}


def _region_doc(region: Region, report: dict, release: str) -> dict:
    return {
        "id": region.id,
        "name": {"it": region.name["it"], "en": region.name["en"]},
        "bbox": list(region.bbox),
        "layers": _region_layers(report, release, required=STANDARD_LAYERS),
    }


def _base_report(config: Config, dist: Path) -> dict | None:
    """The base-pack report, or None when no base pack is configured."""
    if not config.base_packs:
        return None
    if not report_path(dist / BASE_TARGET).exists():
        needed = ", ".join(f"base-{pack.id}" for pack in config.base_packs)
        raise ManifestError(f"{BASE_TARGET}: build-report.json not found (needed for {needed})")
    return read_report(dist, BASE_TARGET)


def _base_docs(config: Config, report: dict | None, release: str) -> list[dict]:
    if report is None:
        return []
    by_step = {step["name"]: step for step in report["steps"]}
    docs = []
    for pack in config.base_packs:
        step = by_step.get(f"base-{pack.id}")
        if step is None or step["status"] == "failed" or not step["outputs"]:
            raise ManifestError(f"base-{pack.id}: not built")
        for output in step["outputs"]:
            if output["layer"] != "basemap":
                raise ManifestError(f"base-{pack.id}: unexpected layer {output['layer']}")
            if not output["file"].startswith(f"base-{pack.id}-"):
                raise ManifestError(
                    f"base-{pack.id}: output {output['file']} does not belong to this base pack"
                )
        entries = _sort_entries([entry_from_output(o, release) for o in step["outputs"]])
        docs.append(_base_doc(pack, entries))
    return docs


def _base_doc(pack: BasePack, entries: list[dict]) -> dict:
    return {
        "id": pack.id,
        "regions": list(pack.regions),
        "max_zoom": pack.max_zoom,
        "layers": {"basemap": entries},
    }


def iter_entries(manifest: dict) -> Iterator[tuple[str, dict]]:
    """Every file entry of every region and base pack, as (dist label, entry).

    The dist label is the directory under dist/ that holds the entry's file: the region's id, or
    BASE_TARGET for every base pack. Every layer is walked, a base pack's too, so a layer added to
    the format is listed without a change here.
    """
    docs = [(r["id"], r) for r in manifest["regions"]]
    docs += [(BASE_TARGET, b) for b in manifest["base"]]
    for label, doc in docs:
        for entries in doc["layers"].values():
            for entry in entries:
                yield label, entry


def _entry_count(manifest: dict) -> int:
    return sum(1 for _ in iter_entries(manifest))


def url_tag(url: str) -> str:
    """The release tag an asset URL names: the path segment after `/releases/download/`."""
    return url.partition("/releases/download/")[2].partition("/")[0]


def carry_over(
    current: dict, previous: dict, damaged: Mapping[str, Collection[str]] | None = None
) -> dict:
    """Append each region's lower-version entries from its last build, so old clients keep a file.

    Only the files of the last build are carried, the highest version the previous manifest has for
    the layer. The lower ones beside them were carried by that build and are dropped, so the window
    ends with a region's second build after a bump. A second build in the same release keeps every
    lower entry. Carried entries are copied unchanged, so their URLs name the release that holds
    them. A region this run didn't build has nothing below its own entries.

    A version with a file in `damaged`, the previous manifest's files by dist label that are not on
    their release any more (`release.damaged_files`), is not carried: no client could install it,
    and there is nothing left to build it with.
    """
    lost = damaged or {}
    merged = copy.deepcopy(current)
    prev_regions = {r["id"]: r for r in previous.get("regions", [])}
    prev_base = {b["id"]: b for b in previous.get("base", [])}
    for label, doc, prev in [(r["id"], r, prev_regions.get(r["id"])) for r in merged["regions"]] + [
        (BASE_TARGET, b, prev_base.get(b["id"])) for b in merged["base"]
    ]:
        if prev is None:
            continue
        for layer, entries in doc["layers"].items():
            floor = min(e["layer_schema_version"] for e in entries)
            before = prev["layers"].get(layer, [])
            last = max((e["layer_schema_version"] for e in before), default=0)
            again = any(
                e["layer_schema_version"] == last and url_tag(e["url"]) == current["release"]
                for e in before
            )
            broken = {e["layer_schema_version"] for e in before if e["file"] in lost.get(label, ())}
            older = [
                e
                for e in before
                if e["layer_schema_version"] < floor
                and e["layer_schema_version"] not in broken
                and (again or e["layer_schema_version"] == last)
            ]
            doc["layers"][layer] = _sort_entries(entries + copy.deepcopy(older))
    return merged


def _check_previous(previous: dict, release: str) -> None:
    """The previous manifest passes the schema and, for a dated release, is not a later one."""
    try:
        validate(previous, "manifest")
    except SchemaError as exc:
        raise ManifestError(f"previous manifest: {exc.path}: {exc.message}") from exc
    earlier = previous["release"]
    if release != CI_RELEASE and (earlier == CI_RELEASE or earlier > release):
        raise ManifestError(
            f"previous manifest {earlier} is not a dated release at or before {release}"
        )


def _check_entry_urls(manifest: dict) -> None:
    """What the schema cannot tie together, on every entry, carried ones included.

    Its own walk rather than iter_entries: a message names a base pack `base-<id>`, which the
    shared dist label does not.
    """
    dated = manifest["release"] != CI_RELEASE
    docs = [(r["id"], r) for r in manifest["regions"]]
    docs += [(f"base-{b['id']}", b) for b in manifest["base"]]
    for label, doc in docs:
        for layer, entries in doc["layers"].items():
            for e in entries:
                if e["url"].rsplit("/", 1)[1] != e["file"]:
                    raise ManifestError(
                        f"{label}: {layer}: url {e['url']} does not name {e['file']}"
                    )
                if dated and url_tag(e["url"]) == CI_RELEASE:
                    raise ManifestError(f"{label}: {layer}: {e['file']} points at {CI_RELEASE}")


def _check_created_at(stamp: str, reports: dict[str, dict]) -> None:
    """A manifest is never older than the newest build report it lists."""
    built: list[tuple[datetime, str]] = []
    for label, report in reports.items():
        try:
            built.append((datetime.strptime(report["built_at"], STAMP_FORMAT), label))
        except (KeyError, TypeError, ValueError) as exc:
            raise ManifestError(f"{label}: build-report.json has no valid built_at") from exc
    newest, label = max(built)
    if datetime.strptime(stamp, STAMP_FORMAT) < newest:
        raise ManifestError(
            f"created_at {stamp} is older than {label}'s build report"
            f" ({newest.strftime(STAMP_FORMAT)})"
        )


def build_manifest(
    config: Config,
    dist: Path,
    release: str,
    *,
    regions: Sequence[str] | None = None,
    previous: dict | None = None,
    damaged: Mapping[str, Collection[str]] | None = None,
    now: datetime | None = None,
) -> dict:
    """The manifest of `release` from the build reports in `dist`, checked before it is returned.

    `regions` limits it to those ids, fixtures allowed (the `data-ci` manifest); otherwise it lists
    every non-fixture region. Each region built needs every standard layer and each configured base
    pack a built `base-<id>` step. `previous` must pass the schema and, for a dated release, be a
    dated release no later than this one. A region without a directory in `dist` wasn't built by
    this run and is taken from it as it stands, name, box and files, whose URLs name the releases
    that hold them. For the others the entries `carry_over` picks from it are appended, so old
    clients keep a file to read. A region that is in neither has never been published and is left
    out, with a warning, so that one that can't be built doesn't hold up the others; without
    `previous` it is an error. `damaged` names the files of `previous` that are not on their
    releases any more, by dist label (`release.damaged_files`): a region with one can't be taken
    from it and has to be built.

    Raises ManifestError for an unknown region id, a region not built that is damaged or, without
    `previous`, at all, a missing, malformed, failed or foreign report, a `previous` that fails
    those checks, a `created_at` older than a report, or an entry whose URL does not name its file
    or, in a dated release, points at `data-ci`; SchemaError when the result fails the schema;
    ValueError when `now` (default: the clock) is naive.
    """
    moment = now or datetime.now(UTC)
    if moment.tzinfo is None:
        raise ValueError("now must be timezone-aware")
    stamp = moment.astimezone(UTC).strftime(STAMP_FORMAT)
    if previous is not None:
        _check_previous(previous, release)
    if regions is None:
        ids = config.region_ids(include_fixtures=False)
    else:
        known = config.region_ids(include_fixtures=True)
        for rid in regions:
            if rid not in known:
                raise ManifestError(f"unknown region '{rid}'")
        ids = [rid for rid in known if rid in regions]
    published = {r["id"]: r for r in previous["regions"]} if previous else {}
    kept = [rid for rid in ids if rid in published and not (dist / rid).exists()]
    for rid in kept:
        if damaged and rid in damaged:
            raise ManifestError(
                f"{rid}: {', '.join(damaged[rid])}: not on the release as the previous manifest"
                " names it; the region has to be built again"
            )
    if previous is not None:
        for rid in [r for r in ids if r not in published and not (dist / r).exists()]:
            log.warning("%s: no release has it and this run did not build it; left out", rid)
            ids.remove(rid)
    reports = {rid: read_report(dist, rid) for rid in ids if rid not in kept}
    base = _base_report(config, dist)
    _check_created_at(stamp, reports if base is None else {**reports, BASE_TARGET: base})
    region_docs = [
        copy.deepcopy(published[rid])
        if rid in kept
        else _region_doc(config.region(rid), reports[rid], release)
        for rid in ids
    ]
    manifest = {
        "manifest_version": MANIFEST_VERSION,
        "created_at": stamp,
        "release": release,
        "shortbread_version": SHORTBREAD_VERSION,
        "attribution": copy.deepcopy(list(ATTRIBUTION)),
        "regions": region_docs,
        "base": _base_docs(config, base, release),
    }
    log.info("built %d regions, kept %d from the previous manifest", len(reports), len(kept))
    if previous is not None:
        built = _entry_count(manifest)
        manifest = carry_over(manifest, previous, damaged)
        carried = _entry_count(manifest) - built
        log.info("carried %d entries from %s", carried, previous["release"])
    validate(manifest, "manifest")
    _check_entry_urls(manifest)
    return manifest


def write_manifest(path: Path, manifest: dict) -> None:
    """Write indented UTF-8 JSON through a temp file and a rename: no reader sees half of it."""
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    text = json.dumps(manifest, indent=2, ensure_ascii=False, allow_nan=False)
    tmp.write_text(text + "\n", encoding="utf-8")
    tmp.replace(path)
