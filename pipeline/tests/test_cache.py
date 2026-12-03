import hashlib
import http.client
import io
import re
import socket
from pathlib import Path

import pytest

from maqs.cache import (
    TIMEOUT_S,
    USER_AGENT,
    FetchError,
    download,
    file_hexdigest,
    md5_of,
    parse_md5_sidecar,
)


class FakeResponse(io.BytesIO):
    """What urlopen returns, as far as download reads it: a body and the final URL."""

    def __init__(self, body: bytes, url: str = "https://example.test/x.pbf"):
        super().__init__(body)
        self.url = url

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()


# 3 MiB and 256 bytes: several reads at any buffer size, and a short last one.
MULTI_CHUNK = bytes(range(256)) * 12289
# From `shasum -a 256` and `md5` over the same bytes, not from hashlib.
KNOWN = [
    pytest.param(
        b"",
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "d41d8cd98f00b204e9800998ecf8427e",
        id="empty",
    ),
    pytest.param(
        MULTI_CHUNK,
        "679361bf172a2b2f3d48919ee7b2b6fea9cf6e351005736ac7274ac8fde4e0f2",
        "87655cb9e87a968c3f7254e28db408de",
        id="multi-chunk",
    ),
]


@pytest.mark.parametrize(("data", "sha256", "md5"), KNOWN)
def test_file_hexdigest_gives_the_known_digests(tmp_path, data, sha256, md5):
    p = tmp_path / "f"
    p.write_bytes(data)
    assert file_hexdigest(p) == sha256
    assert file_hexdigest(p, lambda: hashlib.md5(usedforsecurity=False)) == md5


@pytest.mark.parametrize(("data", "sha256", "md5"), KNOWN)
def test_md5_of_gives_the_known_digest(tmp_path, data, sha256, md5):
    p = tmp_path / "f"
    p.write_bytes(data)
    assert md5_of(p) == md5


def test_md5_of_and_sidecar(tmp_path):
    p = tmp_path / "f.pbf"
    p.write_bytes(b"maqs" * 100)
    digest = hashlib.md5(b"maqs" * 100).hexdigest()
    assert md5_of(p) == digest
    assert parse_md5_sidecar(f"{digest}  nord-est-latest.osm.pbf\n") == digest
    with pytest.raises(FetchError, match="malformed md5"):
        parse_md5_sidecar("not a digest")


def test_download_streams_to_part_file_then_renames(tmp_path):
    seen = {}

    def opener(request, timeout=None):
        seen["ua"] = request.get_header("User-agent")
        seen["timeout"] = timeout
        return FakeResponse(b"payload")

    dest = tmp_path / "x.pbf"
    download("https://example.test/x.pbf", dest, user_agent="maqs-test/1", opener=opener)
    assert dest.read_bytes() == b"payload" and not dest.with_suffix(".pbf.part").exists()
    assert seen["ua"] == "maqs-test/1"
    assert seen["timeout"] == TIMEOUT_S == 60


def test_download_identifies_the_pipeline_by_default(tmp_path):
    # fetch_extract calls download without user_agent, so this is what Geofabrik sees.
    seen = {}

    def opener(request, timeout=None):
        seen["ua"] = request.get_header("User-agent")
        return FakeResponse(b"payload")

    download("https://example.test/x.pbf", tmp_path / "x.pbf", opener=opener)
    assert seen["ua"] == USER_AGENT
    assert re.fullmatch(r"maqs-pipeline/\S+ \(\+https://github\.com/lucavallin/maqs\)", seen["ua"])


def test_download_failure_leaves_no_file(tmp_path):
    def opener(request, timeout=None):
        raise OSError("connection reset")

    dest = tmp_path / "x.pbf"
    with pytest.raises(FetchError, match="connection reset"):
        download("https://example.test/x.pbf", dest, user_agent="t", opener=opener)
    assert not dest.exists() and not list(tmp_path.iterdir())


def test_download_refuses_a_non_https_url_without_opening_it(tmp_path):
    opened = []

    def opener(request, timeout=None):
        opened.append(request)
        return FakeResponse(b"127.0.0.1 localhost\n")

    with pytest.raises(FetchError, match="only https URLs"):
        download("file:///etc/hosts", tmp_path / "hosts", user_agent="t", opener=opener)
    assert opened == [] and list(tmp_path.iterdir()) == []


def test_download_refuses_a_redirect_off_https_and_leaves_no_file(tmp_path):
    def opener(request, timeout=None):
        return FakeResponse(b"payload", url="http://example.test/x.pbf")

    with pytest.raises(FetchError, match=r"redirected to a non-https URL \(http\)"):
        download("https://example.test/x.pbf", tmp_path / "x.pbf", user_agent="t", opener=opener)
    assert list(tmp_path.iterdir()) == []


class TruncatedResponse(FakeResponse):
    """A body that ends early: the first read returns bytes, the next raises IncompleteRead."""

    def read(self, size=-1):
        data = super().read(4)
        if not data:
            raise http.client.IncompleteRead(b"", 10)
        return data


def truncated_body(request, timeout=None):
    return TruncatedResponse(b"part")


def bad_status_line(request, timeout=None):
    raise http.client.BadStatusLine("garbage")  # an HTTPException that is not an OSError


@pytest.mark.parametrize("opener", [truncated_body, bad_status_line])
def test_download_turns_http_errors_into_fetch_errors_and_leaves_no_file(tmp_path, opener):
    dest = tmp_path / "x.pbf"
    with pytest.raises(FetchError, match="download of https://example.test/x.pbf failed"):
        download("https://example.test/x.pbf", dest, user_agent="t", opener=opener)
    assert list(tmp_path.iterdir()) == []


def test_unit_tests_cannot_reach_the_network(tmp_path):
    with pytest.raises(RuntimeError, match="network disabled"):
        download("https://example.test/x.pbf", tmp_path / "x.pbf")


# The guard tests below use a literal loopback address, so nothing is looked up and, should the
# guard break, the connect goes nowhere but this machine.


def test_unit_tests_cannot_connect_through_http_client():
    conn = http.client.HTTPConnection("127.0.0.1", 9, timeout=1)
    with pytest.raises(RuntimeError, match="network disabled"):
        conn.request("GET", "/")


@pytest.mark.parametrize("address", [pytest.param(("127.0.0.1", 9), id="network")])
def test_a_unit_test_with_network_in_its_id_runs_guarded(address):
    with socket.socket() as sock, pytest.raises(RuntimeError, match="network disabled"):
        sock.connect_ex(address)


def test_only_the_network_marker_skips_a_test_without_run_network(pytester):
    # Runs this suite's hooks in an inner session: a node merely named `network` is a unit test.
    pytester.makeconftest(Path(__file__).with_name("conftest.py").read_text(encoding="utf-8"))
    pytester.makepyfile(
        """
        import pytest

        @pytest.mark.parametrize("n", [pytest.param(1, id="network")])
        def test_unit(n):
            pass

        @pytest.mark.network
        def test_live():
            pass
        """
    )
    pytester.runpytest("-p", "no:cacheprovider").assert_outcomes(passed=1, skipped=1)
