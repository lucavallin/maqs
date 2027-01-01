"""The data's credits, read from the one place they are written: DATA_LICENSE.md.

A release page prints the part of that file between two comments, with the table of height models
cut down to the regions the release holds, so the page and the file can't disagree.
"""

from __future__ import annotations

import re
from collections.abc import Collection
from pathlib import Path

DATA_LICENSE = Path(__file__).resolve().parents[3] / "DATA_LICENSE.md"
START = "<!-- credits:start -->\n"
END = "<!-- credits:end -->\n"
# A row of the table of height models: its last cell lists region ids. The header's has a capital.
_ROW = re.compile(r"(\| .+ \| )([a-z][a-z0-9-]*(?:, [a-z][a-z0-9-]*)*) \|")


class CreditsError(ValueError):
    """DATA_LICENSE.md has no credits to print, or none for a region."""


def credits_section(regions: Collection[str], text: str | None = None) -> str:
    """The credits in Markdown for the region ids `regions`, from `text` or DATA_LICENSE.md.

    Everything outside the table is the file's text unchanged. A region without a height model is
    an error: nobody has looked up whose heights its box holds.
    """
    if text is None:
        text = DATA_LICENSE.read_text(encoding="utf-8")
    if text.count(START) != 1 or text.count(END) != 1 or text.index(START) > text.index(END):
        raise CreditsError(f"DATA_LICENSE.md: expected {START.strip()} once, then {END.strip()}")
    section = text[text.index(START) + len(START) : text.index(END)]
    lines: list[str] = []
    credited: set[str] = set()
    for line in section.splitlines():
        row = _ROW.fullmatch(line)
        if row is None:
            lines.append(line)
            continue
        held = [region for region in row[2].split(", ") if region in regions]
        credited.update(held)
        if held:
            lines.append(f"{row[1]}{', '.join(held)} |")
    missing = sorted(set(regions) - credited)
    if missing:
        raise CreditsError(
            f"DATA_LICENSE.md names no height model for {', '.join(missing)};"
            " add the region to its table"
        )
    return "\n".join(lines) + "\n"
