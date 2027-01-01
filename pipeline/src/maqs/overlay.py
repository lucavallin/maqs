"""tippecanoe overlays: GeoJSONSeq in, gzip MVT PMTiles out."""

from __future__ import annotations

import json
from collections.abc import Iterable, Mapping, Sequence
from html import escape
from pathlib import Path

from maqs import tools
from maqs.context import BuildContext
from maqs.credits import CreditsError, credits_section
from maqs.manifest import ATTRIBUTION
from maqs.pmtiles_header import PMTilesError, read_header, read_metadata
from maqs.steps.base import StepError


def overlay_credits(ctx: BuildContext, layer: str) -> dict[str, str]:
    """The credits an overlay's metadata carries, so that a file passed on alone still has them:
    `attribution`, the layer's credits as the linked line map viewers show, and `credits`, what a
    release page prints for the region.

    A fixture region isn't in DATA_LICENSE.md's table; it takes the credits of the published regions
    its box lies in. StepError for a published region that is missing there.
    """
    region = ctx.require_region()
    held = [region.id]
    if region.fixture:
        held = [r.id for r in ctx.config.regions if not r.fixture and _holds(r.bbox, region.bbox)]
    try:
        text = credits_section(held)
    except CreditsError as exc:
        raise StepError(str(exc)) from exc
    shown = [
        f'<a href="{escape(credit["url"])}">{escape(credit["text"])}</a>'
        for credit in ATTRIBUTION
        if layer in credit["layers"]
    ]
    return {"attribution": " · ".join(shown), "credits": text}


def _holds(outer: Sequence[float], inner: Sequence[float]) -> bool:
    return (
        outer[0] <= inner[0]
        and outer[1] <= inner[1]
        and outer[2] >= inner[2]
        and outer[3] >= inner[3]
    )


def _tippecanoe_argv(
    src: Path,
    out: Path,
    layer: str,
    min_zoom: int,
    max_zoom: int,
    extra: Sequence[str] = (),
) -> list[str]:
    """The tippecanoe command; `extra` flags go before the input file."""
    return [
        str(tools.find_tool("tippecanoe")),
        "-o",
        str(out),
        "-f",
        "-q",
        "-l",
        layer,
        f"-Z{min_zoom}",
        f"-z{max_zoom}",
        *extra,
        str(src),
    ]


def _write_geojsonseq(features: Iterable[dict], path: Path) -> int:
    """Write one compact JSON feature per line; returns how many."""
    count = 0
    with path.open("w", encoding="utf-8") as f:
        for feature in features:
            f.write(json.dumps(feature, ensure_ascii=False, separators=(",", ":")) + "\n")
            count += 1
    return count


def _add_metadata(archive: Path, added: Mapping[str, str]) -> None:
    """Add keys to the metadata tippecanoe wrote. Its own --attribution would do for one of them,
    but repeats the text in `generator_options`. StepError for metadata the apps may not read."""
    try:
        metadata = {**read_metadata(archive, read_header(archive)), **added}
    except PMTilesError as exc:
        raise StepError(str(exc)) from exc
    path = archive.with_suffix(".metadata.json")
    try:
        path.write_text(json.dumps(metadata, ensure_ascii=False), encoding="utf-8")
        pmtiles = tools.find_tool("pmtiles")
        tools.run([pmtiles, "edit", archive.name, f"--metadata={path.name}"], cwd=archive.parent)
    finally:
        path.unlink(missing_ok=True)


def build_overlay(
    features: Iterable[dict],
    out: Path,
    layer: str,
    min_zoom: int,
    max_zoom: int,
    metadata: Mapping[str, str],
    extra: Sequence[str] = (),
) -> list[str]:
    """Write the features next to `out`, run tippecanoe, add `metadata` to the archive's, and return
    the tippecanoe command.

    tippecanoe runs in `out`'s folder with bare file names: it writes its command line and the
    output path into the archive's metadata, which would otherwise carry the build folder.
    """
    src = out.with_suffix(".geojsonseq")
    try:
        _write_geojsonseq(features, src)
        argv = _tippecanoe_argv(Path(src.name), Path(out.name), layer, min_zoom, max_zoom, extra)
        tools.run(argv, cwd=out.parent)
        try:
            _add_metadata(out, metadata)
        except Exception:
            out.unlink(missing_ok=True)  # the next run would take it for a finished file
            raise
    finally:
        src.unlink(missing_ok=True)
    return argv
