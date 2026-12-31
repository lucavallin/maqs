"""Tile layers cut from the VersaTiles planet archives by remote range requests (ADR 0004).

Basemap, land cover and base packs are recompressed to gzip because MapLibre Native rejects
brotli PMTiles; the elevation archive is already uncompressed WebP and is left untouched. OSM and
land cover are two containers since VersaTiles retired `osm-landcover.versatiles` (ADR 0021).
"""

from __future__ import annotations

from pathlib import Path

import shapely

from maqs import reuse, tools
from maqs.config import DEFAULT_TERRAIN_MAX_ZOOM, BasePack, Bbox, Region
from maqs.context import BuildContext
from maqs.layers import LAYER_SCHEMA_VERSION, output_name
from maqs.pmtiles_header import PMTilesError, write_bounds, write_max_zoom
from maqs.steps.base import Step, StepError, StepOutcome
from maqs.surveys import COVERAGE_URL, fetch_coverage, finer_ground
from maqs.validate import BASE_PACK_CAP, SIZE_CAP, Expectation

OSM_SOURCE = "https://download.versatiles.org/osm-vector/osm-vector.versatiles"
LANDCOVER_SOURCE = "https://download.versatiles.org/landcover-vector/landcover-vector.versatiles"
ELEVATION_SOURCE = "https://download.versatiles.org/elevation-raster/elevation-raster.versatiles"
BASEMAP_MAX_ZOOM = 14
LANDCOVER_MAX_ZOOM = 10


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
    replaces the box, the border and the file name.

    The box goes into the archive's header after the cut (ADR 0009, amendment): with a border,
    versatiles writes bounds of 0-90 E and 0-66.5 N there, and MaqsUI reads them as the area the
    file covers.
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

    def _box(self, ctx: BuildContext) -> Bbox:
        return ctx.require_region().bbox

    def _border(self, ctx: BuildContext) -> list[str]:
        return _border_args(ctx.require_region())

    def outputs(self, ctx: BuildContext) -> list[Path]:
        return [ctx.out_dir / output_name(self._file_label(ctx), self.layer, "pmtiles")]

    def _max_zoom(self, ctx: BuildContext) -> int:
        return self.max_zoom

    def _arguments(self, ctx: BuildContext) -> list[str]:
        """The command and its options, for `argv` and `build_key` alike, so neither can change
        without the other; the source and the output path follow them."""
        return [
            "convert",
            "--bbox",
            format_bbox(self._box(ctx)),
            *self._border(ctx),
            *(["--max-zoom", str(self._max_zoom(ctx))] if self.cap_zoom else []),
            *(["--compress", "gzip"] if self.recompress else []),
        ]

    def argv(self, ctx: BuildContext, out: Path | None = None) -> list[str]:
        """The command that cuts into `out`, or into the step's output when none is given."""
        return [
            str(tools.find_tool("versatiles")),
            *self._arguments(ctx),
            self.source,
            str(out or self.outputs(ctx)[0]),
        ]

    def _more_settings(self, ctx: BuildContext) -> list[str] | None:
        """What `_complete` adds to the build key; None when it can't be known."""
        return []

    def _complete(self, ctx: BuildContext, part: Path) -> None:
        """Changes the cut before its box is written; most layers leave it as it is."""

    def build_key(self, ctx: BuildContext) -> str | None:
        version = reuse.source_version(self.source)
        more = self._more_settings(ctx)
        if version is None or more is None:
            return None
        return reuse.build_key(
            layer=self.layer,
            schema_version=LAYER_SCHEMA_VERSION[self.layer],
            source=self.source,
            version=version,
            # The pin is the version that runs: `maqs build` refuses any other.
            # The last one is what `build` does to the file and the arguments do not show.
            settings=[
                *self._arguments(ctx),
                f"versatiles {tools.PINS['versatiles']}",
                "header bounds: the box",
                *more,
            ],
        )

    def expectation(self, ctx: BuildContext, output: Path) -> Expectation:
        return Expectation(
            0,
            self._max_zoom(ctx),
            self.tile_types,
            self.size_cap,
            source=self.source,
            terrarium=self.terrarium,
            bbox=self._box(ctx),
        )

    def build(self, ctx: BuildContext) -> StepOutcome:
        """Cut into a part file, write the box into its header and move it into place, so a build
        that stops halfway leaves no output with the wrong bounds."""
        out = self.outputs(ctx)[0]
        # versatiles takes the format from the ending.
        part = out.with_name(f"{out.stem}.part{out.suffix}")
        try:
            tools.run(self.argv(ctx, part))
            self._complete(ctx, part)
            write_bounds(part, self._box(ctx))
            part.replace(out)
        except PMTilesError as exc:
            raise StepError(f"versatiles wrote no readable archive: {exc}") from exc
        finally:
            part.unlink(missing_ok=True)
        return StepOutcome(self.argv(ctx))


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
    """Terrarium tiles from VersaTiles' elevation container, not recompressed, up to the region's
    `terrain_max_zoom` (ADR 0049).

    Where that is 11, the zoom 12 tiles over better-surveyed ground go in as well: the box of a
    region without a survey holds a part of a neighbour that has one, and an installed region
    answers for its whole box. The header still says 11, the last zoom that is there everywhere.
    """

    name = layer = "terrain"
    source = ELEVATION_SOURCE
    tile_types = frozenset({"webp", "png"})
    cap_zoom = True
    recompress = False
    terrarium = True

    def _max_zoom(self, ctx: BuildContext) -> int:
        return ctx.require_region().terrain_max_zoom

    def _is_coarse(self, ctx: BuildContext) -> bool:
        return self._max_zoom(ctx) < DEFAULT_TERRAIN_MAX_ZOOM

    def _more_settings(self, ctx: BuildContext) -> list[str] | None:
        if not self._is_coarse(ctx):
            return []
        version = reuse.source_version(COVERAGE_URL)
        if version is None:
            return None
        return [f"zoom 12 over the surveys of {version}", f"pmtiles {tools.PINS['pmtiles']}"]

    def _complete(self, ctx: BuildContext, part: Path) -> None:
        if not self._is_coarse(ctx):
            return
        ground = finer_ground(fetch_coverage(ctx.cache), self._box(ctx))
        if ground.is_empty:
            return
        zoom = str(DEFAULT_TERRAIN_MAX_ZOOM)
        outline = part.with_suffix(".geojson")
        # versatiles cuts by a box only, and pmtiles by an outline, but not from a .versatiles file.
        boxed, kept, merged = (part.with_suffix(f".{n}.pmtiles") for n in ("box", "kept", "merged"))
        try:
            outline.write_text(shapely.to_geojson(ground), encoding="utf-8")
            box = format_bbox(ground.bounds)
            zooms = ["--min-zoom", zoom, "--max-zoom", zoom]
            versatiles, pmtiles = tools.find_tool("versatiles"), tools.find_tool("pmtiles")
            tools.run([versatiles, "convert", "--bbox", box, *zooms, self.source, boxed])
            tools.run([pmtiles, "extract", boxed, kept, f"--region={outline}"])
            tools.run([pmtiles, "merge", part, kept, merged])
            write_max_zoom(merged, self._max_zoom(ctx))
            merged.replace(part)
        finally:
            for path in (outline, boxed, kept, merged):
                path.unlink(missing_ok=True)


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

    def _box(self, ctx: BuildContext) -> Bbox:
        return ctx.config.base_pack_bbox(self.pack)

    def _border(self, ctx: BuildContext) -> list[str]:
        return []


TILE_STEPS: dict[str, type[_VersatilesStep]] = {
    "basemap": BasemapStep,
    "landcover": LandcoverStep,
    "terrain": TerrainStep,
}
