"""Layer names, their schema versions and the versioned output file names."""

from __future__ import annotations

from maqs.sqlite_out import SCHEMA_VERSION

STANDARD_LAYERS: tuple[str, ...] = (
    "basemap",
    "landcover",
    "terrain",
    "trails",
    "places",
    "curvature",
    "boundaries",
)
# Every layer a build can run, in the order a region's steps run: trails reads the terrain archive.
# STANDARD_LAYERS plus the opt-in terrain-hd.
LAYER_ORDER: tuple[str, ...] = (
    "basemap",
    "landcover",
    "terrain",
    "terrain-hd",
    "trails",
    "places",
    "curvature",
    "boundaries",
)

# Tile layers, version 1: basemap is Shortbread 1.x gzip MVT z0-14 (a minor Shortbread version is
# forward-compatible with the styles of the one before, so it keeps the number); landcover is
# VersaTiles' `versatiles/landcover@1.0` gzip MVT z0-10; terrain is terrarium WebP 512 px z0-12, or
# z0-11 where regions.yaml's terrain_max_zoom says so, then with a second file of role DETAIL_ROLE
# for z12 over surveyed ground (a reader takes each file's range from its header, so all are
# version 1); terrain-hd is terrarium z13 to hd_max_zoom (regions.yaml), WebP or PNG as Mapterhorn
# stores it. A change in encoding, zoom range or schema bumps the number
# (docs/data-format.md).
TILE_SCHEMA_VERSION: dict[str, int] = {"basemap": 1, "landcover": 1, "terrain": 1, "terrain-hd": 1}

LAYER_SCHEMA_VERSION: dict[str, int] = {**TILE_SCHEMA_VERSION, **SCHEMA_VERSION}


# The manifest role, and the part of the file name, of a terrain file that holds a finer zoom for a
# part of its region (ADR 0049).
DETAIL_ROLE = "detail"


def output_name(label: str, layer: str, ext: str, role: str | None = None) -> str:
    """`<label>-<layer>.v<N>.<ext>`: two schema versions of one layer can share a release. A `role`
    that needs a name of its own follows the layer."""
    part = f"{layer}-{role}" if role else layer
    return f"{label}-{part}.v{LAYER_SCHEMA_VERSION[layer]}.{ext}"
