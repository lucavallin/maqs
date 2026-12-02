import dataclasses
import gzip
from pathlib import Path

import pytest

from maqs.pmtiles_header import (
    MAX_METADATA_BYTES,
    PMTilesError,
    inflate_gzip,
    read_header,
    read_metadata,
)
from tests.helpers import write_pmtiles


def test_reads_a_generated_archive(tmp_path):
    p = write_pmtiles(
        tmp_path / "a.pmtiles",
        tile_type=1,
        min_zoom=0,
        max_zoom=14,
        metadata={"attribution": "x"},
    )
    h = read_header(p)
    assert h.tile_type == "mvt"
    assert h.tile_compression == "gzip"
    assert h.internal_compression == "gzip"
    assert (h.min_zoom, h.max_zoom) == (0, 14)
    assert h.addressed_tiles == 1
    assert h.clustered is True
    assert h.bbox == pytest.approx((12.21, 46.08, 12.29, 46.13))
    assert read_metadata(p, h) == {"attribution": "x"}


def test_reads_webp_uncompressed(tmp_path):
    p = write_pmtiles(tmp_path / "t.pmtiles", tile_type=4, max_zoom=12, tile_compression=1)
    h = read_header(p)
    assert h.tile_type == "webp" and h.tile_compression == "none"


def test_rejects_bad_magic(tmp_path):
    p = tmp_path / "x.pmtiles"
    p.write_bytes(b"NOTPMTILES" + b"\x00" * 200)
    with pytest.raises(PMTilesError, match="not a PMTiles v3 archive"):
        read_header(p)


def test_rejects_a_version_other_than_3(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles")
    data = bytearray(p.read_bytes())
    data[7] = 2  # version byte after the magic
    p.write_bytes(bytes(data))
    with pytest.raises(PMTilesError, match="not a PMTiles v3 archive"):
        read_header(p)


def test_rejects_truncated_file(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles")
    p.write_bytes(p.read_bytes()[:100])
    with pytest.raises(PMTilesError, match="truncated"):
        read_header(p)


def test_rejects_metadata_beyond_eof(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles")
    h = dataclasses.replace(read_header(p), metadata_length=10_000)
    with pytest.raises(PMTilesError, match="truncated"):
        read_metadata(p, h)


def test_rejects_a_metadata_length_over_the_cap_before_reading(tmp_path):
    # the file is tiny, so a check run after the bounds check would report "truncated" instead
    p = write_pmtiles(tmp_path / "a.pmtiles")
    h = dataclasses.replace(read_header(p), metadata_length=MAX_METADATA_BYTES + 1)
    with pytest.raises(PMTilesError, match=f"metadata length {MAX_METADATA_BYTES + 1} exceeds"):
        read_metadata(p, h)


def test_rejects_truncated_tile_data(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles")
    p.write_bytes(p.read_bytes()[:-5])
    with pytest.raises(PMTilesError, match="truncated tile data"):
        read_header(p)


def test_rejects_metadata_gzip_bomb(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles", metadata={"k": "a" * (MAX_METADATA_BYTES + 1)})
    with pytest.raises(PMTilesError, match="metadata exceeds"):
        read_metadata(p, read_header(p))


def test_inflate_gzip_rejects_a_stream_cut_before_its_end():
    # zlib returns what it decoded without raising; only the missing end of stream tells.
    with pytest.raises(PMTilesError, match="invalid gzip data"):
        inflate_gzip(gzip.compress(b"x" * 100, mtime=0)[:-8], 1000)


def _overwrite_metadata_start(path: Path, replacement: bytes) -> None:
    data = bytearray(path.read_bytes())
    offset = read_header(path).metadata_offset
    data[offset : offset + len(replacement)] = replacement
    path.write_bytes(bytes(data))


def test_rejects_metadata_that_is_not_json(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles", internal_compression=1, metadata={"a": 1})
    _overwrite_metadata_start(p, b"x")
    with pytest.raises(PMTilesError, match="metadata is not JSON"):
        read_metadata(p, read_header(p))


def test_rejects_metadata_that_is_not_valid_gzip(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles", metadata={"a": 1})
    _overwrite_metadata_start(p, b"\0\0")  # gzip magic
    with pytest.raises(PMTilesError, match="metadata is not valid gzip"):
        read_metadata(p, read_header(p))


def test_rejects_metadata_under_an_unsupported_internal_compression(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles")
    data = bytearray(p.read_bytes())
    data[97] = 3  # brotli
    p.write_bytes(bytes(data))
    with pytest.raises(PMTilesError, match="unsupported internal compression brotli"):
        read_metadata(p, read_header(p))


@pytest.mark.parametrize("payload", [[1, 2], "text", 3])
def test_rejects_non_object_metadata(tmp_path, payload):
    p = write_pmtiles(tmp_path / "a.pmtiles", metadata=payload)
    # the helper writes `metadata or {}`, so bypass falsy values; payloads here are truthy
    with pytest.raises(PMTilesError, match="not a JSON object"):
        read_metadata(p, read_header(p))
