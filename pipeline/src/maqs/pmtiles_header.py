"""Reads the fixed 127-byte PMTiles v3 header and the metadata JSON.

Spec: https://github.com/protomaps/PMTiles/blob/main/spec/v3/spec.md (verified 2026-10-07).
Used for validation so the pipeline never parses a tool's human-readable output.
"""

from __future__ import annotations

import json
import struct
import zlib
from dataclasses import dataclass
from pathlib import Path

HEADER_SIZE = 127
MAX_METADATA_BYTES = 8 * 1024 * 1024
COMPRESSION = {0: "unknown", 1: "none", 2: "gzip", 3: "brotli", 4: "zstd"}
TILE_TYPE = {0: "unknown", 1: "mvt", 2: "png", 3: "jpeg", 4: "webp", 5: "avif", 6: "mlt"}


class PMTilesError(ValueError):
    """The file is not a readable PMTiles v3 archive."""


@dataclass(frozen=True)
class Header:
    """The fixed header, with the compressions and tile type as names and the bbox in degrees.

    A code of 0, or one the spec does not define, reads as `unknown`.
    """

    root_dir_offset: int
    root_dir_length: int
    metadata_offset: int
    metadata_length: int
    leaf_dirs_offset: int
    leaf_dirs_length: int
    tile_data_offset: int
    tile_data_length: int
    addressed_tiles: int
    tile_entries: int
    tile_contents: int
    clustered: bool
    internal_compression: str
    tile_compression: str
    tile_type: str
    min_zoom: int
    max_zoom: int
    bbox: tuple[float, float, float, float]


def read_header(path: Path) -> Header:
    """The archive's header; PMTilesError if it is short, not v3, or a section overruns the file."""
    with path.open("rb") as f:
        raw = f.read(HEADER_SIZE)
    if len(raw) < HEADER_SIZE:
        raise PMTilesError(f"{path}: truncated header ({len(raw)} of {HEADER_SIZE} bytes)")
    if raw[:7] != b"PMTiles" or raw[7] != 3:
        raise PMTilesError(f"{path}: not a PMTiles v3 archive")
    offsets = struct.unpack_from("<QQQQQQQQQQQ", raw, 8)
    clustered, internal, tile_comp, tile_type, min_zoom, max_zoom = raw[96:102]
    lon_min, lat_min, lon_max, lat_max = struct.unpack_from("<iiii", raw, 102)
    header = Header(
        *offsets[:8],
        addressed_tiles=offsets[8],
        tile_entries=offsets[9],
        tile_contents=offsets[10],
        clustered=clustered == 1,
        internal_compression=COMPRESSION.get(internal, "unknown"),
        tile_compression=COMPRESSION.get(tile_comp, "unknown"),
        tile_type=TILE_TYPE.get(tile_type, "unknown"),
        min_zoom=min_zoom,
        max_zoom=max_zoom,
        bbox=(lon_min / 1e7, lat_min / 1e7, lon_max / 1e7, lat_max / 1e7),
    )
    file_size = path.stat().st_size
    sections = {
        "root directory": (header.root_dir_offset, header.root_dir_length),
        "metadata": (header.metadata_offset, header.metadata_length),
        "leaf directories": (header.leaf_dirs_offset, header.leaf_dirs_length),
        "tile data": (header.tile_data_offset, header.tile_data_length),
    }
    for name, (offset, length) in sections.items():
        if offset + length > file_size:
            raise PMTilesError(
                f"{path}: truncated {name} (ends at {offset + length}, file is {file_size} bytes)"
            )
    return header


def read_metadata(path: Path, header: Header) -> dict:
    """The metadata JSON object, capped at MAX_METADATA_BYTES before and after inflating.

    Raises PMTilesError when the metadata is truncated, too large, in an internal compression other
    than gzip or none, or not a JSON object.
    """
    # Bound the read by the cap and the file size so a hostile length cannot force a huge
    # allocation.
    if header.metadata_length > MAX_METADATA_BYTES:
        raise PMTilesError(
            f"{path}: metadata length {header.metadata_length} exceeds {MAX_METADATA_BYTES} bytes"
        )
    if header.metadata_offset + header.metadata_length > path.stat().st_size:
        raise PMTilesError(f"{path}: truncated metadata")
    with path.open("rb") as f:
        f.seek(header.metadata_offset)
        raw = f.read(header.metadata_length)
    if len(raw) < header.metadata_length:
        raise PMTilesError(f"{path}: truncated metadata")
    if header.internal_compression == "gzip":
        try:
            raw = inflate_gzip(raw, MAX_METADATA_BYTES)
        except _InflateLimitError as exc:
            raise PMTilesError(f"{path}: metadata exceeds {MAX_METADATA_BYTES} bytes") from exc
        except PMTilesError as exc:
            raise PMTilesError(f"{path}: metadata is not valid gzip") from exc
    elif header.internal_compression != "none":
        raise PMTilesError(
            f"{path}: unsupported internal compression {header.internal_compression}"
        )
    try:
        metadata = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise PMTilesError(f"{path}: metadata is not JSON") from exc
    if not isinstance(metadata, dict):
        raise PMTilesError(f"{path}: metadata is not a JSON object")
    return metadata


class _InflateLimitError(PMTilesError):
    """Gzip output reached the caller's cap."""


def inflate_gzip(data: bytes, max_bytes: int) -> bytes:
    """Decompress gzip, refusing output beyond max_bytes (gzip bombs)."""
    decompressor = zlib.decompressobj(wbits=31)
    try:
        out = decompressor.decompress(data, max_bytes + 1)
    except zlib.error as exc:
        raise PMTilesError("invalid gzip data") from exc
    if len(out) > max_bytes or decompressor.unconsumed_tail:
        raise _InflateLimitError(f"inflated data exceeds {max_bytes} bytes")
    if not decompressor.eof:
        raise PMTilesError("invalid gzip data")
    return out
