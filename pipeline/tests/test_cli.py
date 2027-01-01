import json
from pathlib import Path

import pytest
import yaml
from click.testing import CliRunner

from maqs import __version__, cli, reuse, tools
from maqs import build as build_module
from maqs.build import LAYER_STEPS
from maqs.cache import USER_AGENT
from maqs.cli import DEFAULT_LAYERS, _parse_layers, main
from maqs.config import load_config
from maqs.layers import LAYER_ORDER, STANDARD_LAYERS
from maqs.steps import tiles
from maqs.steps.base import Anomaly, StepResult
from maqs.tools import ToolStatus
from tests.helpers import terrain_tile, write_pmtiles
from tests.manifest_fixtures import base_report, region_report, write_dist
from tests.step_fixtures import serve
from tests.test_release import bumped, live_asset, published, rel, write_assets
from tests.test_schemas import MANIFEST

REAL = Path(__file__).resolve().parents[2] / "config" / "regions.yaml"
# every published region, in file order; test_config.py pins the list
ALL_REGIONS = tuple(load_config(REAL).region_ids(include_fixtures=False))


def ok_tools(monkeypatch):
    """Every tool at its pin, and the tile sources answering one ETag for the build keys."""
    monkeypatch.setattr(reuse, "source_version", lambda url: '"etag"')
    statuses = [ToolStatus(n, v, v, Path(f"/fake/{n}"), True, "ok") for n, v in tools.PINS.items()]
    monkeypatch.setattr(cli, "check_tools", lambda: statuses)


def build(*args: str):
    return CliRunner().invoke(main, ["--config", str(REAL), "build", *args])


def fake_run_writing_archives(argv, **kw):
    argv = [str(a) for a in argv]
    out = Path(argv[-1])
    out.parent.mkdir(parents=True, exist_ok=True)
    if argv[-2] == tiles.ELEVATION_SOURCE:
        zoom = int(argv[argv.index("--max-zoom") + 1])
        write_pmtiles(out, tile_type=4, max_zoom=zoom, tile_compression=1, tile=terrain_tile())
    elif argv[-2] == tiles.LANDCOVER_SOURCE:
        write_pmtiles(out, tile_type=1, max_zoom=10)
    else:
        write_pmtiles(out, tile_type=1, max_zoom=14, metadata={"attribution": "© OSM"})


def test_version_is_the_one_the_user_agent_sends():
    # One source, the installed package's metadata: Geofabrik sees the version --version prints.
    result = CliRunner().invoke(main, ["--version"])
    assert result.exit_code == 0, result.output
    assert result.output.split()[-1] == __version__
    assert USER_AGENT.startswith(f"maqs-pipeline/{__version__} ")


def test_regions_lists_ids_extracts_and_base_packs(monkeypatch):
    result = CliRunner().invoke(main, ["--config", str(REAL), "regions"])
    assert result.exit_code == 0
    for s in (
        "test",
        "triveneto",
        "veneto",
        "europe/italy/nord-est",
        "base-triveneto",
        "10.3818,44.7923,13.9187,47.0921",
    ):
        assert s in result.output


def test_check_tools_exit_codes(monkeypatch):
    ok_tools(monkeypatch)
    assert CliRunner().invoke(main, ["check-tools"]).exit_code == 0
    bad = [
        ToolStatus("versatiles", "5.0.0", "4.9.0", Path("/x"), False, "found 4.9.0, pinned 5.0.0")
    ]
    monkeypatch.setattr(cli, "check_tools", lambda: bad)
    result = CliRunner().invoke(main, ["check-tools"])
    assert result.exit_code == 1 and "4.9.0" in result.output


def test_build_refuses_unknown_region(monkeypatch, tmp_path):
    ok_tools(monkeypatch)
    result = build("--region", "nope", "--dist", str(tmp_path))
    assert result.exit_code == 2
    assert "unknown region 'nope'" in result.output and "veneto" in result.output


def test_build_refuses_a_base_pack_id_as_region(monkeypatch, tmp_path):
    ok_tools(monkeypatch)
    result = build("--region", "base-triveneto", "--dist", str(tmp_path))
    assert result.exit_code == 2 and "--region base" in result.output


def test_build_refuses_unknown_layer(monkeypatch, tmp_path):
    ok_tools(monkeypatch)
    result = build("--region", "test", "--layers", "lava", "--dist", str(tmp_path))
    assert result.exit_code == 2 and "unknown layer 'lava'" in result.output


def test_build_refuses_an_empty_layer_list(monkeypatch, tmp_path):
    ok_tools(monkeypatch)
    result = build("--region", "test", "--layers", " , ", "--dist", str(tmp_path))
    assert result.exit_code == 2 and "--layers must name at least one layer" in result.output
    assert not (tmp_path / "test").exists()


def test_build_base_refuses_a_config_without_base_packs(monkeypatch, tmp_path):
    ok_tools(monkeypatch)
    no_packs = tmp_path / "regions.yaml"
    no_packs.write_text(
        "schema_version: 1\n"
        "regions:\n"
        "  - { id: solo, name: { it: Solo, en: Solo }, bbox: [12.2, 46.0, 12.3, 46.1] }\n",
        encoding="utf-8",
    )
    result = CliRunner().invoke(
        main, ["--config", str(no_packs), "build", "--region", "base", "--dist", str(tmp_path)]
    )
    assert result.exit_code == 2 and "no base_packs" in result.output


def test_missing_config_file_is_a_usage_error(tmp_path):
    result = CliRunner().invoke(main, ["--config", str(tmp_path / "absent.yaml"), "regions"])
    assert result.exit_code == 2


def test_without_config_the_cli_finds_regions_yaml_in_a_parent_of_the_cwd(tmp_path, monkeypatch):
    # The release workflow runs every command from pipeline/ with no --config.
    (tmp_path / "repo" / "config").mkdir(parents=True)
    (tmp_path / "repo" / "config" / "regions.yaml").write_text(
        REAL.read_text(encoding="utf-8"), encoding="utf-8"
    )
    (tmp_path / "repo" / "pipeline").mkdir()
    monkeypatch.chdir(tmp_path / "repo" / "pipeline")
    result = CliRunner().invoke(main, ["regions"])
    assert result.exit_code == 0, result.output
    assert "europe/italy/nord-est" in result.output


def test_without_config_a_tree_without_regions_yaml_exits_1_and_asks_for_it(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    result = CliRunner().invoke(main, ["regions"])
    assert result.exit_code == 1
    assert "config/regions.yaml not found in" in result.output and "pass --config" in result.output


def test_build_stops_on_tool_mismatch(monkeypatch, tmp_path):
    bad = [
        ToolStatus("versatiles", "5.0.0", "4.9.0", Path("/x"), False, "found 4.9.0, pinned 5.0.0")
    ]
    monkeypatch.setattr(cli, "check_tools", lambda: bad)

    def must_not_run(argv, **kw):
        raise AssertionError(f"a step ran despite the tool mismatch: {argv}")

    monkeypatch.setattr(tools, "run", must_not_run)
    result = build("--region", "test", "--dist", str(tmp_path))
    assert result.exit_code == 1 and "pinned 5.0.0" in result.output
    assert not (tmp_path / "test").exists()


def test_default_dist_and_cache_sit_under_the_repo_root_not_the_cwd(monkeypatch, tmp_path):
    ok_tools(monkeypatch)
    monkeypatch.setattr(tools, "find_tool", lambda name: Path(f"/fake/{name}"))
    monkeypatch.setattr(tools, "run", fake_run_writing_archives)
    repo = tmp_path / "repo"
    (repo / "config").mkdir(parents=True)
    config = repo / "config" / "regions.yaml"
    config.write_text(REAL.read_text(encoding="utf-8"), encoding="utf-8")
    elsewhere = tmp_path / "elsewhere"
    elsewhere.mkdir()
    monkeypatch.chdir(elsewhere)
    seen = {}
    real_resolve_targets = cli.resolve_targets

    def recording_resolve_targets(cfg, target, **kw):
        seen.update(kw)
        return real_resolve_targets(cfg, target, **kw)

    monkeypatch.setattr(cli, "resolve_targets", recording_resolve_targets)
    result = CliRunner().invoke(
        main, ["--config", str(config), "build", "--region", "test", "--layers", "basemap,terrain"]
    )
    assert result.exit_code == 0, result.output
    assert (repo / "dist" / "test" / "test-basemap.v1.pmtiles").exists()
    assert (repo / "dist" / "test" / "build-report.json").exists()
    assert seen["dist"] == repo / "dist" and seen["cache"] == repo / ".cache"
    assert not (elsewhere / "dist").exists()


def test_build_help_names_the_repo_root_defaults():
    result = CliRunner().invoke(main, ["build", "--help"])
    assert result.exit_code == 0
    assert "dist/ under the repo root" in result.output
    assert ".cache/ under the repo root" in result.output


def test_build_runs_steps_and_writes_report(monkeypatch, tmp_path):
    ok_tools(monkeypatch)
    monkeypatch.setattr(tools, "find_tool", lambda name: Path(f"/fake/{name}"))
    monkeypatch.setattr(tools, "run", fake_run_writing_archives)
    result = build("--region", "test", "--layers", "basemap,terrain", "--dist", str(tmp_path))
    assert result.exit_code == 0, result.output
    report = json.loads((tmp_path / "test" / "build-report.json").read_text(encoding="utf-8"))
    assert [s["name"] for s in report["steps"]] == ["basemap", "terrain"]
    assert report["validation"]["ok"] is True
    assert report["tools"] == tools.PINS
    sources = [s["outputs"][0]["source"] for s in report["steps"]]
    assert sources == [tiles.OSM_SOURCE, tiles.ELEVATION_SOURCE]
    assert (tmp_path / "test" / "test-basemap.v1.pmtiles").exists()
    second = build("--region", "test", "--layers", "basemap,terrain", "--dist", str(tmp_path))
    assert second.exit_code == 0 and "skipped" in second.output


def test_fixture_over_the_size_warning_names_both_levers(monkeypatch, tmp_path):
    ok_tools(monkeypatch)
    monkeypatch.setattr(tools, "find_tool", lambda name: Path(f"/fake/{name}"))
    monkeypatch.setattr(tools, "run", fake_run_writing_archives)
    monkeypatch.setattr(build_module, "TEST_REGION_WARN", 0)
    result = build("--region", "test", "--layers", "basemap,terrain", "--dist", str(tmp_path))
    assert result.exit_code == 0, result.output
    assert "warning: test basemap+terrain is" in result.output
    assert "shrink its bbox or set bbox_border: 0" in result.output


def test_build_exit_1_when_a_step_fails(monkeypatch, tmp_path):
    ok_tools(monkeypatch)
    monkeypatch.setattr(tools, "find_tool", lambda name: Path(f"/fake/{name}"))

    def fake_run(argv, **kw):
        raise tools.ToolError([str(a) for a in argv], 1, "network down")

    monkeypatch.setattr(tools, "run", fake_run)
    result = build("--region", "test", "--layers", "basemap,terrain", "--dist", str(tmp_path))
    assert result.exit_code == 1 and "network down" in result.output
    report = json.loads((tmp_path / "test" / "build-report.json").read_text(encoding="utf-8"))
    assert report["validation"]["ok"] is False


LEFT_OUT = (
    "::warning::croatia: terrain-detail was left out because its source is down. To add it once the"
    " source answers: gh workflow run build-maps.yml -f region=croatia -f publish=true"
)
TAKEN = (
    "::warning::croatia: terrain-detail was taken from the last release because its source is down."
    " The region's next build makes it again if something changed."
)


@pytest.mark.parametrize("status, warning", [("omitted", LEFT_OUT), ("reused", TAKEN)])
def test_build_warns_on_github_when_a_source_is_down(monkeypatch, tmp_path, status, warning):
    """The leg stays green, so without it nobody would know. One line, without the tool's own
    text, which can have several: the log has that."""
    ok_tools(monkeypatch)
    why = Anomaly("source_down", "terrain-detail", "what: versatiles exited 1: no\n::error::tail")

    def fake_step(step, ctx):
        if step.name != "terrain-detail":
            return StepResult(step.name, "built", 0.0)
        return StepResult(step.name, status, 0.0, anomalies=[why], anomaly_count=1)

    monkeypatch.setattr(build_module, "run_step", fake_step)
    result = build("--region", "croatia", "--layers", "terrain", "--dist", str(tmp_path))
    assert result.exit_code == 0, result.output
    assert result.stderr.splitlines() == [warning]


def test_build_does_not_warn_when_no_survey_reaches_the_region(monkeypatch, tmp_path):
    ok_tools(monkeypatch)
    monkeypatch.setattr(
        build_module, "run_step", lambda step, ctx: StepResult(step.name, "omitted", 0.0)
    )
    result = build("--region", "croatia", "--layers", "terrain", "--dist", str(tmp_path))
    assert result.exit_code == 0 and "::warning::" not in result.output


@pytest.mark.parametrize(
    "error",
    [
        pytest.param(lambda argv: tools.ToolError(argv, 1, "network down"), id="tool-error"),
        pytest.param(lambda argv: tools.ToolMissing("versatiles"), id="tool-missing"),
    ],
)
def test_build_all_reports_every_region_when_the_first_fails(monkeypatch, tmp_path, error):
    ok_tools(monkeypatch)
    monkeypatch.setattr(tools, "find_tool", lambda name: Path(f"/fake/{name}"))

    def fake_run(argv, **kw):
        argv = [str(a) for a in argv]
        if Path(argv[-1]).parent.name == "test":
            raise error(argv)
        return fake_run_writing_archives(argv, **kw)

    monkeypatch.setattr(tools, "run", fake_run)
    result = build("--region", "all", "--layers", "basemap,terrain", "--dist", str(tmp_path))
    assert result.exit_code == 1
    assert "build failed for: test (see build-report.json)" in result.output
    region_ids = ["test", *ALL_REGIONS]
    reports = {
        rid: json.loads((tmp_path / rid / "build-report.json").read_text(encoding="utf-8"))
        for rid in region_ids
    }
    assert reports["test"]["validation"]["ok"] is False
    assert [s["status"] for s in reports["test"]["steps"]] == ["failed", "failed"]
    assert all(reports[rid]["validation"]["ok"] for rid in region_ids[1:])


def test_build_base_packs(monkeypatch, tmp_path):
    ok_tools(monkeypatch)
    monkeypatch.setattr(tools, "find_tool", lambda name: Path(f"/fake/{name}"))

    def fake_run(argv, **kw):
        out = Path(str(argv[-1]))
        out.parent.mkdir(parents=True, exist_ok=True)
        write_pmtiles(out, tile_type=1, max_zoom=10)
        return None

    monkeypatch.setattr(tools, "run", fake_run)
    result = build("--region", "base", "--dist", str(tmp_path))
    assert result.exit_code == 0, result.output
    assert (tmp_path / "base" / "base-triveneto-basemap.v1.pmtiles").exists()
    report = json.loads((tmp_path / "base" / "build-report.json").read_text(encoding="utf-8"))
    assert report["region"] == "base" and report["validation"]["ok"] is True
    assert [s["name"] for s in report["steps"]] == ["base-triveneto"]
    assert report["steps"][0]["outputs"][0]["file"] == "base-triveneto-basemap.v1.pmtiles"


def test_build_base_puts_every_pack_in_one_report(monkeypatch, tmp_path):
    ok_tools(monkeypatch)
    monkeypatch.setattr(tools, "find_tool", lambda name: Path(f"/fake/{name}"))

    def fake_run(argv, **kw):
        out = Path(str(argv[-1]))
        out.parent.mkdir(parents=True, exist_ok=True)
        write_pmtiles(out, tile_type=1, max_zoom=int(argv[argv.index("--max-zoom") + 1]))

    monkeypatch.setattr(tools, "run", fake_run)
    config = tmp_path / "regions.yaml"
    config.write_text(
        "schema_version: 1\n"
        "base_packs:\n"
        "  - { id: north, regions: [a], max_zoom: 8 }\n"
        "  - { id: south, regions: [b], max_zoom: 9 }\n"
        "regions:\n"
        "  - { id: a, name: { it: A, en: A }, bbox: [12.2, 46.0, 12.3, 46.1] }\n"
        "  - { id: b, name: { it: B, en: B }, bbox: [12.2, 45.0, 12.3, 45.1] }\n",
        encoding="utf-8",
    )
    dist = tmp_path / "dist"
    result = CliRunner().invoke(
        main, ["--config", str(config), "build", "--region", "base", "--dist", str(dist)]
    )
    assert result.exit_code == 0, result.output
    assert sorted(p.name for p in (dist / "base").iterdir()) == [
        "base-north-basemap.v1.pmtiles",
        "base-south-basemap.v1.pmtiles",
        "build-report.json",
    ]
    report = json.loads((dist / "base" / "build-report.json").read_text(encoding="utf-8"))
    assert report["region"] == "base"
    assert [s["name"] for s in report["steps"]] == ["base-north", "base-south"]
    assert [s["outputs"][0]["max_zoom"] for s in report["steps"]] == [8, 9]


def previous_manifest_of(tmp_path, dist):
    """The manifest a release of `dist`'s test region and base packs would have published."""
    path = tmp_path / "previous.json"
    result = manifest_cmd(
        "--release", "data-ci", "--regions", "test", "--dist", str(dist), "--out", str(path)
    )
    assert result.exit_code == 0, result.output
    return path


def test_build_takes_unchanged_files_from_the_previous_manifest(monkeypatch, tmp_path):
    ok_tools(monkeypatch)
    monkeypatch.setattr(tools, "find_tool", lambda name: Path(f"/fake/{name}"))
    monkeypatch.setattr(tools, "run", fake_run_writing_archives)
    first = tmp_path / "first"
    layers = ("--layers", "basemap,terrain")
    assert build("--region", "test", *layers, "--dist", str(first)).exit_code == 0
    report_path = first / "test" / "build-report.json"
    report = json.loads(report_path.read_text(encoding="utf-8"))
    full = region_report("test")
    built = {step["name"]: step for step in report["steps"]}
    full["steps"] = [built.get(step["name"], step) for step in full["steps"]]
    full["built_at"] = report["built_at"]
    write_dist(first, {"test": full, "base": base_report(["triveneto"])})
    previous = previous_manifest_of(tmp_path, first)
    release = "https://github.com/lucavallin/maqs/releases/download/data-ci/"
    serve(
        monkeypatch,
        files={release + p.name: p.read_bytes() for p in (first / "test").glob("*.pmtiles")},
    )

    def must_not_run(argv, **kw):
        raise AssertionError(f"an unchanged file was cut again: {argv}")

    monkeypatch.setattr(tools, "run", must_not_run)
    second = tmp_path / "second"
    result = build("--region", "test", *layers, "--dist", str(second), "--previous", str(previous))
    assert result.exit_code == 0, result.output
    assert "test: basemap reused in" in result.output
    again = json.loads((second / "test" / "build-report.json").read_text(encoding="utf-8"))
    assert [s["status"] for s in again["steps"]] == ["reused", "reused"]
    assert [s["outputs"] for s in again["steps"]] == [s["outputs"] for s in report["steps"]]


@pytest.mark.parametrize(
    "content",
    [
        pytest.param(None, id="missing"),
        pytest.param("<html>", id="not-json"),
        pytest.param('{"manifest_version": 2}', id="not-the-schema"),
    ],
)
def test_build_goes_on_without_an_unreadable_previous_manifest(monkeypatch, tmp_path, content):
    ok_tools(monkeypatch)
    monkeypatch.setattr(tools, "find_tool", lambda name: Path(f"/fake/{name}"))
    monkeypatch.setattr(tools, "run", fake_run_writing_archives)
    previous = tmp_path / "previous.json"
    if content is not None:
        previous.write_text(content, encoding="utf-8")
    args = ("--region", "test", "--layers", "basemap", "--dist", str(tmp_path / "dist"))
    result = build(*args, "--previous", str(previous))
    assert result.exit_code == 0, result.output
    assert f"warning: --previous {previous}: " in result.output
    assert "test: basemap built in" in result.output


def test_default_layers_are_the_layers_the_manifest_requires_in_build_order():
    # The lists themselves are spelled out once, in test_layers.py.
    assert DEFAULT_LAYERS == STANDARD_LAYERS
    assert [layer for layer in LAYER_ORDER if layer in DEFAULT_LAYERS] == list(DEFAULT_LAYERS)
    assert set(LAYER_STEPS) == set(LAYER_ORDER)
    help_text = CliRunner().invoke(main, ["build", "--help"]).output
    help_text = help_text.replace("\n", "").replace(" ", "")
    assert ",".join(DEFAULT_LAYERS) in help_text  # the default
    assert ",".join(LAYER_ORDER) in help_text  # the build order


def test_parse_layers_sorts_by_build_order_and_drops_duplicates():
    assert _parse_layers(None) == list(DEFAULT_LAYERS)
    assert _parse_layers("curvature,basemap,trails,basemap") == ["basemap", "trails", "curvature"]
    assert _parse_layers("terrain-hd,terrain") == ["terrain", "terrain-hd"]


def test_build_runs_the_default_layers_in_order_without_terrain_hd(monkeypatch, tmp_path):
    ok_tools(monkeypatch)
    ran: list[str] = []

    def fake_run_step(step, ctx):
        ran.append(step.name)
        return StepResult(step.name, "built", 0.0)

    monkeypatch.setattr(build_module, "run_step", fake_run_step)
    result = build("--region", "test", "--dist", str(tmp_path))
    assert result.exit_code == 0, result.output
    assert ran == list(STANDARD_LAYERS)


def check_config(*args: str):
    return CliRunner().invoke(main, ["--config", str(REAL), "check-config", *args])


def test_check_config_passes_on_the_real_files():
    result = check_config()
    assert result.exit_code == 0, result.output
    assert "ok: regions.yaml" in result.output and "ok: sources.json" in result.output


def test_check_config_rejects_a_bad_sources_file(tmp_path):
    cfg_dir = tmp_path / "config"
    cfg_dir.mkdir()
    (cfg_dir / "regions.yaml").write_text(REAL.read_text(encoding="utf-8"), encoding="utf-8")
    bad = json.loads((REAL.parent / "sources.json").read_text(encoding="utf-8"))
    bad["layers"]["basemap"][0]["tiles"] = "http://tiles.versatiles.org/tiles/osm/{z}/{x}/{y}"
    (cfg_dir / "sources.json").write_text(json.dumps(bad), encoding="utf-8")
    result = CliRunner().invoke(main, ["--config", str(cfg_dir / "regions.yaml"), "check-config"])
    assert result.exit_code == 2
    assert "sources.json: /layers/basemap/0/tiles" in result.output


def test_check_config_rejects_a_bad_regions_file_with_a_message(tmp_path):
    bad = tmp_path / "regions.yaml"
    bad.write_text("regions: [\n", encoding="utf-8")
    result = CliRunner().invoke(main, ["--config", str(bad), "check-config"])
    assert result.exit_code == 1
    assert "invalid configuration:" in result.output and "invalid YAML" in result.output


def test_check_config_names_a_region_without_credits_before_anything_is_built(tmp_path):
    cfg_dir = tmp_path / "config"
    cfg_dir.mkdir()
    sources = (REAL.parent / "sources.json").read_text(encoding="utf-8")
    (cfg_dir / "sources.json").write_text(sources, encoding="utf-8")
    config = yaml.safe_load(REAL.read_text(encoding="utf-8"))
    region = next(r for r in config["regions"] if r["id"] == "veneto")
    config["regions"] += [
        region | {"id": "atlantis"},
        region | {"id": "test-atlantis", "fixture": True},  # never published, so it needs none
    ]
    (cfg_dir / "regions.yaml").write_text(yaml.safe_dump(config), encoding="utf-8")
    result = CliRunner().invoke(main, ["--config", str(cfg_dir / "regions.yaml"), "check-config"])
    assert result.exit_code == 1
    assert "DATA_LICENSE.md names no height model for atlantis;" in result.output


def test_check_config_validates_a_manifest(tmp_path):
    good = tmp_path / "manifest.json"
    good.write_text(json.dumps(MANIFEST), encoding="utf-8")
    assert check_config("--manifest", str(good)).exit_code == 0
    bad_doc = json.loads(good.read_text(encoding="utf-8"))
    bad_doc["regions"][0]["layers"]["trails"][0]["url"] = (
        "https://github.com/lucavallin/maqs/releases/latest/download/veneto-trails.v1.sqlite"
    )
    bad = tmp_path / "bad.json"
    bad.write_text(json.dumps(bad_doc), encoding="utf-8")
    result = check_config("--manifest", str(bad))
    assert result.exit_code == 2 and "/regions/0/layers/trails/0/url" in result.output


def manifest_cmd(*args: str):
    return CliRunner().invoke(main, ["--config", str(REAL), "manifest", *args])


def full_dist(tmp_path):
    reports = {r: region_report(r) for r in ALL_REGIONS}
    reports["test"] = region_report("test")
    reports["base"] = base_report(["triveneto"])
    return write_dist(tmp_path / "dist", reports)


def test_manifest_command_writes_a_valid_manifest(tmp_path):
    dist = full_dist(tmp_path)
    result = manifest_cmd("--release", "data-2026-11", "--dist", str(dist))
    assert result.exit_code == 0, result.output
    out = dist / "manifest.json"
    assert "wrote" in result.output and out.exists()
    doc = json.loads(out.read_text(encoding="utf-8"))
    assert doc["release"] == "data-2026-11"
    assert [r["id"] for r in doc["regions"]] == list(ALL_REGIONS)
    assert check_config("--manifest", str(out)).exit_code == 0


def test_manifest_command_fails_on_a_missing_region(tmp_path):
    dist = full_dist(tmp_path)
    (dist / "veneto" / "build-report.json").unlink()
    result = manifest_cmd("--release", "data-2026-11", "--dist", str(dist))
    assert result.exit_code == 1 and "veneto: build-report.json not found" in result.output
    assert not (dist / "manifest.json").exists()


def test_manifest_command_rejects_a_bad_release_tag(tmp_path):
    dist = full_dist(tmp_path)
    assert manifest_cmd("--release", "latest", "--dist", str(dist)).exit_code == 2
    assert manifest_cmd("--release", "data-ci", "--dist", str(dist)).exit_code == 2
    refused = manifest_cmd("--release", "data-2026-11", "--dist", str(dist), "--regions", "test")
    assert refused.exit_code == 2


def test_manifest_command_data_ci_covers_only_the_listed_regions(tmp_path):
    reports = {"test": region_report("test"), "base": base_report(["triveneto"])}
    dist = write_dist(tmp_path / "dist", reports)
    result = manifest_cmd("--release", "data-ci", "--dist", str(dist), "--regions", "test")
    assert result.exit_code == 0, result.output
    assert "(1 regions, 1 base packs)" in result.output
    doc = json.loads((dist / "manifest.json").read_text(encoding="utf-8"))
    assert [r["id"] for r in doc["regions"]] == ["test"]


def test_manifest_command_applies_previous(tmp_path):
    dist = full_dist(tmp_path)
    previous = tmp_path / "previous.json"
    first = manifest_cmd("--release", "data-2026-10", "--dist", str(dist), "--out", str(previous))
    assert first.exit_code == 0
    # The new build ships curvature schema 2; the previous release's v1 entries are carried over.
    report_file = dist / "veneto" / "build-report.json"
    report = json.loads(report_file.read_text(encoding="utf-8"))
    for s in report["steps"]:
        if s["name"] == "curvature":
            s["outputs"][0]["layer_schema_version"] = 2
            s["outputs"][0]["file"] = s["outputs"][0]["file"].replace(".v1.", ".v2.")
    report_file.write_text(json.dumps(report), encoding="utf-8")
    result = manifest_cmd(
        "--release", "data-2026-11", "--dist", str(dist), "--previous", str(previous)
    )
    assert result.exit_code == 0, result.output
    doc = json.loads((dist / "manifest.json").read_text(encoding="utf-8"))
    veneto = next(r for r in doc["regions"] if r["id"] == "veneto")
    assert [e["layer_schema_version"] for e in veneto["layers"]["curvature"]] == [2, 1]
    carried = veneto["layers"]["curvature"][1]["url"]
    assert carried.endswith("/data-2026-10/veneto-curvature.v1.sqlite")
    other = next(r for r in doc["regions"] if r["id"] == "triveneto")
    # Same version in both releases: not carried.
    assert [e["layer_schema_version"] for e in other["layers"]["curvature"]] == [1]


def test_manifest_command_fails_on_an_unreadable_previous(tmp_path):
    dist = full_dist(tmp_path)
    broken = tmp_path / "previous.json"
    broken.write_text("{not json", encoding="utf-8")
    result = manifest_cmd(
        "--release", "data-2026-11", "--dist", str(dist), "--previous", str(broken)
    )
    assert result.exit_code == 1 and "--previous" in result.output


def test_manifest_command_refuses_a_previous_that_fails_the_schema(tmp_path):
    dist = full_dist(tmp_path)
    previous = tmp_path / "previous.json"
    first = manifest_cmd("--release", "data-2026-10", "--dist", str(dist), "--out", str(previous))
    assert first.exit_code == 0, first.output
    doc = json.loads(previous.read_text(encoding="utf-8"))
    doc["regions"][0]["layers"]["trails"][0]["sha256"] = "not-a-digest"
    previous.write_text(json.dumps(doc), encoding="utf-8")
    result = manifest_cmd(
        "--release", "data-2026-11", "--dist", str(dist), "--previous", str(previous)
    )
    assert result.exit_code == 1
    assert f"--previous {previous}: /regions/0/layers/trails/0/sha256: " in result.output
    assert not (dist / "manifest.json").exists()


@pytest.mark.parametrize("tag", ["data-2026-13", "data-2026-00", "data-2026-11\n"])
def test_manifest_command_rejects_a_month_outside_01_to_12(tmp_path, tag):
    dist = full_dist(tmp_path)
    result = manifest_cmd("--release", tag, "--dist", str(dist))
    assert result.exit_code == 2 and "--release must look like data-YYYY-MM" in result.output


def test_manifest_command_says_how_many_entries_it_carried(tmp_path):
    dist = full_dist(tmp_path)
    previous = tmp_path / "previous.json"
    first = manifest_cmd("--release", "data-2026-10", "--dist", str(dist), "--out", str(previous))
    assert first.exit_code == 0 and "carried" not in first.output
    same = manifest_cmd(
        "--release", "data-2026-11", "--dist", str(dist), "--previous", str(previous)
    )
    assert same.exit_code == 0 and "carried 0 entries from data-2026-10" in same.output
    report_file = dist / "veneto" / "build-report.json"
    report = json.loads(report_file.read_text(encoding="utf-8"))
    for s in report["steps"]:
        if s["name"] == "trails":
            for o in s["outputs"]:
                o["layer_schema_version"] = 2
                o["file"] = o["file"].replace(".v1.", ".v2.")
    report_file.write_text(json.dumps(report), encoding="utf-8")
    bumped = manifest_cmd(
        "--release", "data-2026-11", "--dist", str(dist), "--previous", str(previous)
    )
    assert bumped.exit_code == 0 and "carried 2 entries from data-2026-10" in bumped.output


def test_regions_json_lists_regions_base_packs_and_extracts():
    result = CliRunner().invoke(main, ["--config", str(REAL), "regions", "--json"])
    assert result.exit_code == 0, result.output
    doc = json.loads(result.output)
    ids = [r["id"] for r in doc["regions"]]
    assert ids == ["test", *ALL_REGIONS]
    test = doc["regions"][0]
    assert test["fixture"] is True and test["extracts"] == ["europe/italy/nord-est"]
    assert test["name"] == {"it": "Nevegal (test)", "en": "Nevegal (test)"}
    assert test["bbox"] == [12.21, 46.08, 12.29, 46.13]
    assert all(r["fixture"] is False for r in doc["regions"][1:])
    assert doc["base_packs"] == [{"id": "triveneto", "regions": ["triveneto"], "max_zoom": 10}]
    assert doc["geofabrik_extracts"] == load_config(REAL).geofabrik_extracts()
    assert [r["id"] for r in doc["regions"] if not r["fixture"]] == ids[1:]


def test_regions_json_without_a_manifest_needs_every_region():
    result = CliRunner().invoke(main, ["--config", str(REAL), "regions", "--json"])
    regions = json.loads(result.output)["regions"]
    assert {r["id"] for r in regions if r["due"]} == set(ALL_REGIONS)
    assert {r["id"] for r in regions if r["needed"]} == set(ALL_REGIONS)
    assert not any(r["new"] for r in regions)  # so a leg that fails stops the release


def test_regions_json_reads_what_is_new_and_due_from_the_manifest(tmp_path):
    previous = tmp_path / "manifest.json"
    previous.write_text(json.dumps(MANIFEST), encoding="utf-8")  # veneto alone
    args = ["--config", str(REAL), "regions", "--json", "--previous", str(previous)]
    result = CliRunner().invoke(main, args)
    assert result.exit_code == 0, result.output
    regions = json.loads(result.output)["regions"]
    assert {r["id"] for r in regions if r["new"]} == set(ALL_REGIONS) - {"veneto"}
    assert not any(r["needed"] for r in regions)
    assert {r["id"] for r in regions if r["due"]} == set(ALL_REGIONS)  # the others are new
    previous.write_text('{"release": "latest"}', encoding="utf-8")
    broken = CliRunner().invoke(main, args)
    assert broken.exit_code != 0 and "--previous" in broken.output


def test_regions_json_needs_a_region_whose_files_are_not_as_the_manifest_names_them(tmp_path):
    previous, releases = tmp_path / "manifest.json", tmp_path / "releases.json"
    previous.write_text(json.dumps(MANIFEST), encoding="utf-8")
    live = published(MANIFEST)
    releases.write_text(json.dumps(live), encoding="utf-8")
    files = ["--previous", str(previous), "--releases", str(releases)]
    args = ["--config", str(REAL), "regions", "--json", *files]

    def needed():
        result = CliRunner().invoke(main, args)
        assert result.exit_code == 0, result.output
        doc = json.loads(result.stdout)
        return [r["id"] for r in doc["regions"] if r["needed"]], result.stderr

    assert needed() == ([], "")
    trails = next(a for a in live[0]["assets"] if a["name"] == "veneto-trails.v1.sqlite")
    trails["digest"] = "sha256:" + "0" * 64
    releases.write_text(json.dumps(live), encoding="utf-8")
    regions, warned = needed()
    assert regions == ["veneto"]
    assert "::warning::veneto: veneto-trails.v1.sqlite: not as the manifest names it" in warned
    releases.write_text("{}", encoding="utf-8")
    assert CliRunner().invoke(main, args).exit_code != 0


def test_regions_json_lists_each_regions_extracts():
    result = CliRunner().invoke(main, ["--config", str(REAL), "regions", "--json"])
    assert result.exit_code == 0, result.output
    extracts = {r["id"]: r["extracts"] for r in json.loads(result.output)["regions"]}
    # its own, then the neighbours its places reach into: what one build job has to have
    assert extracts["veneto"] == [
        "europe/italy/nord-est",
        "europe/austria",
        "europe/italy/nord-ovest",
    ]


def test_regions_lists_every_extract_of_a_region_or_a_dash(tmp_path):
    config = tmp_path / "regions.yaml"
    config.write_text(
        "schema_version: 1\n"
        "regions:\n"
        "  - { id: a, name: { it: A, en: A }, bbox: [9.4, 47.0, 9.6, 47.2],"
        " osm: { geofabrik: [europe/switzerland, europe/liechtenstein] } }\n"
        "  - { id: b, name: { it: B, en: B }, bbox: [12.2, 45.0, 12.3, 45.1] }\n",
        encoding="utf-8",
    )
    result = CliRunner().invoke(main, ["--config", str(config), "regions"])
    assert result.exit_code == 0, result.output
    lines = result.output.splitlines()
    assert lines[0].endswith("osm=europe/switzerland,europe/liechtenstein")
    assert lines[1].endswith("osm=-")


def fetch(*args: str):
    return CliRunner().invoke(main, ["--config", str(REAL), "fetch", *args])


def test_fetch_downloads_the_named_extract(monkeypatch, tmp_path):
    calls = []

    def fake_fetch(cache, extract):
        calls.append((cache, extract))
        p = cache / "geofabrik" / "europe-italy-nord-est-latest.osm.pbf"
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(b"pbf")
        return p

    monkeypatch.setattr(cli.extract, "fetch_extract", fake_fetch)
    result = fetch("--extract", "europe/italy/nord-est", "--cache", str(tmp_path))
    assert result.exit_code == 0, result.output
    assert calls == [(tmp_path, "europe/italy/nord-est")]
    assert "ok:" in result.output and "3 bytes" in result.output


def test_fetch_rejects_an_unknown_extract(tmp_path):
    result = fetch("--extract", "europe/nowhere", "--cache", str(tmp_path))
    assert result.exit_code == 2 and "europe/italy/nord-est" in result.output


def test_fetch_reports_a_download_failure(monkeypatch, tmp_path):
    def boom(cache, extract):
        raise cli.extract.FetchError("md5 mismatch for x")

    monkeypatch.setattr(cli.extract, "fetch_extract", boom)
    result = fetch("--extract", "europe/italy/nord-est", "--cache", str(tmp_path))
    assert result.exit_code == 1 and "md5 mismatch" in result.output


def release_check(tmp_path, doc: dict, *args: str):
    (tmp_path / "manifest.json").write_text(json.dumps(doc), encoding="utf-8")
    return CliRunner().invoke(
        main,
        [
            "release-check",
            "--dist",
            str(tmp_path / "dist"),
            "--manifest",
            str(tmp_path / "manifest.json"),
            *args,
        ],
    )


def test_release_check_prints_paths_the_total_and_the_carried_count_then_notes(tmp_path):
    doc = json.loads(json.dumps(MANIFEST))
    write_assets(tmp_path / "dist", doc)
    result = release_check(tmp_path, doc, "--notes", str(tmp_path / "notes.md"))
    assert result.exit_code == 0, result.output
    lines = result.stdout.splitlines()
    assert "veneto/veneto-trails.v1.sqlite 1234" in lines
    assert "base/base-triveneto-basemap.v1.pmtiles 1234" in lines
    assert all((tmp_path / "dist" / line.split()[0]).is_file() for line in lines[:7])
    assert lines[7].startswith("total 7 assets, ")
    assert lines[8] == "carried 0 entries from earlier releases"
    assert lines[9] == f"wrote {tmp_path / 'notes.md'}"
    assert (tmp_path / "notes.md").read_text(encoding="utf-8").startswith("# Map data 2026-11")


def test_release_check_writes_no_notes_for_a_region_without_credits(tmp_path):
    doc = json.loads(json.dumps(MANIFEST))
    write_assets(tmp_path / "dist", doc)
    (tmp_path / "dist" / "veneto").rename(tmp_path / "dist" / "atlantis")
    doc["regions"][0]["id"] = "atlantis"
    doc["base"][0]["regions"] = ["atlantis"]
    result = release_check(tmp_path, doc, "--notes", str(tmp_path / "notes.md"))
    assert result.exit_code == 1 and "no height model for atlantis" in result.output
    assert not (tmp_path / "notes.md").exists()


def test_release_check_fails_on_a_missing_asset(tmp_path):
    doc = json.loads(json.dumps(MANIFEST))
    write_assets(tmp_path / "dist", doc)
    (tmp_path / "dist" / "base" / "base-triveneto-basemap.v1.pmtiles").unlink()
    result = release_check(tmp_path, doc)
    assert result.exit_code == 1 and "base-triveneto-basemap.v1.pmtiles: missing" in result.output


def test_release_check_with_previous_skips_files_already_on_the_release(tmp_path):
    doc, previous = bumped(json.loads(json.dumps(MANIFEST)), tmp_path / "dist")
    assert release_check(tmp_path, doc).exit_code == 1  # v1 is not in dist
    (tmp_path / "previous.json").write_text(json.dumps(previous), encoding="utf-8")
    result = release_check(tmp_path, doc, "--previous", str(tmp_path / "previous.json"))
    assert result.exit_code == 0, result.output
    assert "veneto/veneto-curvature.v2.sqlite 1234" in result.stdout.splitlines()
    assert "curvature.v1" not in result.stdout
    assert "total 7 assets, " in result.stdout


def test_release_check_counts_entries_carried_from_earlier_releases(tmp_path):
    doc = json.loads(json.dumps(MANIFEST))
    write_assets(tmp_path / "dist", doc)
    carried = json.loads(json.dumps(doc["regions"][0]["layers"]["curvature"][0]))
    carried["url"] = carried["url"].replace("data-2026-11", "data-2026-10")
    doc["regions"][0]["layers"]["curvature"].append(carried)
    result = release_check(tmp_path, doc)
    assert result.exit_code == 0, result.output
    assert result.stdout.splitlines()[-1] == "carried 1 entries from earlier releases"


def test_release_check_refuses_a_manifest_that_fails_the_schema(tmp_path):
    doc = json.loads(json.dumps(MANIFEST))
    write_assets(tmp_path / "dist", doc)
    doc["regions"][0]["layers"]["trails"][0]["sha256"] = "Z" * 64
    result = release_check(tmp_path, doc)
    assert result.exit_code == 1
    assert "/regions/0/layers/trails/0/sha256" in result.output


def test_release_check_refuses_an_unreadable_previous(tmp_path):
    doc = json.loads(json.dumps(MANIFEST))
    write_assets(tmp_path / "dist", doc)
    (tmp_path / "previous.json").write_text("{not json", encoding="utf-8")
    result = release_check(tmp_path, doc, "--previous", str(tmp_path / "previous.json"))
    assert result.exit_code == 1 and "previous.json" in result.output


def previous_manifest(tmp_path, releases, release="data-2026-11"):
    path = tmp_path / "releases.json"
    path.write_text(json.dumps(releases), encoding="utf-8")
    return CliRunner().invoke(
        main, ["previous-manifest", "--releases", str(path), "--release", release]
    )


def test_previous_manifest_prints_the_tag_to_carry_over_from(tmp_path):
    result = previous_manifest(tmp_path, [rel("data-2026-09"), rel("data-2026-10")])
    assert result.exit_code == 0, result.output
    assert result.stdout == "data-2026-10\n" and result.stderr == ""


def test_previous_manifest_prints_none_without_a_published_manifest(tmp_path):
    result = previous_manifest(tmp_path, [])
    assert result.exit_code == 0, result.output
    assert result.stdout == "none\n"


def test_previous_manifest_sends_warnings_to_stderr_as_workflow_commands(tmp_path):
    result = previous_manifest(tmp_path, [rel("data-2026-11", manifest=False), rel("data-2026-10")])
    assert result.exit_code == 0, result.output
    assert result.stdout == "data-2026-10\n"
    assert result.stderr.startswith("::warning::data-2026-11 has no manifest.json")


def test_previous_manifest_exits_1_when_the_newest_release_has_no_manifest(tmp_path):
    result = previous_manifest(tmp_path, [rel("data-2026-12", manifest=False), rel("data-2026-10")])
    assert result.exit_code == 1 and result.stdout == ""
    assert "gh release delete data-2026-12 --cleanup-tag" in result.stderr


def test_previous_manifest_exits_1_on_unreadable_or_malformed_input(tmp_path):
    broken = tmp_path / "broken.json"
    broken.write_text("[not json", encoding="utf-8")
    result = CliRunner().invoke(
        main, ["previous-manifest", "--releases", str(broken), "--release", "data-2026-11"]
    )
    assert result.exit_code == 1 and "broken.json" in result.output
    assert previous_manifest(tmp_path, {"message": "Not Found"}).exit_code == 1


@pytest.mark.parametrize("tag", ["data-ci", "latest", "data-2026-13"])
def test_previous_manifest_refuses_a_release_that_is_not_a_month(tmp_path, tag):
    result = previous_manifest(tmp_path, [], release=tag)
    assert result.exit_code == 2 and "data-YYYY-MM" in result.output


def release_uploads(tmp_path, doc: dict, live: str):
    (tmp_path / "manifest.json").write_text(json.dumps(doc), encoding="utf-8")
    (tmp_path / "live.json").write_text(live, encoding="utf-8")
    args = ["--dist", str(tmp_path / "dist"), "--manifest", str(tmp_path / "manifest.json")]
    return CliRunner().invoke(
        main, ["release-uploads", *args, "--live", str(tmp_path / "live.json")]
    )


def test_release_uploads_prints_what_to_do_with_each_file_then_the_counts(tmp_path):
    doc = json.loads(json.dumps(MANIFEST))
    write_assets(tmp_path / "dist", doc)
    layers = doc["regions"][0]["layers"]
    live = [live_asset(layers["trails"][0]), live_asset(layers["places"][0], digest=None)]
    result = release_uploads(tmp_path, doc, json.dumps(live))
    assert result.exit_code == 0, result.output
    lines = result.stdout.splitlines()
    assert "unchanged veneto/veneto-trails.v1.sqlite" in lines
    assert "changed veneto/veneto-places.v1.sqlite" in lines
    assert "new base/base-triveneto-basemap.v1.pmtiles" in lines
    assert lines[-1] == "total 5 new, 1 changed, 1 unchanged"
    assert len(lines) == 8


@pytest.mark.parametrize("live", ["{not json", '{"message": "Not Found"}'])
def test_release_uploads_refuses_an_unreadable_asset_list(tmp_path, live):
    doc = json.loads(json.dumps(MANIFEST))
    write_assets(tmp_path / "dist", doc)
    result = release_uploads(tmp_path, doc, live)
    assert result.exit_code == 1 and "live.json" in result.output


def test_release_uploads_fails_on_a_file_that_is_nowhere(tmp_path):
    doc = json.loads(json.dumps(MANIFEST))
    write_assets(tmp_path / "dist", doc)
    (tmp_path / "dist" / "base" / "base-triveneto-basemap.v1.pmtiles").unlink()
    result = release_uploads(tmp_path, doc, "[]")
    assert result.exit_code == 1 and "base-triveneto-basemap.v1.pmtiles: missing" in result.output
