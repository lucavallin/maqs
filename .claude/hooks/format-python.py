#!/usr/bin/env python3
"""PostToolUse hook: format an edited pipeline Python file and report what ruff still finds.

Claude Code runs this after every Edit or Write (.claude/settings.json). For a `.py` file under
`pipeline/` it runs the locked ruff from `pipeline/.venv` (`ruff format`, then `ruff check --no-fix`),
the checks `pipeline.yml` runs, and hands the result to Claude. It never applies lint fixes: ruff's
unused-import fix would delete an import Claude added one edit before its use. It calls the
venv's ruff directly rather than `uv run`, which would lock and sync the project as a side effect.
Any other path exits 0 at once. The tool has already run, so this hook cannot block anything.

Standard library only, Python 3.9 compatible.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys

LIMIT = 4000
# The repository root, from this file's place in it (<root>/.claude/hooks/format-python.py).
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__))))


def tell(text: str, problem: bool) -> None:
    """A problem goes back to Claude as PostToolUse feedback; anything else as added context."""
    if problem:
        print(json.dumps({"decision": "block", "reason": text[:LIMIT]}))
    else:
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "PostToolUse", "additionalContext": text[:LIMIT]}}))


def main() -> int:
    try:
        event = json.load(sys.stdin)
        tool, data = event["tool_name"], event.get("tool_input") or {}
    except (ValueError, KeyError, TypeError):
        return 0  # nothing to format; guard-edit.py is the hook that fails closed
    if tool not in ("Edit", "Write") or not isinstance(data.get("file_path"), str):
        return 0
    path = os.path.realpath(data["file_path"])
    rel = os.path.relpath(path, ROOT).replace(os.sep, "/")
    if not (rel.startswith("pipeline/") and rel.endswith(".py")) or not os.path.isfile(path):
        return 0
    pipeline = os.path.join(ROOT, "pipeline")
    ruff = os.path.join(pipeline, ".venv", "bin", "ruff")
    if not os.access(ruff, os.X_OK):
        tell(f"format-python: {rel} was not formatted or linted: pipeline/.venv/bin/ruff is missing; "
             "run `uv sync` in pipeline/, then `uv run ruff format` and `uv run ruff check`.", False)
        return 0
    try:
        formatted = subprocess.run([ruff, "format", "--quiet", "--no-cache", path], cwd=pipeline,
                                   capture_output=True, text=True, timeout=20)
        linted = subprocess.run([ruff, "check", "--no-fix", "--no-cache", "--quiet", "--output-format", "concise", path],
                                cwd=pipeline, capture_output=True, text=True, timeout=20)
    except (OSError, subprocess.TimeoutExpired) as error:
        tell(f"format-python: ruff did not finish on {rel} ({error}); run `uv run ruff format` and "
             "`uv run ruff check` yourself.", False)
        return 0
    if formatted.returncode != 0:
        tell(f"format-python: ruff format failed on {rel}:\n" + (formatted.stderr or formatted.stdout).strip(), True)
    elif linted.returncode != 0:
        tell(f"format-python: ruff check findings in {rel} (CI runs the same check; fix them before you "
             "finish):\n" + (linted.stdout or linted.stderr).strip(), False)
    return 0


if __name__ == "__main__":
    sys.exit(main())
