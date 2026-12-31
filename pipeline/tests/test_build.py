import json
from pathlib import Path

import pytest

from maqs import build
from maqs.build import BuildTargetError, resolve_targets, run_build
from maqs.config import load_config
from maqs.steps.base import Anomaly, StepResult

REAL = Path(__file__).resolve().parents[2] / "config" / "regions.yaml"


@pytest.fixture
def cfg():
    return load_config(REAL)


@pytest.mark.parametrize(
    "target, message",
    [
        ("nope", "unknown region 'nope'; valid: test, triveneto, veneto,"),
        (
            "base-triveneto",
            "'base-triveneto' is a base pack; base packs are built with --region base",
        ),
    ],
)
def test_an_unknown_target_is_a_build_target_error(cfg, tmp_path, target, message):
    # A typed error the CLI turns into a usage error; the module itself never needs click.
    with pytest.raises(BuildTargetError) as exc:
        resolve_targets(cfg, target, dist=tmp_path, cache=tmp_path, force=False)
    assert str(exc.value).startswith(message)


def test_all_is_every_region_and_base_is_one_context_without_a_region(cfg, tmp_path):
    every = resolve_targets(cfg, "all", dist=tmp_path, cache=tmp_path, force=False)
    assert [c.label for c in every] == cfg.region_ids(include_fixtures=True)
    (base,) = resolve_targets(cfg, "base", dist=tmp_path, cache=tmp_path, force=True)
    assert base.region is None and base.out_dir == tmp_path / "base" and base.force is True


def test_each_target_is_reported_before_the_next_one_runs(cfg, tmp_path, monkeypatch):
    # The CLI prints a target's steps as soon as it is built, not after the whole run.
    ran: list[str] = []

    def fake_run_step(step, ctx):
        ran.append(ctx.label)
        return StepResult(step.name, "built", 0.0)

    monkeypatch.setattr(build, "run_step", fake_run_step)
    contexts = resolve_targets(cfg, "all", dist=tmp_path, cache=tmp_path, force=False)
    built = run_build(contexts, layers=["basemap", "terrain"], tool_versions={"pmtiles": "1"})
    first = next(built)
    assert first.label == "test" and ran == ["test", "test"]
    assert [r.name for r in first.results] == ["basemap", "terrain"] and first.warning is None
    report = json.loads((tmp_path / "test" / "build-report.json").read_text(encoding="utf-8"))
    assert report == first.report and report["tools"] == {"pmtiles": "1"}
    assert [b.label for b in built] == [c.label for c in contexts[1:]]


@pytest.mark.parametrize(
    "region, layers, steps",
    [
        ("croatia", ["terrain", "trails"], ["terrain", "terrain-detail", "trails"]),
        ("croatia", ["basemap"], ["basemap"]),
        ("slovenia", ["terrain", "trails"], ["terrain", "trails"]),
    ],
)
def test_terrain_that_ends_at_zoom_11_has_a_step_for_its_finer_part(
    cfg, tmp_path, monkeypatch, region, layers, steps
):
    monkeypatch.setattr(build, "run_step", lambda step, ctx: StepResult(step.name, "built", 0.0))
    contexts = resolve_targets(cfg, region, dist=tmp_path, cache=tmp_path, force=False)
    (built,) = run_build(contexts, layers=layers, tool_versions={})
    assert [r.name for r in built.results] == steps


def test_a_region_that_goes_without_its_finer_part_passes_and_says_so(cfg, tmp_path, monkeypatch):
    """One host that is down must not hold back the release of every region."""
    why = Anomaly("source_down", "terrain-detail", "left out: the host is down")
    result = StepResult("terrain-detail", "omitted", 1.0, anomalies=[why], anomaly_count=1)
    monkeypatch.setattr(build, "run_step", lambda step, ctx: result)
    contexts = resolve_targets(cfg, "croatia", dist=tmp_path, cache=tmp_path, force=False)
    (built,) = run_build(contexts, layers=["terrain"], tool_versions={})
    assert built.report["validation"] == {"ok": True, "failures": []}
    step = built.report["steps"][-1]
    assert (step["status"], step["outputs"]) == ("omitted", [])
    assert step["anomalies"][0]["message"] == "left out: the host is down"
