"""pipeline/bootstrap.sh installs nothing it has not verified: on Ubuntu each download is checked
against a pinned SHA-256 and each source clone against a pinned commit, because a release asset or
a tag can change after it was pinned. The structure tests read the script; the behaviour tests run
its two helpers under `sh`, with a stub `curl` and a local git repository, so nothing touches the
network."""

import hashlib
import os
import re
import shlex
import shutil
import subprocess
from pathlib import Path

import pytest

BOOTSTRAP = Path(__file__).resolve().parents[1] / "bootstrap.sh"
SCRIPT = BOOTSTRAP.read_text(encoding="utf-8")
CURL = re.compile(r"(?<![\w-])curl\s+-")  # a curl invocation, not the apt package name
NEEDS_SHA256SUM = pytest.mark.skipif(
    shutil.which("sha256sum") is None,
    reason="fetch_verified checks with sha256sum (coreutils on Ubuntu); this host has none",
)
# Git that ignores the user's and the system's configuration (signing, hooks, default branch).
GIT_ENVIRON = {
    **os.environ,
    "GIT_CONFIG_GLOBAL": os.devnull,
    "GIT_CONFIG_NOSYSTEM": "1",
    "GIT_AUTHOR_NAME": "maqs",
    "GIT_AUTHOR_EMAIL": "maqs@example.invalid",
    "GIT_COMMITTER_NAME": "maqs",
    "GIT_COMMITTER_EMAIL": "maqs@example.invalid",
}


def commands() -> list[str]:
    """The script's commands, one per line: continuations joined, comments and blanks dropped."""
    lines = SCRIPT.replace("\\\n", " ").splitlines()
    return [line.strip() for line in lines if line.strip() and not line.strip().startswith("#")]


def calls(name: str) -> list[list[str]]:
    """Every call of a function in the script, split into words with the quotes removed."""
    return [shlex.split(line) for line in commands() if line.startswith(f"{name} ")]


def function(name: str) -> str:
    """The text of one shell function in the script, from `name() {` to its closing brace."""
    match = re.search(rf"^{name}\(\) \{{\n.*?^\}}\n", SCRIPT, re.MULTILINE | re.DOTALL)
    assert match, f"bootstrap.sh defines no {name}()"
    return match.group(0)


def arch_branches() -> dict[str, str]:
    """The branches of install_ubuntu's `case "$arch"`, by pattern, without the catch-all."""
    block = re.search(r'case "\$arch" in\n(.*?)\n\s*esac', SCRIPT, re.DOTALL)
    assert block, "bootstrap.sh has no case on the architecture"
    branches = {}
    for part in block.group(1).split(";;"):
        pattern = re.match(r"\s*([\w|]+)\)", part)
        if pattern:
            branches[pattern.group(1)] = part
    return branches


def run_function(name: str, *args: str, env: dict[str, str]) -> subprocess.CompletedProcess[str]:
    """Runs one function from the script under `sh -eu`, as the script does, with `args`."""
    script = f'set -eu\n{function(name)}{name} "$@"\n'
    return subprocess.run(
        ["sh", "-c", script, "bootstrap.sh", *args],
        env=env,
        capture_output=True,
        text=True,
        encoding="utf-8",
        timeout=60,
        check=False,
    )


def test_every_download_is_checked_against_its_sha256():
    lines = commands()
    downloads = [i for i, line in enumerate(lines) if CURL.search(line)]
    assert downloads, "bootstrap.sh downloads nothing"
    for i in downloads:
        target = re.search(r"\s-o\s+(\S+)", lines[i])
        assert target, f"a download that is not written to a file: {lines[i]}"
        check = lines[i + 1]
        assert re.search(r"\|\s*sha256sum -c -", check), f"not checked: {lines[i]}"
        assert target.group(1) in check, f"checks another file: {check}"


def test_every_download_passes_a_pinned_sha256_for_each_architecture():
    fetches = calls("fetch_verified")
    assert len(fetches) == 2, fetches
    branches = arch_branches()
    assert set(branches) == {"x86_64", "aarch64|arm64"}
    for call in fetches:
        variable = re.fullmatch(r"\$(\w+)", call[3])
        assert variable, f"the digest is not a pinned variable: {call}"
        pins = {
            arch: re.search(rf'\b{variable.group(1)}="([0-9a-f]{{64}})"', text)
            for arch, text in branches.items()
        }
        assert all(pins.values()), f"{variable.group(1)} is not pinned for every architecture"
        assert len({pin.group(1) for pin in pins.values() if pin}) == len(branches), pins


def test_every_clone_is_checked_against_its_commit():
    lines = commands()
    clones = [i for i, line in enumerate(lines) if re.search(r"\bgit clone\b", line)]
    assert clones, "bootstrap.sh clones nothing"
    for i in clones:
        directory = lines[i].split()[-1]
        check = lines[i + 1]
        assert f"git -C {directory} rev-parse HEAD" in check, f"not checked: {lines[i]}"
        assert "] ||" in check, f"a check that cannot fail: {check}"


def test_every_clone_passes_a_pinned_commit():
    clones = calls("clone_at")
    assert len(clones) == 3, clones
    for call in clones:
        variable = re.fullmatch(r"\$(\w+)", call[4])
        assert variable, f"the commit is not a pinned variable: {call}"
        pin = rf'^{variable.group(1)}="[0-9a-f]{{40}}"$'
        assert re.search(pin, SCRIPT, re.MULTILINE), f"{variable.group(1)} is not a commit"


@pytest.fixture
def stub_curl(tmp_path: Path) -> dict[str, str]:
    """An environment whose `curl` copies the local file given as the URL to the `-o` path."""
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    curl = bin_dir / "curl"
    curl.write_text(
        "#!/bin/sh\n"
        "while [ $# -gt 0 ]; do\n"
        '  case "$1" in -o) out="$2"; shift 2 ;; -*) shift ;; *) src="$1"; shift ;; esac\n'
        "done\n"
        'cp "$src" "$out"\n',
        encoding="utf-8",
    )
    curl.chmod(0o755)
    return {**os.environ, "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}"}


@NEEDS_SHA256SUM
def test_fetch_verified_keeps_a_file_whose_sha256_matches(tmp_path, stub_curl):
    asset = tmp_path / "asset.tar.gz"
    asset.write_bytes(b"release asset")
    digest = hashlib.sha256(b"release asset").hexdigest()
    dest = tmp_path / "download"
    result = run_function("fetch_verified", str(dest), str(asset), digest, env=stub_curl)
    assert result.returncode == 0, result.stderr
    assert dest.read_bytes() == b"release asset"


@NEEDS_SHA256SUM
def test_fetch_verified_fails_on_a_sha256_mismatch(tmp_path, stub_curl):
    asset = tmp_path / "asset.tar.gz"
    asset.write_bytes(b"a replaced release asset")
    digest = hashlib.sha256(b"release asset").hexdigest()
    result = run_function("fetch_verified", str(tmp_path / "x"), str(asset), digest, env=stub_curl)
    assert result.returncode != 0
    assert "does not match its pinned SHA-256" in result.stderr


def git(*args: str, cwd: Path) -> str:
    result = subprocess.run(
        ["git", *args],
        cwd=cwd,
        env=GIT_ENVIRON,
        capture_output=True,
        text=True,
        encoding="utf-8",
        timeout=60,
        check=True,
    )
    return result.stdout.strip()


@pytest.fixture
def upstream(tmp_path: Path) -> Path:
    """A local repository with two commits, `first` and then `second`, and no tags yet."""
    repo = tmp_path / "upstream"
    repo.mkdir()
    git("init", "-q", "-b", "main", cwd=repo)
    for text in ("first", "second"):
        (repo / "file.txt").write_text(text, encoding="utf-8")
        git("add", "file.txt", cwd=repo)
        git("commit", "-q", "-m", text, cwd=repo)
    return repo


@pytest.mark.parametrize("annotated", [False, True], ids=["lightweight", "annotated"])
def test_clone_at_checks_out_the_pinned_commit(tmp_path, upstream, annotated):
    first = git("rev-parse", "HEAD~1", cwd=upstream)
    git("tag", *(["-a", "-m", "v1"] if annotated else []), "v1", first, cwd=upstream)
    dest = tmp_path / "clone"
    result = run_function("clone_at", str(dest), upstream.as_uri(), "v1", first, env=GIT_ENVIRON)
    assert result.returncode == 0, result.stderr
    assert (dest / "file.txt").read_text(encoding="utf-8") == "first"


def test_clone_at_fails_when_the_tag_has_moved(tmp_path, upstream):
    first = git("rev-parse", "HEAD~1", cwd=upstream)
    git("tag", "v1", "HEAD", cwd=upstream)  # the tag names `second`, not the pinned `first`
    dest = tmp_path / "clone"
    result = run_function("clone_at", str(dest), upstream.as_uri(), "v1", first, env=GIT_ENVIRON)
    assert result.returncode != 0
    assert f"is not commit {first}" in result.stderr
