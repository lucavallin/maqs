"""Which regions a scheduled run builds: a share of them, the longest unbuilt first (ADR 0050)."""

from __future__ import annotations

from collections.abc import Collection, Sequence

# How many scheduled runs renew every region once. Three monthly runs make a quarter; a cron that
# runs more often raises it with it.
RUNS_PER_ROUND = 3


def built_on(region: dict) -> str:
    """The day a manifest's region was last built, `YYYY-MM-DD`: the newest `data_date` of its
    files. The data layers are built every time; a tile file copied from an older release keeps the
    day it was cut."""
    return max(entry["data_date"] for entries in region["layers"].values() for entry in entries)


def due_regions(
    ids: Sequence[str], previous: dict | None, damaged: Collection[str] = ()
) -> list[str]:
    """The regions of `ids` that the next scheduled run builds, in the order of `ids`.

    They are the ones the manifest `previous` doesn't have, all of them when there is none, the
    `damaged` ones, whose published files are not those it names (`release.damaged_files`), and of
    the others the `1 / RUNS_PER_ROUND` built longest ago, a tie decided by the order of `ids`. So
    a new region doesn't wait, one built by hand goes to the back of the queue, and a run that
    failed is made up for by the next without anybody keeping count.
    """
    regions = previous["regions"] if previous else []
    built = {r["id"]: built_on(r) for r in regions if r["id"] not in damaged}
    known = [rid for rid in ids if rid in built]
    share = -(-len(known) // RUNS_PER_ROUND)
    oldest = set(sorted(known, key=built.__getitem__)[:share])
    return [rid for rid in ids if rid not in built or rid in oldest]
