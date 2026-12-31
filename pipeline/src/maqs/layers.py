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
# z0-11 where regions.yaml's terrain_max_zoom says so, with z12 over surveyed ground alone (a reader
# takes the range from the header, so both are version 1); terrain-hd is terrarium z13 to
# hd_max_zoom (regions.yaml), WebP or PNG as Mapterhorn stores it. A change in encoding, zoom range
# or schema bumps the number
# (docs/data-format.md).
TILE_SCHEMA_VERSION: dict[str, int] = {"basemap": 1, "landcover": 1, "terrain": 1, "terrain-hd": 1}

LAYER_SCHEMA_VERSION: dict[str, int] = {**TILE_SCHEMA_VERSION, **SCHEMA_VERSION}


def output_name(label: str, layer: str, ext: str) -> str:
    """`<label>-<layer>.v<N>.<ext>`: two schema versions of one layer can share a release."""
    return f"{label}-{layer}.v{LAYER_SCHEMA_VERSION[layer]}.{ext}"
