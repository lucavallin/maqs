from pathlib import Path

import pytest

from maqs import tools
from maqs.config import load_config
from maqs.context import BuildContext
from maqs.credits import credits_section
from maqs.overlay import build_overlay, overlay_credits
from maqs.steps.base import StepError
from maqs.tools import ToolError
from tests.helpers import write_pmtiles
from tests.step_fixtures import REGIONS_YAML, region_ctx, stub_tippecanoe

OSM = '<a href="https://www.openstreetmap.org/copyright">© OpenStreetMap contributors</a>'


def test_overlay_command_names_files_relative_to_the_output_folder(monkeypatch, tmp_path: Path):
    # tippecanoe stores its command line and the output path in the archive's metadata
    # (generator_options, name, description), so an absolute path would publish the build folder.
    calls = stub_tippecanoe(monkeypatch, min_zoom=6, max_zoom=14)
    out = tmp_path / "region" / "test-trails.v1.pmtiles"
    out.parent.mkdir()

    argv = build_overlay([], out, "trails", 6, 14, {})

    assert calls["cwd"] == out.parent
    assert argv[argv.index("-o") + 1] == "test-trails.v1.pmtiles"
    assert argv[-1] == "test-trails.v1.geojsonseq"
    assert not any(str(tmp_path) in a for a in argv[1:])
    assert [p.name for p in out.parent.iterdir()] == ["test-trails.v1.pmtiles"]


def test_the_credits_join_the_metadata_tippecanoe_wrote(monkeypatch, tmp_path: Path):
    calls = stub_tippecanoe(monkeypatch, min_zoom=6, max_zoom=14)

    build_overlay([], tmp_path / "x.pmtiles", "trails", 6, 14, {"attribution": "© É"})

    assert calls["edit"][1:3] == ["edit", "x.pmtiles"]
    assert calls["metadata"] == {"generator": "tippecanoe", "attribution": "© É"}


def test_an_archive_that_did_not_get_its_credits_is_not_left_behind(monkeypatch, tmp_path: Path):
    stub_tippecanoe(monkeypatch, min_zoom=6, max_zoom=14)
    run = tools.run

    def failing(argv, **kw):
        if Path(argv[0]).name == "pmtiles":
            raise ToolError([str(a) for a in argv], 1, "no space")
        return run(argv, **kw)

    monkeypatch.setattr(tools, "run", failing)
    with pytest.raises(ToolError):
        build_overlay([], tmp_path / "x.pmtiles", "trails", 6, 14, {})
    assert list(tmp_path.iterdir()) == []


def test_metadata_the_apps_may_not_read_fails_the_step(monkeypatch, tmp_path: Path):
    # tippecanoe lists the values it saw in the metadata, so one `ele` of 95 digits lands there.
    stub_tippecanoe(monkeypatch, min_zoom=8, max_zoom=14)
    run = tools.run

    def with_a_long_number(argv, **kw):
        done = run(argv, **kw)
        raw = b'{"max": ' + b"9" * 95 + b"}"
        write_pmtiles(tmp_path / "x.pmtiles", min_zoom=8, max_zoom=14, raw_metadata=raw)
        return done

    monkeypatch.setattr(tools, "run", with_a_long_number)
    with pytest.raises(StepError, match=r"x\.pmtiles: metadata has the number 9+\.\.\. \(95"):
        build_overlay([], tmp_path / "x.pmtiles", "places", 8, 14, {})
    assert list(tmp_path.iterdir()) == []


@pytest.mark.parametrize("layer", ["trails", "places"])
def test_an_overlay_carries_the_short_credit_and_the_regions_full_credits(tmp_path: Path, layer):
    found = overlay_credits(region_ctx(tmp_path, "croatia"), layer)

    assert found == {"attribution": OSM, "credits": credits_section(["croatia"])}


def test_a_fixture_region_carries_the_credits_of_the_regions_around_it(tmp_path: Path):
    found = overlay_credits(region_ctx(tmp_path, "test"), "places")

    assert found["credits"] == credits_section(["triveneto", "veneto", "trentino-alto-adige"])


def test_a_region_nobody_looked_up_the_credits_of_cannot_be_built(tmp_path: Path):
    path = tmp_path / "regions.yaml"
    text = REGIONS_YAML.read_text(encoding="utf-8").replace("id: croatia", "id: atlantis")
    path.write_text(text, encoding="utf-8")
    config = load_config(path)
    ctx = BuildContext(config, tmp_path, tmp_path, force=False, region=config.region("atlantis"))

    with pytest.raises(StepError, match="no height model for atlantis"):
        overlay_credits(ctx, "trails")
