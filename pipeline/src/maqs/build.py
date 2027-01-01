"""A build run: `--region` resolved into build contexts, each context's steps run in layer order
and its build report written. The CLI parses the options and prints; nothing here needs click."""

from __future__ import annotations

from collections.abc import Iterator, Sequence
from dataclasses import dataclass
from pathlib import Path

from maqs.boundaries.step import BoundariesStep
from maqs.config import DEFAULT_TERRAIN_MAX_ZOOM, Config
from maqs.context import BASE_TARGET, BuildContext
from maqs.curvature.step import CurvatureStep
from maqs.places.step import PlacesStep
from maqs.report import build_report, report_path, write_report
from maqs.steps.base import Step, StepResult, run_step
from maqs.steps.terrain_hd import TerrainHDStep
from maqs.steps.tiles import TILE_STEPS, BasePackStep, TerrainDetailStep
from maqs.trails.step import TrailsStep
from maqs.validate import TEST_REGION_WARN

LAYER_STEPS: dict[str, type] = {
    **TILE_STEPS,
    "terrain-hd": TerrainHDStep,
    "trails": TrailsStep,
    "places": PlacesStep,
    "curvature": CurvatureStep,
    "boundaries": BoundariesStep,
}


class BuildTargetError(ValueError):
    """`--region` names nothing the configuration can build; the message lists what it can."""


@dataclass(frozen=True)
class TargetResult:
    """One built target: its step results, the report written for it and an optional warning."""

    label: str
    results: list[StepResult]
    report: dict
    warning: str | None


def resolve_targets(
    cfg: Config,
    target: str,
    *,
    dist: Path,
    cache: Path,
    force: bool,
    previous: dict | None = None,
) -> list[BuildContext]:
    """The build contexts `--region` names: a region id, `all` or `base`.

    `base` is one context with no region: every base pack is a step of it, so all packs share
    `dist/base/` and one build report. `previous` is the manifest whose unchanged files the build
    may take (`BuildContext.previous`).
    """
    if target == BASE_TARGET:
        if not cfg.base_packs:
            raise BuildTargetError(f"--region {BASE_TARGET}: no base_packs are configured")
        return [BuildContext(cfg, dist, cache, force, previous=previous)]
    if target == "all":
        return [
            BuildContext(cfg, dist, cache, force, region=cfg.region(rid), previous=previous)
            for rid in cfg.region_ids(include_fixtures=True)
        ]
    try:
        region = cfg.region(target)
    except KeyError:
        valid = ", ".join([*cfg.region_ids(include_fixtures=True), "all", BASE_TARGET])
        if any(target == f"base-{p.id}" for p in cfg.base_packs):
            raise BuildTargetError(
                f"'{target}' is a base pack; base packs are built with --region {BASE_TARGET}"
                f" (valid: {valid})"
            ) from None
        raise BuildTargetError(f"unknown region '{target}'; valid: {valid}") from None
    return [BuildContext(cfg, dist, cache, force, region=region, previous=previous)]


def _fixture_warning(ctx: BuildContext, results: list[StepResult]) -> str | None:
    """The `test` fixture's basemap and terrain over the size the Swift fixtures can carry."""
    if ctx.region is None or not ctx.region.fixture:
        return None
    total = sum(o.bytes for r in results for o in r.outputs if o.layer in ("basemap", "terrain"))
    if total <= TEST_REGION_WARN:
        return None
    return (
        f"{ctx.label} basemap+terrain is {total} bytes, over {TEST_REGION_WARN};"
        " shrink its bbox or set bbox_border: 0"
    )


def _region_steps(ctx: BuildContext, layers: Sequence[str]) -> list[Step]:
    """The steps of `layers`, and with terrain that ends early the one for its finer part."""
    steps: list[Step] = []
    for name in layers:
        steps.append(LAYER_STEPS[name]())
        if name == "terrain" and ctx.require_region().terrain_max_zoom < DEFAULT_TERRAIN_MAX_ZOOM:
            steps.append(TerrainDetailStep())
    return steps


def run_build(
    contexts: Sequence[BuildContext],
    *,
    layers: Sequence[str],
    tool_versions: dict[str, str | None],
) -> Iterator[TargetResult]:
    """Run each context's steps and write its report, yielding each target as it finishes.

    A region runs the steps of `layers`; the base-pack context runs one step per base pack. A
    failed step shows as `validation.ok == False` in the report, and the next target still runs.
    `tool_versions` is recorded in each report.
    """
    for ctx in contexts:
        steps: list[Step] = (
            [BasePackStep(p) for p in ctx.config.base_packs]
            if ctx.region is None
            else _region_steps(ctx, layers)
        )
        results = [run_step(step, ctx) for step in steps]
        report = build_report(ctx.label, results, tool_versions)
        write_report(report_path(ctx.out_dir), report)
        yield TargetResult(ctx.label, results, report, _fixture_warning(ctx, results))
