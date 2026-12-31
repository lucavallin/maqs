"""The only way the pipeline runs external CLIs: logged, pinned, shell-free."""

from __future__ import annotations

import logging
import re
import shlex
import shutil
import subprocess
import sys
from collections.abc import Iterable, Sequence
from dataclasses import dataclass
from pathlib import Path

log = logging.getLogger(__name__)

PINS: dict[str, str] = {
    "versatiles": "5.16.0",
    "pmtiles": "1.31.2",
    "osmium": "1.19.1",
    "tippecanoe": "2.79.0",
}

VERSION_ARGS: dict[str, list[str]] = {
    "versatiles": ["--version"],
    "pmtiles": ["version"],
    "osmium": ["--version"],
    "tippecanoe": ["--version"],
}

_VERSION_RE = re.compile(r"(\d+\.\d+\.\d+)")


class ToolMissing(RuntimeError):
    """A pinned tool is not on PATH."""

    def __init__(self, name: str) -> None:
        """`name` is the tool that is not on PATH."""
        super().__init__(f"{name} not found on PATH")


class ToolError(RuntimeError):
    """A tool exited non-zero. Carries the command and the tail of its stderr."""

    def __init__(self, argv: list[str], returncode: int, stderr_tail: str) -> None:
        """Keep the command, exit code (-1 if it could not start) and stderr tail for the report.

        The message shows the tail's last 500 characters.
        """
        self.argv = argv
        self.returncode = returncode
        self.stderr_tail = stderr_tail
        super().__init__(f"{argv[0]} exited {returncode}: {stderr_tail.strip()[-500:]}")


def find_tool(name: str) -> Path:
    """The tool's path on PATH; ToolMissing when it is not there."""
    found = shutil.which(name)
    if not found:
        raise ToolMissing(name)
    return Path(found)


def run(
    argv: Sequence[str | Path],
    *,
    cwd: Path | None = None,
    capture: bool = True,
    timeout: float | None = None,
) -> subprocess.CompletedProcess[str]:
    """Run a command without a shell; raise ToolError on non-zero exit, or once it has run for
    `timeout` seconds and is stopped."""
    command = [str(a) for a in argv]
    log.info("run: %s", shlex.join(command))
    try:
        result = subprocess.run(
            command,
            cwd=str(cwd) if cwd else None,
            capture_output=capture,
            text=True,
            # UTF-8 whatever the locale. Callers parse a version, a timestamp or a tile count from
            # the output or show its tail in an error, so an undecodable byte becomes U+FFFD
            # instead of failing the step.
            encoding="utf-8",
            errors="replace",
            check=False,
            timeout=timeout,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise ToolError(command, -1, str(exc)) from exc
    if result.returncode != 0:
        tail = (result.stderr or "")[-4000:]
        raise ToolError(command, result.returncode, tail)
    return result


def parse_version(name: str, output: str) -> str | None:
    """The x.y.z on a version output's first line, `dev` for a development pmtiles, else None."""
    if name == "pmtiles" and output.strip().startswith("pmtiles dev"):
        return "dev"
    match = _VERSION_RE.search(output.splitlines()[0] if output else "")
    return match.group(1) if match else None


def tool_version(name: str) -> str | None:
    """The installed tool's version, or None when its output names none; ToolMissing off PATH."""
    try:
        result = run([find_tool(name), *VERSION_ARGS[name]])
    except ToolError as exc:
        # tippecanoe --version exits 1 while printing the version; use whatever came out.
        return parse_version(name, exc.stderr_tail)
    return parse_version(name, result.stdout or result.stderr)


@dataclass(frozen=True)
class ToolStatus:
    """One tool checked against its pin: the version and path found, whether it passes, and why."""

    name: str
    pinned: str
    found: str | None
    path: Path | None
    ok: bool
    note: str


def check_tools(names: Iterable[str] = PINS) -> list[ToolStatus]:
    """Each tool's status against its pin in PINS; a missing tool or another version fails.

    The exception is Homebrew's pmtiles on macOS, which reports `dev` and passes unverified.
    """
    statuses: list[ToolStatus] = []
    for name in names:
        pinned = PINS[name]
        try:
            path = find_tool(name)
        except ToolMissing:
            note = f"{name} not found on PATH"
            statuses.append(ToolStatus(name, pinned, None, None, False, note))
            continue
        found = tool_version(name)
        if found == pinned:
            statuses.append(ToolStatus(name, pinned, found, path, True, "ok"))
        elif name == "pmtiles" and found == "dev" and sys.platform == "darwin":
            # Homebrew's build reports "dev"; elsewhere bootstrap.sh installs a release that
            # reports its version, so "dev" there is a mismatch.
            note = "Homebrew build reports 'dev': version unverifiable, assumed pinned"
            statuses.append(ToolStatus(name, pinned, found, path, True, note))
        else:
            note = f"found {found or 'unknown'}, pinned {pinned}"
            statuses.append(ToolStatus(name, pinned, found, path, False, note))
    return statuses
