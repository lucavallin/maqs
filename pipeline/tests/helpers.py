"""Builds tiny, valid PMTiles v3 archives so tests never need binaries in git."""

from __future__ import annotations

import functools
import gzip
import io
import json
import math
import struct
from pathlib import Path

from PIL import Image

from maqs.pmtiles_reader import zxy_to_tile_id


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


def _message(*fields: tuple[int, int | bytes]) -> bytes:
    """A protocol buffer message: a varint for a number, a length and the bytes for bytes."""
    out = b""
    for number, value in fields:
        if isinstance(value, int):
            out += _varint(number << 3) + _varint(value)
        else:
            out += _varint(number << 3 | 2) + _varint(len(value)) + value
    return out


def coverage_feature(source: int, *rings: list[tuple[int, int]]) -> bytes:
    """A polygon feature with the layer's `source` value of that index, from rings in tile units
    without the closing point: clockwise on the screen for an outer one."""
    commands: list[int] = []
    across = down = 0
    for ring in rings:
        steps = []
        for x, y in ring:
            steps += [_zigzag(x - across), _zigzag(y - down)]
            across, down = x, y
        commands += [1 << 3 | 1, *steps[:2], (len(ring) - 1) << 3 | 2, *steps[2:], 1 << 3 | 7]
    geometry = b"".join(_varint(value) for value in commands)
    return _message((2, _varint(0) + _varint(source)), (3, 3), (4, geometry))


def coverage_tile(sources: list[str], features: list[bytes]) -> bytes:
    """One vector tile in the shape of Mapterhorn's coverage."""
    values = [(4, _message((1, name.encode()))) for name in sources]
    layer = _message(
        (15, 2), (1, b"coverage"), *((2, f) for f in features), (3, b"source"), *values, (5, 4096)
    )
    return _message((3, layer))


def _zigzag(value: int) -> int:
    return value << 1 if value >= 0 else (-value << 1) - 1


def write_coverage(path: Path, **boxes: tuple[float, float, float, float]) -> Path:
    """Mapterhorn's coverage at zoom 6 with one box in degrees for each source; the world model
    is everywhere."""
    side = 64 * 4096

    def pixel(lon: float, lat: float) -> tuple[int, int]:
        y = (1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2
        return round((lon + 180) / 360 * side), round(y * side)

    tiles: dict[tuple[int, int], list[bytes]] = {}
    for index, (west, south, east, north) in enumerate([(0, 30, 40, 70), *boxes.values()]):
        left, top = pixel(west, north)
        right, bottom = pixel(east, south)
        for x in range(left // 4096, (right - 1) // 4096 + 1):
            for y in range(top // 4096, (bottom - 1) // 4096 + 1):
                a, c = (min(max(v - x * 4096, 0), 4096) for v in (left, right))
                b, d = (min(max(v - y * 4096, 0), 4096) for v in (top, bottom))
                ring = [(a, b), (c, b), (c, d), (a, d)]
                tiles.setdefault((x, y), []).append(coverage_feature(index, ring))
    return write_pmtiles(
        path,
        min_zoom=6,
        max_zoom=6,
        tiles=[
            (zxy_to_tile_id(6, x, y), coverage_tile(["glo30", *boxes], features))
            for (x, y), features in tiles.items()
        ],
    )
