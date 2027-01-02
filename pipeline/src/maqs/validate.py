"""Checks every output before it can be reported or released."""

from __future__ import annotations

import logging
import sqlite3
import struct
from dataclasses import dataclass, field
from pathlib import Path

from maqs import tools
from maqs.cache import file_hexdigest
from maqs.config import Bbox, RowRange
from maqs.pmtiles_header import E7, Header, PMTilesError, read_header, read_metadata
from maqs.pmtiles_reader import PMTilesArchive, tile_id_to_zxy
from maqs.sqlite_out import SCHEMA_VERSION, open_readonly, table_names

log = logging.getLogger(__name__)

SIZE_CAP = int(1.9 * 2**30)
BASE_PACK_CAP = 15_000_000
TEST_REGION_WARN = 5_000_000
ALLOWED_COMPRESSION = {"none", "gzip"}
TERRARIUM_SCHEMA = "dem/terrarium"
TERRAIN_TILE_SIZES = (256, 512)
# What MaqsTerrain assumes when the metadata has no tile_size.
DEFAULT_TERRAIN_TILE_SIZE = 512
# The bytes the longest image header read below needs: a VP8 or VP8X chunk ends its size at 30.
IMAGE_HEADER_BYTES = 30
PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"


class ValidationError(ValueError):
    """One or more checks failed; the message lists all of them."""


@dataclass(frozen=True)
class Expectation:
    """What a PMTiles output must be: this zoom range, one of these tile types, under `size_cap`.

    Every archive must also be clustered, address at least one tile and use gzip or no compression.
    A `terrarium` archive must also have metadata MaqsTerrain opens, and tiles of the size it
    declares. With a `bbox`, the header's bounds must be that box: MaqsUI answers every tile inside
    an installed archive's bounds from the archive, and one too wide blanks other regions. With
    `within`, they must lie inside that box, for a file that covers only a part of its region.
    With `credits`, its metadata must hold the credits `maqs.overlay` adds.
    """

    min_zoom: int
    max_zoom: int
    tile_types: frozenset[str]
    size_cap: int = SIZE_CAP
    # The archive the output was cut from, copied into the report as provenance.
    source: str | None = None
    terrarium: bool = False
    bbox: Bbox | None = None
    within: Bbox | None = None
    credits: bool = False


@dataclass(frozen=True)
class SqliteExpectation:
    """What a layer database must hold: these tables, a matching metadata row and rows in range.

    The metadata row names this layer, this region and the layer's schema version; the file must
    stay under `size_cap` bytes.
    """

    layer: str
    region: str
    tables: frozenset[str]
    count_tables: tuple[str, ...]
    row_ranges: dict[str, RowRange] = field(default_factory=dict)
    size_cap: int = SIZE_CAP


@dataclass(frozen=True)
class OutputInfo:
    """A validated output as build-report.json lists it.

    The tile fields are None for a SQLite file and `rows` is None for a PMTiles one; `run_step`
    fills in `layer`, `layer_schema_version`, `data_date` and, for a file this run cut or reused
    whose step has one, `build_key` (`maqs.reuse`).
    """

    file: str
    bytes: int
    sha256: str
    tile_type: str | None
    min_zoom: int | None
    max_zoom: int | None
    tiles: int | None
    compression: str | None
    attribution: str | None
    source_data_date: str | None
    source: str | None
    metadata: dict
    rows: dict[str, int] | None = None
    layer: str | None = None
    layer_schema_version: int | None = None
    data_date: str | None = None
    build_key: str | None = None


def sha256(path: Path) -> str:
    """The file's SHA-256 as lowercase hex, the digest the manifest publishes."""
    return file_hexdigest(path)


def _validate_pmtiles(path: Path, expect: Expectation) -> OutputInfo:
    failures: list[str] = []
    size = path.stat().st_size
    if size >= expect.size_cap:
        failures.append(f"{size} bytes exceeds the size cap of {expect.size_cap}")
    try:
        header = read_header(path)
    except PMTilesError as exc:
        extra = "; " + "; ".join(failures) if failures else ""
        raise ValidationError(f"{path.name}: {exc}{extra}") from exc
    failures += _header_failures(header, expect)
    metadata: dict = {}
    if header.internal_compression in ALLOWED_COMPRESSION:
        try:
            metadata = read_metadata(path, header)
        except PMTilesError as exc:
            failures.append(str(exc))
        else:
            if expect.credits:
                failures += _credit_failures(metadata)
    if expect.terrarium:
        failures += _terrarium_failures(metadata)
        # Only an archive that passed every other check is walked: the walk needs readable
        # directories, and a declared tile_size MaqsTerrain accepts to compare against.
        if not failures:
            failures += _terrain_tile_failures(path, metadata)
    if not failures:
        failures += verify_failures(path)
    if failures:
        raise ValidationError(f"{path.name}: " + "; ".join(failures))
    return OutputInfo(
        file=path.name,
        bytes=size,
        sha256=sha256(path),
        tile_type=header.tile_type,
        min_zoom=header.min_zoom,
        max_zoom=header.max_zoom,
        tiles=header.addressed_tiles,
        compression=header.tile_compression,
        attribution=metadata.get("attribution"),
        source_data_date=metadata.get("planetiler:osm:osmosisreplicationtime"),
        source=expect.source,
        metadata=metadata,
    )


def _credit_failures(metadata: dict) -> list[str]:
    missing = [
        key
        for key in ("attribution", "credits")
        if not isinstance(metadata.get(key), str) or not metadata[key]
    ]
    return [f"metadata has no {', '.join(missing)}"] if missing else []


def verify_failures(path: Path) -> list[str]:
    """What `pmtiles verify`, the format's own check, finds wrong: a directory or a count that
    doesn't add up, or a zoom range that isn't the tiles'. It reads no tile, so it takes
    milliseconds."""
    try:
        tools.run([tools.find_tool("pmtiles"), "verify", path])
    except (tools.ToolError, tools.ToolMissing) as exc:
        return [f"pmtiles verify: {exc}"]
    return []


def _header_failures(header: Header, expect: Expectation) -> list[str]:
    failures: list[str] = []
    if header.tile_compression not in ALLOWED_COMPRESSION:
        failures.append(
            f"tile compression {header.tile_compression} (MapLibre reads gzip or none only)"
        )
    if header.internal_compression not in ALLOWED_COMPRESSION:
        failures.append(f"internal compression {header.internal_compression}")
    if (header.min_zoom, header.max_zoom) != (expect.min_zoom, expect.max_zoom):
        failures.append(
            f"zoom range {header.min_zoom}-{header.max_zoom}, "
            f"expected {expect.min_zoom}-{expect.max_zoom}"
        )
    if header.tile_type not in expect.tile_types:
        failures.append(
            f"tile type {header.tile_type}, expected one of {sorted(expect.tile_types)}"
        )
    if header.addressed_tiles == 0:
        failures.append("zero tiles")
    if not header.clustered:
        failures.append("not clustered")
    if expect.bbox is not None and not _same_box(header.bbox, expect.bbox):
        failures.append(f"header bounds {header.bbox}, expected the box {expect.bbox}")
    if expect.within is not None and not _inside(header.bbox, expect.within):
        failures.append(f"header bounds {header.bbox}, expected them inside {expect.within}")
    return failures


def _same_box(a: Bbox, b: Bbox) -> bool:
    """Equal in the header's unit of 1e-7 degrees, one unit of rounding allowed on each side."""
    return all(abs(round(x * E7) - round(y * E7)) <= 1 for x, y in zip(a, b, strict=True))


def _inside(a: Bbox, b: Bbox) -> bool:
    """Whether `a` lies in `b`, with the same unit of rounding allowed."""
    west, south, east, north = (round(x * E7) - round(y * E7) for x, y in zip(a, b, strict=True))
    return west >= -1 and south >= -1 and east <= 1 and north <= 1


def _terrarium_failures(metadata: dict) -> list[str]:
    """What `LocalTileProvider` in MaqsTerrain refuses in an archive's metadata.

    It reads `tile_schema` only when it is a string, and refuses any `tile_size` entry that is not
    a whole number 256 or 512 (512.0 is one; a string, a boolean or null is not); without the entry
    it assumes 512.
    """
    failures: list[str] = []
    schema = metadata.get("tile_schema")
    if isinstance(schema, str) and schema != TERRARIUM_SCHEMA:
        failures.append(
            f"metadata tile_schema {schema!r}, which MaqsTerrain refuses: "
            f"write {TERRARIUM_SCHEMA!r} or none"
        )
    if "tile_size" in metadata and metadata["tile_size"] not in TERRAIN_TILE_SIZES:
        failures.append(
            f"metadata tile_size {metadata['tile_size']!r}, which MaqsTerrain refuses: "
            "write 256 or 512, or none for 512"
        )
    return failures


def _terrain_tile_failures(path: Path, metadata: dict) -> list[str]:
    """The first tile, in tile id order, whose image header is unreadable or gives another size
    than the square MaqsTerrain expects: the metadata's tile_size, or 512 px without one.
    MaqsTerrain refuses to decode either.

    Only each tile's header is read, never its pixels, so a region's thousands of tiles take a
    fraction of a second. A VP8X header gives the canvas size, and the frame inside it is not
    read.
    """
    if "tile_size" in metadata:
        tile_size = int(metadata["tile_size"])
        why = "as the metadata's tile_size says"
    else:
        tile_size = DEFAULT_TERRAIN_TILE_SIZE
        why = "as MaqsTerrain assumes when the metadata has no tile_size"
    try:
        for tile_id, head in PMTilesArchive(path).tile_heads(IMAGE_HEADER_BYTES):
            size = _image_size(head)
            if size == (tile_size, tile_size):
                continue
            if size is None:
                return [
                    f"terrain tile {_tile_name(tile_id)} has no readable WebP or PNG header, so "
                    "MaqsTerrain cannot decode it: rebuild the archive from a good source"
                ]
            return [
                f"terrain tile {_tile_name(tile_id)} is {size[0]}x{size[1]} px, not {tile_size} px "
                f"square {why}, so MaqsTerrain refuses it: write every tile {tile_size} px "
                "square, or declare the size all of them have (256 or 512)"
            ]
    except PMTilesError as exc:
        return [str(exc)]
    return []


def _tile_name(tile_id: int) -> str:
    """The tile's z/x/y, or its id when it lies beyond zoom 31, where no tile can be."""
    try:
        z, x, y = tile_id_to_zxy(tile_id)
    except ValueError:
        return f"with id {tile_id}"
    return f"{z}/{x}/{y}"


def _image_size(head: bytes) -> tuple[int, int] | None:
    """Width and height from the start of a WebP (a VP8, VP8L or VP8X chunk first) or PNG (its
    IHDR chunk), or None when the bytes are neither or end too soon."""
    if head.startswith(PNG_SIGNATURE):
        if len(head) < 24 or head[12:16] != b"IHDR":
            return None
        width, height = struct.unpack_from(">II", head, 16)
        return width, height
    if len(head) < 16 or head[:4] != b"RIFF" or head[8:12] != b"WEBP":
        return None
    chunk = head[12:16]
    if chunk == b"VP8 ":
        # A key frame's start code, then 14-bit width and height, each with 2 bits of scale.
        if len(head) < 30 or head[23:26] != b"\x9d\x01\x2a":
            return None
        width, height = struct.unpack_from("<HH", head, 26)
        return width & 0x3FFF, height & 0x3FFF
    if chunk == b"VP8L":
        # The signature byte, then width - 1 and height - 1 in 14 bits each, and a 3-bit version
        # that must be 0.
        if len(head) < 25 or head[20] != 0x2F:
            return None
        bits = int.from_bytes(head[21:25], "little")
        if bits >> 29:
            return None
        return (bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1
    if chunk == b"VP8X":
        # Flags and reserved bytes, then the canvas width - 1 and height - 1 in 24 bits each.
        if len(head) < 30:
            return None
        return int.from_bytes(head[24:27], "little") + 1, int.from_bytes(head[27:30], "little") + 1
    return None


def _validate_sqlite(path: Path, expect: SqliteExpectation) -> OutputInfo:
    failures: list[str] = []
    size = path.stat().st_size
    if size >= expect.size_cap:
        failures.append(f"{size} bytes exceeds the size cap of {expect.size_cap}")
    try:
        conn = open_readonly(path)
    except sqlite3.Error as exc:
        raise ValidationError(f"{path.name}: cannot open: {exc}") from exc
    try:
        try:
            check = conn.execute("PRAGMA integrity_check").fetchone()
        except sqlite3.DatabaseError as exc:
            raise ValidationError(f"{path.name}: {exc}") from exc
        if check != ("ok",):
            raise ValidationError(f"{path.name}: integrity check failed: {check}")
        missing = sorted(expect.tables - table_names(conn))
        if missing:
            raise ValidationError(f"{path.name}: missing tables: {', '.join(missing)}")
        meta_failures, osm_timestamp, attribution = _check_metadata(conn, expect)
        rows, row_failures = _count_rows(conn, expect, path.name)
        failures += meta_failures + row_failures
    except sqlite3.DatabaseError as exc:
        raise ValidationError(f"{path.name}: {exc}") from exc
    finally:
        conn.close()
    if failures:
        raise ValidationError(f"{path.name}: " + "; ".join(failures))
    return OutputInfo(
        file=path.name,
        bytes=size,
        sha256=sha256(path),
        tile_type=None,
        min_zoom=None,
        max_zoom=None,
        tiles=None,
        compression=None,
        attribution=attribution,
        source_data_date=osm_timestamp,
        source=None,
        metadata={},
        rows=rows,
    )


def _check_metadata(
    conn: sqlite3.Connection, expect: SqliteExpectation
) -> tuple[list[str], str | None, str | None]:
    """The metadata row's failures, with its osm_timestamp and attribution for the report."""
    meta = conn.execute(
        "SELECT schema_version, layer, region, osm_timestamp, attribution FROM metadata"
    ).fetchall()
    if len(meta) != 1:
        return [f"metadata has {len(meta)} rows, expected 1"], None, None
    schema_version, layer, region, osm_timestamp, attribution = meta[0]
    failures: list[str] = []
    if layer != expect.layer:
        failures.append(f"metadata layer {layer!r}, expected {expect.layer!r}")
    if region != expect.region:
        failures.append(f"metadata region {region!r}, expected {expect.region!r}")
    expected_version = SCHEMA_VERSION.get(expect.layer)
    if not isinstance(schema_version, int):
        failures.append(f"metadata schema_version {schema_version!r} is not an integer")
    elif schema_version != expected_version:
        failures.append(f"metadata schema_version {schema_version}, expected {expected_version}")
    return failures, osm_timestamp, attribution


def _count_rows(
    conn: sqlite3.Connection, expect: SqliteExpectation, name: str
) -> tuple[dict[str, int], list[str]]:
    """Each counted table's rows, and a failure for each count outside its expected range."""
    rows: dict[str, int] = {}
    failures: list[str] = []
    for table in expect.count_tables:
        rows[table] = conn.execute(f"SELECT count(*) FROM {table}").fetchone()[0]
        wanted = expect.row_ranges.get(table)
        if wanted is not None and not (wanted.min <= rows[table] <= wanted.max):
            failures.append(f"{table} has {rows[table]} rows, expected {wanted.min}..{wanted.max}")
        elif rows[table] == 0:
            log.warning("%s: %s has zero rows", name, table)
    return rows, failures


def validate_output(path: Path, expect: Expectation | SqliteExpectation) -> OutputInfo:
    """Check one output against its expectation; returns its report entry or raises ValidationError.

    A PMTiles file needs a size under the cap, a readable header and metadata, the expected zooms
    and tile type, gzip or no compression, clustered tiles and at least one tile, the box as its
    header bounds where the expectation has one, for terrain metadata MaqsTerrain opens and tiles of
    the size it declares, and a passing `pmtiles verify`. A SQLite file needs a size under the cap,
    a passing `integrity_check`, the expected tables, one metadata row with this layer, region and
    schema version, and row counts in range; a table left empty, where its range allows that, only
    logs a warning.
    """
    if isinstance(expect, SqliteExpectation):
        return _validate_sqlite(path, expect)
    return _validate_pmtiles(path, expect)
