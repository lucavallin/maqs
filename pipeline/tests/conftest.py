import socket
import urllib.request
from pathlib import Path

import pytest

from maqs import validate
from maqs.context import BuildContext
from tests.step_fixtures import region_ctx

# pytest's own plugin for running the hooks below in an inner session (test_cache.py).
pytest_plugins = ["pytester"]


def pytest_addoption(parser: pytest.Parser) -> None:
    parser.addoption(
        "--run-network",
        action="store_true",
        default=False,
        help="run tests that hit live sources",
    )


def _is_live(node: pytest.Item) -> bool:
    # The marker, not `"network" in node.keywords`: keywords also hold directory, module,
    # function and parametrize-id names, so a unit test named `network` would be skipped.
    return node.get_closest_marker("network") is not None


def pytest_collection_modifyitems(config: pytest.Config, items: list[pytest.Item]) -> None:
    if config.getoption("--run-network"):
        return
    skip = pytest.mark.skip(reason="needs --run-network")
    for item in items:
        if _is_live(item):
            item.add_marker(skip)


@pytest.fixture(autouse=True)
def _no_network_in_unit_tests(request: pytest.FixtureRequest, monkeypatch: pytest.MonkeyPatch):
    """Unit tests never reach the network; only tests marked `network` may.

    urlopen is the pipeline's one entry point; the socket patch also refuses http.client, a
    library or a raw socket that a later change might add.
    """
    if _is_live(request.node):
        return

    def refuse(*args, **kwargs):
        raise RuntimeError("network disabled in unit tests")

    monkeypatch.setattr(urllib.request, "urlopen", refuse)
    monkeypatch.setattr(socket.socket, "connect", refuse)
    monkeypatch.setattr(socket.socket, "connect_ex", refuse)


@pytest.fixture(autouse=True)
def _no_pmtiles_in_unit_tests(request: pytest.FixtureRequest, monkeypatch: pytest.MonkeyPatch):
    """The unit job has no tile tools, so validation leaves out `pmtiles verify`; test_validate.py
    tests that call, and the live builds run it."""
    if not _is_live(request.node):
        monkeypatch.setattr(validate, "verify_failures", lambda path: [])


@pytest.fixture
def ctx(tmp_path: Path) -> BuildContext:
    """The `test` region's build context, writing under tmp_path; a module may override it."""
    return region_ctx(tmp_path)
