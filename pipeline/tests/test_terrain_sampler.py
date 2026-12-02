import io
import os
import struct
from collections.abc import Sequence
from itertools import pairwise
from pathlib import Path

import pytest
from PIL import EpsImagePlugin, Image

from maqs.osm.terrain_sampler import TerrainSampler, ascent_descent, lonlat_to_pixel, terrarium_to_m
from maqs.pmtiles_header import PMTilesError
from maqs.pmtiles_reader import zxy_to_tile_id
from tests.helpers import _varint, write_pmtiles

SIZE = 512
TEST_TILE = zxy_to_tile_id(12, 2187, 1455)


def terrarium_tile(elevation_at) -> bytes:
    """A lossless WebP terrarium tile whose elevation at (px, py) is elevation_at(px, py)."""
    img = Image.new("RGB", (SIZE, SIZE))
    pixels = img.load()
    for py in range(SIZE):
        for px in range(SIZE):
            v = elevation_at(px, py) + 32768.0
            whole = int(v)
            pixels[px, py] = (whole // 256, whole % 256, int(round((v - whole) * 256)) % 256)
    out = io.BytesIO()
    img.save(out, "WEBP", lossless=True)
    return out.getvalue()


def tile_archive(path: Path, tile: bytes) -> Path:
    """A terrain archive whose one tile, 12/2187/1455, is these bytes."""
    return write_pmtiles(
        path, tile_type=4, max_zoom=12, tile_compression=1, tile=tile, tile_id=TEST_TILE
    )


def tile_row_archive(path: Path, tile: bytes, xs: Sequence[int]) -> Path:
    """An uncompressed z12 terrain archive whose tiles (x, 1455), for x in xs, share one blob."""
    ids = sorted(zxy_to_tile_id(12, x, 1455) for x in xs)
    root = (
        _varint(len(ids))
        + b"".join(_varint(b - a) for a, b in pairwise([0, *ids]))
        + _varint(1) * len(ids)  # run lengths
        + _varint(len(tile)) * len(ids)
        + _varint(1) * len(ids)  # offset 0 + 1 each time (0 would mean "after the previous tile")
    )
    data_offset = 127 + len(root)
    header = bytearray(b"PMTiles\x03")
    header += struct.pack(
        "<QQQQQQQQQQQ",
        *(127, len(root)),  # root directory
        *(data_offset, 0),  # metadata
        *(data_offset, 0),  # leaf directories
        *(data_offset, len(tile)),  # tile data
        *(len(ids), len(ids), 1),  # addressed tiles, entries, contents
    )
    header += bytes([0, 1, 1, 4, 0, 12])  # not clustered, no compression, WebP, z0-12
    header += struct.pack("<iiii", 0, 0, 0, 0) + bytes([0]) + struct.pack("<ii", 0, 0)
    path.write_bytes(bytes(header) + root + tile)
    return path


def test_terrarium_decode():
    assert terrarium_to_m(128, 0, 0) == 0.0
    assert terrarium_to_m(131, 232, 128) == pytest.approx(1000.5)


def test_lonlat_to_pixel_center_of_the_test_bbox():
    tx, ty, px, py = lonlat_to_pixel(12.25, 46.105, 12, SIZE)
    assert (tx, ty) == (2187, 1455)
    assert 0 <= px < SIZE and 0 <= py < SIZE


@pytest.fixture
def archive(tmp_path):
    tile = terrarium_tile(lambda px, py: 1000.0 + px)  # 1 m per pixel eastwards
    return write_pmtiles(
        tmp_path / "terrain.pmtiles",
        tile_type=4,
        min_zoom=0,
        max_zoom=12,
        tile_compression=1,
        tile=tile,
        tile_id=TEST_TILE,
    )


def test_elevation_is_bilinear_within_the_tile(archive):
    sampler = TerrainSampler(archive)
    assert sampler.zoom == 12
    _, _, px, _ = lonlat_to_pixel(12.25, 46.105, 12, SIZE)
    e = sampler.elevation(12.25, 46.105)
    assert e == pytest.approx(1000.0 + px - 0.5, abs=0.01)  # pixel centres sit at +0.5


def test_elevation_is_none_outside_coverage(archive):
    sampler = TerrainSampler(archive)
    assert sampler.elevation(13.5, 46.105) is None  # no tile there
    assert sampler.elevation(200.0, 46.105) is None  # off the world
    assert sampler.elevation(12.25, 89.0) is None  # beyond Web Mercator
    assert sampler.elevation(float("nan"), 46.105) is None


def test_tile_cache_evicts_the_least_recently_used_tile(tmp_path, monkeypatch):
    a, b, c = 2187, 2188, 2189
    path = tile_row_archive(
        tmp_path / "row.pmtiles", terrarium_tile(lambda px, py: 1000.0), (a, b, c)
    )
    sampler = TerrainSampler(path, max_tiles=2)
    reads: list[int] = []
    read_tile = sampler.archive.tile

    def counting_read(z: int, x: int, y: int) -> bytes | None:
        reads.append(x)
        return read_tile(z, x, y)

    monkeypatch.setattr(sampler.archive, "tile", counting_read)
    for x in (a, b, a, c, a, b):  # a is used again before c arrives, so b is the one evicted
        centre_lon = (x + 0.5) / (1 << 12) * 360.0 - 180.0
        assert sampler.elevation(centre_lon, 46.105) == pytest.approx(1000.0)
    assert reads == [a, b, c, b]


def test_the_default_tile_cache_keeps_256_tiles(tmp_path, monkeypatch):
    # 256 decoded tiles of at most 1 MiB each: the 256 MiB the sampler's comment states. A 4 px
    # tile at 1000 m keeps the 257 decodes fast.
    small = io.BytesIO()
    Image.new("RGB", (4, 4), (131, 232, 0)).save(small, "WEBP", lossless=True)
    xs = range(2000, 2257)
    sampler = TerrainSampler(tile_row_archive(tmp_path / "row.pmtiles", small.getvalue(), xs))
    reads: list[int] = []
    read_tile = sampler.archive.tile

    def counting_read(z: int, x: int, y: int) -> bytes | None:
        reads.append(x)
        return read_tile(z, x, y)

    monkeypatch.setattr(sampler.archive, "tile", counting_read)
    for x in (*xs, xs[1], xs[0]):  # xs[1] is still cached after 257 tiles; xs[0] was evicted
        centre_lon = (x + 0.5) / (1 << 12) * 360.0 - 180.0
        assert sampler.elevation(centre_lon, 46.105) == pytest.approx(1000.0)
    assert reads == [*xs, xs[0]]


def test_undecodable_tile_is_a_typed_error(tmp_path):
    p = write_pmtiles(
        tmp_path / "bad.pmtiles",
        tile_type=4,
        max_zoom=12,
        tile_compression=1,
        tile=b"not an image",
        tile_id=TEST_TILE,
    )
    with pytest.raises(PMTilesError, match="not a readable image"):
        TerrainSampler(p).elevation(12.25, 46.105)


def test_a_tile_in_another_image_format_never_reaches_its_decoder(tmp_path, monkeypatch):
    # Pillow renders EPS by running Ghostscript, found as `gs` on PATH, on the tile bytes. The
    # stand-in records whether it ran; Pillow caches that lookup per process, so reset it.
    marker = tmp_path / "gs-ran"
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    gs = bin_dir / "gs"
    gs.write_text(f'#!/bin/sh\ntouch "{marker}"\n', encoding="utf-8")
    gs.chmod(0o755)
    monkeypatch.setenv("PATH", f"{bin_dir}{os.pathsep}{os.environ['PATH']}")
    monkeypatch.setattr(EpsImagePlugin, "gs_binary", None)
    eps = b"%!PS-Adobe-3.0 EPSF-3.0\n%%BoundingBox: 0 0 1 1\nshowpage\n"
    p = tile_archive(tmp_path / "eps.pmtiles", eps)
    with pytest.raises(PMTilesError, match="not a readable image"):
        TerrainSampler(p).elevation(12.25, 46.105)
    assert not marker.exists()


def test_an_oversized_tile_is_refused_before_it_is_decoded(tmp_path):
    out = io.BytesIO()
    Image.new("RGB", (2 * SIZE, 2 * SIZE)).save(out, "PNG")
    png = out.getvalue()
    # Cut just after the IDAT chunk type: the header still names the size, but decoding fails as
    # truncated, so only a check made before decoding can report the size.
    p = tile_archive(tmp_path / "big.pmtiles", png[: png.index(b"IDAT") + 4])
    with pytest.raises(PMTilesError, match="1024x1024, not a square of at most 512 px"):
        TerrainSampler(p).elevation(12.25, 46.105)


def test_a_non_square_tile_is_refused(tmp_path):
    out = io.BytesIO()
    Image.new("RGB", (SIZE, SIZE // 2)).save(out, "WEBP", lossless=True)
    p = tile_archive(tmp_path / "wide.pmtiles", out.getvalue())
    with pytest.raises(PMTilesError, match="512x256, not a square of at most 512 px"):
        TerrainSampler(p).elevation(12.25, 46.105)


def test_ascent_descent_with_hysteresis(archive, monkeypatch):
    sampler = TerrainSampler(archive)
    # 9 samples: 0, 25, ..., 175 m and the endpoint at ~190 m. +12 (the +2/+4 steps stay under
    # the hysteresis until 112), -9, +17.
    profile = iter([100.0, 102.0, 104.0, 112.0, 111.0, 103.0, 103.0, 120.0, 120.0])
    monkeypatch.setattr(sampler, "elevation", lambda lon, lat: next(profile))
    coords = [(12.25, 46.10), (12.2525, 46.10)]  # ~190 m
    ascent, descent, missing = ascent_descent(sampler, coords)
    assert ascent == pytest.approx(29.0) and descent == pytest.approx(9.0) and missing == 0


def test_a_step_of_exactly_the_hysteresis_is_not_counted(archive, monkeypatch):
    sampler = TerrainSampler(archive)
    # 5 samples: 0, 25, 50, 75 m and the endpoint at ~77 m, each within 5 m of the first
    profile = iter([100.0, 105.0, 100.0, 95.0, 100.0])
    monkeypatch.setattr(sampler, "elevation", lambda lon, lat: next(profile))
    ascent, descent, missing = ascent_descent(sampler, [(12.25, 46.10), (12.2510, 46.10)])
    assert (ascent, descent, missing) == (0.0, 0.0, 0)


def test_ascent_descent_counts_missing_samples(archive, monkeypatch):
    sampler = TerrainSampler(archive)
    # 5 samples: 0, 25, 50, 75 m and the endpoint at ~77 m
    values = iter([100.0, None, None, 130.0, 130.0])
    monkeypatch.setattr(sampler, "elevation", lambda lon, lat: next(values))
    ascent, descent, missing = ascent_descent(sampler, [(12.25, 46.10), (12.2510, 46.10)])
    assert ascent == pytest.approx(30.0) and descent == 0.0 and missing == 2


def test_ascent_descent_all_missing_is_none(archive, monkeypatch):
    sampler = TerrainSampler(archive)
    monkeypatch.setattr(sampler, "elevation", lambda lon, lat: None)
    result = ascent_descent(sampler, [(13.5, 46.1), (13.51, 46.1)])
    assert result == (None, None, 32)
