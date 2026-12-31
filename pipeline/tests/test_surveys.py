import subprocess
from pathlib import Path

import pytest
import shapely

from maqs import tools
from maqs.pmtiles_header import PMTilesError
from maqs.pmtiles_reader import zxy_to_tile_id
from maqs.surveys import COVERAGE_URL, fetch_coverage, finer_ground, surveyed
from tests.helpers import coverage_feature, coverage_tile, write_coverage, write_pmtiles

ITALY = (6.0, 36.0, 19.0, 47.0)


def test_the_surveys_come_back_in_degrees_and_the_world_model_does_not(tmp_path):
    path = write_coverage(tmp_path / "c.pmtiles", alps=(10, 45, 12, 47), south=(15, 38, 16, 39))
    found = surveyed(path, ITALY)
    expected = shapely.union(shapely.box(10, 45, 12, 47), shapely.box(15, 38, 16, 39))
    # A unit of a tile is 0.0014 degrees, so the edges may lie that far off.
    assert shapely.area(shapely.symmetric_difference(found, expected)) < 0.02


def test_only_the_tiles_that_touch_the_box_are_read(tmp_path):
    path = write_coverage(tmp_path / "c.pmtiles", near=(10, 45, 12, 47), far=(30, 50, 31, 51))
    assert shapely.total_bounds(surveyed(path, ITALY)).tolist() == pytest.approx(
        [10, 45, 12, 47], abs=0.002
    )


def test_ground_without_a_tile_has_no_survey(tmp_path):
    path = write_coverage(tmp_path / "c.pmtiles")
    assert surveyed(path, (-60, -20, -50, -10)).is_empty


def test_the_ground_worth_zoom_12_is_surveyed_in_the_box_and_south_of_60(tmp_path):
    path = write_coverage(tmp_path / "c.pmtiles", north=(10, 55, 20, 65))
    found = finer_ground(path, (15, 50, 30, 70))
    assert shapely.bounds(found).tolist() == pytest.approx([15, 55, 20, 60], abs=0.002)
    assert finer_ground(path, (15, 60, 30, 70)).is_empty
    # A box beside the survey, in the same tile.
    assert finer_ground(path, (21, 56, 22, 57)).is_empty


def test_a_hole_in_a_survey_is_not_surveyed(tmp_path):
    outer = [(0, 0), (4096, 0), (4096, 4096), (0, 4096)]
    hole = [(0, 0), (0, 2048), (2048, 2048), (2048, 0)]
    tile = coverage_tile(["survey"], [coverage_feature(0, outer, hole)])
    tiles = [(zxy_to_tile_id(6, 32, 31), tile)]
    path = write_pmtiles(tmp_path / "c.pmtiles", min_zoom=6, max_zoom=6, tiles=tiles)
    # The tile's south-west corner is 0 E, 0 N, and the hole is its north-west quarter.
    found = surveyed(path, (1, 1, 2, 2))
    assert found.contains(shapely.Point(1, 1)) and found.contains(shapely.Point(5, 5))
    assert not found.intersects(shapely.Point(1, 5))


@pytest.mark.parametrize(
    "tile",
    [
        coverage_tile(["survey"], [coverage_feature(3, [(0, 0), (9, 0), (9, 9)])]),
        coverage_tile(["survey"], [coverage_feature(0, [(0, 0), (9, 0), (9, 9)])])[:-9],
        b"\x1f",
    ],
)
def test_a_file_of_another_shape_is_refused(tmp_path, tile):
    tiles = [(zxy_to_tile_id(6, 32, 31), tile)]
    path = write_pmtiles(tmp_path / "c.pmtiles", min_zoom=6, max_zoom=6, tiles=tiles)
    with pytest.raises(PMTilesError, match="not Mapterhorn's coverage"):
        surveyed(path, (1, 1, 2, 2))


@pytest.fixture
def versatiles(monkeypatch):
    """Stands in for the cut; records the commands."""
    calls = []

    def run(argv, **_):
        calls.append([str(a) for a in argv])
        write_coverage(Path(argv[-1]))
        return subprocess.CompletedProcess(argv, 0, "", "")

    monkeypatch.setattr(tools, "find_tool", lambda name: Path(f"/usr/bin/{name}"))
    monkeypatch.setattr(tools, "run", run)
    return calls


def test_the_coverage_is_cut_once(tmp_path, versatiles):
    path = fetch_coverage(tmp_path)
    assert fetch_coverage(tmp_path) == path == tmp_path / "mapterhorn" / "coverage-z6.pmtiles"
    assert len(versatiles) == 1
    zooms = ["--min-zoom", "6", "--max-zoom", "6"]
    assert versatiles[0][:-1] == ["/usr/bin/versatiles", "convert", *zooms, COVERAGE_URL]
    assert [p.name for p in path.parent.iterdir()] == ["coverage-z6.pmtiles"]


def test_a_cut_that_fails_leaves_nothing(tmp_path, monkeypatch, versatiles):
    def run(argv, **_):
        Path(argv[-1]).write_bytes(b"half")
        raise tools.ToolError([str(a) for a in argv], 1, "connection reset")

    monkeypatch.setattr(tools, "run", run)
    with pytest.raises(tools.ToolError):
        fetch_coverage(tmp_path)
    assert list((tmp_path / "mapterhorn").iterdir()) == []
