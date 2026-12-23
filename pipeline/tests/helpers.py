"""Builds tiny, valid PMTiles v3 archives so tests never need binaries in git."""

from __future__ import annotations

import functools
import gzip
import io
import json
import struct
from pathlib import Path

from PIL import Image


def _varint(value: int) -> bytes:
    out = bytearray()
    while True:
        byte = value & 0x7F
        value >>= 7
        if value:
            out.append(byte | 0x80)
        else:
            out.append(byte)
            return bytes(out)


def _compress(data: bytes, compression: int) -> bytes:
    if compression == 2:
        return gzip.compress(data, mtime=0)
    if compression == 1:
        return data
    raise ValueError(f"helper supports none/gzip only, got {compression}")


@functools.cache
def terrain_tile(
    size: int = 512,
    *,
    height: int | None = None,
    image_format: str = "WEBP",
    lossless: bool = True,
    exif: bytes = b"",
) -> bytes:
    """A one-colour image `size` px wide and `height` (or `size`) px high: a lossless WebP, whose
    first chunk is VP8L as in the terrain archives, by default; VP8 with `lossless=False`; VP8X
    with `exif`; or a PNG with `image_format="PNG"`."""
    out = io.BytesIO()
    image = Image.new("RGB", (size, height or size), (128, 0, 0))
    if image_format == "PNG":
        image.save(out, "PNG")
    else:
        image.save(out, "WEBP", lossless=lossless, exif=exif)
    return out.getvalue()


def write_pmtiles(
    path: Path,
    *,
    tile_type: int = 1,
    min_zoom: int = 0,
    max_zoom: int = 0,
    tile_compression: int = 2,
    internal_compression: int = 2,
    metadata: dict | None = None,
    raw_metadata: bytes | None = None,
    tile: bytes = b"\x1a\x00",
    tile_id: int = 0,
    tiles: list[tuple[int, bytes]] | None = None,
    bbox: tuple[float, float, float, float] = (12.21, 46.08, 12.29, 46.13),
) -> Path:
    """One tile archive, or one of `tiles`, (tile id, bytes) pairs, when given. `raw_metadata`,
    when given, is written as the metadata instead of `metadata`, for JSON a dict cannot hold,
    such as a key twice."""
    pairs = sorted(tiles) if tiles is not None else [(tile_id, tile)]
    blobs = [_compress(data, tile_compression) for _, data in pairs]
    ids = [pair_id for pair_id, _ in pairs]
    tile_data = b"".join(blobs)
    # One entry per tile, in id order: id deltas, run lengths of 1, lengths, then offsets, the
    # first written as offset + 1 and the rest as 0, "right after the previous one".
    directory = (
        _varint(len(pairs))
        + b"".join(_varint(b - a) for a, b in zip([0, *ids], ids, strict=False))
        + _varint(1) * len(pairs)
        + b"".join(_varint(len(blob)) for blob in blobs)
        + _varint(1)
        + _varint(0) * (len(pairs) - 1)
    )
    root = _compress(directory, internal_compression)
    if raw_metadata is None:
        raw_metadata = json.dumps(metadata or {}).encode()
    meta = _compress(raw_metadata, internal_compression)
    root_offset = 127
    meta_offset = root_offset + len(root)
    leaf_offset = meta_offset + len(meta)
    data_offset = leaf_offset
    header = bytearray(b"PMTiles\x03")
    header += struct.pack(
        "<QQQQQQQQQQQ",
        root_offset,
        len(root),
        meta_offset,
        len(meta),
        leaf_offset,
        0,
        data_offset,
        len(tile_data),
        len(pairs),
        len(pairs),
        len(pairs),
    )
    header += bytes([1, internal_compression, tile_compression, tile_type, min_zoom, max_zoom])
    header += struct.pack("<iiii", *(round(v * 1e7) for v in bbox))
    center_lon = int(((bbox[0] + bbox[2]) / 2) * 1e7)
    center_lat = int(((bbox[1] + bbox[3]) / 2) * 1e7)
    header += bytes([min_zoom]) + struct.pack("<ii", center_lon, center_lat)
    assert len(header) == 127, len(header)
    path.write_bytes(bytes(header) + root + meta + tile_data)
    return path
