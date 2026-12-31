"""Reads the fixed 127-byte PMTiles v3 header and the metadata JSON, and writes the header's bounds.

Spec: https://github.com/protomaps/PMTiles/blob/main/spec/v3/spec.md (verified 2026-10-07).
Used for validation so the pipeline never parses a tool's human-readable output.
"""

from __future__ import annotations

import json
import re
import struct
import unicodedata
import zlib
from dataclasses import dataclass
from pathlib import Path
from typing import NoReturn

HEADER_SIZE = 127
# The header's bounds and centre are int32 values in units of 1e-7 degrees; the centre's zoom byte
# lies between the two.
MAX_ZOOM_OFFSET = 101
BOUNDS_OFFSET = 102
CENTER_OFFSET = 119
E7 = 10_000_000
MAX_METADATA_BYTES = 8 * 1024 * 1024
COMPRESSION = {0: "unknown", 1: "none", 2: "gzip", 3: "brotli", 4: "zstd"}
TILE_TYPE = {0: "unknown", 1: "mvt", 2: "png", 3: "jpeg", 4: "webp", 5: "avif", 6: "mlt"}
# Foundation reads a number of 18 or more digits as an NSDecimalNumber and refuses the whole
# document when the exponent that leaves falls outside -128 to 127; it read `0.` and 200 zeros, or
# 1.00000000000000001e300, as no number at all (probed on macOS 27.0.1, 2026-12-03). Which
# literals take that path is undocumented, so the bound is on the literal: up to 38 digits and an
# exponent from -90 to 90 keep any such exponent inside the range, and below 18 digits both read
# the same double.
MAX_NUMBER_DIGITS = 38
MAX_NUMBER_EXPONENT = 90
# A key or number is shown cut to this many characters, so a crafted one of megabytes cannot
# flood the log and build-report.json.
MAX_SHOWN = 40
# Foundation reads 512 levels of arrays and objects, the top-level object counted, and refuses the
# whole document beyond that (probed 2026-12-03); Python's json raises a RecursionError somewhere
# past 1,000. The pipeline refuses well below both.
MAX_METADATA_DEPTH = 64
# An unpaired surrogate escape decodes to one of these; Foundation refuses the document over it.
_SURROGATE = re.compile("[\ud800-\udfff]")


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
    lon_min, lat_min, lon_max, lat_max = struct.unpack_from("<iiii", raw, BOUNDS_OFFSET)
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
        bbox=(lon_min / E7, lat_min / E7, lon_max / E7, lat_max / E7),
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


def write_bounds(path: Path, bbox: tuple[float, float, float, float]) -> None:
    """Write `bbox`, in degrees, as the archive's bounds and its middle as the centre, in place.

    Every other byte stays, the centre's zoom included. PMTilesError if `read_header` refuses the
    file, which is then unchanged.
    """
    read_header(path)
    lon_min, lat_min, lon_max, lat_max = (round(v * E7) for v in bbox)
    with path.open("r+b") as f:
        f.seek(BOUNDS_OFFSET)
        f.write(struct.pack("<iiii", lon_min, lat_min, lon_max, lat_max))
        f.seek(CENTER_OFFSET)
        f.write(struct.pack("<ii", (lon_min + lon_max) // 2, (lat_min + lat_max) // 2))


def write_max_zoom(path: Path, zoom: int) -> None:
    """Write `zoom` as the archive's highest zoom, in place; every other byte stays."""
    read_header(path)
    with path.open("r+b") as f:
        f.seek(MAX_ZOOM_OFFSET)
        f.write(bytes([zoom]))


def read_metadata(path: Path, header: Header) -> dict:
    """The metadata JSON object, capped at MAX_METADATA_BYTES before and after inflating.

    Raises PMTilesError when the metadata is truncated, too large, in an internal compression other
    than gzip or none, or not a JSON object, and when it holds what the apps' PMTiles reader
    (Foundation's JSONSerialization) reads differently from Python: a key twice in one object, at
    any depth, a number it may refuse (NaN, an infinity, more than MAX_NUMBER_DIGITS digits or an
    exponent beyond MAX_NUMBER_EXPONENT), nesting deeper than MAX_METADATA_DEPTH, or a lone
    surrogate in a key or string.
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
        text = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise PMTilesError(f"{path}: metadata is not JSON") from exc
    if _deeper_than(text, MAX_METADATA_DEPTH):
        raise PMTilesError(
            f"{path}: metadata nests arrays and objects more than {MAX_METADATA_DEPTH} levels "
            "deep, which the apps' PMTiles reader may refuse along with the archive: write "
            "flatter metadata"
        )
    try:
        metadata = json.loads(
            text,
            object_pairs_hook=_object_with_each_key_once,
            parse_constant=_refuse_constant,
            parse_float=_readable_float,
            parse_int=_readable_int,
        )
    except _ReadDifferentlyError as exc:
        raise PMTilesError(f"{path}: metadata {exc}") from exc
    except json.JSONDecodeError as exc:
        raise PMTilesError(f"{path}: metadata is not JSON") from exc
    if not isinstance(metadata, dict):
        raise PMTilesError(f"{path}: metadata is not a JSON object")
    return metadata


class _ReadDifferentlyError(ValueError):
    """JSON that Python's json reads one way and Foundation's JSONSerialization, which the apps'
    PMTiles reader uses, another or not at all."""


def _shown(text: str) -> str:
    return text if len(text) <= MAX_SHOWN else f"{text[:MAX_SHOWN]}... ({len(text)} characters)"


def _deeper_than(text: str, limit: int) -> bool:
    """Whether the JSON text nests arrays and objects more than `limit` levels deep, the top-level
    one counted, found before parsing so a deep document never reaches the parser's recursion.

    One pass over the characters, which stops at the first level past the limit; brackets inside
    strings are text, and a string that never ends runs to the end of the text, where the parser
    then refuses it. In a malformed document the count may run high, which only refuses it sooner.
    """
    depth = 0
    in_string = escaped = False
    for char in text:
        if in_string:
            if escaped:
                escaped = False
            elif char == "\\":
                escaped = True
            elif char == '"':
                in_string = False
        elif char == '"':
            in_string = True
        elif char in "[{":
            depth += 1
            if depth > limit:
                return True
        elif char in "]}":
            depth -= 1
    return False


def _has_lone_surrogate(value: object) -> bool:
    """Whether a string, or a string in a list at any depth, holds a lone surrogate. An object's
    own strings are checked when that object is read."""
    if isinstance(value, str):
        return _SURROGATE.search(value) is not None
    if isinstance(value, list):
        return any(_has_lone_surrogate(item) for item in value)
    return False


def _lone_surrogate(where: str) -> _ReadDifferentlyError:
    return _ReadDifferentlyError(
        f"has a lone surrogate in {where}, an unpaired \\uD800 to \\uDFFF escape that the apps' "
        "PMTiles reader refuses along with the archive: write the character itself or both "
        "halves of its pair"
    )


def _object_with_each_key_once(pairs: list[tuple[str, object]]) -> dict:
    # Python keeps the last of two equal keys and Foundation the first (checked 2026-12-03), and
    # the reader's Swift dictionary also counts two canonically equivalent spellings, such as
    # U+00E9 and e with U+0301, as one key: NFC makes them equal here too.
    result: dict = {}
    seen: set[str] = set()
    for key, value in pairs:
        if _has_lone_surrogate(key):
            raise _lone_surrogate(f"the key {_shown(repr(key))}")
        if _has_lone_surrogate(value):
            raise _lone_surrogate(f"the value of {_shown(repr(key))}")
        normalized = unicodedata.normalize("NFC", key)
        if normalized in seen:
            raise _ReadDifferentlyError(
                f"has the key {_shown(repr(key))} twice in one object, which Python reads as its "
                "last value and the apps' PMTiles reader as its first: write each key once"
            )
        seen.add(normalized)
        result[key] = value
    return result


def _unreadable_number(number: str) -> _ReadDifferentlyError:
    return _ReadDifferentlyError(
        f"has the number {_shown(number)}, which the apps' PMTiles reader may refuse along with "
        f"the archive: write a finite number of at most {MAX_NUMBER_DIGITS} digits with an "
        f"exponent from -{MAX_NUMBER_EXPONENT} to {MAX_NUMBER_EXPONENT}"
    )


def _refuse_constant(name: str) -> NoReturn:
    # NaN, Infinity and -Infinity, which Python reads and JSON does not have.
    raise _unreadable_number(name)


def _check_number(text: str) -> None:
    mantissa, _, exponent = text.lower().partition("e")
    digits = sum(char in "0123456789" for char in mantissa)
    # The length test comes first, so int() never meets an exponent of thousands of digits.
    if (
        digits > MAX_NUMBER_DIGITS
        or len(exponent) > 4
        or abs(int(exponent or "0")) > MAX_NUMBER_EXPONENT
    ):
        raise _unreadable_number(text)


def _readable_float(text: str) -> float:
    _check_number(text)
    return float(text)


def _readable_int(text: str) -> int:
    _check_number(text)
    return int(text)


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
