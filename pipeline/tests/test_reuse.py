import hashlib
import http.client
import urllib.error
import urllib.request

import pytest

from maqs.cache import TIMEOUT_S, USER_AGENT
from maqs.reuse import build_key, fetch_previous, previous_entry, source_version
from tests.step_fixtures import serve

SOURCE = "https://download.example.test/osm.versatiles"
INPUTS = {
    "layer": "basemap",
    "schema_version": 1,
    "source": SOURCE,
    "version": '"v1"',
    "settings": ["convert", "--bbox", "12,46,13,47"],
}
BODY = b"tiles" * 1000


def entry(**changes):
    url = "https://github.com/lucavallin/maqs/releases/download/data-2026-11/a-basemap.v1.pmtiles"
    digest = hashlib.sha256(BODY).hexdigest()
    return {"file": "a-basemap.v1.pmtiles", "url": url, "bytes": len(BODY), "sha256": digest} | (
        changes
    )


def test_the_version_is_the_etag_of_a_head_request(monkeypatch):
    seen = serve(monkeypatch, etag='"4d59-14"')
    assert source_version(SOURCE) == '"4d59-14"'
    (request,) = seen
    assert (request.get_method(), request.full_url) == ("HEAD", SOURCE)
    assert request.get_header("User-agent") == USER_AGENT


def test_the_head_request_has_a_timeout(monkeypatch):
    given = {}

    def urlopen(request, timeout=None):
        given["timeout"] = timeout
        raise TimeoutError("timed out")

    monkeypatch.setattr(urllib.request, "urlopen", urlopen)
    assert source_version(SOURCE) is None
    assert given["timeout"] == TIMEOUT_S


@pytest.mark.parametrize("etag", [None, ""])
def test_a_source_without_an_etag_has_no_version(monkeypatch, caplog, etag):
    serve(monkeypatch, etag=etag)
    assert source_version(SOURCE) is None
    assert "no ETag" in caplog.text


def test_a_redirect_off_https_gives_no_version(monkeypatch, caplog):
    serve(monkeypatch, etag='"v1"', redirect="http://download.example.test/osm.versatiles")
    assert source_version(SOURCE) is None
    assert "non-https" in caplog.text


@pytest.mark.parametrize(
    "error",
    [
        urllib.error.URLError("no route to host"),
        urllib.error.HTTPError(SOURCE, 503, "Service Unavailable", None, None),
        http.client.BadStatusLine("garbage"),
        ValueError("Invalid IPv6 URL"),  # urllib, on a redirect it cannot parse
    ],
)
def test_a_network_error_gives_no_version(monkeypatch, caplog, error):
    def urlopen(request, timeout=None):
        raise error

    monkeypatch.setattr(urllib.request, "urlopen", urlopen)
    assert source_version(SOURCE) is None
    assert SOURCE in caplog.text


def test_the_key_changes_with_each_input():
    key = build_key(**INPUTS)
    assert key == build_key(**INPUTS)
    changes = {
        "layer": "terrain",
        "schema_version": 2,
        "source": SOURCE + "2",
        "version": '"v2"',
        "settings": ["convert", "--bbox", "12,46,13,48"],
    }
    keys = {build_key(**(INPUTS | {name: value})) for name, value in changes.items()}
    assert len(keys | {key}) == len(changes) + 1


def test_the_key_is_pinned():
    """The key published last month is compared with this month's, so a change to how it is made
    cuts every file again once: deliberate only. From `shasum -a 256` over the JSON."""
    assert build_key(**INPUTS) == (
        "3e791f47f4a9be907415920592f1cc41174e8bf37df5da39b59076416d995a57"
    )


def test_settings_that_join_alike_give_different_keys():
    a = build_key(**(INPUTS | {"settings": ["--max-zoom", "10"]}))
    assert a != build_key(**(INPUTS | {"settings": ["--max-zoom 10"]}))


def test_the_previous_entry_has_the_same_file_and_key():
    region, base = entry(build_key="k1"), entry(file="base-a-basemap.v1.pmtiles", build_key="k2")
    keyless = entry(file="a-terrain.v1.pmtiles")
    previous = {
        "regions": [{"layers": {"basemap": [region], "terrain": [keyless]}}],
        "base": [{"layers": {"basemap": [base]}}],
    }
    assert previous_entry(previous, "a-basemap.v1.pmtiles", "k1") is region
    assert previous_entry(previous, "base-a-basemap.v1.pmtiles", "k2") is base
    assert previous_entry(previous, "a-basemap.v1.pmtiles", "k2") is None
    assert previous_entry(previous, "a-terrain.v1.pmtiles", "k1") is None


def test_a_previous_file_arrives_checked_and_alone(tmp_path, monkeypatch):
    serve(monkeypatch, files={entry()["url"]: BODY})
    dst = tmp_path / "test" / "a-basemap.v1.pmtiles"
    assert fetch_previous(entry(), dst) is True
    assert [(p.name, p.read_bytes()) for p in dst.parent.iterdir()] == [(dst.name, BODY)]


@pytest.mark.parametrize(
    ("given", "files", "warning"),
    [
        pytest.param(entry(), {}, "404", id="missing"),
        pytest.param(entry(bytes=4), {entry()["url"]: BODY}, "5000 bytes", id="wrong-size"),
        pytest.param(entry(sha256="0" * 64), {entry()["url"]: BODY}, "sha256", id="wrong-hash"),
    ],
)
def test_a_previous_file_that_is_not_the_manifests_leaves_nothing(
    tmp_path, monkeypatch, caplog, given, files, warning
):
    serve(monkeypatch, files=files)
    assert fetch_previous(given, tmp_path / "a-basemap.v1.pmtiles") is False
    assert list(tmp_path.iterdir()) == []
    assert warning in caplog.text


def test_a_folder_that_cannot_be_written_is_a_false_not_an_error(tmp_path, monkeypatch):
    serve(monkeypatch, files={entry()["url"]: BODY})
    (tmp_path / "test").write_text("a file where the folder should be", encoding="utf-8")
    assert fetch_previous(entry(), tmp_path / "test" / "a-basemap.v1.pmtiles") is False
