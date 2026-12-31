import dataclasses
import gzip
import struct
from pathlib import Path

import pytest

from maqs import pmtiles_header
from maqs.pmtiles_header import (
    MAX_METADATA_BYTES,
    PMTilesError,
    inflate_gzip,
    read_header,
    read_metadata,
    write_bounds,
    write_max_zoom,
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


def test_write_bounds_changes_the_bounds_and_the_centre_and_no_other_byte(tmp_path):
    # What versatiles 5.16.0 wrote for a cut with --bbox-border 1.
    wide = (-0.0109863, -0.0109863, 90.0109863, 66.5176385)
    p = write_pmtiles(tmp_path / "a.pmtiles", max_zoom=14, metadata={"a": 1}, bbox=wide)
    before = p.read_bytes()
    write_bounds(p, (5.9559, 45.8179, 10.4922, 47.8085))
    after = p.read_bytes()
    assert struct.unpack_from("<iiii", after, 102) == (59559000, 458179000, 104922000, 478085000)
    assert struct.unpack_from("<ii", after, 119) == (82240500, 468132000)
    # 118 is the centre's zoom.
    assert len(after) == len(before)
    changed = {i for i, (a, b) in enumerate(zip(before, after, strict=True)) if a != b}
    assert changed <= {*range(102, 118), *range(119, 127)}
    assert read_header(p).bbox == (5.9559, 45.8179, 10.4922, 47.8085)


def test_write_max_zoom_changes_that_byte_alone(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles", max_zoom=12, metadata={"a": 1})
    before = p.read_bytes()
    write_max_zoom(p, 11)
    assert p.read_bytes() == before[:101] + b"\x0b" + before[102:]
    assert read_header(p).max_zoom == 11


def test_write_bounds_rounds_to_the_header_s_unit(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles")
    # 5.0017 * 1e7 is 50016999.99999999 in floating point, so truncating would lose a unit.
    write_bounds(p, (-5.0017, -1.0, 5.0017, 1.0))
    assert struct.unpack_from("<iiii", p.read_bytes(), 102) == (
        -50017000,
        -10000000,
        50017000,
        10000000,
    )


def test_write_bounds_refuses_a_file_that_is_no_archive(tmp_path):
    p = tmp_path / "x.pmtiles"
    p.write_bytes(b"NOTPMTILES" + b"\x00" * 200)
    before = p.read_bytes()
    with pytest.raises(PMTilesError, match="not a PMTiles v3 archive"):
        write_bounds(p, (0.0, 0.0, 1.0, 1.0))
    assert p.read_bytes() == before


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


# Python's json keeps the last of two equal keys, where Foundation's JSONSerialization, which
# MaqsPMTiles reads the metadata with, keeps the first; so the pipeline would check one value and
# the apps read another. Swift also counts canonically equivalent spellings as one key.
@pytest.mark.parametrize("internal_compression", [1, 2], ids=["none", "gzip"])
@pytest.mark.parametrize(
    ("raw", "key"),
    [
        (b'{"tile_size": 256, "tile_size": 512}', "'tile_size'"),
        (b'{"vector_layers": [{"id": "a", "fields": {"k": "String", "k": "Number"}}]}', "'k'"),
        ('{"\u00e9": 1, "e\u0301": 2}'.encode(), repr("e\u0301")),
        (
            b'{"' + b"k" * 100 + b'": 1, "' + b"k" * 100 + b'": 2}',
            "'" + "k" * 39 + "... (102 characters)",
        ),
    ],
    ids=["top level", "nested in a list", "canonically equivalent", "long key shown cut"],
)
def test_rejects_metadata_with_a_key_twice_in_one_object(tmp_path, raw, key, internal_compression):
    p = write_pmtiles(
        tmp_path / "a.pmtiles", raw_metadata=raw, internal_compression=internal_compression
    )
    with pytest.raises(PMTilesError) as exc:
        read_metadata(p, read_header(p))
    assert f"metadata has the key {key} twice in one object" in str(exc.value)
    assert "write each key once" in str(exc.value)


# Python's json reads NaN and the infinities, and any number; Foundation's JSONSerialization refuses
# the whole document over those and over some long or large numbers, so MaqsPMTiles could not open
# the archive. The last two Foundation reads, but no bound on the value catches every number it
# refuses, so the rule is on the literal and refuses them too.
@pytest.mark.parametrize(
    ("raw", "number"),
    [
        (b'{"tile_size": NaN}', "NaN"),
        (b'{"maxzoom": Infinity}', "Infinity"),
        (b'{"bounds": [-Infinity, 0, 1, 1]}', "-Infinity"),
        (b'{"minzoom": 1e999}', "1e999"),
        (b'{"center": [{"lon": -1e999}]}', "-1e999"),
        (b'{"scale": 1' + b"0" * 400 + b"}", "1" + "0" * 39 + "... (401 characters)"),
        (b'{"scale": 1' + b"0" * 200 + b"}", "1" + "0" * 39 + "... (201 characters)"),
        (b'{"scale": 1.00000000000000001e300}', "1.00000000000000001e300"),
        (b'{"scale": 0.' + b"0" * 200 + b"}", "0." + "0" * 38 + "... (202 characters)"),
        (b'{"scale": 1' + b"0" * 38 + b"}", "1" + "0" * 38),
        (b'{"scale": 1e91}', "1e91"),
        (b'{"scale": 1e-999}', "1e-999"),
        (b'{"scale": 1E-0091}', "1E-0091"),
    ],
    ids=[
        "NaN",
        "Infinity",
        "-Infinity in a list",
        "float overflow",
        "nested",
        "huge integer",
        "200 zeros",
        "18 digits at e300",
        "zero with 200 zeros",
        "39 digits",
        "exponent 91",
        "exponent -999",
        "long exponent",
    ],
)
def test_rejects_metadata_with_a_number_the_apps_may_refuse(tmp_path, raw, number):
    p = write_pmtiles(tmp_path / "a.pmtiles", raw_metadata=raw)
    with pytest.raises(PMTilesError) as exc:
        read_metadata(p, read_header(p))
    assert f"metadata has the number {number}, which the apps' PMTiles reader may refuse" in str(
        exc.value
    )
    assert "write a finite number of at most 38 digits with an exponent from -90 to 90" in str(
        exc.value
    )


def test_reads_metadata_with_one_key_in_sibling_objects_and_numbers_at_the_bounds(tmp_path):
    # Each number at a corner of the rule, every one of which Foundation reads (probed 2026-12-03).
    raw = (
        b'{"a": {"k": 1}, "b": {"k": 2}, "max": -'
        + b"9" * 38
        + b'e90, "min": 0.'
        + b"0" * 36
        + b'1e-90, "zero": 0.'
        + b"0" * 37
        + b', "exp": 1E+90, "neg": -0.0, '
        b'"repr": 0.30000000000000004}'
    )
    p = write_pmtiles(tmp_path / "a.pmtiles", raw_metadata=raw)
    assert read_metadata(p, read_header(p)) == {
        "a": {"k": 1},
        "b": {"k": 2},
        "max": -float("9" * 38 + "e90"),
        "min": 1e-127,
        "zero": 0.0,
        "exp": 1e90,
        "neg": -0.0,
        "repr": 0.30000000000000004,
    }


def nested_metadata(levels: int, opener: bytes = b"[", closer: bytes = b"]") -> bytes:
    """A metadata object `levels` containers deep, itself included."""
    return b'{"k": ' + opener * (levels - 1) + b"1" + closer * (levels - 1) + b"}"


# Foundation's JSONSerialization reads 512 levels and refuses the whole document beyond that
# (probed 2026-12-03), and Python's json raises a RecursionError, which the step runner does not
# catch, somewhere past 1,000; the pipeline refuses beyond 64.
@pytest.mark.parametrize(
    "raw",
    [
        nested_metadata(65),
        nested_metadata(65, b'{"a": ', b"}"),
        nested_metadata(513),
        nested_metadata(100_000),
    ],
    ids=["65 arrays", "65 objects", "past Foundation's 512", "deep enough for a RecursionError"],
)
def test_rejects_metadata_nested_more_than_64_levels(tmp_path, raw):
    p = write_pmtiles(tmp_path / "a.pmtiles", raw_metadata=raw)
    with pytest.raises(PMTilesError) as exc:
        read_metadata(p, read_header(p))
    assert "metadata nests arrays and objects more than 64 levels deep" in str(exc.value)


def test_reads_metadata_64_levels_deep_with_brackets_inside_its_strings(tmp_path):
    # Brackets in a string, escaped quote or not, are text, not nesting.
    raw = nested_metadata(64)[:-1] + b', "s": "[[[[\\"{{{{' + b"[" * 100 + b'"}'
    p = write_pmtiles(tmp_path / "a.pmtiles", raw_metadata=raw)
    metadata = read_metadata(p, read_header(p))
    assert metadata["s"] == '[[[["{{{{' + "[" * 100


# Python's json reads an unpaired surrogate escape into the string; Foundation's JSONSerialization
# refuses the whole document over one, in a key or a value (probed 2026-12-03).
@pytest.mark.parametrize(
    ("raw", "where"),
    [
        (b'{"a": "\\ud800"}', "the value of 'a'"),
        (b'{"a": "x\\udc00y"}', "the value of 'a'"),
        (b'{"\\ud83d": 1}', "the key '\\ud83d'"),
        (b'{"a": "ok\\ud83d"}', "the value of 'a'"),
        (b'{"a": [["\\udfff"]]}', "the value of 'a'"),
        (b'{"a": {"b": "\\ude00\\ud83d"}}', "the value of 'b'"),
    ],
    ids=["high", "low", "in a key", "high at the end", "in a nested list", "pair reversed"],
)
def test_rejects_metadata_with_a_lone_surrogate(tmp_path, raw, where):
    p = write_pmtiles(tmp_path / "a.pmtiles", raw_metadata=raw)
    with pytest.raises(PMTilesError) as exc:
        read_metadata(p, read_header(p))
    assert f"metadata has a lone surrogate in {where}" in str(exc.value)


def test_reads_metadata_with_a_surrogate_pair(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles", raw_metadata=b'{"a": ["\\ud83d\\ude00"]}')
    assert read_metadata(p, read_header(p)) == {"a": ["\U0001f600"]}


def test_rejects_metadata_that_is_not_utf8(tmp_path):
    p = write_pmtiles(tmp_path / "a.pmtiles", raw_metadata=b'{"a": "\xff"}')
    with pytest.raises(PMTilesError, match="metadata is not JSON"):
        read_metadata(p, read_header(p))


class _CountedText(str):
    """A string that counts the characters read from it by iteration."""

    reads = 0

    def __iter__(self):
        for char in super().__iter__():
            _CountedText.reads += 1
            yield char


def _count_scanned(monkeypatch) -> type[_CountedText]:
    """Make the depth scan read a _CountedText, so a test can bound its work without a clock."""
    real = pmtiles_header._deeper_than
    _CountedText.reads = 0
    monkeypatch.setattr(
        pmtiles_header, "_deeper_than", lambda text, limit: real(_CountedText(text), limit)
    )
    return _CountedText


def test_an_unterminated_string_full_of_quotes_is_scanned_once(tmp_path, monkeypatch):
    # A regular expression that looks for each string's end tries again from every quote inside
    # one that never ends, which takes time quadratic in its length: about 5e11 steps here.
    counted = _count_scanned(monkeypatch)
    raw = b'{"a": "' + b'\\"' * 500_000
    p = write_pmtiles(tmp_path / "a.pmtiles", raw_metadata=raw)
    with pytest.raises(PMTilesError, match="metadata is not JSON"):
        read_metadata(p, read_header(p))
    assert counted.reads == len(raw)


def test_the_depth_scan_stops_at_the_first_level_past_64(tmp_path, monkeypatch):
    counted = _count_scanned(monkeypatch)
    raw = b'{"k": ' + b"[" * 64 + b'"' + b"x" * 1_000_000
    p = write_pmtiles(tmp_path / "a.pmtiles", raw_metadata=raw)
    with pytest.raises(PMTilesError, match="more than 64 levels deep"):
        read_metadata(p, read_header(p))
    assert counted.reads == len(b'{"k": ') + 64
