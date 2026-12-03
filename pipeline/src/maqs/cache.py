"""Downloads into .cache/ with an identifying User-Agent, streamed, verified, atomic."""

from __future__ import annotations

import hashlib
import http.client
import re
import urllib.parse
import urllib.request
from collections.abc import Callable
from pathlib import Path

from maqs import __version__

USER_AGENT = f"maqs-pipeline/{__version__} (+https://github.com/lucavallin/maqs)"
# Seconds without a byte (connect or read) before a download is abandoned; not a total limit.
TIMEOUT_S = 60
_MD5_RE = re.compile(r"^([0-9a-fA-F]{32})\b")


class FetchError(OSError):
    """A download or an input cut failed; the message says which file and why."""


# `hashlib._Hash` is typeshed's name for a hash object; hashlib exports no public one.
def file_hexdigest(path: Path, digest: Callable[[], hashlib._Hash] = hashlib.sha256) -> str:
    """The file's digest as lowercase hex, SHA-256 unless `digest` makes another hash object."""
    with path.open("rb") as f:
        return hashlib.file_digest(f, digest).hexdigest()


def md5_of(path: Path) -> str:
    """The file's MD5 as lowercase hex, checked against Geofabrik's `.md5` sidecar for integrity."""
    return file_hexdigest(path, lambda: hashlib.md5(usedforsecurity=False))


def parse_md5_sidecar(text: str) -> str:
    """The lowercased digest that starts an `.md5` sidecar; FetchError when there is none."""
    match = _MD5_RE.match(text.strip())
    if not match:
        raise FetchError(f"malformed md5 sidecar: {text.strip()[:60]!r}")
    return match.group(1).lower()


def download(
    url: str,
    dest: Path,
    *,
    user_agent: str = USER_AGENT,
    opener: Callable | None = None,
) -> None:
    """Stream an https url into dest via a .part file; on any failure leave nothing behind."""
    # urlopen also opens file: and ftp: URLs; an extract only ever comes over TLS.
    if urllib.parse.urlsplit(url).scheme != "https":
        raise FetchError(f"download of {url} refused: only https URLs are fetched")
    # Resolved per call, not bound at definition, so tests can stub urllib.request.urlopen.
    opener = opener or urllib.request.urlopen
    dest.parent.mkdir(parents=True, exist_ok=True)
    part = dest.with_suffix(dest.suffix + ".part")
    # S310 warns that urlopen opens any scheme; this url's is https, checked above.
    request = urllib.request.Request(url, headers={"User-Agent": user_agent})  # noqa: S310
    try:
        with opener(request, timeout=TIMEOUT_S) as response, part.open("wb") as out:
            # urllib follows a redirect to http or ftp, and once TLS is gone the MD5 sidecar from
            # the same host proves nothing; response.url is the URL after every redirect. Only
            # the scheme is named, since a redirect target may carry a query string.
            final = urllib.parse.urlsplit(response.url).scheme
            if final != "https":
                raise FetchError(f"redirected to a non-https URL ({final})")
            for chunk in iter(lambda: response.read(1 << 20), b""):
                out.write(chunk)
        part.replace(dest)
    except (OSError, http.client.HTTPException) as exc:
        # HTTPException covers a body cut short (IncompleteRead) and a dropped connection
        # (RemoteDisconnected, also an OSError); timeouts and resets are OSErrors.
        part.unlink(missing_ok=True)
        raise FetchError(f"download of {url} failed: {exc}") from exc
