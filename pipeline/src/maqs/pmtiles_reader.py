"""Tile lookup in a local PMTiles v3 archive: Hilbert tile ids, directories, leaf directories.

Everything is bounds-checked against the file; a corrupt directory or an oversized tile is a
PMTilesError. Only what the terrain sampler needs; the Swift reader mirrors it. Like the Swift
reader, it keeps parsed leaf directories in a small cache, so the lookups under one leaf parse it
once.
"""

from __future__ import annotations

import zlib
from bisect import bisect_right
from collections import OrderedDict
from collections.abc import Iterator, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import BinaryIO

from maqs.pmtiles_header import Header, PMTilesError, inflate_gzip, read_header

MAX_TILE_BYTES = 64 * 1024 * 1024
MAX_DIRECTORY_BYTES = 16 * 1024 * 1024
# The parsed leaf directories an archive keeps, counted in entries rather than leaves (a leaf counts
# at least one, so empty leaves cannot grow the cache): about 11 MiB of Entry objects at the 168
# bytes each tracemalloc measured on CPython 3.12. A leaf over the bound, as a 16 MiB directory of
# one-byte varints is (4.2 million entries, about 700 MiB parsed), is parsed for its lookup and
# not kept, so a hostile archive costs no more memory than it did without the cache.
LEAF_CACHE_ENTRIES = 65_536


def zxy_to_tile_id(z: int, x: int, y: int) -> int:
    """The PMTiles v3 tile id: position along the Hilbert curve, after all lower zooms."""
    if z < 0 or z > 31:
        raise ValueError(f"zoom {z} out of range 0..31")
    n = 1 << z
    if not (0 <= x < n and 0 <= y < n):
        raise ValueError(f"tile {x}/{y} out of range for zoom {z}")
    acc = ((1 << (2 * z)) - 1) // 3  # tiles in all lower zooms
    d = 0
    s = n >> 1
    while s > 0:
        rx = 1 if x & s else 0
        ry = 1 if y & s else 0
        d += s * s * ((3 * rx) ^ ry)
        if ry == 0:
            if rx == 1:
                x, y = n - 1 - x, n - 1 - y
            x, y = y, x
        s >>= 1
    return acc + d


def tile_id_to_zxy(tile_id: int) -> tuple[int, int, int]:
    """The z, x and y of a PMTiles v3 tile id, the inverse of `zxy_to_tile_id`."""
    if tile_id < 0:
        raise ValueError(f"tile id {tile_id} is negative")
    z = acc = 0
    while tile_id >= acc + (1 << (2 * z)):
        acc += 1 << (2 * z)
        z += 1
        if z > 31:
            raise ValueError(f"tile id {tile_id} is beyond zoom 31")
    d = tile_id - acc
    x = y = 0
    s = 1
    while s < 1 << z:
        rx = 1 & (d // 2)
        ry = 1 & (d ^ rx)
        if ry == 0:
            if rx == 1:
                x, y = s - 1 - x, s - 1 - y
            x, y = y, x
        x += s * rx
        y += s * ry
        d //= 4
        s *= 2
    return z, x, y


@dataclass(frozen=True)
class Entry:
    """One directory entry: a run of `run_length` identical tiles from `tile_id`, or a leaf at 0.

    `offset` counts from the start of the tile data section, or of the leaf section for a leaf.
    """

    tile_id: int
    offset: int
    length: int
    run_length: int  # 0 = pointer to a leaf directory


def _read_varint(data: bytes, pos: int) -> tuple[int, int]:
    result = shift = 0
    while True:
        if pos >= len(data):
            raise PMTilesError("truncated directory varint")
        byte = data[pos]
        pos += 1
        result |= (byte & 0x7F) << shift
        if byte < 0x80:
            return result, pos
        shift += 7
        if shift > 63:
            raise PMTilesError("directory varint too long")


def read_directory(data: bytes) -> list[Entry]:
    """The entries of a decompressed directory; PMTilesError when it is truncated or corrupt."""
    count, pos = _read_varint(data, 0)
    # Each entry needs at least four bytes, so a larger count is corrupt (and must not drive
    # a huge allocation).
    if count * 4 > len(data):
        raise PMTilesError(f"directory claims {count} entries in {len(data)} bytes")
    ids: list[int] = []
    last = 0
    for _ in range(count):
        delta, pos = _read_varint(data, pos)
        last += delta
        ids.append(last)
    runs: list[int] = []
    for _ in range(count):
        value, pos = _read_varint(data, pos)
        runs.append(value)
    lengths: list[int] = []
    for _ in range(count):
        value, pos = _read_varint(data, pos)
        lengths.append(value)
    offsets: list[int] = []
    for i in range(count):
        value, pos = _read_varint(data, pos)
        if value == 0 and i > 0:
            offsets.append(offsets[i - 1] + lengths[i - 1])
        else:
            offsets.append(value - 1)
        if offsets[i] < 0:
            raise PMTilesError("directory entry has a negative tile offset")
    return [Entry(ids[i], offsets[i], lengths[i], runs[i]) for i in range(count)]


def find_entry(entries: Sequence[Entry], tile_id: int) -> Entry | None:
    """The last entry at or before `tile_id` when a leaf pointer or a run holding it; else None."""
    i = bisect_right(entries, tile_id, key=lambda e: e.tile_id) - 1
    if i < 0:
        return None
    entry = entries[i]
    if entry.run_length == 0:
        return entry  # leaf pointer: covers every id from its tile_id to the next entry
    if tile_id < entry.tile_id + entry.run_length:
        return entry
    return None


class PMTilesArchive:
    """Tile lookups in one local archive, every read checked against its section and capped.

    Parsed leaf directories are cached up to LEAF_CACHE_ENTRIES entries.
    """

    def __init__(self, path: Path) -> None:
        """Read the header and the root directory; PMTilesError when either is unreadable."""
        self.path = path
        self.header: Header = read_header(path)
        self._root = self._directory(self.header.root_dir_offset, self.header.root_dir_length)
        # (offset, length) in the leaf section -> (parsed leaf, its cost), least recently used
        # first.
        self._leaves: OrderedDict[tuple[int, int], tuple[list[Entry], int]] = OrderedDict()
        self._leaf_entries = 0

    def _read(self, offset: int, length: int) -> bytes:
        with self.path.open("rb") as f:
            f.seek(offset)
            data = f.read(length)
        if len(data) != length:
            raise PMTilesError(f"{self.path}: truncated read at {offset}+{length}")
        return data

    def _section(self, offset: int, length: int, cap: int) -> bytes:
        if length > cap:
            raise PMTilesError(f"{self.path}: section of {length} bytes exceeds {cap}")
        raw = self._read(offset, length)
        compression = self.header.internal_compression
        if compression == "gzip":
            return self._inflate(raw, cap)
        if compression == "none":
            return raw
        raise PMTilesError(f"{self.path}: unsupported internal compression {compression}")

    def _directory(self, offset: int, length: int) -> list[Entry]:
        """The directory section at `offset`. read_directory sees only bytes, so its errors gain
        the archive's path here; the section's own errors carry it already."""
        data = self._section(offset, length, MAX_DIRECTORY_BYTES)
        try:
            return read_directory(data)
        except PMTilesError as exc:
            raise PMTilesError(f"{self.path}: {exc}") from exc

    def _leaf(self, offset: int, length: int) -> list[Entry]:
        """The leaf directory at `offset` in the leaf section, parsed once while cached."""
        key = (offset, length)
        if key in self._leaves:
            self._leaves.move_to_end(key)
            return self._leaves[key][0]
        leaf = self._directory(self.header.leaf_dirs_offset + offset, length)
        cost = max(1, len(leaf))
        if cost <= LEAF_CACHE_ENTRIES:
            self._leaves[key] = (leaf, cost)
            self._leaf_entries += cost
            while self._leaf_entries > LEAF_CACHE_ENTRIES:
                _, (_, evicted) = self._leaves.popitem(last=False)
                self._leaf_entries -= evicted
        return leaf

    def _inflate(self, raw: bytes, cap: int) -> bytes:
        """inflate_gzip, its errors prefixed with the archive's path, which its bytes lack."""
        try:
            return inflate_gzip(raw, cap)
        except PMTilesError as exc:
            raise PMTilesError(f"{self.path}: {exc}") from exc

    def tile(self, z: int, x: int, y: int) -> bytes | None:
        """The decompressed tile, or None when the archive has no such tile."""
        tile_id = zxy_to_tile_id(z, x, y)
        entry = find_entry(self._root, tile_id)
        if entry is not None and entry.run_length == 0:
            if entry.offset + entry.length > self.header.leaf_dirs_length:
                raise PMTilesError(f"{self.path}: leaf directory beyond the leaf section")
            entry = find_entry(self._leaf(entry.offset, entry.length), tile_id)
            if entry is not None and entry.run_length == 0:
                raise PMTilesError(f"{self.path}: nested leaf directories are not supported")
        if entry is None:
            return None
        if entry.length > MAX_TILE_BYTES:
            raise PMTilesError(
                f"{self.path}: tile of {entry.length} bytes exceeds {MAX_TILE_BYTES}"
            )
        if entry.offset + entry.length > self.header.tile_data_length:
            raise PMTilesError(f"{self.path}: tile entry beyond the tile data section")
        raw = self._read(self.header.tile_data_offset + entry.offset, entry.length)
        compression = self.header.tile_compression
        if compression == "gzip":
            return self._inflate(raw, MAX_TILE_BYTES)
        if compression == "none":
            return raw
        raise PMTilesError(f"{self.path}: unsupported tile compression {compression}")

    def tile_heads(self, size: int) -> Iterator[tuple[int, bytes]]:
        """Each tile entry's id and the first `size` bytes of its tile, decompressed, in tile id
        order: enough to read an image header without decoding the rest. An uncompressed tile is
        read only that far, a gzip one whole. Leaf directories are read one at a time and not
        cached."""
        with self.path.open("rb") as f:
            for entry in self._tile_entries():
                yield entry.tile_id, self._head(f, entry, size)

    def _tile_entries(self) -> Iterator[Entry]:
        for entry in self._root:
            if entry.run_length > 0:
                yield entry
                continue
            if entry.offset + entry.length > self.header.leaf_dirs_length:
                raise PMTilesError(f"{self.path}: leaf directory beyond the leaf section")
            for inner in self._directory(self.header.leaf_dirs_offset + entry.offset, entry.length):
                if inner.run_length == 0:
                    raise PMTilesError(f"{self.path}: nested leaf directories are not supported")
                yield inner

    def _head(self, f: BinaryIO, entry: Entry, size: int) -> bytes:
        if entry.length > MAX_TILE_BYTES:
            raise PMTilesError(
                f"{self.path}: tile of {entry.length} bytes exceeds {MAX_TILE_BYTES}"
            )
        if entry.offset + entry.length > self.header.tile_data_length:
            raise PMTilesError(f"{self.path}: tile entry beyond the tile data section")
        f.seek(self.header.tile_data_offset + entry.offset)
        compression = self.header.tile_compression
        if compression == "none":
            return f.read(min(size, entry.length))
        if compression == "gzip":
            # The whole tile, capped above, since the compressed bytes a prefix needs vary.
            try:
                return zlib.decompressobj(wbits=31).decompress(f.read(entry.length), size)
            except zlib.error as exc:
                raise PMTilesError(f"{self.path}: invalid gzip data") from exc
        raise PMTilesError(f"{self.path}: unsupported tile compression {compression}")
