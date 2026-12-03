import gzip
import struct

import pytest

from maqs import pmtiles_reader
from maqs.pmtiles_header import PMTilesError
from maqs.pmtiles_reader import (
    Entry,
    PMTilesArchive,
    find_entry,
    read_directory,
    tile_id_to_zxy,
    zxy_to_tile_id,
)
from tests.helpers import _varint, write_pmtiles


@pytest.mark.parametrize(
    "zxy, tile_id",
    [
        ((0, 0, 0), 0),
        ((1, 0, 0), 1),
        ((1, 0, 1), 2),
        ((1, 1, 1), 3),
        ((1, 1, 0), 4),
        ((2, 0, 0), 5),
    ],
)
def test_zxy_to_tile_id_matches_the_spec_order(zxy, tile_id):
    assert zxy_to_tile_id(*zxy) == tile_id


def test_zxy_to_tile_id_rejects_out_of_range():
    with pytest.raises(ValueError, match="out of range"):
        zxy_to_tile_id(1, 2, 0)
    with pytest.raises(ValueError, match="out of range"):
        zxy_to_tile_id(32, 0, 0)


def test_read_directory_decodes_deltas_and_implicit_offsets():
    # two entries: id 5 len 10 at offset 0, id 7 len 20 at offset 10 (implicit), one leaf
    # pointer id 9
    data = (
        _varint(3)
        + _varint(5)
        + _varint(2)
        + _varint(2)
        + _varint(1)
        + _varint(1)
        + _varint(0)
        + _varint(10)
        + _varint(20)
        + _varint(99)
        + _varint(1)
        + _varint(0)
        + _varint(501)
    )
    entries = read_directory(data)
    assert entries == [Entry(5, 0, 10, 1), Entry(7, 10, 20, 1), Entry(9, 500, 99, 0)]
    assert find_entry(entries, 5) == entries[0] and find_entry(entries, 7) == entries[1]
    assert find_entry(entries, 6) is None and find_entry(entries, 9) == entries[2]


def test_read_directory_run_length_covers_a_range():
    data = _varint(1) + _varint(10) + _varint(4) + _varint(8) + _varint(1)
    (entry,) = read_directory(data)
    assert entry == Entry(10, 0, 8, 4)
    assert find_entry([entry], 13) == entry and find_entry([entry], 14) is None


def test_read_directory_rejects_truncated_data():
    with pytest.raises(PMTilesError, match="directory claims"):
        read_directory(_varint(2) + _varint(5))


def test_read_directory_rejects_a_varint_cut_off_by_the_end_of_the_data():
    # One entry passes the count check; its offset varint has a continuation bit and no next byte.
    with pytest.raises(PMTilesError, match="truncated directory varint"):
        read_directory(_varint(1) + b"\x05\x01\x01\x80")


def test_read_directory_rejects_a_varint_longer_than_ten_bytes():
    with pytest.raises(PMTilesError, match="directory varint too long"):
        read_directory(b"\x80" * 10 + b"\x01" + bytes(60))


def test_an_empty_directory_finds_no_tile():
    # The spec requires at least one entry, but the reference readers accept an empty one.
    entries = read_directory(_varint(0))
    assert entries == [] and find_entry(entries, 0) is None


def test_read_directory_rejects_an_entry_count_larger_than_the_data():
    with pytest.raises(PMTilesError, match="directory claims"):
        read_directory(_varint(1_000_000_000) + _varint(1))


def test_archive_returns_the_decompressed_tile(tmp_path):
    tile_id = zxy_to_tile_id(12, 2187, 1455)
    p = write_pmtiles(
        tmp_path / "a.pmtiles", tile_type=1, max_zoom=12, tile=b"hello-tile", tile_id=tile_id
    )
    archive = PMTilesArchive(p)
    assert archive.tile(12, 2187, 1455) == b"hello-tile"
    assert archive.tile(12, 2188, 1455) is None


def test_archive_returns_uncompressed_tile_as_is(tmp_path):
    p = write_pmtiles(
        tmp_path / "t.pmtiles",
        tile_type=4,
        max_zoom=12,
        tile_compression=1,
        tile=b"RIFF....",
        tile_id=zxy_to_tile_id(12, 1, 1),
    )
    assert PMTilesArchive(p).tile(12, 1, 1) == b"RIFF...."


def _write_leaf_archive(
    tmp_path,
    root_leaf_offset_varint=1,
    leaf_run_length=1,
    root_leaf_length=None,
    leaf_directory=None,
):
    tile_id = zxy_to_tile_id(12, 5, 6)
    tile = b"leaf-tile"
    if leaf_directory is None:
        leaf_directory = (
            _varint(1)
            + _varint(tile_id)
            + _varint(leaf_run_length)
            + _varint(len(tile))
            + _varint(1)
        )
    leaf = gzip.compress(leaf_directory, mtime=0)
    leaf_length = len(leaf) if root_leaf_length is None else root_leaf_length
    # root: one leaf pointer (run length 0) at leaf offset 0
    root = gzip.compress(
        _varint(1)
        + _varint(0)
        + _varint(0)
        + _varint(leaf_length)
        + _varint(root_leaf_offset_varint)
    )
    meta = gzip.compress(b"{}", mtime=0)
    root_off = 127
    meta_off = root_off + len(root)
    leaf_off = meta_off + len(meta)
    data_off = leaf_off + len(leaf)
    header = bytearray(b"PMTiles\x03")
    header += struct.pack(
        "<QQQQQQQQQQQ",
        root_off,
        len(root),
        meta_off,
        len(meta),
        leaf_off,
        len(leaf),
        data_off,
        len(tile),
        1,
        1,
        1,
    )
    header += bytes([1, 2, 1, 1, 0, 12]) + struct.pack("<iiii", 0, 0, 1, 1)
    header += bytes([0]) + struct.pack("<ii", 0, 0)
    p = tmp_path / "leaf.pmtiles"
    p.write_bytes(bytes(header) + root + meta + leaf + tile)
    return p


def test_archive_follows_a_leaf_directory(tmp_path):
    archive = PMTilesArchive(_write_leaf_archive(tmp_path))
    assert archive.tile(12, 5, 6) == b"leaf-tile"
    assert archive.tile(12, 5, 7) is None


def _write_archive_with_leaves(tmp_path, tiles):
    """An archive whose root points at one leaf per tile, each leaf holding that one tile."""
    tiles = sorted((zxy_to_tile_id(*zxy), data) for zxy, data in tiles)
    leaves = [
        gzip.compress(
            _varint(1) + _varint(tile_id) + _varint(1) + _varint(len(data)) + _varint(offset + 1),
            mtime=0,
        )
        for (tile_id, data), offset in zip(
            tiles, [sum(len(d) for _, d in tiles[:i]) for i in range(len(tiles))], strict=True
        )
    ]
    # Each leaf pointer covers the ids from its first tile up to the next pointer's.
    starts = [0] + [tile_id for tile_id, _ in tiles[1:]]
    root = (
        _varint(len(tiles))
        + b"".join(_varint(b - a) for a, b in zip([0, *starts], starts, strict=False))
        + _varint(0) * len(tiles)
        + b"".join(_varint(len(leaf)) for leaf in leaves)
        + _varint(1)
        + _varint(0) * (len(tiles) - 1)
    )
    root = gzip.compress(root, mtime=0)
    meta = gzip.compress(b"{}", mtime=0)
    leaf_section = b"".join(leaves)
    tile_data = b"".join(data for _, data in tiles)
    root_off = 127
    meta_off = root_off + len(root)
    leaf_off = meta_off + len(meta)
    data_off = leaf_off + len(leaf_section)
    header = bytearray(b"PMTiles\x03")
    header += struct.pack(
        "<QQQQQQQQQQQ",
        root_off,
        len(root),
        meta_off,
        len(meta),
        leaf_off,
        len(leaf_section),
        data_off,
        len(tile_data),
        len(tiles),
        len(tiles),
        len(tiles),
    )
    header += bytes([1, 2, 1, 1, 0, 12]) + struct.pack("<iiii", 0, 0, 1, 1)
    header += bytes([0]) + struct.pack("<ii", 0, 0)
    p = tmp_path / "leaves.pmtiles"
    p.write_bytes(bytes(header) + root + meta + leaf_section + tile_data)
    return p


def _count_parses(monkeypatch):
    """The entry count of every directory the reader parses, in order."""
    parsed = []
    real = pmtiles_reader.read_directory

    def counting(data):
        entries = real(data)
        parsed.append(len(entries))
        return entries

    monkeypatch.setattr(pmtiles_reader, "read_directory", counting)
    return parsed


def test_a_leaf_directory_is_parsed_once_for_the_lookups_under_it(tmp_path, monkeypatch):
    parsed = _count_parses(monkeypatch)
    archive = PMTilesArchive(_write_leaf_archive(tmp_path))
    assert archive.tile(12, 5, 6) == b"leaf-tile"
    assert archive.tile(12, 5, 7) is None
    assert archive.tile(12, 5, 6) == b"leaf-tile"
    assert len(parsed) == 2  # the root, then the leaf once


def test_a_leaf_over_the_cache_bound_is_parsed_for_each_lookup(tmp_path, monkeypatch):
    # What a hostile 16 MiB leaf gets: parsed when needed, never held.
    monkeypatch.setattr(pmtiles_reader, "LEAF_CACHE_ENTRIES", 0)
    parsed = _count_parses(monkeypatch)
    archive = PMTilesArchive(_write_leaf_archive(tmp_path))
    assert archive.tile(12, 5, 6) == b"leaf-tile"
    assert archive.tile(12, 5, 6) == b"leaf-tile"
    assert len(parsed) == 3


def test_the_leaf_cache_drops_the_least_recently_used_leaf_at_its_bound(tmp_path, monkeypatch):
    a, b, c = (12, 5, 6), (12, 1000, 1000), (12, 4000, 100)
    path = _write_archive_with_leaves(tmp_path, [(a, b"tile-a"), (b, b"tile-b"), (c, b"tile-c")])
    monkeypatch.setattr(pmtiles_reader, "LEAF_CACHE_ENTRIES", 2)  # two one-entry leaves
    parsed = _count_parses(monkeypatch)
    archive = PMTilesArchive(path)
    for zxy, data in [(a, b"tile-a"), (b, b"tile-b"), (a, b"tile-a"), (c, b"tile-c")]:
        assert archive.tile(*zxy) == data
    assert len(parsed) == 4  # the root and each leaf once
    assert archive.tile(*a) == b"tile-a"  # used after b, so c pushed b out, not a
    assert len(parsed) == 4
    assert archive.tile(*b) == b"tile-b"
    assert len(parsed) == 5


def test_archive_rejects_tile_beyond_eof(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles", max_zoom=12, tile=b"x" * 100, tile_id=0)
    data = bytearray(p.read_bytes())
    # inflate the tile data length in the header (bytes 64..72) past the file end
    data[64:72] = (10_000).to_bytes(8, "little")
    p.write_bytes(bytes(data))
    with pytest.raises(PMTilesError, match="truncated"):
        PMTilesArchive(p)


def test_archive_rejects_entry_beyond_the_tile_data_section(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles", max_zoom=12, tile=b"x" * 100, tile_id=0)
    data = bytearray(p.read_bytes())
    # shrink the declared tile data length so the directory entry points past it
    data[64:72] = (10).to_bytes(8, "little")
    p.write_bytes(bytes(data))
    with pytest.raises(PMTilesError, match="beyond the tile data"):
        PMTilesArchive(p).tile(0, 0, 0)


def test_archive_rejects_gzip_bomb_tile(tmp_path):
    bomb = gzip.compress(b"\0" * (70 * 1024 * 1024), mtime=0)
    p = tmp_path / "b.pmtiles"
    # write the archive with the precompressed blob by bypassing the helper's compression
    write_pmtiles(p, max_zoom=12, tile_compression=1, tile=bomb, tile_id=0)
    data = bytearray(p.read_bytes())
    data[98] = 2  # declare gzip tile compression
    p.write_bytes(bytes(data))
    with pytest.raises(PMTilesError, match="exceeds"):
        PMTilesArchive(p).tile(0, 0, 0)


def test_archive_rejects_leaf_pointer_beyond_the_leaf_section(tmp_path):
    p = _write_leaf_archive(tmp_path, root_leaf_offset_varint=1000)
    with pytest.raises(PMTilesError, match="beyond the leaf section"):
        PMTilesArchive(p).tile(12, 5, 6)


def test_archive_rejects_unsupported_tile_compression(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles", max_zoom=12, tile_compression=1, tile_id=0)
    data = bytearray(p.read_bytes())
    data[98] = 3  # brotli
    p.write_bytes(bytes(data))
    with pytest.raises(PMTilesError, match="unsupported tile compression"):
        PMTilesArchive(p).tile(0, 0, 0)


def test_archive_rejects_a_leaf_entry_that_points_at_another_leaf(tmp_path):
    p = _write_leaf_archive(tmp_path, leaf_run_length=0)
    with pytest.raises(PMTilesError, match="nested leaf directories are not supported"):
        PMTilesArchive(p).tile(12, 5, 6)


def test_archive_rejects_a_zero_length_leaf_entry(tmp_path):
    # The spec forbids length 0; the empty gzip section is a typed error, not a crash.
    p = _write_leaf_archive(tmp_path, root_leaf_length=0)
    with pytest.raises(PMTilesError, match="invalid gzip data"):
        PMTilesArchive(p).tile(12, 5, 6)


def test_a_zero_length_tile_entry_reads_empty_uncompressed_and_fails_under_gzip(tmp_path):
    # The spec forbids length 0; either way the read neither crashes nor allocates unbounded.
    p = write_pmtiles(tmp_path / "z.pmtiles", max_zoom=12, tile_compression=1, tile=b"", tile_id=0)
    assert PMTilesArchive(p).tile(0, 0, 0) == b""
    data = bytearray(p.read_bytes())
    data[98] = 2  # declare gzip tile compression
    p.write_bytes(bytes(data))
    with pytest.raises(PMTilesError, match="invalid gzip data"):
        PMTilesArchive(p).tile(0, 0, 0)


def test_archive_rejects_unsupported_internal_compression(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles", max_zoom=12)
    data = bytearray(p.read_bytes())
    data[97] = 3  # brotli
    p.write_bytes(bytes(data))
    with pytest.raises(PMTilesError, match="unsupported internal compression brotli"):
        PMTilesArchive(p)


# The cap tests use uncompressed sections so the cap's own message is what matches: under gzip,
# inflate_gzip's limit would raise "exceeds" as well.


def test_archive_refuses_a_tile_over_the_tile_cap(tmp_path, monkeypatch):
    monkeypatch.setattr(pmtiles_reader, "MAX_TILE_BYTES", 1)
    p = write_pmtiles(tmp_path / "a.pmtiles", max_zoom=12, tile_compression=1, tile_id=0)
    with pytest.raises(PMTilesError, match="tile of 2 bytes exceeds 1"):
        PMTilesArchive(p).tile(0, 0, 0)


def test_archive_refuses_a_directory_over_the_directory_cap(tmp_path, monkeypatch):
    monkeypatch.setattr(pmtiles_reader, "MAX_DIRECTORY_BYTES", 1)
    p = write_pmtiles(tmp_path / "a.pmtiles", max_zoom=12, internal_compression=1)
    with pytest.raises(PMTilesError, match="section of 5 bytes exceeds 1"):
        PMTilesArchive(p)


def test_read_directory_rejects_a_first_entry_with_offset_zero():
    data = _varint(1) + _varint(0) + _varint(1) + _varint(5) + _varint(0)
    with pytest.raises(PMTilesError, match="negative tile offset"):
        read_directory(data)


def _root_directory_with_too_many_entries(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles", max_zoom=12, internal_compression=1)
    data = bytearray(p.read_bytes())
    data[127] = 0x7F  # the root's entry count: 127 entries cannot fit in its five bytes
    p.write_bytes(bytes(data))
    return p


def _tile_that_is_not_gzip(tmp_path):
    p = write_pmtiles(
        tmp_path / "a.pmtiles", max_zoom=12, tile_compression=1, tile=b"not gzip", tile_id=0
    )
    data = bytearray(p.read_bytes())
    data[98] = 2  # declare gzip tile compression
    p.write_bytes(bytes(data))
    return p


@pytest.mark.parametrize(
    "build, read, message",
    [
        pytest.param(
            _root_directory_with_too_many_entries,
            PMTilesArchive,
            "directory claims 127 entries",
            id="root-directory",
        ),
        pytest.param(
            lambda tmp_path: _write_leaf_archive(tmp_path, leaf_directory=_varint(100)),
            lambda p: PMTilesArchive(p).tile(12, 5, 6),
            "directory claims 100 entries",
            id="leaf-directory",
        ),
        pytest.param(
            lambda tmp_path: _write_leaf_archive(tmp_path, root_leaf_length=0),
            lambda p: PMTilesArchive(p).tile(12, 5, 6),
            "invalid gzip data",
            id="leaf-section-gzip",
        ),
        pytest.param(
            _tile_that_is_not_gzip,
            lambda p: PMTilesArchive(p).tile(0, 0, 0),
            "invalid gzip data",
            id="tile-gzip",
        ),
    ],
)
def test_an_error_from_a_corrupt_section_names_the_archive(tmp_path, build, read, message):
    path = build(tmp_path)
    with pytest.raises(PMTilesError, match=message) as exc:
        read(path)
    assert str(exc.value).startswith(f"{path}: ")


@pytest.mark.parametrize(
    "zxy, tile_id",
    [
        ((0, 0, 0), 0),
        ((1, 0, 0), 1),
        ((1, 0, 1), 2),
        ((1, 1, 1), 3),
        ((1, 1, 0), 4),
        ((2, 0, 0), 5),
    ],
)
def test_tile_id_to_zxy_follows_the_spec_order(zxy, tile_id):
    assert tile_id_to_zxy(tile_id) == zxy


def test_tile_id_to_zxy_inverts_zxy_to_tile_id():
    # Every tile up to zoom 5, and the corners and a middle tile of zooms 12, 13 and 31.
    tiles = [(z, x, y) for z in range(6) for x in range(1 << z) for y in range(1 << z)]
    tiles += [
        (z, x, y)
        for z in (12, 13, 31)
        for x, y in ((0, 0), ((1 << z) - 1, 0), (0, (1 << z) - 1), ((1 << z) - 1, (1 << z) - 1))
    ]
    tiles += [(12, 2187, 1455), (13, 4375, 2911)]
    assert [tile_id_to_zxy(zxy_to_tile_id(*zxy)) for zxy in tiles] == tiles


@pytest.mark.parametrize(
    ("tile_id", "message"),
    [(-1, "is negative"), (zxy_to_tile_id(31, 0, 0) + (1 << 62), "beyond zoom 31")],
)
def test_tile_id_to_zxy_rejects_an_id_outside_zooms_0_to_31(tile_id, message):
    with pytest.raises(ValueError, match=message):
        tile_id_to_zxy(tile_id)


def test_tile_heads_reads_the_start_of_each_tile_in_tile_id_order(tmp_path):
    tiles = [((12, 5, 6), b"second-tile"), ((3, 1, 2), b"first-tile"), ((12, 9, 9), b"third")]
    archive = PMTilesArchive(_write_archive_with_leaves(tmp_path, tiles))
    assert list(archive.tile_heads(5)) == [
        (zxy_to_tile_id(3, 1, 2), b"first"),
        (zxy_to_tile_id(12, 5, 6), b"secon"),
        (zxy_to_tile_id(12, 9, 9), b"third"),
    ]


def test_tile_heads_reads_a_run_of_tiles_once_under_its_first_id(tmp_path):
    archive = PMTilesArchive(_write_leaf_archive(tmp_path, leaf_run_length=3))
    assert list(archive.tile_heads(30)) == [(zxy_to_tile_id(12, 5, 6), b"leaf-tile")]


def test_tile_heads_reads_the_tiles_of_the_root_directory(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles", tile_compression=1, tile=b"RIFF....WEBP", tile_id=4)
    assert list(PMTilesArchive(p).tile_heads(30)) == [(4, b"RIFF....WEBP")]


def test_tile_heads_inflates_only_the_start_of_a_gzip_tile(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles", tile=b"\x89PNG" + b"x" * 10_000)
    assert list(PMTilesArchive(p).tile_heads(6)) == [(0, b"\x89PNGxx")]


@pytest.mark.parametrize(
    ("make", "message"),
    [
        (
            lambda tmp_path: _write_leaf_archive(tmp_path, root_leaf_length=10_000),
            "leaf directory beyond the leaf section",
        ),
        (
            lambda tmp_path: _write_leaf_archive(tmp_path, leaf_run_length=0),
            "nested leaf directories are not supported",
        ),
    ],
    ids=["leaf beyond its section", "nested leaf"],
)
def test_tile_heads_rejects_a_bad_leaf_directory(tmp_path, make, message):
    with pytest.raises(PMTilesError, match=message):
        list(PMTilesArchive(make(tmp_path)).tile_heads(30))


def _patch(path, offset: int, data: bytes) -> None:
    raw = bytearray(path.read_bytes())
    raw[offset : offset + len(data)] = data
    path.write_bytes(bytes(raw))


def test_tile_heads_rejects_a_tile_beyond_the_tile_data_section(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles", tile_compression=1, tile=b"x" * 100)
    _patch(p, 64, (10).to_bytes(8, "little"))  # tile data length
    with pytest.raises(PMTilesError, match="tile entry beyond the tile data section"):
        list(PMTilesArchive(p).tile_heads(30))


def test_tile_heads_rejects_a_tile_over_the_size_cap(tmp_path, monkeypatch):
    monkeypatch.setattr(pmtiles_reader, "MAX_TILE_BYTES", 99)
    p = write_pmtiles(tmp_path / "a.pmtiles", tile_compression=1, tile=b"x" * 100)
    with pytest.raises(PMTilesError, match="tile of 100 bytes exceeds 99"):
        list(PMTilesArchive(p).tile_heads(30))


def test_tile_heads_rejects_a_gzip_tile_that_does_not_inflate(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles", tile=b"x" * 100)
    header = PMTilesArchive(p).header
    _patch(p, header.tile_data_offset, b"\0\0")  # gzip magic
    with pytest.raises(PMTilesError, match="invalid gzip data"):
        list(PMTilesArchive(p).tile_heads(30))


def test_tile_heads_rejects_an_unsupported_tile_compression(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles")
    _patch(p, 98, bytes([3]))  # tile compression -> brotli
    with pytest.raises(PMTilesError, match="unsupported tile compression brotli"):
        list(PMTilesArchive(p).tile_heads(30))
