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


@dataclass(frozen=True)
class Anomaly:
    """A data problem (broken relation, missing tag) the build records and carries on past."""

    kind: str
    id: str
    message: str


@dataclass
class StepOutcome:
    """What a build returns besides its files: the command it ran and the anomalies it found."""

    command: list[str] = field(default_factory=list)
    anomalies: list[Anomaly] = field(default_factory=list)


class Step(Protocol):
    """One build step, run by `run_step`; `name` labels it in the report, `layer` tags its outputs.

    `run_step` calls `build` unless every output exists and the run has no --force, then validates
    each output against its `expectation`. `build` raises ToolError, ToolMissing, StepError, OSError
    or a SQLite I/O error for an expected failure, which fails the step but not the run, and
    returns data problems as anomalies instead of raising.
    """

    name: str
    layer: str

    def outputs(self, ctx: BuildContext) -> list[Path]:
        """The files the step writes under `ctx.out_dir`."""

    def expectation(self, ctx: BuildContext, output: Path) -> Expectation | SqliteExpectation:
        """What `output` must pass: an Expectation for PMTiles, a SqliteExpectation for SQLite."""

    def build(self, ctx: BuildContext) -> StepOutcome:
        """Write every output, or raise one of the expected failures."""


@dataclass
class StepResult:
    """One step's entry in build-report.json: status, time, command, validated outputs and error.

    `anomalies` is capped at MAX_REPORTED_ANOMALIES; `anomaly_count` and `anomaly_kinds` stay exact.
    """

    name: str
    status: Literal["built", "skipped", "failed"]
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


def run_step(step: Step, ctx: BuildContext) -> StepResult:
    """Build (unless skipped) and validate one step; expected failures become a failed result.

    Tool, step, filesystem (SQLite's I/O errors included) and validation failures are recorded
    so the build report is still written and `--region all` moves on to the next region.
    Anything else is a bug and propagates.
    """
    started = time.monotonic()
    outputs = step.outputs(ctx)
    if all(p.exists() for p in outputs) and not ctx.force:
        log.info("%s: skipped: outputs present", step.name)
        partial = StepResult(step.name, "skipped", 0.0)
    else:
        try:
            ctx.out_dir.mkdir(parents=True, exist_ok=True)
            outcome = step.build(ctx)
        except (ToolError, ToolMissing, StepError, OSError) as exc:
            log.error("%s: %s", step.name, exc)
            argv = list(exc.argv) if isinstance(exc, ToolError) else []
            return _failed(StepResult(step.name, "failed", 0.0, command=argv), started, str(exc))
        except sqlite3.OperationalError as exc:
            if not _is_sqlite_io_error(exc):
                raise
            log.error("%s: %s", step.name, exc)
            return _failed(StepResult(step.name, "failed", 0.0), started, str(exc))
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
            info = validate_output(path, step.expectation(ctx, path))
            infos.append(
                replace(
                    info,
                    layer=step.layer,
                    layer_schema_version=LAYER_SCHEMA_VERSION[step.layer],
                    data_date=ctx.data_date,
                )
            )
        except (ValidationError, OSError) as exc:
            hint = " Rerun with --force to rebuild it." if partial.status == "skipped" else ""
            log.error("%s: validation failed: %s", step.name, exc)
            return _failed(replace(partial, outputs=infos), started, f"{exc}{hint}")
    return replace(partial, seconds=time.monotonic() - started, outputs=infos)
