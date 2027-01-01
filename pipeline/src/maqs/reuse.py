"""Take a tile file from the previous data release when nothing that made it has changed (ADR 0036).

A build key names everything a file is made from: the source archive's version, the command and
the format. The manifest publishes it, and a later build whose key is the same downloads the
published file instead of cutting it again. Reuse only saves time, so every doubt here is a warning
and an answer that makes the caller build.
"""

from __future__ import annotations

import hashlib
import http.client
import json
import logging
import urllib.parse
import urllib.request
from collections.abc import Sequence
from pathlib import Path

from maqs.cache import TIMEOUT_S, USER_AGENT, download, file_hexdigest

log = logging.getLogger(__name__)


def source_version(url: str) -> str | None:
    """The ETag a HEAD request of the https `url` ends at after redirects; None, with a warning,
    without one or on any network error."""
    # S310 warns that urlopen opens any scheme; the sources are https constants.
    request = urllib.request.Request(  # noqa: S310
        url, headers={"User-Agent": USER_AGENT}, method="HEAD"
    )
    try:
        with urllib.request.urlopen(request, timeout=TIMEOUT_S) as response:  # noqa: S310
            final = urllib.parse.urlsplit(response.url).scheme
            etag = response.headers.get("ETag")
    except (OSError, http.client.HTTPException, ValueError) as exc:
        # ValueError: a redirect to a URL urllib cannot parse.
        log.warning("%s: no version, so its files are built: %s", url, exc)
        return None
    if final != "https":
        log.warning("%s: redirected to a non-https URL (%s), so its files are built", url, final)
        return None
    if not etag:
        log.warning("%s: no ETag, so its files are built", url)
        return None
    return etag


def build_key(
    *, layer: str, schema_version: int, source: str, version: str, settings: Sequence[str]
) -> str:
    """The SHA-256, as lowercase hex, of the canonical JSON of what a file is made from.

    `version` is the source's (`source_version`); `settings` is every other input that changes the
    output. A change to this function cuts every file again once.
    """
    inputs = {
        "layer": layer,
        "schema_version": schema_version,
        "source": source,
        "version": version,
        "settings": list(settings),
    }
    canonical = json.dumps(inputs, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    return hashlib.sha256(canonical.encode()).hexdigest()


def previous_entry(previous: dict, file: str, key: str | None) -> dict | None:
    """The entry of the manifest `previous` for `file` with the build key `key`, or None. With no
    `key`, whatever the file was made from.

    Its own walk, not `manifest.iter_entries`: `manifest` imports the step runner, which imports
    this module.
    """
    for doc in [*previous["regions"], *previous["base"]]:
        for entries in doc["layers"].values():
            for entry in entries:
                if entry["file"] == file and key in (None, entry.get("build_key")):
                    return entry
    return None


def fetch_previous(entry: dict, dst: Path) -> bool:
    """Download a manifest entry's file to `dst`, which gets it only with the entry's size and hash.

    Any failure is a warning and False, with nothing left behind.
    """
    partial = dst.with_name(dst.name + ".previous")
    try:
        download(entry["url"], partial)
        size = partial.stat().st_size
        if size != entry["bytes"]:
            raise ValueError(f"{size} bytes, the manifest says {entry['bytes']}")
        if file_hexdigest(partial) != entry["sha256"]:
            raise ValueError("its sha256 is not the manifest's")
        partial.replace(dst)
    except (OSError, ValueError) as exc:
        log.warning("%s: not reused, so it is built: %s", dst.name, exc)
        discard(partial)
        return False
    return True


def discard(path: Path) -> None:
    """Delete `path` if it is there. A failure is only logged: the build comes next and reports
    what is wrong with the folder."""
    try:
        path.unlink(missing_ok=True)
    except OSError as exc:
        log.warning("%s: %s", path.name, exc)
