"""The CLI pins are written four times: pipeline/bootstrap.sh installs them, maqs.tools.PINS is
what `maqs check-tools` checks, and TOOLS_KEY in pipeline.yml and build-maps.yml keys the cache of
the installed binaries. A stale key restores the old binaries on a cache hit and skips the
bootstrap, so `maqs check-tools` fails for no obvious reason (in build-maps.yml, only on the
monthly run). These tests keep the four equal."""

import re
from pathlib import Path

import pytest
import yaml

from maqs.tools import PINS

PIPELINE = Path(__file__).resolve().parents[1]
WORKFLOWS = PIPELINE.parent / ".github" / "workflows"
BOOTSTRAP_PINS = {
    name.lower(): version
    for name, version in re.findall(
        r'^([A-Z][A-Z_]*)_VERSION="([^"]*)"$',
        (PIPELINE / "bootstrap.sh").read_text(encoding="utf-8"),
        re.MULTILINE,
    )
}
# Pinned by bootstrap.sh but missing from PINS, each with the reason.
NOT_IN_PINS = {
    "libosmium": "the library osmium is built against, not a CLI `maqs check-tools` can ask for "
    "its version; TOOLS_KEY, built from PINS, leaves it out too",
}


def test_bootstrap_pins_the_tools_in_pins_and_nothing_unlisted():
    assert set(BOOTSTRAP_PINS) == set(PINS) | set(NOT_IN_PINS)


@pytest.mark.parametrize("name", list(PINS))
def test_bootstrap_installs_the_version_pins_names(name):
    assert BOOTSTRAP_PINS.get(name) == PINS[name]


@pytest.mark.parametrize(
    ("workflow", "env_at"),
    [("pipeline.yml", ("jobs", "smoke", "env")), ("build-maps.yml", ("env",))],
    ids=["pipeline.yml", "build-maps.yml"],
)
def test_tools_cache_key_names_every_pin(workflow, env_at):
    node = yaml.safe_load((WORKFLOWS / workflow).read_text(encoding="utf-8"))
    for key in env_at:
        node = node[key]
    assert node["TOOLS_KEY"] == "-".join(f"{name}-{version}" for name, version in PINS.items())
