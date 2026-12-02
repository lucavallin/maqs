"""build-report.json: what was built, from what, with which tools, and whether it is valid."""

from __future__ import annotations

import json
from dataclasses import asdict
from datetime import UTC, datetime
from pathlib import Path

from maqs.steps.base import StepResult

REPORT_VERSION = 1
# `built_at` is written with this format and parsed with it by the manifest.
STAMP_FORMAT = "%Y-%m-%dT%H:%M:%SZ"


def report_path(out_dir: Path) -> Path:
    """Where a target's build report lives: `<out_dir>/build-report.json`."""
    return out_dir / "build-report.json"


def build_report(
    label: str,
    results: list[StepResult],
    tool_versions: dict[str, str | None],
    built_at: datetime | None = None,
) -> dict:
    """The build-report.json document of one target; validation fails when any step failed.

    Each step lists its outputs without the archive metadata, its anomalies and any error.
    `built_at` defaults to now.
    """
    stamp = (built_at or datetime.now(UTC)).strftime(STAMP_FORMAT)
    steps = []
    failures = []
    for r in results:
        outputs = []
        for o in r.outputs:
            d = asdict(o)
            d.pop("metadata")
            if d["rows"] is None:
                d.pop("rows")
            outputs.append(d)
        step = {
            "name": r.name,
            "status": r.status,
            "seconds": round(r.seconds, 3),
            "command": r.command,
            "outputs": outputs,
            "anomalies": [asdict(a) for a in r.anomalies],
            "anomaly_count": r.anomaly_count,
            "anomaly_kinds": r.anomaly_kinds,
        }
        if r.error:
            step["error"] = r.error
            failures.append(f"{r.name}: {r.error}")
        steps.append(step)
    return {
        "report_version": REPORT_VERSION,
        "region": label,
        "built_at": stamp,
        "tools": tool_versions,
        "steps": steps,
        "validation": {"ok": not failures, "failures": failures},
    }


def write_report(path: Path, report: dict) -> None:
    """Write indented UTF-8 JSON through a temp file and a rename."""
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    tmp.replace(path)
