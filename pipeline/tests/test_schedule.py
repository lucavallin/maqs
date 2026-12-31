from pathlib import Path

import pytest

from maqs.config import load_config
from maqs.schedule import RUNS_PER_ROUND, built_on, due_regions

REAL = Path(__file__).resolve().parents[2] / "config" / "regions.yaml"


def manifest(**built):
    """A manifest's regions by the day their trails were built; the basemap is an older copy."""
    return {
        "regions": [
            {
                "id": rid,
                "layers": {
                    "basemap": [{"data_date": "2026-01-01"}],
                    "trails": [{"data_date": day}],
                },
            }
            for rid, day in built.items()
        ]
    }


def test_a_region_is_as_old_as_its_newest_file():
    (region,) = manifest(a="2026-12-24")["regions"]
    assert built_on(region) == "2026-12-24"


def test_the_third_built_longest_ago_is_due():
    days = {"a": "2027-03-01", "b": "2027-01-01", "c": "2027-02-01", "d": "2027-01-01"}
    assert due_regions(list(days), manifest(**days)) == ["b", "d"]


def test_a_new_region_does_not_wait_and_takes_nobodys_turn():
    days = {"a": "2027-01-01", "b": "2027-02-01", "c": "2027-03-01"}
    assert due_regions(["a", "new", "b", "c"], manifest(**days)) == ["a", "new"]


def test_without_a_release_every_region_is_due():
    assert due_regions(["a", "b"], None) == ["a", "b"]


def test_a_region_no_longer_configured_does_not_count():
    days = {"a": "2027-03-01", "b": "2027-02-01", "gone": "2026-01-01"}
    assert due_regions(["a", "b"], manifest(**days)) == ["b"]


@pytest.mark.parametrize("count", [1, 2, 3, 18, 19, 20])
def test_every_region_is_renewed_once_in_a_round_and_none_waits_longer(count):
    """All start with one date, as after a run of every region."""
    ids = [f"r{i:02}" for i in range(count)]
    built = dict.fromkeys(ids, 0)
    for run in range(1, 4 * RUNS_PER_ROUND + 1):
        due = due_regions(
            ids, manifest(**{rid: f"2027-{at + 1:02}-01" for rid, at in built.items()})
        )
        assert len(due) == -(-count // RUNS_PER_ROUND)
        built |= dict.fromkeys(due, run)
        if run >= RUNS_PER_ROUND:
            assert run - min(built.values()) < RUNS_PER_ROUND


def test_the_configured_regions_are_renewed_in_one_round():
    ids = load_config(REAL).region_ids(include_fixtures=False)
    built = dict.fromkeys(ids, "2027-01-01")
    for run in range(RUNS_PER_ROUND):
        built |= dict.fromkeys(due_regions(ids, manifest(**built)), f"2027-{run + 2:02}-01")
    assert "2027-01-01" not in built.values()


def test_a_damaged_region_does_not_wait_and_takes_nobodys_turn():
    days = {"a": "2027-01-01", "b": "2027-02-01", "c": "2027-03-01", "d": "2027-03-02"}
    assert due_regions(list(days), manifest(**days), damaged={"d": ["f"]}) == ["a", "d"]
