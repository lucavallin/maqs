import dataclasses
import hashlib
import json
import re
from pathlib import Path

import pytest

from maqs import tools, validate
from maqs.places.step import PlacesStep
from maqs.pmtiles_header import write_bounds
from maqs.pmtiles_reader import zxy_to_tile_id
from maqs.steps.terrain_hd import TerrainHDStep
from maqs.steps.tiles import BasemapStep, BasePackStep, LandcoverStep, TerrainStep
from maqs.trails.step import TrailsStep
from maqs.validate import Expectation, ValidationError, sha256, validate_output
from tests.helpers import terrain_tile, write_pmtiles
from tests.step_fixtures import region_ctx

BASEMAP = Expectation(min_zoom=0, max_zoom=14, tile_types=frozenset({"mvt"}), source="https://x")
TERRAIN = Expectation(min_zoom=0, max_zoom=12, tile_types=frozenset({"webp", "png"}))
FIXTURES = Path(__file__).resolve().parents[2] / "Tests" / "MaqsTestSupport" / "Fixtures" / "test"
TERRAIN_STEPS = pytest.mark.parametrize(
    "step", [TerrainStep(), TerrainHDStep()], ids=["terrain", "terrain-hd"]
)


def test_sha256_matches_hashlib(tmp_path):
    p = tmp_path / "f"
    p.write_bytes(b"maqs" * 1000)
    assert sha256(p) == hashlib.sha256(b"maqs" * 1000).hexdigest()


@pytest.mark.parametrize(
    ("data", "digest"),
    [
        pytest.param(
            b"", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", id="empty"
        ),
        # 3 MiB and 256 bytes: several reads at any buffer size, and a short last one.
        pytest.param(
            bytes(range(256)) * 12289,
            "679361bf172a2b2f3d48919ee7b2b6fea9cf6e351005736ac7274ac8fde4e0f2",
            id="multi-chunk",
        ),
    ],
)
def test_sha256_gives_the_digest_shasum_gives(tmp_path, data, digest):
    # The manifest publishes these digests and clients check downloads against them.
    p = tmp_path / "f"
    p.write_bytes(data)
    assert sha256(p) == digest


def test_valid_basemap_passes_and_reports(tmp_path):
    p = write_pmtiles(
        tmp_path / "x-basemap.pmtiles",
        tile_type=1,
        max_zoom=14,
        metadata={
            "attribution": "© OSM",
            "planetiler:osm:osmosisreplicationtime": "2026-06-07T23:59:58Z",
        },
    )
    info = validate_output(p, BASEMAP)
    assert info.file == "x-basemap.pmtiles" and info.tiles == 1 and info.compression == "gzip"
    assert info.attribution == "© OSM" and info.source_data_date == "2026-06-07T23:59:58Z"
    assert info.sha256 == sha256(p) and info.bytes == p.stat().st_size
    assert info.source == "https://x"


def test_source_defaults_to_none(tmp_path):
    p = write_pmtiles(tmp_path / "t.pmtiles", tile_type=4, max_zoom=12, tile_compression=1)
    assert validate_output(p, TERRAIN).source is None


def test_rejects_an_unclustered_archive(tmp_path):
    p = write_pmtiles(tmp_path / "b.pmtiles", max_zoom=14)
    data = bytearray(p.read_bytes())
    data[96] = 0  # clustered byte
    p.write_bytes(bytes(data))
    with pytest.raises(ValidationError, match="not clustered"):
        validate_output(p, BASEMAP)


def test_rejects_mlt_where_only_mvt_is_allowed(tmp_path):
    p = write_pmtiles(tmp_path / "b.pmtiles", tile_type=6, max_zoom=14)
    with pytest.raises(ValidationError, match=r"tile type mlt, expected one of \['mvt'\]"):
        validate_output(p, BASEMAP)


def test_rejects_brotli(tmp_path):
    p = write_pmtiles(tmp_path / "b.pmtiles", max_zoom=14)
    data = bytearray(p.read_bytes())
    data[98] = 3  # tile compression byte -> brotli
    p.write_bytes(bytes(data))
    with pytest.raises(ValidationError, match="tile compression brotli"):
        validate_output(p, BASEMAP)


def write_bounds_of(path, bbox) -> Path:
    write_bounds(write_pmtiles(path, max_zoom=14), bbox)
    return path


def test_rejects_wrong_zoom_range(tmp_path):
    p = write_pmtiles(tmp_path / "b.pmtiles", max_zoom=12)
    with pytest.raises(ValidationError, match="zoom range 0-12, expected 0-14"):
        validate_output(p, BASEMAP)


def test_rejects_header_bounds_other_than_the_box(tmp_path):
    wide = (-0.0109863, -0.0109863, 90.0109863, 66.5176385)
    p = write_pmtiles(tmp_path / "b.pmtiles", max_zoom=14, bbox=wide)
    with pytest.raises(ValidationError) as exc:
        validate_output(p, dataclasses.replace(BASEMAP, bbox=(12.21, 46.08, 12.29, 46.13)))
    assert str(exc.value) == (
        "b.pmtiles: header bounds (-0.0109863, -0.0109863, 90.0109863, 66.5176385), "
        "expected the box (12.21, 46.08, 12.29, 46.13)"
    )


@pytest.mark.parametrize("side", range(4))
def test_header_bounds_may_differ_by_the_header_s_rounding_only(tmp_path, side):
    box = (12.21, 46.08, 12.29, 46.13)
    expect = dataclasses.replace(BASEMAP, bbox=box)

    def archive(off):
        bbox = tuple(v + off * (i == side) for i, v in enumerate(box))
        return write_bounds_of(tmp_path / "b.pmtiles", bbox)

    validate_output(archive(0), expect)
    validate_output(archive(1e-7), expect)
    with pytest.raises(ValidationError, match="header bounds"):
        validate_output(archive(3e-7), expect)


def test_an_expectation_without_a_box_takes_any_bounds(tmp_path):
    # Tippecanoe's overlays: their bounds are those of their features.
    p = write_pmtiles(tmp_path / "b.pmtiles", max_zoom=14, bbox=(1.0, 2.0, 3.0, 4.0))
    validate_output(p, BASEMAP)


def test_rejects_wrong_tile_type(tmp_path):
    p = write_pmtiles(tmp_path / "t.pmtiles", tile_type=1, max_zoom=12, tile_compression=1)
    with pytest.raises(ValidationError, match="tile type mvt"):
        validate_output(p, TERRAIN)


def test_rejects_zero_tiles(tmp_path):
    p = write_pmtiles(tmp_path / "b.pmtiles", max_zoom=14)
    data = bytearray(p.read_bytes())
    data[72:80] = (0).to_bytes(8, "little")  # addressed tiles
    p.write_bytes(bytes(data))
    with pytest.raises(ValidationError, match="zero tiles"):
        validate_output(p, BASEMAP)


def test_rejects_truncated_file(tmp_path):
    p = write_pmtiles(tmp_path / "b.pmtiles", max_zoom=14)
    p.write_bytes(p.read_bytes()[:60])
    with pytest.raises(ValidationError, match="truncated"):
        validate_output(p, BASEMAP)


def test_rejects_truncated_tile_data(tmp_path):
    p = write_pmtiles(tmp_path / "b.pmtiles", max_zoom=14)
    p.write_bytes(p.read_bytes()[:-5])
    with pytest.raises(ValidationError, match="truncated"):
        validate_output(p, BASEMAP)


def test_internal_compression_failure_is_listed_with_others(tmp_path):
    p = write_pmtiles(tmp_path / "b.pmtiles", max_zoom=12)
    data = bytearray(p.read_bytes())
    data[97] = 3  # internal compression byte -> brotli
    p.write_bytes(bytes(data))
    # validate's own message, not read_metadata's "unsupported internal compression brotli".
    with pytest.raises(ValidationError, match=r"pmtiles: internal compression brotli") as exc:
        validate_output(p, BASEMAP)
    assert "zoom range" in str(exc.value)


def test_metadata_that_fails_to_read_is_a_validation_error(tmp_path):
    p = write_pmtiles(tmp_path / "b.pmtiles", max_zoom=14)
    data = bytearray(p.read_bytes())
    offset = int.from_bytes(data[24:32], "little")  # metadata offset
    data[offset : offset + 2] = b"\0\0"  # gzip magic
    p.write_bytes(bytes(data))
    with pytest.raises(ValidationError, match="metadata is not valid gzip"):
        validate_output(p, BASEMAP)


def test_size_cap_boundary(tmp_path):
    p = write_pmtiles(tmp_path / "b.pmtiles", max_zoom=14)
    size = p.stat().st_size
    validate_output(p, Expectation(0, 14, frozenset({"mvt"}), size_cap=size + 1))
    with pytest.raises(ValidationError, match="exceeds the size cap"):
        validate_output(p, Expectation(0, 14, frozenset({"mvt"}), size_cap=size))


def test_lists_every_failure_at_once(tmp_path):
    p = write_pmtiles(tmp_path / "b.pmtiles", tile_type=4, max_zoom=12, tile_compression=1)
    with pytest.raises(ValidationError) as exc:
        validate_output(p, BASEMAP)
    assert "tile type webp" in str(exc.value) and "zoom range" in str(exc.value)


def test_a_failed_check_is_a_value_error(tmp_path):
    # Like the pipeline's other input errors (ConfigError, PMTilesError), it derives from
    # ValueError, the builtin closest to "this file is not what it must be".
    p = write_pmtiles(tmp_path / "b.pmtiles", max_zoom=12)
    with pytest.raises(ValueError, match="zoom range 0-12, expected 0-14"):
        validate_output(p, BASEMAP)


def test_constants():
    # SIZE_CAP is tied to the manifest schema's bytes maximum in test_schemas.py.
    assert validate.BASE_PACK_CAP == 15_000_000


def terrain_archive(tmp_path, step, metadata) -> tuple[Path, Expectation]:
    """A one-tile WebP archive in the zoom range `step` expects of the `test` region, and that
    expectation. The tile has the size the metadata declares, or 512 px."""
    ctx = region_ctx(tmp_path)
    expect = step.expectation(ctx, step.outputs(ctx)[0])
    declared = metadata.get("tile_size")
    path = write_pmtiles(
        tmp_path / "t.pmtiles",
        tile_type=4,
        min_zoom=expect.min_zoom,
        max_zoom=expect.max_zoom,
        tile_compression=1,
        metadata=metadata,
        tile=terrain_tile(int(declared) if declared in (256, 512) else 512),
    )
    return path, expect


# What MaqsTerrain's LocalTileProvider refuses: a string tile_schema other than dem/terrarium
# (versatiles merge writes "rgba", ADR 0024 change 6), and a tile_size entry that is not a whole
# number 256 or 512. Such an archive would ship and then fail to open on every phone.
@TERRAIN_STEPS
@pytest.mark.parametrize(
    ("metadata", "message"),
    [
        (
            {"tile_schema": "rgba"},
            "metadata tile_schema 'rgba', which MaqsTerrain refuses: write 'dem/terrarium' or none",
        ),
        (
            {"tile_schema": "dem/mapbox", "tile_size": 512},
            "metadata tile_schema 'dem/mapbox', which MaqsTerrain refuses",
        ),
        (
            {"tile_size": 1024},
            "metadata tile_size 1024, which MaqsTerrain refuses: write 256 or 512, or none for 512",
        ),
        ({"tile_size": "512"}, "metadata tile_size '512', which MaqsTerrain refuses"),
        ({"tile_size": 512.5}, "metadata tile_size 512.5, which MaqsTerrain refuses"),
        ({"tile_size": None}, "metadata tile_size None, which MaqsTerrain refuses"),
        ({"tile_size": True}, "metadata tile_size True, which MaqsTerrain refuses"),
    ],
    ids=["rgba schema", "mapbox schema", "1024", "string", "fraction", "null", "boolean"],
)
def test_terrain_metadata_maqsterrain_refuses_fails_validation(tmp_path, step, metadata, message):
    path, expect = terrain_archive(tmp_path, step, metadata)
    with pytest.raises(ValidationError, match=re.escape(message)):
        validate_output(path, expect)


@TERRAIN_STEPS
@pytest.mark.parametrize(
    "metadata",
    [
        {},
        {"attribution": "© Mapterhorn"},
        {"tile_schema": "dem/terrarium", "tile_size": 512},
        {"tile_size": 256},
        {"tile_size": 512.0},
        {"tile_schema": 5},
    ],
    ids=["none", "attribution only", "terrarium 512", "256", "512.0", "non-string schema"],
)
def test_terrain_metadata_maqsterrain_opens_passes_validation(tmp_path, step, metadata):
    # Mapterhorn's archives, which `pmtiles extract` copies, carry only `attribution`; a missing
    # tile_size means 512 to MaqsTerrain, JSON's 512.0 reads as 512 there, and it reads
    # tile_schema only when it is a string.
    path, expect = terrain_archive(tmp_path, step, metadata)
    assert validate_output(path, expect).metadata == metadata


def terrain_tiles_archive(
    tmp_path, step, tiles, metadata=None, tile_compression=1
) -> tuple[Path, Expectation]:
    """An archive of `tiles`, ((x, y), bytes) pairs at the top zoom `step` expects of the `test`
    region, WebP by its header, and that expectation."""
    ctx = region_ctx(tmp_path)
    expect = step.expectation(ctx, step.outputs(ctx)[0])
    path = write_pmtiles(
        tmp_path / "t.pmtiles",
        tile_type=4,
        min_zoom=expect.min_zoom,
        max_zoom=expect.max_zoom,
        tile_compression=tile_compression,
        metadata=metadata,
        tiles=[(zxy_to_tile_id(expect.max_zoom, x, y), data) for (x, y), data in tiles],
    )
    return path, expect


def with_bytes(data: bytes, offset: int, replacement: bytes) -> bytes:
    return data[:offset] + replacement + data[offset + len(replacement) :]


# MaqsTerrain decodes a tile only when it is as many pixels square as the metadata's tile_size
# (512 without one), so an archive with a tile of another size would ship and fail on every phone.
# The first tile, at x 0 and y 0, is right; the one after it is not.
@TERRAIN_STEPS
@pytest.mark.parametrize(
    ("tile", "declared", "size"),
    [
        (terrain_tile(256), None, "256x256"),
        (terrain_tile(512), 256, "512x512"),
        (terrain_tile(256, lossless=False), 512, "256x256"),
        (terrain_tile(256, exif=b"Exif\0\0MM\0*\0\0\0\x08\0\0"), None, "256x256"),
        (terrain_tile(256, image_format="PNG"), 512, "256x256"),
        (terrain_tile(512, height=256), None, "512x256"),
    ],
    ids=["VP8L", "VP8L for 256", "VP8", "VP8X", "PNG", "not square"],
)
def test_a_terrain_tile_of_another_size_than_the_metadata_declares_fails_validation(
    tmp_path, step, tile, declared, size
):
    metadata = {} if declared is None else {"tile_size": declared}
    right = terrain_tile(declared or 512)
    path, expect = terrain_tiles_archive(
        tmp_path, step, [((0, 0), right), ((5, 7), tile)], metadata
    )
    z = expect.max_zoom
    with pytest.raises(ValidationError) as exc:
        validate_output(path, expect)
    why = (
        "as MaqsTerrain assumes when the metadata has no tile_size"
        if declared is None
        else "as the metadata's tile_size says"
    )
    assert (
        f"terrain tile {z}/5/7 is {size} px, not {declared or 512} px square {why}, so "
        "MaqsTerrain refuses it" in str(exc.value)
    )


VP8 = terrain_tile(512, lossless=False)
VP8L = terrain_tile(512)
VP8X = terrain_tile(512, exif=b"Exif\0\0MM\0*\0\0\0\x08\0\0")
PNG = terrain_tile(512, image_format="PNG")


@TERRAIN_STEPS
@pytest.mark.parametrize(
    "tile",
    [
        b"",
        b"\x1a\x00",
        VP8L[:24],
        PNG[:23],
        VP8X[:29],
        VP8[:29],
        with_bytes(VP8, 23, b"\0\0\0"),
        with_bytes(VP8L, 20, b"\0"),
        with_bytes(VP8L, 24, bytes([VP8L[24] | 0x20])),
        with_bytes(VP8L, 12, b"VP8Z"),
        with_bytes(VP8L, 8, b"AVI "),
        with_bytes(PNG, 12, b"IDAT"),
    ],
    ids=[
        "empty",
        "MVT",
        "VP8L cut short",
        "PNG cut short",
        "VP8X cut short",
        "VP8 cut short",
        "VP8 without its start code",
        "VP8L without its signature",
        "VP8L of another version",
        "unknown WebP chunk",
        "RIFF but not WebP",
        "PNG without IHDR first",
    ],
)
def test_a_terrain_tile_without_a_readable_image_header_fails_validation(tmp_path, step, tile):
    path, expect = terrain_tiles_archive(tmp_path, step, [((0, 0), VP8L), ((5, 7), tile)])
    with pytest.raises(ValidationError) as exc:
        validate_output(path, expect)
    assert f"terrain tile {expect.max_zoom}/5/7 has no readable WebP or PNG header" in str(
        exc.value
    )


@TERRAIN_STEPS
def test_only_the_first_bad_terrain_tile_is_named(tmp_path, step):
    bad = {(9, 9): terrain_tile(256), (5, 7): b"", (3, 1): terrain_tile(512, height=500)}
    path, expect = terrain_tiles_archive(tmp_path, step, [((0, 0), VP8L), *bad.items()])
    z = expect.max_zoom
    first = min(bad, key=lambda xy: zxy_to_tile_id(z, *xy))
    with pytest.raises(ValidationError) as exc:
        validate_output(path, expect)
    named = [xy for xy in bad if f"terrain tile {z}/{xy[0]}/{xy[1]} " in str(exc.value)]
    assert named == [first]


@TERRAIN_STEPS
@pytest.mark.parametrize(
    ("tiles", "metadata", "tile_compression"),
    [
        ([VP8L, VP8, VP8X, PNG], {}, 1),
        ([VP8L, PNG], {"tile_size": 512.0}, 1),
        ([terrain_tile(256), terrain_tile(256, image_format="PNG")], {"tile_size": 256}, 1),
        ([VP8L, VP8], {}, 2),
    ],
    ids=["every kind at 512", "512.0", "256 declared", "gzip tiles"],
)
def test_terrain_tiles_of_the_declared_size_pass_validation(
    tmp_path, step, tiles, metadata, tile_compression
):
    numbered = [((x, 0), tile) for x, tile in enumerate(tiles)]
    path, expect = terrain_tiles_archive(tmp_path, step, numbered, metadata, tile_compression)
    info = validate_output(path, expect)
    # The report's size stays the file's, not the tile size the walk compares against.
    assert (info.tiles, info.bytes) == (len(tiles), path.stat().st_size)


@TERRAIN_STEPS
def test_a_bad_terrain_tile_beyond_zoom_31_is_named_by_its_id(tmp_path, step):
    # Nothing bounds a directory's tile ids, so one past zoom 31 has no z/x/y to name it by.
    ctx = region_ctx(tmp_path)
    expect = step.expectation(ctx, step.outputs(ctx)[0])
    beyond = zxy_to_tile_id(31, 0, 0) + 2**62
    path = write_pmtiles(
        tmp_path / "t.pmtiles",
        tile_type=4,
        min_zoom=expect.min_zoom,
        max_zoom=expect.max_zoom,
        tile_compression=1,
        tiles=[(0, VP8L), (beyond, b"junk")],
    )
    with pytest.raises(ValidationError) as exc:
        validate_output(path, expect)
    assert f"terrain tile with id {beyond} has no readable WebP or PNG header" in str(exc.value)


@TERRAIN_STEPS
def test_a_terrain_tile_that_does_not_inflate_fails_validation(tmp_path, step):
    path, expect = terrain_tiles_archive(tmp_path, step, [((0, 0), VP8L)], tile_compression=2)
    data = bytearray(path.read_bytes())
    offset = int.from_bytes(data[56:64], "little")  # tile data offset
    data[offset : offset + 2] = b"\0\0"  # gzip magic
    path.write_bytes(bytes(data))
    with pytest.raises(ValidationError, match="invalid gzip data"):
        validate_output(path, expect)


@TERRAIN_STEPS
def test_terrain_tiles_are_not_read_while_another_check_fails(tmp_path, step):
    # The walk needs a declared size MaqsTerrain accepts; the metadata failure is the one to fix.
    path, expect = terrain_tiles_archive(tmp_path, step, [((0, 0), b"")], {"tile_size": 1024})
    with pytest.raises(ValidationError) as exc:
        validate_output(path, expect)
    assert "metadata tile_size 1024" in str(exc.value) and "terrain tile" not in str(exc.value)


def test_the_committed_terrain_fixture_passes_the_terrain_checks(tmp_path):
    step = TerrainStep()
    ctx = region_ctx(tmp_path)
    fixture = FIXTURES / "test-terrain.v1.pmtiles"
    info = validate_output(fixture, step.expectation(ctx, fixture))
    assert info.metadata["tile_schema"] == "dem/terrarium" and info.metadata["tile_size"] == 512


def test_a_basemap_is_not_held_to_the_terrain_metadata(tmp_path):
    ctx = region_ctx(tmp_path)
    step = BasemapStep()
    path = write_pmtiles(
        tmp_path / "b.pmtiles",
        max_zoom=14,
        metadata={"tile_schema": "shortbread@1.1"},
    )
    assert validate_output(path, step.expectation(ctx, path)).tile_type == "mvt"


TILE_TYPE_CODES = {"mvt": 1, "png": 2, "webp": 4}
EVERY_ARCHIVE_STEP = pytest.mark.parametrize(
    "make_step",
    [
        lambda ctx: BasemapStep(),
        lambda ctx: LandcoverStep(),
        lambda ctx: TerrainStep(),
        lambda ctx: TerrainHDStep(),
        lambda ctx: TrailsStep(),
        lambda ctx: PlacesStep(),
        lambda ctx: BasePackStep(ctx.config.base_packs[0]),
    ],
    ids=["basemap", "landcover", "terrain", "terrain-hd", "trails", "places", "base pack"],
)


def archive_with_raw_metadata(tmp_path, make_step, raw_metadata) -> tuple[Path, Expectation]:
    """A one-tile archive of the zooms and tile type a step expects of its PMTiles output, with
    `raw_metadata` as its metadata, and that expectation."""
    ctx = region_ctx(tmp_path)
    step = make_step(ctx)
    output = next(o for o in step.outputs(ctx) if o.suffix == ".pmtiles")
    expect = step.expectation(ctx, output)
    tile_type = max(expect.tile_types)  # webp for terrain, whose tiles below are WebP
    raster = tile_type != "mvt"
    path = write_pmtiles(
        tmp_path / output.name,
        tile_type=TILE_TYPE_CODES[tile_type],
        min_zoom=expect.min_zoom,
        max_zoom=expect.max_zoom,
        tile_compression=1 if raster else 2,
        raw_metadata=raw_metadata,
        tile=terrain_tile() if raster else b"\x1a\x00",
    )
    if expect.bbox is not None:
        write_bounds(path, expect.bbox)
    return path, expect


# Python's json keeps the last of two equal keys and reads NaN and Infinity, where Foundation's
# JSONSerialization, which MaqsPMTiles reads the metadata with, keeps the first key and refuses
# such a number, so the apps would read other metadata than the pipeline checked, or none.
@EVERY_ARCHIVE_STEP
@pytest.mark.parametrize(
    ("raw", "message"),
    [
        (
            b'{"attribution": "a", "attribution": "b"}',
            "metadata has the key 'attribution' twice in one object",
        ),
        (
            b'{"maxzoom": NaN}',
            "metadata has the number NaN, which the apps' PMTiles reader may refuse",
        ),
    ],
    ids=["key twice", "NaN"],
)
def test_every_archive_with_metadata_the_apps_read_differently_fails_validation(
    tmp_path, make_step, raw, message
):
    path, expect = archive_with_raw_metadata(tmp_path, make_step, raw)
    with pytest.raises(ValidationError, match=re.escape(message)):
        validate_output(path, expect)


@EVERY_ARCHIVE_STEP
def test_every_archive_with_metadata_both_read_alike_passes_validation(tmp_path, make_step):
    # The same archives with the key once and a plain number: what fails above is the metadata.
    raw = b'{"attribution": "a", "credits": "c", "maxzoom": 14}'
    path, expect = archive_with_raw_metadata(tmp_path, make_step, raw)
    read = {"attribution": "a", "credits": "c", "maxzoom": 14}
    assert validate_output(path, expect).metadata == read


@pytest.mark.parametrize("make_step", [TrailsStep, PlacesStep], ids=["trails", "places"])
@pytest.mark.parametrize(
    ("metadata", "missing"),
    [
        ({}, "attribution, credits"),
        ({"attribution": "a"}, "credits"),
        ({"credits": "c"}, "attribution"),
        ({"attribution": "a", "credits": ""}, "credits"),
        ({"attribution": 1, "credits": "c"}, "attribution"),
    ],
    ids=["neither", "no credits", "no attribution", "empty", "not a string"],
)
def test_an_overlay_without_its_credits_fails_validation(tmp_path, make_step, metadata, missing):
    # One of a build before it had them, or one that stopped between tippecanoe and the credits.
    raw = json.dumps(metadata).encode()
    path, expect = archive_with_raw_metadata(tmp_path, lambda ctx: make_step(), raw)
    with pytest.raises(ValidationError, match=f"metadata has no {missing}$"):
        validate_output(path, expect)


@pytest.mark.parametrize(
    ("make_step", "name"),
    [
        (lambda ctx: BasemapStep(), "test-basemap.v1.pmtiles"),
        (lambda ctx: LandcoverStep(), "test-landcover.v1.pmtiles"),
        (lambda ctx: TrailsStep(), "test-trails.v1.pmtiles"),
        (lambda ctx: PlacesStep(), "test-places.v1.pmtiles"),
    ],
    ids=["basemap", "landcover", "trails", "places"],
)
def test_every_committed_fixture_archive_passes_validation(tmp_path, make_step, name):
    # The terrain fixture has its own test above.
    ctx = region_ctx(tmp_path)
    fixture = FIXTURES / name
    # The overlays are older than their credits, as those of an earlier release are.
    expect = dataclasses.replace(make_step(ctx).expectation(ctx, fixture), credits=False)
    assert validate_output(fixture, expect).file == name


VERIFY = validate.verify_failures


def test_an_archive_the_formats_own_check_refuses_is_refused(tmp_path, monkeypatch):
    """`pmtiles verify` says why, whatever our own checks think of the file."""
    path = write_pmtiles(tmp_path / "a.pmtiles", max_zoom=14)
    ran = []

    def refuse(argv, **kw):
        ran.append([str(arg) for arg in argv])
        raise tools.ToolError(ran[-1], 1, "header MaxZoom=11 does not match max tile z 12")

    monkeypatch.setattr(validate, "verify_failures", VERIFY)
    monkeypatch.setattr(tools, "find_tool", lambda name: Path(f"/usr/bin/{name}"))
    monkeypatch.setattr(tools, "run", refuse)
    with pytest.raises(ValidationError, match="pmtiles verify: .*does not match max tile z 12"):
        validate_output(path, BASEMAP)
    assert ran == [["/usr/bin/pmtiles", "verify", str(path)]]


def test_an_archive_nothing_can_verify_is_refused(tmp_path, monkeypatch):
    path = write_pmtiles(tmp_path / "a.pmtiles", max_zoom=14)

    def missing(name):
        raise tools.ToolMissing(name)

    monkeypatch.setattr(validate, "verify_failures", VERIFY)
    monkeypatch.setattr(tools, "find_tool", missing)
    with pytest.raises(ValidationError, match="pmtiles not found"):
        validate_output(path, BASEMAP)


@pytest.mark.parametrize(
    ("bbox", "ok"),
    [
        ((12.21, 46.08, 12.29, 46.13), True),
        ((12.22, 46.09, 12.28, 46.12), True),
        ((12.20, 46.09, 12.28, 46.12), False),
        ((12.22, 46.09, 12.28, 46.14), False),
    ],
)
def test_a_file_for_a_part_of_a_region_lies_inside_its_box(tmp_path, bbox, ok):
    path = write_pmtiles(tmp_path / "a.pmtiles", max_zoom=14, bbox=bbox)
    expect = dataclasses.replace(BASEMAP, within=(12.21, 46.08, 12.29, 46.13))
    if ok:
        validate_output(path, expect)
    else:
        with pytest.raises(ValidationError, match="expected them inside"):
            validate_output(path, expect)
