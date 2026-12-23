import dataclasses
from pathlib import Path

import pytest

from maqs import reuse, tools
from maqs.config import load_config
from maqs.context import BuildContext
from maqs.places.step import PlacesStep
from maqs.steps import tiles
from maqs.steps.base import run_step
from maqs.steps.terrain_hd import TerrainHDStep
from maqs.steps.tiles import BasemapStep, BasePackStep, LandcoverStep, TerrainStep, format_bbox
from tests.helpers import write_pmtiles
from tests.step_fixtures import serve

REAL = Path(__file__).resolve().parents[2] / "config" / "regions.yaml"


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


def test_build_runs_the_argv(veneto, versatiles_bin, monkeypatch):
    ran = []
    monkeypatch.setattr(tools, "run", lambda argv, **kw: ran.append([str(a) for a in argv]))
    step = BasemapStep()
    assert step.build(veneto).command == step.argv(veneto)
    assert ran == [step.argv(veneto)]


TILE_LAYER_STEPS = [BasemapStep, LandcoverStep, TerrainStep]


@pytest.mark.parametrize("step", TILE_LAYER_STEPS)
def test_the_key_is_made_from_the_arguments_of_the_build(veneto, versatiles_bin, monkeypatch, step):
    """Everything versatiles is told but the output path, and its version; not where this machine
    keeps the binary or its files."""
    serve(monkeypatch, etag='"v1"')
    given = {}
    monkeypatch.setattr(reuse, "build_key", lambda **kw: given.update(kw) or "key")
    assert step().build_key(veneto) == "key"
    *arguments, version = given["settings"]
    assert [*arguments, given["source"]] == step().argv(veneto)[1:-1]
    assert version == f"versatiles {tools.PINS['versatiles']}"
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
    """Stands in for versatiles: writes a basemap at the output path and records the command."""
    ran = []

    def fake_run(argv, **kw):
        ran.append(argv)
        write_pmtiles(Path(argv[-1]), max_zoom=14)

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
