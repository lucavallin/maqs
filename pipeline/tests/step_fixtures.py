"""Shared stand-ins for the step tests: the build context, the osmium tags-filter cut, the
tippecanoe and pmtiles runs and the servers the tile files come from. None of them touches a real
binary or the network."""

from __future__ import annotations

import io
import json
import subprocess
import urllib.error
import urllib.request
from email.message import Message
from pathlib import Path
from typing import Any

import pytest

from maqs import tools
from maqs.config import load_config
from maqs.context import BuildContext
from maqs.osm import extract
from tests.helpers import write_pmtiles

REGIONS_YAML = Path(__file__).resolve().parents[2] / "config" / "regions.yaml"


def region_ctx(tmp_path: Path, region_id: str = "test") -> BuildContext:
    """A build context for one region of the real regions.yaml, writing under tmp_path."""
    cfg = load_config(REGIONS_YAML)
    return BuildContext(
        config=cfg,
        dist=tmp_path / "dist",
        cache=tmp_path / ".cache",
        force=False,
        region=cfg.region(region_id),
    )


def stub_tags_filter(monkeypatch: pytest.MonkeyPatch) -> dict[str, Any]:
    """Replace `osmium tags-filter` with a copy of its input; records the expressions."""
    seen: dict[str, Any] = {}

    def fake_tags_filter(src: Path, dst: Path, expressions: list[str]) -> list[str]:
        seen["expressions"] = list(expressions)
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_bytes(src.read_bytes())
        return ["osmium", "tags-filter"]

    monkeypatch.setattr(extract, "tags_filter", fake_tags_filter)
    return seen


def stub_tippecanoe(
    monkeypatch: pytest.MonkeyPatch, min_zoom: int, max_zoom: int
) -> dict[str, Any]:
    """Replace the tippecanoe run with a tiny MVT archive at `-o`, and the `pmtiles edit` after it;
    records tippecanoe's argv and features, and the metadata the archive was given."""
    monkeypatch.setattr(tools, "find_tool", lambda name: Path(f"/usr/bin/{name}"))
    calls: dict[str, Any] = {}

    def write(out: Path, metadata: dict[str, Any]) -> None:
        write_pmtiles(out, tile_type=1, min_zoom=min_zoom, max_zoom=max_zoom, metadata=metadata)

    def fake_run(argv: list[Any], **kw: Any) -> subprocess.CompletedProcess[str]:
        argv = [str(a) for a in argv]
        folder = kw.get("cwd") or Path()
        if Path(argv[0]).name == "pmtiles":
            calls["edit"] = argv
            calls["metadata"] = json.loads(
                (folder / argv[-1].removeprefix("--metadata=")).read_text(encoding="utf-8")
            )
            write(folder / argv[2], calls["metadata"])
            return subprocess.CompletedProcess(argv, 0, "", "")
        calls["argv"] = argv
        calls["cwd"] = kw.get("cwd")
        lines = (folder / argv[-1]).read_text(encoding="utf-8").splitlines()
        calls["features"] = [json.loads(line) for line in lines if line.strip()]
        out = folder / argv[argv.index("-o") + 1]
        write(out, {"generator": "tippecanoe"})
        return subprocess.CompletedProcess(argv, 0, "", "")

    monkeypatch.setattr(tools, "run", fake_run)
    return calls


class FakeResponse(io.BytesIO):
    """What urlopen returns, as far as the pipeline reads it: a body, the final URL, headers."""

    def __init__(self, body: bytes, url: str, headers: dict[str, str]) -> None:
        super().__init__(body)
        self.url = url
        self.headers = headers


def serve(
    monkeypatch: pytest.MonkeyPatch,
    *,
    etag: str | None = None,
    files: dict[str, bytes] | None = None,
    redirect: str | None = None,
) -> list[urllib.request.Request]:
    """Stand in for the network: a HEAD of any URL answers `etag`, a GET of a URL in `files` its
    bytes and of any other a 404. Every response comes from `redirect` when it is given. Returns
    the list the requests are recorded in."""
    seen: list[urllib.request.Request] = []

    def urlopen(request: urllib.request.Request, timeout: float | None = None) -> FakeResponse:
        seen.append(request)
        url = request.full_url
        if request.get_method() == "HEAD":
            return FakeResponse(b"", redirect or url, {"ETag": etag} if etag else {})
        if url not in (files or {}):
            raise urllib.error.HTTPError(url, 404, "Not Found", Message(), None)
        return FakeResponse(files[url], redirect or url, {})

    monkeypatch.setattr(urllib.request, "urlopen", urlopen)
    return seen
