import dataclasses
from pathlib import Path

import pytest
import shapely

from maqs import reuse, tools
from maqs.config import load_config
from maqs.context import BuildContext
from maqs.places.step import PlacesStep
from maqs.pmtiles_header import read_header
from maqs.pmtiles_reader import zxy_to_tile_id
from maqs.steps import tiles
from maqs.steps.base import run_step
from maqs.steps.terrain_hd import TerrainHDStep
from maqs.steps.tiles import (
    BasemapStep,
    BasePackStep,
    LandcoverStep,
    TerrainDetailStep,
    TerrainStep,
    format_bbox,
)
from tests.helpers import terrain_tile, write_coverage, write_pmtiles
from tests.step_fixtures import serve

REAL = Path(__file__).resolve().parents[2] / "config" / "regions.yaml"
WIDE = (-0.0109863, -0.0109863, 90.0109863, 66.5176385)


@pytest.fixture
def cfg():
    return load_config(REAL)


@pytest.fixture
def veneto(cfg, tmp_path):
    return BuildContext(
        config=cfg,
        dist=tmp_path / "dist",
        cache=tmp_path / ".cache",
        force=False,
        region=cfg.region("veneto"),
    )


@pytest.fixture
def fixture_region(cfg, tmp_path):
    return BuildContext(
        config=cfg,
        dist=tmp_path / "dist",
        cache=tmp_path / ".cache",
        force=False,
        region=cfg.region("test"),
    )


@pytest.fixture
def versatiles_bin(monkeypatch):
    monkeypatch.setattr(tools, "find_tool", lambda name: Path("/usr/bin/versatiles"))


def test_format_bbox_is_plain_decimal():
    assert format_bbox((10.6231, 44.7923, 13.1021, 46.6806)) == "10.6231,44.7923,13.1021,46.6806"
    assert format_bbox((1e-7, 0.0, 180.0, 90.0)) == "0.0000001,0,180,90"


def test_basemap_argv_and_outputs(veneto, versatiles_bin):
    step = BasemapStep()
    assert (step.name, step.layer) == ("basemap", "basemap")
    assert step.outputs(veneto) == [veneto.dist / "veneto" / "veneto-basemap.v1.pmtiles"]
    assert step.argv(veneto) == [
        "/usr/bin/versatiles",
        "convert",
        "--bbox",
        "10.6231,44.7923,13.1021,46.6806",
        "--bbox-border",
        "1",
        "--compress",
        "gzip",
        tiles.OSM_SOURCE,
        str(veneto.dist / "veneto" / "veneto-basemap.v1.pmtiles"),
    ]
    e = step.expectation(veneto, step.outputs(veneto)[0])
    assert (e.min_zoom, e.max_zoom) == (0, 14) and e.tile_types == frozenset({"mvt"})
    assert e.source == tiles.OSM_SOURCE


def test_the_sources_are_versatiles_current_containers():
    """ADR 0021: `osm-landcover.versatiles` is gone; OSM and land cover are two containers, and
    `elevation.versatiles` redirects to `elevation-raster`."""
    assert tiles.OSM_SOURCE == "https://download.versatiles.org/osm-vector/osm-vector.versatiles"
    assert tiles.LANDCOVER_SOURCE == (
        "https://download.versatiles.org/landcover-vector/landcover-vector.versatiles"
    )
    assert tiles.ELEVATION_SOURCE == (
        "https://download.versatiles.org/elevation-raster/elevation-raster.versatiles"
    )


def test_landcover_argv_and_outputs(veneto, versatiles_bin):
    step = LandcoverStep()
    assert (step.name, step.layer) == ("landcover", "landcover")
    assert step.outputs(veneto) == [veneto.dist / "veneto" / "veneto-landcover.v1.pmtiles"]
    assert step.argv(veneto) == [
        "/usr/bin/versatiles",
        "convert",
        "--bbox",
        "10.6231,44.7923,13.1021,46.6806",
        "--bbox-border",
        "1",
        "--compress",
        "gzip",
        tiles.LANDCOVER_SOURCE,
        str(veneto.dist / "veneto" / "veneto-landcover.v1.pmtiles"),
    ]
    e = step.expectation(veneto, step.outputs(veneto)[0])
    assert (e.min_zoom, e.max_zoom) == (0, 10) and e.tile_types == frozenset({"mvt"})
    assert e.source == tiles.LANDCOVER_SOURCE


def test_terrain_argv_and_outputs(veneto, versatiles_bin):
    step = TerrainStep()
    assert (step.name, step.layer) == ("terrain", "terrain")
    assert step.outputs(veneto) == [veneto.dist / "veneto" / "veneto-terrain.v1.pmtiles"]
    assert step.argv(veneto) == [
        "/usr/bin/versatiles",
        "convert",
        "--bbox",
        "10.6231,44.7923,13.1021,46.6806",
        "--bbox-border",
        "1",
        "--max-zoom",
        "12",
        tiles.ELEVATION_SOURCE,
        str(veneto.dist / "veneto" / "veneto-terrain.v1.pmtiles"),
    ]
    e = step.expectation(veneto, step.outputs(veneto)[0])
    assert (e.min_zoom, e.max_zoom) == (0, 12) and e.tile_types == frozenset({"webp", "png"})
    assert e.source == tiles.ELEVATION_SOURCE


def test_a_region_may_end_its_terrain_at_zoom_11(veneto, versatiles_bin, monkeypatch):
    step = TerrainStep()
    monkeypatch.setattr(reuse, "source_version", lambda url: "etag")
    finer = step.build_key(veneto)
    coarse = dataclasses.replace(
        veneto, region=dataclasses.replace(veneto.region, terrain_max_zoom=11)
    )
    argv = step.argv(coarse)
    assert argv[argv.index("--max-zoom") + 1] == "11"
    assert step.expectation(coarse, step.outputs(coarse)[0]).max_zoom == 11
    # So a build takes no zoom 12 file of the release before for it.
    assert step.build_key(coarse) != finer


@pytest.fixture
def coarse(veneto):
    """Veneto with its terrain ending at zoom 11."""
    return dataclasses.replace(
        veneto, region=dataclasses.replace(veneto.region, terrain_max_zoom=11)
    )


@pytest.fixture
def terrain_tools(monkeypatch):
    """Stands in for versatiles and pmtiles: each command writes a zoom 12 archive and is recorded
    without the folder. The outline a cut is made by is read before it is deleted."""
    ran, outlines = [], []

    def fake_run(argv, **kw):
        argv = [str(arg) for arg in argv]
        ran.append([Path(arg).name if arg.startswith("/") else arg for arg in argv])
        for arg in argv:
            if arg.startswith("--region="):
                ran[-1].remove(arg)
                outlines.append(
                    shapely.from_geojson(Path(arg.partition("=")[2]).read_text("utf-8"))
                )
        out = argv[3] if argv[1] == "extract" else argv[-1]
        tile = (zxy_to_tile_id(12, 2196, 1450), terrain_tile(512))
        write_pmtiles(
            Path(out), tile_type=4, tile_compression=1, min_zoom=12, max_zoom=12, tiles=[tile]
        )

    monkeypatch.setattr(tools, "find_tool", lambda name: Path(f"/usr/bin/{name}"))
    monkeypatch.setattr(tools, "run", fake_run)
    monkeypatch.setattr(reuse, "source_version", lambda url: None)
    return ran, outlines


def survey(ctx, **boxes):
    path = ctx.cache / "mapterhorn" / "coverage-z6.pmtiles"
    path.parent.mkdir(parents=True)
    write_coverage(path, **boxes)


def test_a_zoom_11_region_gets_zoom_12_over_a_neighbours_survey_as_a_second_file(
    coarse, terrain_tools
):
    ran, outlines = terrain_tools
    survey(coarse, neighbour=(12, 46, 14, 48))
    result = run_step(TerrainDetailStep(), coarse)
    assert (result.status, result.error) == ("built", None)
    name = "veneto-terrain-detail.v1"
    boxed, kept = ran
    zoom_12 = ["--min-zoom", "12", "--max-zoom", "12"]
    assert boxed[4:] == [*zoom_12, tiles.ELEVATION_SOURCE, f"{name}.part.box.pmtiles"]
    west, south, east, north = (float(v) for v in boxed[3].split(","))
    assert (west, south) == pytest.approx((12, 46), abs=0.002)
    assert (east, north) == (13.1021, 46.6806)
    assert kept == ["pmtiles", "extract", f"{name}.part.box.pmtiles", f"{name}.part.pmtiles"]
    assert outlines[0].bounds == pytest.approx((west, south, east, north))
    (info,) = result.outputs
    assert (info.file, info.layer, info.min_zoom, info.max_zoom) == (
        f"{name}.pmtiles",
        "terrain",
        12,
        12,
    )
    # The box of the surveyed ground, not of the region: outside it the file has nothing to say.
    out = coarse.out_dir / info.file
    assert read_header(out).bbox == pytest.approx((west, south, east, north))
    assert list(coarse.out_dir.iterdir()) == [out]


@pytest.mark.parametrize("boxes", [{}, {"beside": (13.2, 45, 14, 46)}])
def test_without_a_survey_in_the_box_there_is_no_second_file(coarse, terrain_tools, boxes):
    survey(coarse, **boxes)
    result = run_step(TerrainDetailStep(), coarse)
    assert (result.status, result.outputs, result.anomalies) == ("omitted", [], [])
    assert terrain_tools[0] == []


@pytest.mark.parametrize("trouble", ["down", "garbage"])
def test_a_region_is_built_without_its_detail_while_mapterhorn_is_down(
    coarse, terrain_tools, monkeypatch, trouble
):
    def fetch(argv, **kw):
        if trouble == "down":
            raise tools.ToolError([str(arg) for arg in argv], 1, "connection refused")
        Path(argv[-1]).write_bytes(b"<html>")

    monkeypatch.setattr(tools, "run", fetch)
    result = run_step(TerrainDetailStep(), coarse)
    assert (result.status, result.outputs, result.error) == ("omitted", [], None)
    assert result.anomalies[0].message.startswith("left out: no outlines of Mapterhorn's surveys")


def test_versatiles_failing_on_the_elevations_is_a_failure(coarse, terrain_tools, monkeypatch):
    """The region's other terrain comes from the same host, so nothing is saved by going on."""
    survey(coarse, neighbour=(12, 46, 14, 48))

    def fail(argv, **kw):
        raise tools.ToolError([str(arg) for arg in argv], 1, "HTTP 503")

    monkeypatch.setattr(tools, "run", fail)
    assert run_step(TerrainDetailStep(), coarse).status == "failed"
    assert list(coarse.out_dir.iterdir()) == []


def test_new_surveys_change_the_key_of_the_detail_alone(coarse, veneto, monkeypatch):
    def keys(surveys):
        versions = {tiles.ELEVATION_SOURCE: "e", tiles.COVERAGE_URL: surveys}
        monkeypatch.setattr(reuse, "source_version", versions.get)
        return TerrainStep().build_key(coarse), TerrainDetailStep().build_key(coarse)

    (main, first), (same, second), (still, unknown) = keys("a"), keys("b"), keys(None)
    assert main == same == still
    assert len({main, first, second}) == 3
    assert unknown is None


def test_a_region_with_bbox_border_0_gets_no_border_flag(fixture_region, versatiles_bin):
    out = fixture_region.dist / "test"
    assert BasemapStep().argv(fixture_region) == [
        "/usr/bin/versatiles",
        "convert",
        "--bbox",
        "12.21,46.08,12.29,46.13",
        "--compress",
        "gzip",
        tiles.OSM_SOURCE,
        str(out / "test-basemap.v1.pmtiles"),
    ]
    assert TerrainStep().argv(fixture_region) == [
        "/usr/bin/versatiles",
        "convert",
        "--bbox",
        "12.21,46.08,12.29,46.13",
        "--max-zoom",
        "12",
        tiles.ELEVATION_SOURCE,
        str(out / "test-terrain.v1.pmtiles"),
    ]


def test_base_pack_argv_outputs_and_cap(cfg, tmp_path, versatiles_bin):
    ctx = BuildContext(config=cfg, dist=tmp_path, cache=tmp_path, force=False)
    step = BasePackStep(next(p for p in cfg.base_packs if p.id == "triveneto"))
    assert (step.name, step.layer) == ("base-triveneto", "basemap")
    assert step.outputs(ctx) == [tmp_path / "base" / "base-triveneto-basemap.v1.pmtiles"]
    assert step.argv(ctx) == [
        "/usr/bin/versatiles",
        "convert",
        "--bbox",
        "10.3818,44.7923,13.9187,47.0921",
        "--max-zoom",
        "10",
        "--compress",
        "gzip",
        tiles.OSM_SOURCE,
        str(tmp_path / "base" / "base-triveneto-basemap.v1.pmtiles"),
    ]
    e = step.expectation(ctx, step.outputs(ctx)[0])
    assert (e.min_zoom, e.max_zoom) == (0, 10) and e.size_cap == 15_000_000
    assert e.tile_types == frozenset({"mvt"}) and e.source == tiles.OSM_SOURCE


TILE_LAYER_STEPS = [BasemapStep, LandcoverStep, TerrainStep]


def test_build_cuts_into_a_part_file_and_moves_it_into_place(veneto, cuts):
    step = BasemapStep()
    out = step.outputs(veneto)[0]
    out.parent.mkdir(parents=True)
    assert step.build(veneto).command == step.argv(veneto)
    # versatiles takes the format from the ending, so the part file keeps it.
    part = out.with_name("veneto-basemap.v1.part.pmtiles")
    assert cuts == [[*step.argv(veneto)[:-1], str(part)]]
    assert list(out.parent.iterdir()) == [out]


@pytest.mark.parametrize("step", TILE_LAYER_STEPS)
def test_a_cut_has_the_region_s_box_whatever_versatiles_wrote(veneto, cuts, step):
    out = step().outputs(veneto)[0]
    out.parent.mkdir(parents=True)
    step().build(veneto)
    assert read_header(out).bbox == veneto.region.bbox
    assert step().expectation(veneto, out).bbox == veneto.region.bbox


def test_a_base_pack_has_the_box_of_its_regions(cfg, tmp_path, cuts):
    ctx = BuildContext(config=cfg, dist=tmp_path, cache=tmp_path, force=False)
    step = BasePackStep(cfg.base_packs[0])
    out = step.outputs(ctx)[0]
    out.parent.mkdir(parents=True)
    step.build(ctx)
    box = (10.3818, 44.7923, 13.9187, 47.0921)
    assert read_header(out).bbox == step.expectation(ctx, out).bbox == box


def test_a_cut_stopped_before_its_box_is_written_leaves_no_output(veneto, cuts, monkeypatch):
    def interrupted(path, bbox):
        raise KeyboardInterrupt

    serve(monkeypatch)
    monkeypatch.setattr(tiles, "write_bounds", interrupted)
    out = BasemapStep().outputs(veneto)[0]
    with pytest.raises(KeyboardInterrupt):
        run_step(BasemapStep(), veneto)
    assert list(out.parent.iterdir()) == []


def test_a_cut_that_is_no_archive_fails_the_step(veneto, versatiles_bin, monkeypatch):
    serve(monkeypatch)
    monkeypatch.setattr(tools, "run", lambda argv, **kw: Path(argv[-1]).write_bytes(b"x"))
    result = run_step(BasemapStep(), veneto)
    assert result.status == "failed" and "truncated header" in result.error
    assert list(veneto.out_dir.iterdir()) == []


def test_a_present_file_with_other_bounds_fails(fixture_region):
    """A file cut before the box was written is not skipped over as finished."""
    out = BasemapStep().outputs(fixture_region)[0]
    out.parent.mkdir(parents=True)
    write_pmtiles(out, max_zoom=14, bbox=WIDE)
    result = run_step(BasemapStep(), fixture_region)
    assert result.status == "failed" and "header bounds" in result.error
    assert "--force" in result.error


@pytest.mark.parametrize("step", TILE_LAYER_STEPS)
def test_the_key_is_made_from_the_arguments_of_the_build(veneto, versatiles_bin, monkeypatch, step):
    """Everything versatiles is told but the output path, its version, and that the box is written
    into the header; not where this machine keeps the binary or its files."""
    serve(monkeypatch, etag='"v1"')
    given = {}
    monkeypatch.setattr(reuse, "build_key", lambda **kw: given.update(kw) or "key")
    assert step().build_key(veneto) == "key"
    *arguments, version, bounds = given["settings"]
    assert [*arguments, given["source"]] == step().argv(veneto)[1:-1]
    assert version == f"versatiles {tools.PINS['versatiles']}"
    # What the step does to the file after the command, which the arguments do not show.
    assert bounds == "header bounds: the box"
    assert (given["layer"], given["schema_version"], given["version"]) == (step.layer, 1, '"v1"')


def test_the_key_asks_for_the_version_of_the_source_the_build_reads(veneto, monkeypatch):
    seen = serve(monkeypatch, etag='"v1"')
    for step in TILE_LAYER_STEPS:
        step().build_key(veneto)
    assert [r.full_url for r in seen] == [step.source for step in TILE_LAYER_STEPS]


def test_every_tile_file_has_a_key_of_its_own(cfg, veneto, fixture_region, monkeypatch):
    serve(monkeypatch, etag='"v1"')
    base = BuildContext(config=cfg, dist=veneto.dist, cache=veneto.cache, force=False)
    keys = [step().build_key(ctx) for step in TILE_LAYER_STEPS for ctx in (veneto, fixture_region)]
    keys.append(BasePackStep(cfg.base_packs[0]).build_key(base))
    assert None not in keys and len(set(keys)) == len(keys)


def test_other_layers_have_no_key(veneto):
    assert PlacesStep().build_key(veneto) is None
    assert TerrainHDStep().build_key(veneto) is None


@pytest.fixture
def cuts(versatiles_bin, monkeypatch):
    """Stands in for versatiles: writes a basemap at the output path, with the bounds versatiles
    5.16.0 gives a cut with a border, and records the command."""
    ran = []

    def fake_run(argv, **kw):
        ran.append(argv)
        write_pmtiles(Path(argv[-1]), max_zoom=14, bbox=WIDE)

    monkeypatch.setattr(tools, "run", fake_run)
    return ran


def test_no_etag_means_no_key_and_a_build(fixture_region, cuts, monkeypatch, caplog):
    serve(monkeypatch, etag=None)
    fixture_region.previous = {"release": "data-2026-11", "regions": [], "base": []}
    result = run_step(BasemapStep(), fixture_region)
    assert (result.status, len(cuts), result.outputs[0].build_key) == ("built", 1, None)
    assert "no ETag" in caplog.text


def released(ctx, tmp_path, monkeypatch):
    """Builds the basemap under ETag v1, serves it from data-2026-11 and starts an empty dist."""
    serve(monkeypatch, etag='"v1"')
    info = run_step(BasemapStep(), ctx).outputs[0]
    url = f"https://github.com/lucavallin/maqs/releases/download/data-2026-11/{info.file}"
    entry = {"url": url, "data_date": "2026-11-01"}
    entry |= {key: getattr(info, key) for key in ("file", "bytes", "sha256", "build_key")}
    ctx.previous = {
        "release": "data-2026-11",
        "regions": [{"id": "test", "layers": {"basemap": [entry]}}],
        "base": [],
    }
    files = {url: (ctx.out_dir / info.file).read_bytes()}
    ctx.dist = tmp_path / "next"
    return files


def test_a_changed_box_or_source_builds(fixture_region, cuts, tmp_path, monkeypatch):
    files = released(fixture_region, tmp_path, monkeypatch)
    region = fixture_region.region

    def status(dist, etag='"v1"', **changes):
        serve(monkeypatch, etag=etag, files=files)
        fixture_region.dist = tmp_path / dist
        fixture_region.region = dataclasses.replace(region, **changes)
        return run_step(BasemapStep(), fixture_region).status

    assert status("same") == "reused"
    assert status("source", etag='"v2"') == "built"
    assert status("box", bbox=(12.2, 46.08, 12.29, 46.13)) == "built"
    assert status("border", bbox_border=1) == "built"
