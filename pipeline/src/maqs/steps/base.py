"""The Step protocol and the runner that applies the skip rule and validation."""

from __future__ import annotations

import logging
import sqlite3
import time
from collections import Counter
from dataclasses import dataclass, field, replace
from pathlib import Path
from typing import Literal, Protocol

from maqs.context import BuildContext
from maqs.layers import LAYER_SCHEMA_VERSION
from maqs.reuse import discard, fetch_previous, previous_entry
from maqs.tools import ToolError, ToolMissing
from maqs.validate import (
    Expectation,
    OutputInfo,
    SqliteExpectation,
    ValidationError,
    validate_output,
)

log = logging.getLogger(__name__)


MAX_REPORTED_ANOMALIES = 1000


# SQLite's primary result codes for a full disk, an I/O error and a file it cannot open: the
# filesystem's failures. Every other SQLite error (a syntax error, a missing table) is a bug.
_SQLITE_IO_ERRORS = frozenset({sqlite3.SQLITE_FULL, sqlite3.SQLITE_IOERR, sqlite3.SQLITE_CANTOPEN})


class StepError(RuntimeError):
    """A step cannot build its output for a reason no tool reported; the message says what to do."""


class SourceDownError(RuntimeError):
    """A host doesn't answer, or not with what a step reads, and the region can do without the
    step's files. They are taken from the last release or left out, so that one host being down
    doesn't hold back every region's release."""


@dataclass(frozen=True)
class Anomaly:
    """A data problem (broken relation, missing tag) the build records and carries on past."""

    kind: str
    id: str
    message: str


@dataclass
class StepOutcome:
    """What a build returns besides its files: the command it ran and the anomalies it found.
    `omitted` when the region needs none of the step's files, and it wrote none."""

    command: list[str] = field(default_factory=list)
    anomalies: list[Anomaly] = field(default_factory=list)
    omitted: bool = False


class Step(Protocol):
    """One build step, run by `run_step`; `name` labels it in the report, `layer` tags its outputs.

    Unless every output exists and the run has no --force, `run_step` takes the outputs from the
    previous release when their `build_key` is unchanged and otherwise calls `build`; then it
    validates each output against its `expectation`. `build` raises ToolError, ToolMissing,
    StepError, OSError or a SQLite I/O error for an expected failure, which fails the step but not
    the run, and returns data problems as anomalies instead of raising. It raises SourceDownError
    for files the region can do without. A step inherits from this class, so one without a
    `build_key` of its own is always built.
    """

    name: str
    layer: str

    def outputs(self, ctx: BuildContext) -> list[Path]:
        """The files the step writes under `ctx.out_dir`."""

    def expectation(self, ctx: BuildContext, output: Path) -> Expectation | SqliteExpectation:
        """What `output` must pass: an Expectation for PMTiles, a SqliteExpectation for SQLite."""

    def build_key(self, ctx: BuildContext) -> str | None:
        """What the outputs are made from, as one digest (`maqs.reuse.build_key`), or None when a
        build cannot tell; it never raises for a source it cannot reach."""
        return None

    def build(self, ctx: BuildContext) -> StepOutcome:
        """Write every output, or raise one of the expected failures."""


@dataclass
class StepResult:
    """One step's entry in build-report.json: status, time, command, validated outputs and error.

    A `reused` step's outputs came from the previous release, so it ran no command. An `omitted`
    step has none: the region needs none, or an anomaly says why it goes without.
    `anomalies` is capped at MAX_REPORTED_ANOMALIES; `anomaly_count` and `anomaly_kinds` stay exact.
    """

    name: str
    status: Literal["built", "reused", "omitted", "skipped", "failed"]
    seconds: float
    command: list[str] = field(default_factory=list)
    outputs: list[OutputInfo] = field(default_factory=list)
    error: str | None = None
    anomalies: list[Anomaly] = field(default_factory=list)
    anomaly_count: int = 0
    anomaly_kinds: dict[str, int] = field(default_factory=dict)


def _kind_counts(anomalies: list[Anomaly]) -> dict[str, int]:
    """Full per-kind totals, in kind order, so the report stays exact when the list is capped."""
    return dict(sorted(Counter(a.kind for a in anomalies).items()))


def _is_sqlite_io_error(exc: sqlite3.OperationalError) -> bool:
    # The extended code's low byte is the primary one; an error the sqlite3 module raised
    # itself carries no code.
    code = getattr(exc, "sqlite_errorcode", None)
    return code is not None and (code & 0xFF) in _SQLITE_IO_ERRORS


def _failed(partial: StepResult, started: float, error: str) -> StepResult:
    """What the step produced before it failed, marked failed with `error` and its time."""
    return replace(partial, status="failed", seconds=time.monotonic() - started, error=error)


def _validated(
    step: Step,
    ctx: BuildContext,
    path: Path,
    *,
    data_date: str,
    key: str | None,
    released: bool = False,
) -> OutputInfo:
    """The report entry of an output that passes its expectation; ValidationError or OSError.
    A `released` file may be older than the credits in its metadata, and is taken without them."""
    expect = step.expectation(ctx, path)
    if released and isinstance(expect, Expectation):
        expect = replace(expect, credits=False)
    return replace(
        validate_output(path, expect),
        layer=step.layer,
        layer_schema_version=LAYER_SCHEMA_VERSION[step.layer],
        data_date=data_date,
        build_key=key,
    )


def _reused(
    step: Step, ctx: BuildContext, key: str | None, outputs: list[Path]
) -> list[OutputInfo] | None:
    """The outputs taken from the previous release, or None when the step has to build them. With
    no `key`, whatever they were made from.

    Each keeps its previous entry's `data_date`, the day it was cut, and its build key. A file that
    cannot be fetched or no longer passes its expectation is a warning, and is not left in place.
    """
    if ctx.previous is None:
        return None
    infos: list[OutputInfo] = []
    for path in outputs:
        entry = previous_entry(ctx.previous, path.name, key)
        if entry is None:
            log.info("%s: no such file in the previous release", step.name)
            return None
        if not fetch_previous(entry, path):
            return None
        try:
            made_from = entry.get("build_key")
            info = _validated(
                step, ctx, path, data_date=entry["data_date"], key=made_from, released=True
            )
            infos.append(info)
        except (ValidationError, OSError) as exc:
            log.warning("%s: the previous release's file is not reused: %s", step.name, exc)
            discard(path)
            return None
    log.info("%s: reused from the previous release", step.name)
    return infos


def _source_down(
    step: Step, ctx: BuildContext, outputs: list[Path], started: float, error: SourceDownError
) -> StepResult:
    """The result of a step whose source is down: the last release's files, else none, and an
    anomaly that says so."""
    infos = _reused(step, ctx, None, outputs)
    what = "left out" if infos is None else "taken from the last release"
    log.warning("%s: %s: %s", step.name, what, error)
    anomaly = Anomaly("source_down", step.name, f"{what}: {error}")
    return StepResult(
        step.name,
        "omitted" if infos is None else "reused",
        time.monotonic() - started,
        outputs=infos or [],
        anomalies=[anomaly],
        anomaly_count=1,
        anomaly_kinds=_kind_counts([anomaly]),
    )


def run_step(step: Step, ctx: BuildContext) -> StepResult:
    """Skip, reuse or build one step, and validate it; expected failures become a failed result.

    Tool, step, filesystem (SQLite's I/O errors included) and validation failures are recorded
    so the build report is still written and `--region all` moves on to the next region.
    Anything else is a bug and propagates.
    """
    started = time.monotonic()
    outputs = step.outputs(ctx)
    # A skipped output keeps None: an earlier run cut it, maybe from an older source than today's.
    key: str | None = None
    if all(p.exists() for p in outputs) and not ctx.force:
        log.info("%s: skipped: outputs present", step.name)
        partial = StepResult(step.name, "skipped", 0.0)
    else:
        # Read before the build, so a source replaced meanwhile leaves the old version's key.
        key = step.build_key(ctx)
        reused = None if ctx.force or key is None else _reused(step, ctx, key, outputs)
        if reused is not None:
            return StepResult(step.name, "reused", time.monotonic() - started, outputs=reused)
        try:
            ctx.out_dir.mkdir(parents=True, exist_ok=True)
            outcome = step.build(ctx)
        except SourceDownError as exc:
            return _source_down(step, ctx, outputs, started, exc)
        except (ToolError, ToolMissing, StepError, OSError) as exc:
            log.error("%s: %s", step.name, exc)
            argv = list(exc.argv) if isinstance(exc, ToolError) else []
            return _failed(StepResult(step.name, "failed", 0.0, command=argv), started, str(exc))
        except sqlite3.OperationalError as exc:
            if not _is_sqlite_io_error(exc):
                raise
            log.error("%s: %s", step.name, exc)
            return _failed(StepResult(step.name, "failed", 0.0), started, str(exc))
        if outcome.omitted:
            return StepResult(step.name, "omitted", time.monotonic() - started)
        partial = StepResult(
            step.name,
            "built",
            0.0,
            command=outcome.command,
            anomalies=outcome.anomalies[:MAX_REPORTED_ANOMALIES],
            anomaly_count=len(outcome.anomalies),
            anomaly_kinds=_kind_counts(outcome.anomalies),
        )
    infos: list[OutputInfo] = []
    for path in outputs:
        try:
            infos.append(_validated(step, ctx, path, data_date=ctx.data_date, key=key))
        except (ValidationError, OSError) as exc:
            hint = " Rerun with --force to rebuild it." if partial.status == "skipped" else ""
            log.error("%s: validation failed: %s", step.name, exc)
            return _failed(replace(partial, outputs=infos), started, f"{exc}{hint}")
    return replace(partial, seconds=time.monotonic() - started, outputs=infos)
