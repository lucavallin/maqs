"""Tile layers cut from the VersaTiles planet archives by remote range requests (ADR 0004).

Basemap, land cover and base packs are recompressed to gzip because MapLibre Native rejects
brotli PMTiles; the elevation archive is already uncompressed WebP and is left untouched. OSM and
land cover are two containers since VersaTiles retired `osm-landcover.versatiles` (ADR 0021).
"""

from __future__ import annotations

from pathlib import Path

from maqs import reuse, tools
from maqs.config import BasePack, Bbox, Region
from maqs.context import BuildContext
from maqs.layers import LAYER_SCHEMA_VERSION, output_name
from maqs.steps.base import Step, StepOutcome
from maqs.validate import BASE_PACK_CAP, SIZE_CAP, Expectation

OSM_SOURCE = "https://download.versatiles.org/osm-vector/osm-vector.versatiles"
LANDCOVER_SOURCE = "https://download.versatiles.org/landcover-vector/landcover-vector.versatiles"
ELEVATION_SOURCE = "https://download.versatiles.org/elevation-raster/elevation-raster.versatiles"
BASEMAP_MAX_ZOOM = 14
LANDCOVER_MAX_ZOOM = 10
TERRAIN_MAX_ZOOM = 12


def format_bbox(bbox: Bbox) -> str:
    """The box in the CLIs' --bbox form, `lon_min,lat_min,lon_max,lat_max`, up to 7 decimals."""
    return ",".join(f"{v:.7f}".rstrip("0").rstrip(".") for v in bbox)


def _border_args(region: Region) -> list[str]:
    """`--bbox-border N` when the region asks for a tile ring; nothing for a border of 0."""
    return ["--bbox-border", str(region.bbox_border)] if region.bbox_border > 0 else []


class _VersatilesStep(Step):
    """`versatiles convert` of one VersaTiles container over the region's box and border.

    The subclasses are data: the container, the zooms and tile types the output must have, whether
    the zooms are capped (`--max-zoom`, for a container that goes deeper than the layer), whether
    the tiles are recompressed to gzip and whether the metadata must be terrarium's. A base pack
    replaces the box and the file name.
    """

    name: str
    layer: str
    source: str
    max_zoom: int
    tile_types: frozenset[str] = frozenset({"mvt"})
    cap_zoom = False
    recompress = True
    terrarium = False
    size_cap = SIZE_CAP

    def _file_label(self, ctx: BuildContext) -> str:
        return ctx.label

    def _extent(self, ctx: BuildContext) -> list[str]:
        region = ctx.require_region()
        return ["--bbox", format_bbox(region.bbox), *_border_args(region)]

    def outputs(self, ctx: BuildContext) -> list[Path]:
        return [ctx.out_dir / output_name(self._file_label(ctx), self.layer, "pmtiles")]

    def _arguments(self, ctx: BuildContext) -> list[str]:
        """The command and its options, for `argv` and `build_key` alike, so neither can change
        without the other; the source and the output path follow them."""
        return [
            "convert",
            *self._extent(ctx),
            *(["--max-zoom", str(self.max_zoom)] if self.cap_zoom else []),
            *(["--compress", "gzip"] if self.recompress else []),
        ]

    def argv(self, ctx: BuildContext) -> list[str]:
        return [
            str(tools.find_tool("versatiles")),
            *self._arguments(ctx),
            self.source,
            str(self.outputs(ctx)[0]),
        ]

    def build_key(self, ctx: BuildContext) -> str | None:
        version = reuse.source_version(self.source)
        if version is None:
            return None
        return reuse.build_key(
            layer=self.layer,
            schema_version=LAYER_SCHEMA_VERSION[self.layer],
            source=self.source,
            version=version,
            # The pin is the version that runs: `maqs build` refuses any other.
            settings=[*self._arguments(ctx), f"versatiles {tools.PINS['versatiles']}"],
        )

    def expectation(self, ctx: BuildContext, output: Path) -> Expectation:
        return Expectation(
            0,
            self.max_zoom,
            self.tile_types,
            self.size_cap,
            source=self.source,
            terrarium=self.terrarium,
        )

    def build(self, ctx: BuildContext) -> StepOutcome:
        argv = self.argv(ctx)
        tools.run(argv)
        return StepOutcome(argv)


class BasemapStep(_VersatilesStep):
    """Shortbread tiles, z0-14, from VersaTiles' OSM container, recompressed to gzip (ADR 0004)."""

    name = layer = "basemap"
    source = OSM_SOURCE
    max_zoom = BASEMAP_MAX_ZOOM


class LandcoverStep(_VersatilesStep):
    """ESA WorldCover with OSM's land use burned in, one `landcover` layer of Shortbread kinds,
    z0-10: the colour under OSM's own fills where OSM maps none (ADR 0021)."""

    name = layer = "landcover"
    source = LANDCOVER_SOURCE
    max_zoom = LANDCOVER_MAX_ZOOM


class TerrainStep(_VersatilesStep):
    """Terrarium tiles from VersaTiles' elevation container, capped at z12, not recompressed."""

    name = layer = "terrain"
    source = ELEVATION_SOURCE
    max_zoom = TERRAIN_MAX_ZOOM
    tile_types = frozenset({"webp", "png"})
    cap_zoom = True
    recompress = False
    terrarium = True


class BasePackStep(_VersatilesStep):
    """One base pack; every configured pack is one step of the single `base` target. Its box is
    the union of its regions' boxes, with no border, and its files are named after the pack."""

    layer = "basemap"
    source = OSM_SOURCE
    cap_zoom = True
    size_cap = BASE_PACK_CAP

    def __init__(self, pack: BasePack) -> None:
        """The step of `pack`: named `base-<id>`, capped at the pack's `max_zoom`."""
        self.pack = pack
        self.name = f"base-{pack.id}"
        self.max_zoom = pack.max_zoom

    def _file_label(self, ctx: BuildContext) -> str:
        return self.name

    def _extent(self, ctx: BuildContext) -> list[str]:
        return ["--bbox", format_bbox(ctx.config.base_pack_bbox(self.pack))]


TILE_STEPS: dict[str, type[_VersatilesStep]] = {
    "basemap": BasemapStep,
    "landcover": LandcoverStep,
    "terrain": TerrainStep,
}
