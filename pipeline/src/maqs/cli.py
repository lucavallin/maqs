"""Command-line entry point: build, regions, fetch, propose, check-tools, check-config,
manifest, previous-manifest, release-check, release-uploads."""

from __future__ import annotations

import json
import logging
from collections.abc import Collection, Iterable
from pathlib import Path

import click

from maqs.build import LAYER_STEPS, BuildTargetError, resolve_targets, run_build
from maqs.config import DEFAULT_CONFIG_PATH, Config, ConfigError, load_config
from maqs.credits import CreditsError, credits_section
from maqs.layers import LAYER_ORDER, STANDARD_LAYERS
from maqs.manifest import CI_RELEASE, RELEASE_TAG, ManifestError, build_manifest, write_manifest
from maqs.osm import extract
from maqs.pmtiles_header import PMTilesError
from maqs.propose import ProposeError, propose_from_cache
from maqs.release import (
    ReleaseError,
    ReleaseStateError,
    carried_count,
    choose_previous,
    damaged_files,
    local_assets,
    plan_uploads,
    release_notes,
)
from maqs.schedule import due_regions
from maqs.schemas import SchemaError, validate
from maqs.steps.base import StepResult
from maqs.tools import ToolError, ToolMissing, check_tools

# Every layer the manifest requires of a region; terrain-hd is opt-in.
DEFAULT_LAYERS: tuple[str, ...] = STANDARD_LAYERS
LOG_FORMAT = "%(levelname)s %(name)s: %(message)s"


class _ClickStderrHandler(logging.Handler):
    """Writes log records to whatever stderr is current when the record is emitted.

    A plain StreamHandler binds the stream once; under click's CliRunner that stream is
    replaced per invocation, so a bound handler would write to a dead stream afterwards.
    """

    def emit(self, record: logging.LogRecord) -> None:
        try:
            click.echo(self.format(record), err=True)
        except Exception:  # a logging handler reports its own failures, never raises
            self.handleError(record)


def _configure_logging(verbose: bool) -> None:
    logger = logging.getLogger("maqs")
    logger.setLevel(logging.DEBUG if verbose else logging.INFO)
    if not any(isinstance(h, _ClickStderrHandler) for h in logger.handlers):
        handler = _ClickStderrHandler()
        handler.setFormatter(logging.Formatter(LOG_FORMAT))
        logger.addHandler(handler)


def _find_config(explicit: Path | None) -> Path:
    if explicit:
        return explicit
    here = Path.cwd().resolve()
    for candidate in (here, *here.parents):
        path = candidate / DEFAULT_CONFIG_PATH
        if path.exists():
            return path
    raise click.ClickException(
        f"{DEFAULT_CONFIG_PATH} not found in {here} or any parent; pass --config"
    )


@click.group()
@click.version_option(package_name="maqs")
@click.option(
    "--config",
    "config_path",
    type=click.Path(path_type=Path, exists=True, dir_okay=False),
    default=None,
    help="Path to regions.yaml.",
)
@click.option("-v", "--verbose", is_flag=True, help="Debug logging.")
@click.pass_context
def main(ctx: click.Context, config_path: Path | None, verbose: bool) -> None:
    """Build and inspect maqs data packs."""
    _configure_logging(verbose)
    ctx.obj = {"config_path": config_path}


def _config_path(ctx: click.Context) -> Path:
    return _find_config(ctx.obj["config_path"]).resolve()


def _load(config_path: Path) -> Config:
    try:
        return load_config(config_path)
    except ConfigError as exc:
        raise click.ClickException(f"invalid configuration: {exc}") from exc


def _repo_root(config_path: Path) -> Path:
    """The parent of the `config/` directory holding regions.yaml; defaults live under it."""
    return config_path.parent.parent


def _join(values: Iterable[object]) -> str:
    return ",".join(str(v) for v in values)


def _regions_json(cfg: Config, previous: dict | None, damaged: Collection[str]) -> dict:
    """The machine-readable region list the release workflow builds its matrix from.

    `due`: the next scheduled run builds it (`maqs.schedule`). `needed`: every run that publishes
    does, because the next manifest can't take it from `previous`, whose files of it are `damaged`
    or which isn't there. `new`: `previous` doesn't have it, so a release can go out without it.
    A fixture is none of them.
    """
    ids = cfg.region_ids(include_fixtures=False)
    due = due_regions(ids, previous, damaged)
    published = {r["id"] for r in previous["regions"]} if previous else set()
    return {
        "regions": [
            {
                "id": r.id,
                "fixture": r.fixture,
                "name": {"it": r.name["it"], "en": r.name["en"]},
                "bbox": list(r.bbox),
                "extracts": [*r.extracts, *r.places_neighbours],
                "due": r.id in due,
                "needed": r.id in ids and (previous is None or r.id in damaged),
                "new": r.id in ids and previous is not None and r.id not in published,
            }
            for r in cfg.regions
        ],
        "base_packs": [
            {"id": p.id, "regions": list(p.regions), "max_zoom": p.max_zoom} for p in cfg.base_packs
        ],
        "geofabrik_extracts": cfg.geofabrik_extracts(),
    }


@main.command()
@click.option("--json", "as_json", is_flag=True, help="Machine-readable output for the workflows.")
@click.option(
    "--previous",
    type=click.Path(path_type=Path, exists=True, dir_okay=False),
    default=None,
    help="The latest published manifest, for --json to say which regions are due.",
)
@click.option(
    "--releases",
    "releases_file",
    type=click.Path(path_type=Path, exists=True, dir_okay=False),
    default=None,
    help="With --previous: the repository's releases as `maqs previous-manifest` takes them. A"
    " region whose published files are not the ones the manifest names is due as well.",
)
@click.pass_context
def regions(
    ctx: click.Context, as_json: bool, previous: Path | None, releases_file: Path | None
) -> None:
    """List configured regions, their OSM extracts, and the base packs."""
    cfg = _load(_config_path(ctx))
    if as_json:
        manifest = previous and _load_document(previous, "manifest", label=f"--previous {previous}")
        damaged = _damaged_files(manifest, releases_file) if manifest else {}
        for label, files in damaged.items():
            names = ", ".join(files)
            click.echo(f"::warning::{label}: {names}: not as the manifest names it", err=True)
        click.echo(json.dumps(_regions_json(cfg, manifest, damaged), ensure_ascii=False))
        return
    for r in cfg.regions:
        flag = " (fixture)" if r.fixture else ""
        click.echo(
            f"{r.id}{flag}: {r.name['en']} / {r.name['it']}  bbox={_join(r.bbox)}"
            f"  osm={_join(r.extracts) or '-'}"
        )
    for p in cfg.base_packs:
        click.echo(
            f"base-{p.id}: regions={_join(p.regions)} max_zoom={p.max_zoom}"
            f" bbox={_join(cfg.base_pack_bbox(p))}"
        )
    click.echo(f"geofabrik extracts: {', '.join(cfg.geofabrik_extracts()) or '-'}")


@main.command()
@click.option(
    "--extract",
    "extract_id",
    required=True,
    help="Geofabrik extract, e.g. europe/italy/nord-est.",
)
@click.option(
    "--cache",
    type=click.Path(path_type=Path),
    default=None,
    show_default=".cache/ under the repo root",
    help="Download cache; a given path is relative to the current directory.",
)
@click.pass_context
def fetch(ctx: click.Context, extract_id: str, cache: Path | None) -> None:
    """Download one Geofabrik extract into the cache (md5-verified); reuse it when present."""
    config_path = _config_path(ctx)
    known = _load(config_path).geofabrik_extracts()
    if extract_id not in known:
        raise click.UsageError(f"unknown extract '{extract_id}'; configured: {', '.join(known)}")
    if cache is None:
        cache = _repo_root(config_path) / ".cache"
    try:
        path = extract.fetch_extract(cache, extract_id)
    except extract.FetchError as exc:
        raise click.ClickException(str(exc)) from exc
    click.echo(f"ok: {path} ({path.stat().st_size} bytes)")


@main.command()
@click.option(
    "--extract",
    "extract_id",
    required=True,
    help="Geofabrik extract, e.g. europe/croatia; it need not be configured.",
)
@click.option(
    "--admin",
    multiple=True,
    type=click.IntRange(min=1),
    help="Border relation of a region that is only a part of the extract; may be repeated.",
)
@click.option(
    "--report",
    type=click.Path(path_type=Path, exists=True, dir_okay=False),
    default=None,
    help="The region's build-report.json, to write expect from its counts.",
)
@click.option(
    "--cache",
    type=click.Path(path_type=Path),
    default=None,
    show_default=".cache/ under the repo root",
    help="Download cache; a given path is relative to the current directory.",
)
@click.pass_context
def propose(
    ctx: click.Context,
    extract_id: str,
    admin: tuple[int, ...],
    report: Path | None,
    cache: Path | None,
) -> None:
    """Print a region's entry for regions.yaml, made from the extract's borders."""
    config_path = _config_path(ctx)
    cfg = _load(config_path)
    if cache is None:
        cache = _repo_root(config_path) / ".cache"
    try:
        entry = propose_from_cache(extract_id, cache, cfg, admin=admin, report=report)
    except (ProposeError, PMTilesError, extract.FetchError, ToolError, ToolMissing) as exc:
        raise click.ClickException(str(exc)) from exc
    click.echo(entry, nl=False)


def _checked_tool_versions() -> dict[str, str | None]:
    """Print every pinned tool's status; exit 1 unless all match their pins."""
    statuses = check_tools()
    for s in statuses:
        click.echo(f"{s.name:<11} pinned {s.pinned:<8} found {s.found or '-':<8} {s.note}")
    if not all(s.ok for s in statuses):
        raise click.ClickException("tool check failed; run pipeline/bootstrap.sh")
    return {s.name: s.found for s in statuses}


@main.command("check-tools")
def check_tools_command() -> None:
    """Verify the pinned external tools are installed at the pinned versions."""
    _checked_tool_versions()


def _parse_layers(raw: str | None) -> list[str]:
    """The requested layers in build order, duplicates removed; None means the defaults."""
    if raw is None:
        return list(DEFAULT_LAYERS)
    layers = [s.strip() for s in raw.split(",") if s.strip()]
    if not layers:
        raise click.UsageError("--layers must name at least one layer")
    for layer in layers:
        if layer not in LAYER_STEPS:
            raise click.UsageError(f"unknown layer '{layer}'; valid: {', '.join(LAYER_ORDER)}")
    return [layer for layer in LAYER_ORDER if layer in layers]


def _read_releases(path: Path) -> object:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise click.ClickException(f"{path}: {exc}") from exc


def _damaged_files(manifest: dict, releases_file: Path | None) -> dict[str, list[str]]:
    """`release.damaged_files` for a file of releases; without one nothing is known to be."""
    if releases_file is None:
        return {}
    try:
        return damaged_files(manifest, _read_releases(releases_file))
    except ReleaseStateError as exc:
        raise click.ClickException(f"{releases_file}: {exc}") from exc


def _reusable_manifest(path: Path | None) -> dict | None:
    """The manifest `maqs build` may take files from. Reuse only saves time, so one that is
    missing or fails the schema is a warning and None, where `maqs manifest` would refuse it."""
    if path is None:
        return None
    try:
        return _load_document(path, "manifest", label=f"--previous {path}")
    except click.ClickException as exc:
        click.echo(f"warning: {exc.message}; every file is built")
        return None


@main.command()
@click.option("--region", "target", required=True, help="A region id, 'all', or 'base'.")
@click.option(
    "--layers",
    default=",".join(DEFAULT_LAYERS),
    show_default=True,
    help=(
        f"Comma-separated layer names, built in this order: {', '.join(LAYER_ORDER)}."
        " terrain-hd is opt-in."
    ),
)
@click.option("--force", is_flag=True, help="Rebuild even when outputs exist.")
@click.option(
    "--dist",
    type=click.Path(path_type=Path),
    default=None,
    show_default="dist/ under the repo root",
    help="Output directory; a given path is relative to the current directory.",
)
@click.option(
    "--cache",
    type=click.Path(path_type=Path),
    default=None,
    show_default=".cache/ under the repo root",
    help="Download cache; a given path is relative to the current directory.",
)
@click.option(
    "--previous",
    type=click.Path(path_type=Path),
    default=None,
    help="The latest published manifest; its tile files whose source and settings have not changed"
    " are downloaded instead of built. One that cannot be read is a warning.",
)
@click.pass_context
def build(
    ctx: click.Context,
    target: str,
    layers: str,
    force: bool,
    dist: Path | None,
    cache: Path | None,
    previous: Path | None,
) -> None:
    """Build layers for a region (or all regions, or the base packs)."""
    config_path = _config_path(ctx)
    cfg = _load(config_path)
    if dist is None:
        dist = _repo_root(config_path) / "dist"
    if cache is None:
        cache = _repo_root(config_path) / ".cache"
    layer_names = _parse_layers(layers)
    try:  # resolved before the tools are checked, so a typo fails at once
        contexts = resolve_targets(
            cfg,
            target,
            dist=dist,
            cache=cache,
            force=force,
            previous=_reusable_manifest(previous),
        )
    except BuildTargetError as exc:
        raise click.UsageError(str(exc)) from exc
    versions = _checked_tool_versions()
    failed: list[str] = []
    for built in run_build(contexts, layers=layer_names, tool_versions=versions):
        for r in built.results:
            down = [a.message for a in r.anomalies if a.kind == "source_down"]
            detail = "".join(f" — {text}" for text in [r.error, *down] if text)
            click.echo(f"{built.label}: {r.name} {r.status} in {r.seconds:.1f}s{detail}")
            if down:
                click.echo(_source_down_warning(built.label, r), err=True)
        if built.warning:
            click.echo(f"warning: {built.warning}")
        if not built.report["validation"]["ok"]:
            failed.append(built.label)
    if failed:
        raise click.ClickException(f"build failed for: {', '.join(failed)} (see build-report.json)")
    click.echo("ok")


def _source_down_warning(region: str, result: StepResult) -> str:
    """The GitHub Actions warning for a step whose source was down: the build passes, so nothing
    else tells the maintainer. The reason stays in the log, because a tool's text can have several
    lines and a warning has one."""
    if result.status == "omitted":
        return (
            f"::warning::{region}: {result.name} was left out because its source is down. To add it"
            " once the source answers: gh workflow run build-maps.yml"
            f" -f region={region} -f publish=true"
        )
    return (
        f"::warning::{region}: {result.name} was taken from the last release because its source is"
        " down. The region's next build makes it again if something changed."
    )


def _load_document(
    path: Path,
    schema: str,
    *,
    label: str,
    error: type[click.ClickException] = click.ClickException,
) -> dict:
    """A JSON file that parses and passes `schema`; anything else raises `error`, its message
    starting with `label`. ClickException exits 1; check-config passes UsageError, exit 2."""
    try:
        doc = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise error(f"{label}: {exc}") from exc
    try:
        validate(doc, schema)
    except SchemaError as exc:
        raise error(f"{label}: {exc.path}: {exc.message}") from exc
    return doc


@main.command("check-config")
@click.option(
    "--manifest",
    "manifest_file",
    type=click.Path(path_type=Path, exists=True, dir_okay=False),
    default=None,
    help="Also validate this manifest.json against config/schemas/manifest.schema.json.",
)
@click.pass_context
def check_config(ctx: click.Context, manifest_file: Path | None) -> None:
    """Validate regions.yaml, config/sources.json, the credits of every published region and,
    optionally, a manifest."""
    config_path = _config_path(ctx)
    config = _load(config_path)
    click.echo(f"ok: {config_path.name}")
    documents = [(config_path.parent / "sources.json", "sources")]
    if manifest_file is not None:
        documents.append((manifest_file, "manifest"))
    for path, schema in documents:
        _load_document(path, schema, label=path.name, error=click.UsageError)
        click.echo(f"ok: {path.name}")
    # The release page prints them, and refuses a region without any; say so before its builds.
    try:
        credits_section([region.id for region in config.regions if not region.fixture])
    except CreditsError as exc:
        raise click.ClickException(str(exc)) from exc
    click.echo("ok: DATA_LICENSE.md")


@main.command()
@click.option(
    "--release",
    required=True,
    help="Release tag, data-YYYY-MM (data-ci with --regions).",
)
@click.option(
    "--dist",
    type=click.Path(path_type=Path),
    default=None,
    show_default="dist/ under the repo root",
)
@click.option(
    "--out",
    type=click.Path(path_type=Path),
    default=None,
    show_default="<dist>/manifest.json",
)
@click.option(
    "--previous",
    type=click.Path(path_type=Path, exists=True, dir_okay=False),
    default=None,
    help="The latest published manifest; the regions not in dist/ and the lower schema versions of"
    " those that are come from it.",
)
@click.option(
    "--releases",
    "releases_file",
    type=click.Path(path_type=Path, exists=True, dir_okay=False),
    default=None,
    help="With --previous: the repository's releases as `maqs previous-manifest` takes them. A"
    " region taken from the previous manifest must have its files there as it names them.",
)
@click.option(
    "--regions",
    "region_list",
    default=None,
    help="Comma-separated region ids; required with data-ci, refused for a data-YYYY-MM release.",
)
@click.pass_context
def manifest(
    ctx: click.Context,
    release: str,
    dist: Path | None,
    out: Path | None,
    previous: Path | None,
    releases_file: Path | None,
    region_list: str | None,
) -> None:
    """Assemble and validate manifest.json from every region's build report."""
    config_path = _config_path(ctx)
    cfg = _load(config_path)
    if release == CI_RELEASE:
        if region_list is None:
            raise click.UsageError(f"--release {CI_RELEASE} requires --regions")
    elif not RELEASE_TAG.fullmatch(release):
        raise click.UsageError(f"--release must look like data-YYYY-MM, got '{release}'")
    elif region_list is not None:
        raise click.UsageError("--regions is only valid with --release data-ci")
    region_ids = [r.strip() for r in region_list.split(",") if r.strip()] if region_list else None
    if region_list is not None and not region_ids:
        raise click.UsageError("--regions must name at least one region")
    if dist is None:
        dist = _repo_root(config_path) / "dist"
    if out is None:
        out = dist / "manifest.json"
    previous_doc = (
        None
        if previous is None
        else _load_document(previous, "manifest", label=f"--previous {previous}")
    )
    try:
        doc = build_manifest(
            cfg,
            dist,
            release,
            regions=region_ids,
            previous=previous_doc,
            damaged=_damaged_files(previous_doc, releases_file) if previous_doc else None,
        )
    except (ManifestError, SchemaError) as exc:
        raise click.ClickException(str(exc)) from exc
    write_manifest(out, doc)
    click.echo(f"wrote {out} ({len(doc['regions'])} regions, {len(doc['base'])} base packs)")


@main.command("previous-manifest")
@click.option(
    "--releases",
    "releases_file",
    type=click.Path(path_type=Path, exists=True, dir_okay=False),
    required=True,
    help="The JSON array of `gh api repos/<owner>/<repo>/releases --paginate | jq -s add`.",
)
@click.option("--release", required=True, help="This run's tag, data-YYYY-MM.")
def previous_manifest(releases_file: Path, release: str) -> None:
    """Print the data release whose manifest.json this run carries over from, or `none`.

    Warnings go to stderr as GitHub Actions `::warning::` lines; a release state the owner
    has to resolve exits 1.
    """
    if not RELEASE_TAG.fullmatch(release):
        raise click.UsageError(f"--release must look like data-YYYY-MM, got '{release}'")
    releases = _read_releases(releases_file)
    try:
        tag, warnings = choose_previous(releases, release)
    except ReleaseStateError as exc:
        raise click.ClickException(str(exc)) from exc
    for warning in warnings:
        click.echo(f"::warning::{warning}", err=True)
    click.echo(tag or "none")


@main.command("release-check")
@click.option(
    "--dist", type=click.Path(path_type=Path, exists=True, file_okay=False), required=True
)
@click.option(
    "--manifest",
    "manifest_file",
    type=click.Path(path_type=Path, exists=True, dir_okay=False),
    required=True,
)
@click.option(
    "--previous",
    type=click.Path(path_type=Path, exists=True, dir_okay=False),
    default=None,
    help="The manifest passed to `maqs manifest --previous`; files it already names under"
    " this release with the same sha256 need not be in dist and are not uploaded.",
)
@click.option(
    "--notes", type=click.Path(path_type=Path), default=None, help="Write the release notes here."
)
def release_check(
    dist: Path, manifest_file: Path, previous: Path | None, notes: Path | None
) -> None:
    """Assert every asset the manifest names for its release is in dist with the right bytes.

    Prints one `<label>/<file> <bytes>` line per file of this release in dist (relative to it),
    a total line, and how many entries were carried from earlier releases.
    """
    doc = _load_document(manifest_file, "manifest", label=str(manifest_file))
    previous_doc = (
        None if previous is None else _load_document(previous, "manifest", label=str(previous))
    )
    try:
        assets = local_assets(doc, dist, previous=previous_doc)
    except ReleaseError as exc:
        raise click.ClickException(str(exc)) from exc
    for asset in assets:
        click.echo(f"{asset.label}/{asset.file} {asset.bytes}")
    click.echo(f"total {len(assets)} assets, {sum(a.bytes for a in assets)} bytes")
    carried = carried_count(doc)
    click.echo(f"carried {carried} entries from earlier releases")
    if notes is not None:
        try:
            text = release_notes(doc, carried)
        except CreditsError as exc:
            raise click.ClickException(str(exc)) from exc
        notes.write_text(text, encoding="utf-8")
        click.echo(f"wrote {notes}")


@main.command("release-uploads")
@click.option(
    "--dist", type=click.Path(path_type=Path, exists=True, file_okay=False), required=True
)
@click.option(
    "--manifest",
    "manifest_file",
    type=click.Path(path_type=Path, exists=True, dir_okay=False),
    required=True,
)
@click.option(
    "--live",
    "live_file",
    type=click.Path(path_type=Path, exists=True, dir_okay=False),
    required=True,
    help="The JSON array of `gh api repos/<owner>/<repo>/releases/<id>/assets --paginate"
    " | jq -s add`, read just before the upload.",
)
def release_uploads(dist: Path, manifest_file: Path, live_file: Path) -> None:
    """Print which files of a checked release to upload, given the assets it has now.

    One line per file, `new`, `changed` or `unchanged` and its `<label>/<file>` path relative to
    dist, then the counts. `unchanged` files stay as they are on the release.
    """
    doc = _load_document(manifest_file, "manifest", label=str(manifest_file))
    try:
        live = json.loads(live_file.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise click.ClickException(f"{live_file}: {exc}") from exc
    try:
        plan = plan_uploads(doc, dist, live)
    except ReleaseStateError as exc:
        raise click.ClickException(f"{live_file}: {exc}") from exc
    except ReleaseError as exc:
        raise click.ClickException(str(exc)) from exc
    kinds = {"new": plan.new, "changed": plan.changed, "unchanged": plan.unchanged}
    for kind, paths in kinds.items():
        for path in paths:
            click.echo(f"{kind} {path}")
    click.echo("total " + ", ".join(f"{len(paths)} {kind}" for kind, paths in kinds.items()))
