"""The workflow steps that decide what a CI run does, run the way a runner runs them.

Each `run:` body is written to a file and run under the step's shell, with stub commands first on
PATH and GITHUB_OUTPUT in tmp_path, so nothing reaches the network or gh. test_workflows.py pins
what the workflows must say (actions, permissions, the order of the release steps); these tests
pin what the bodies do, so an edit that keeps the text and changes the outcome fails here.
"""

import json
import os
import re
import shlex
import shutil
import subprocess
import sys
from pathlib import Path

import pytest
import yaml
from click.testing import CliRunner

from maqs.cli import main
from maqs.osm.extract import extract_name
from tests.test_release import live_asset, write_assets
from tests.test_schemas import MANIFEST

REPO = Path(__file__).resolve().parents[2]
WORKFLOWS = REPO / ".github" / "workflows"
# GitHub's Linux runners run `shell: bash` as `bash --noprofile --norc -eo pipefail {0}` and a step
# without a shell as `bash -e {0}`; no step here uses another shell.
SHELLS = {"bash": ["bash", "--noprofile", "--norc", "-eo", "pipefail"], None: ["bash", "-e"]}


def job_steps(workflow: str, job: str) -> dict[str, dict]:
    doc = yaml.safe_load((WORKFLOWS / workflow).read_text(encoding="utf-8"))
    return {step["name"]: step for step in doc["jobs"][job]["steps"] if "name" in step}


def environment(tmp_path: Path, **values: str) -> dict[str, str]:
    """The whole environment of a step: the stubs ahead of the host's PATH, a HOME and a git
    without the user's or the system's configuration, then `values`."""
    return {
        "PATH": f"{tmp_path / 'stubs'}{os.pathsep}{os.environ['PATH']}",
        "HOME": str(tmp_path),
        "GIT_CONFIG_GLOBAL": os.devnull,
        "GIT_CONFIG_NOSYSTEM": "1",
        **values,
    }


def stub(tmp_path: Path, name: str, accepts: str, prints: str) -> None:
    """A command on PATH that accepts only the arguments `accepts` and then runs `prints`."""
    path = tmp_path / "stubs" / name
    path.parent.mkdir(exist_ok=True)
    path.write_text(
        f'#!/bin/sh\n[ "$*" = {shlex.quote(accepts)} ] || '
        f'{{ echo "unexpected call: {name} $*" >&2; exit 2; }}\n{prints}\n',
        encoding="utf-8",
    )
    path.chmod(0o755)


def run_step(
    step: dict, root: Path, env: dict[str, str], tmp_path: Path
) -> subprocess.CompletedProcess[str]:
    """Runs one step's body from `root`, or its working-directory under it. `env` is the whole
    environment and must give every variable the step's own `env:` sets."""
    missing = set(step.get("env", {})) - set(env)
    assert not missing, f"no value for the step's {sorted(missing)}"
    script = tmp_path / "step.sh"
    script.write_text(step["run"], encoding="utf-8")
    return subprocess.run(
        [*SHELLS[step.get("shell")], str(script)],
        cwd=root / step.get("working-directory", "."),
        env=env,
        capture_output=True,
        text=True,
        encoding="utf-8",
        timeout=60,
        check=False,
    )


def outputs(written: str) -> dict[str, str]:
    """GITHUB_OUTPUT's `name=value` lines; a name written twice is an injected line."""
    pairs = [line.split("=", 1) for line in written.splitlines()]
    names = [name for name, _ in pairs]
    assert len(names) == len(set(names)), f"an output written twice: {names}"
    return dict(pairs)


# build-maps.yml's plan. The stub `uv` prints the fields of `maqs regions --json` the plan reads
# (test_cli.py pins the whole document) and the stub `date` a fixed month. Of the three regions a
# release can have, `alpha` is due, `delta` isn't, and `beta-gamma` is new, so it is due as well.
# In `DAMAGED`, delta's files are not as the manifest names them.

PLAN = job_steps("build-maps.yml", "prepare")["Plan the run"]
NORD_EST, AUSTRIA, CROATIA = "europe/italy/nord-est", "europe/austria", "europe/croatia"
EXTRACTS = {
    "test": [NORD_EST],
    "alpha": [NORD_EST, AUSTRIA],
    "beta-gamma": [CROATIA, AUSTRIA],
    "delta": [AUSTRIA],
}
REGIONS = {
    "regions": [
        {
            "id": region,
            "fixture": region == "test",
            "extracts": extracts,
            "due": region in ("alpha", "beta-gamma"),
            "needed": False,
            "new": region == "beta-gamma",
        }
        for region, extracts in EXTRACTS.items()
    ],
    "geofabrik_extracts": [NORD_EST, AUSTRIA, CROATIA],
}
DAMAGED = json.loads(json.dumps(REGIONS))
DAMAGED["regions"][3] |= {"due": True, "needed": True}
EVERY_REGION = ["alpha", "beta-gamma", "delta"]
DUE = ["alpha", "beta-gamma"]


def run_plan(
    tmp_path: Path,
    *,
    ref: str = "refs/heads/main",
    region: str = "",
    layers: str = "",
    publish: str = "",
    regions_json: str | None = None,
    published: bool = True,
) -> tuple[subprocess.CompletedProcess[str], str]:
    """Runs the plan step as a run on `ref` with the dispatch inputs `region`, `layers` and
    `publish` (all empty on the cron) and returns the result and what it wrote to GITHUB_OUTPUT.
    `published` says whether the step before it found a manifest."""
    regions = tmp_path / "regions.json"
    regions.write_text(regions_json or json.dumps(REGIONS), encoding="utf-8")
    args = "run maqs regions --json"
    if published:
        args += " --previous ../previous/manifest.json --releases ../previous/releases.json"
    stub(tmp_path, "uv", args, f"cat {shlex.quote(str(regions))}")
    stub(tmp_path, "date", "-u +%Y-%m", "echo 2026-12")
    root = tmp_path / "repo"
    (root / "pipeline").mkdir(parents=True)
    if published:
        (root / "previous").mkdir()
        (root / "previous" / "manifest.json").write_text("{}", encoding="utf-8")
    github_output = tmp_path / "github_output"
    github_output.touch()
    env = environment(
        tmp_path,
        GITHUB_REF=ref,
        GITHUB_OUTPUT=str(github_output),
        REGION=region,
        LAYERS=layers,
        PUBLISH=publish,
    )
    result = run_step(PLAN, root, env, tmp_path)
    return result, github_output.read_text(encoding="utf-8")


MAIN = "refs/heads/main"


@pytest.mark.parametrize(
    ("ref", "region", "layers", "publish", "targets", "publishes"),
    [
        pytest.param(MAIN, "", "", "", [*DUE, "base"], True, id="cron-on-main-publishes"),
        pytest.param(MAIN, "", "", "false", [*DUE, "base"], True, id="dispatch-without-a-region"),
        pytest.param("refs/heads/x", "", "", "", [*DUE, "base"], False, id="another-branch"),
        pytest.param("refs/heads/main-next", "", "", "", [*DUE, "base"], False, id="a-main-prefix"),
        pytest.param("refs/tags/v1.0.0", "", "", "", [*DUE, "base"], False, id="a-tag"),
        pytest.param(MAIN, "delta", "", "false", ["delta"], False, id="one-region"),
        pytest.param(MAIN, "delta", "", "true", ["delta", "base"], True, id="publish-a-region"),
        pytest.param(
            MAIN, "beta-gamma", "", "true", ["beta-gamma", "base"], True, id="publish-a-new-region"
        ),
        pytest.param(
            "refs/heads/x",
            "alpha",
            "",
            "true",
            ["alpha", "base"],
            False,
            id="publish-from-another-branch",
        ),
        pytest.param(MAIN, "all", "", "true", [*EVERY_REGION, "base"], True, id="publish-all"),
        pytest.param(MAIN, "all", "", "false", [*EVERY_REGION, "base"], False, id="build-all"),
        pytest.param(MAIN, "test", "", "false", ["test"], False, id="the-fixture-region"),
        pytest.param(MAIN, "base", "", "false", ["base"], False, id="the-base-packs"),
        pytest.param(MAIN, "base", "", "true", ["base"], True, id="publish-the-base-packs"),
        pytest.param(MAIN, "", "basemap,terrain-hd", "false", EVERY_REGION, False, id="layers"),
        pytest.param(MAIN, "alpha", "trails", "false", ["alpha"], False, id="region-layers"),
    ],
)
def test_the_plan_decides_the_targets_and_whether_the_run_publishes(
    tmp_path, ref, region, layers, publish, targets, publishes
):
    """A run on main publishes the regions that are due, or those it is told to publish; any other
    builds its targets and stops."""
    result, written = run_plan(tmp_path, ref=ref, region=region, layers=layers, publish=publish)
    assert result.returncode == 0, result.stderr
    planned = outputs(written)
    expected = [(target, EXTRACTS.get(target, [])) for target in targets]
    assert [(t["id"], t["extracts"]) for t in json.loads(planned["targets"])] == expected
    assert planned["publish"] == ("true" if publishes else "false")


@pytest.mark.parametrize(
    ("region", "layers", "message"),
    [
        pytest.param("alpha", "trails", "leave layers empty", id="some-layers"),
        pytest.param("", "trails", "leave layers empty", id="some-layers-of-every-region"),
        pytest.param("test", "", "is a fixture and is never published", id="the-fixture"),
    ],
)
def test_the_plan_refuses_to_publish_what_no_release_can_hold(tmp_path, region, layers, message):
    result, written = run_plan(tmp_path, region=region, layers=layers, publish="true")
    assert (result.returncode, written) == (1, "")
    assert message in result.stderr


@pytest.mark.parametrize(
    ("region", "publish", "targets"),
    [
        pytest.param("", "", [*EVERY_REGION, "base"], id="the-cron"),
        pytest.param("alpha", "true", ["alpha", "delta", "base"], id="another-region-by-hand"),
        pytest.param("base", "true", ["delta", "base"], id="the-base-packs-by-hand"),
        pytest.param("alpha", "false", ["alpha"], id="not-in-a-run-that-only-builds"),
    ],
)
def test_a_run_that_publishes_builds_a_damaged_region_again(tmp_path, region, publish, targets):
    result, written = run_plan(
        tmp_path, region=region, publish=publish, regions_json=json.dumps(DAMAGED)
    )
    assert result.returncode == 0, result.stderr
    planned = json.loads(outputs(written)["targets"])
    assert [t["id"] for t in planned] == targets
    assert not any(t["optional"] for t in planned if t["id"] == "delta")


@pytest.mark.parametrize(
    ("region", "optional"),
    [
        pytest.param("", ["beta-gamma"], id="the-cron"),
        pytest.param("all", ["beta-gamma"], id="all"),
        pytest.param("beta-gamma", [], id="not-when-it-is-the-one-asked-for"),
    ],
)
def test_a_release_can_go_out_without_a_new_region(tmp_path, region, optional):
    result, written = run_plan(tmp_path, region=region, publish="true" if region else "")
    assert result.returncode == 0, result.stderr
    planned = json.loads(outputs(written)["targets"])
    assert [t["id"] for t in planned if t["optional"]] == optional


def test_the_plan_of_a_first_release_asks_for_the_regions_without_a_manifest(tmp_path):
    result, _ = run_plan(tmp_path, published=False)
    assert result.returncode == 0, result.stderr


# build-maps.yml's previous manifest: a stub `curl` answers the one URL the step may ask for.

FETCH_MANIFEST = "Fetch the latest published manifest"


def run_fetch(
    tmp_path: Path, answers: str, *, reuse: str
) -> tuple[subprocess.CompletedProcess[str], str]:
    """Runs the fetch step with a `curl` that runs `answers` and the input `reuse` as the runner
    writes it (empty on the cron); returns the result and what it wrote to GITHUB_OUTPUT."""
    url = "https://github.com/owner/maqs/releases/latest/download/manifest.json"
    out = "previous/manifest.json"
    flags = "-sSL --proto =https --retry 3 --max-time 60"
    stub(tmp_path, "curl", f"{flags} -o {out} -w %{{http_code}} {url}", answers)
    root = tmp_path / "repo"
    root.mkdir()
    github_output = tmp_path / "github_output"
    github_output.touch()
    env = environment(
        tmp_path,
        GITHUB_REPOSITORY="owner/maqs",
        GITHUB_OUTPUT=str(github_output),
        REUSE=reuse,
    )
    step = job_steps("build-maps.yml", "prepare")[FETCH_MANIFEST]
    result = run_step(step, root, env, tmp_path)
    assert "unexpected call" not in result.stderr
    return result, github_output.read_text(encoding="utf-8")


def answer(code: str, body: str) -> str:
    return f"printf %s {shlex.quote(body)} > previous/manifest.json; printf {code}"


FOUND = answer("200", '{"release": "data-2026-11"}')


@pytest.mark.parametrize(
    ("reuse", "handed"),
    [
        pytest.param("", "release=data-2026-11\nreuse=true\n", id="the-cron-has-no-inputs"),
        pytest.param("true", "release=data-2026-11\nreuse=true\n", id="reuse"),
        pytest.param("false", "release=data-2026-11\n", id="cut-everything"),
    ],
)
def test_the_plan_gets_the_manifest_and_the_legs_only_when_they_may_reuse(tmp_path, reuse, handed):
    result, written = run_fetch(tmp_path, FOUND, reuse=reuse)
    assert result.returncode == 0, result.stderr
    assert written == handed
    assert (tmp_path / "repo" / "previous" / "manifest.json").exists()
    assert "::warning::" not in result.stdout


def test_without_a_release_the_run_goes_on_and_says_so(tmp_path):
    result, written = run_fetch(tmp_path, answer("404", "Not Found"), reuse="true")
    assert (result.returncode, written) == (0, ""), result.stderr
    assert "::warning::" in result.stdout
    assert not (tmp_path / "repo" / "previous" / "manifest.json").exists()


@pytest.mark.parametrize(
    "answers",
    [
        pytest.param("printf 000; exit 6", id="no-network"),
        pytest.param(answer("503", "busy"), id="an-outage"),
        pytest.param(answer("200", "<html>"), id="not-json"),
        pytest.param(answer("200", "{}"), id="not-a-manifest"),
        pytest.param(answer("200", '{"release": "data-2026-11\\nreuse=x"}'), id="a-second-line"),
    ],
)
def test_a_manifest_that_cannot_be_read_stops_the_run(tmp_path, answers):
    """Every region would look new, and an outage of a minute would build them all."""
    result, written = run_fetch(tmp_path, answers, reuse="true")
    assert (result.returncode, written) == (1, "")
    assert "::error::" in result.stderr


@pytest.mark.parametrize("previous", [True, False])
def test_a_leg_builds_with_the_previous_manifest_when_it_arrived(tmp_path, previous):
    workspace = tmp_path / "repo"
    (workspace / "pipeline").mkdir(parents=True)
    manifest = workspace / "previous" / "manifest.json"
    args = f"run maqs build --region alpha --dist {workspace}/dist --cache {workspace}/.cache"
    if previous:
        manifest.parent.mkdir()
        manifest.write_text("{}", encoding="utf-8")
        args += f" --previous {manifest}"
    stub(tmp_path, "uv", args, "echo built")
    env = environment(tmp_path, GITHUB_WORKSPACE=str(workspace), TARGET="alpha", LAYERS="")
    step = job_steps("build-maps.yml", "build")["Build ${{ matrix.target.id }}"]
    result = run_step(step, workspace, env, tmp_path)
    assert (result.returncode, result.stdout) == (0, "built\n"), result.stderr


@pytest.mark.parametrize(
    ("region", "extracts"),
    [
        pytest.param("", [AUSTRIA, CROATIA, NORD_EST], id="the-regions-due-name-each-once"),
        pytest.param("alpha", [AUSTRIA, NORD_EST], id="one-region"),
        pytest.param("base", [], id="the-base-packs-need-none"),
    ],
)
def test_the_plan_lists_each_extract_the_targets_need_once(tmp_path, region, extracts):
    result, written = run_plan(tmp_path, region=region)
    assert result.returncode == 0, result.stderr
    planned = outputs(written)
    assert json.loads(planned["extracts"]) == extracts
    # The extract job's `if` compares the text.
    assert (planned["extracts"] == "[]") == (not extracts)


@pytest.mark.parametrize(
    ("region", "extracts"),
    [
        pytest.param(
            "trentino-alto-adige",
            [NORD_EST, AUSTRIA, "europe/switzerland", "europe/italy/nord-ovest"],
            id="trentino-alto-adige",
        ),
        pytest.param("base", [], id="base"),
    ],
)
def test_a_region_job_takes_only_its_own_extracts(tmp_path, region, extracts):
    """The plan over the committed config, so a change to either side of the JSON fails here."""
    config = ["--config", str(REPO / "config" / "regions.yaml")]
    listed = CliRunner().invoke(main, [*config, "regions", "--json"])
    assert listed.exit_code == 0, listed.output
    result, written = run_plan(tmp_path, region=region, regions_json=listed.stdout)
    assert result.returncode == 0, result.stderr
    planned = outputs(written)
    assert json.loads(planned["targets"]) == [
        {"id": region, "extracts": extracts, "optional": False}
    ]
    assert json.loads(planned["extracts"]) == sorted(extracts)


def test_the_plan_names_the_month_and_passes_the_layers_on(tmp_path):
    result, written = run_plan(tmp_path, layers="basemap,terrain")
    assert result.returncode == 0, result.stderr
    planned = outputs(written)
    assert planned["release"] == "data-2026-12"
    assert planned["layers"] == "basemap,terrain"


def test_the_plan_writes_every_output_the_workflow_reads(tmp_path):
    text = (WORKFLOWS / "build-maps.yml").read_text(encoding="utf-8")
    read = set(re.findall(r"steps\.plan\.outputs\.([\w-]+)", text))
    result, written = run_plan(tmp_path)
    assert result.returncode == 0, result.stderr
    assert read and read <= set(outputs(written))


@pytest.mark.parametrize(
    "layers",
    [
        pytest.param("basemap;terrain", id="a-semicolon"),
        pytest.param("Basemap", id="a-capital"),
        pytest.param(",basemap", id="a-leading-comma"),
        pytest.param("basemap,", id="a-trailing-comma"),
        pytest.param("basemap,,terrain", id="a-doubled-comma"),
        pytest.param("basemap terrain", id="a-space"),
        pytest.param("basemap\nfull=true", id="a-newline-carrying-an-output"),
    ],
)
def test_the_plan_refuses_malformed_layers_and_writes_nothing(tmp_path, layers):
    result, written = run_plan(tmp_path, layers=layers)
    assert result.returncode != 0
    assert written == ""
    assert "layers must be comma-separated layer names" in result.stderr


@pytest.mark.parametrize(
    "region",
    [
        pytest.param("nowhere", id="unknown"),
        pytest.param("alph", id="a-prefix-of-a-region"),
        pytest.param("alp.a", id="a-pattern-matching-a-region"),
    ],
)
def test_the_plan_refuses_an_unknown_region_and_writes_nothing(tmp_path, region):
    result, written = run_plan(tmp_path, region=region)
    assert result.returncode != 0
    assert written == ""
    assert f"unknown region '{region}'" in result.stderr


# build-maps.yml's extracts: the job that downloads all of a run's, one after another, and the step
# of a region's leg that keeps its own.


def fetching(tmp_path: Path, extract: str) -> str:
    return f"run maqs fetch --extract {extract} --cache {tmp_path}/extracts"


def run_downloads(
    tmp_path: Path, extracts: list[str], *, refused: str | None = None, times: int = 0
) -> tuple[subprocess.CompletedProcess[str], list[str], list[str]]:
    """Downloads `extracts` with a `maqs fetch` that fails for `refused` the first `times` times;
    returns the result, every command the step gave `uv` and the waits it asked for."""
    calls, waits = tmp_path / "calls", tmp_path / "waits"
    stubs = tmp_path / "stubs"
    stubs.mkdir(exist_ok=True)
    fails = fetching(tmp_path, refused) if refused else ""
    uv = f"""#!/bin/sh
echo "$*" >> "{calls}"
[ "$*" != "{fails}" ] || [ "$(grep -cxF -- "$*" "{calls}")" -gt {times} ]
"""
    for name, body in {"uv": uv, "sleep": f'#!/bin/sh\necho "$1" >> "{waits}"\n'}.items():
        (stubs / name).write_text(body, encoding="utf-8")
        (stubs / name).chmod(0o755)
    if refused:
        curl = (
            "-4 -sS -o /dev/null --max-time 20"
            " -A maqs-pipeline-ci (+https://github.com/lucavallin/maqs)"
            " -w over IPv4: HTTP %{http_code} from %{remote_ip}\\n"
            f" https://download.geofabrik.de/{refused}-latest.osm.pbf.md5"
        )
        stub(tmp_path, "curl", curl, 'echo "curl: (7) Connection refused" >&2; exit 7')
    (tmp_path / "pipeline").mkdir()
    env = environment(tmp_path, EXTRACTS=json.dumps(extracts), GITHUB_WORKSPACE=str(tmp_path))
    result = run_step(job_steps("build-maps.yml", "extract")["Download"], tmp_path, env, tmp_path)
    return (
        result,
        calls.read_text(encoding="utf-8").splitlines() if calls.exists() else [],
        waits.read_text(encoding="utf-8").split() if waits.exists() else [],
    )


@pytest.mark.parametrize(
    "extracts",
    [
        pytest.param([AUSTRIA], id="a-subset-run"),
        pytest.param([AUSTRIA, CROATIA, NORD_EST], id="several"),
    ],
)
def test_the_run_s_extracts_are_downloaded_once_each_in_order(tmp_path, extracts):
    result, calls, waits = run_downloads(tmp_path, extracts)
    assert result.returncode == 0, result.stderr
    assert calls == [fetching(tmp_path, extract) for extract in extracts]
    assert waits == []


def test_an_extract_that_fails_once_is_tried_again_after_a_short_pause(tmp_path):
    result, calls, waits = run_downloads(
        tmp_path, [AUSTRIA, CROATIA, NORD_EST], refused=CROATIA, times=1
    )
    assert result.returncode == 0, result.stderr
    tried = [AUSTRIA, CROATIA, CROATIA, NORD_EST]
    assert calls == [fetching(tmp_path, extract) for extract in tried]
    assert waits == ["20"]


def test_an_extract_that_fails_twice_ends_the_downloads_and_says_what_ipv4_answered(tmp_path):
    """Geofabrik goes on refusing a runner it has refused, so the job asks for nothing more. urllib
    reports the last address it tried, IPv6 on a runner that has none."""
    result, calls, waits = run_downloads(
        tmp_path, [AUSTRIA, CROATIA, NORD_EST], refused=CROATIA, times=2
    )
    assert result.returncode != 0
    assert calls == [fetching(tmp_path, extract) for extract in (AUSTRIA, CROATIA, CROATIA)]
    assert waits == ["20"]
    assert "curl: (7) Connection refused" in result.stderr
    assert CROATIA in result.stderr


@pytest.mark.parametrize(
    ("own", "missing"),
    [
        pytest.param([NORD_EST, AUSTRIA], None, id="its-own-of-several"),
        pytest.param([CROATIA], None, id="one"),
        pytest.param([], None, id="base-downloads-nothing"),
        pytest.param([NORD_EST, AUSTRIA], AUSTRIA, id="one-missing"),
    ],
)
def test_a_region_leg_keeps_its_own_extracts_and_deletes_the_others(tmp_path, own, missing):
    """The build gets the disk space the others took. For a missing one `maqs build` would ask
    Geofabrik, on every leg, so the leg stops."""

    def files(extracts: list[str]) -> set[str]:
        names = [f"{extract_name(extract)}-latest.osm.pbf" for extract in extracts]
        return {name + suffix for name in names for suffix in ("", ".md5")}

    arrived = [e for e in (NORD_EST, AUSTRIA, CROATIA) if own and e != missing]
    for name in files(arrived):
        (tmp_path / "extracts").mkdir(exist_ok=True)
        (tmp_path / "extracts" / name).write_text(name, encoding="utf-8")
    result = run_step(
        job_steps("build-maps.yml", "build")["Keep the region's extracts"],
        tmp_path,
        environment(tmp_path, EXTRACTS=json.dumps(own, indent=2)),
        tmp_path,
    )
    assert (result.returncode == 0) == (missing is None), result.stderr
    if missing:
        assert missing in result.stderr and "fresh run" in result.stderr
        return
    kept = {f.name: f.read_text(encoding="utf-8") for f in tmp_path.glob(".cache/geofabrik/*")}
    assert kept == {name: name for name in files(own)}
    assert not (tmp_path / "extracts").exists()


@pytest.mark.parametrize(
    ("job", "needed"),
    [
        pytest.param("extract", 9, id="extract"),
        pytest.param("build", 9, id="build"),
        pytest.param("release", 25, id="release"),
    ],
)
@pytest.mark.parametrize("short", [0, 1])
def test_a_job_says_how_much_disk_is_free_and_stops_below_its_need(tmp_path, job, needed, short):
    free = needed - short
    stub(tmp_path, "df", "-BG --output=avail /", f"printf ' Avail\\n  {free}G\\n'")
    step = job_steps("build-maps.yml", job)["Disk space"]
    result = run_step(step, tmp_path, environment(tmp_path), tmp_path)
    assert f"free: {free} GB" in result.stdout
    assert (result.returncode != 0) == bool(short)
    assert (f"less than {needed} GB" in result.stderr) == bool(short)


LAY_OUT, ARRIVED = "Lay out dist/", "Check that every region arrived"


@pytest.mark.parametrize(
    ("planned", "arrived", "published"),
    [
        pytest.param(["base"], ["base"], True, id="the-base-packs-alone"),
        pytest.param(["alpha", "base"], ["alpha", "base"], True, id="a-region-by-hand"),
        pytest.param(["alpha", "base"], ["base"], False, id="the-region-failed"),
        pytest.param(["alpha", "base"], ["alpha"], False, id="the-base-packs-failed"),
        pytest.param(["alpha", "base"], [], False, id="both-failed"),
        pytest.param(["new", "base"], ["base"], True, id="only-a-new-region-failed"),
    ],
)
def test_the_files_are_laid_out_however_many_artifacts_arrive(
    tmp_path, planned, arrived, published
):
    """actions/download-artifact unpacks a single artifact into `path` itself, several each into a
    folder of its name, and makes no folder for none."""
    for target in arrived:
        folder = tmp_path / "artifacts" / ("" if len(arrived) == 1 else f"dist-{target}")
        folder.mkdir(parents=True)
        report = json.dumps({"region": target})
        (folder / "build-report.json").write_text(report, encoding="utf-8")
        (folder / f"{target}.pmtiles").write_text(target, encoding="utf-8")
    steps = job_steps("build-maps.yml", "release")
    result = run_step(steps[LAY_OUT], tmp_path, environment(tmp_path), tmp_path)
    assert result.returncode == 0, result.stderr
    dist = tmp_path / "dist"
    files = {str(f.relative_to(dist)) for f in dist.rglob("*") if f.is_file()}
    assert files == {
        f"{t}/{name}" for t in arrived for name in ("build-report.json", f"{t}.pmtiles")
    }

    targets = [{"id": t, "extracts": [], "optional": t == "new"} for t in planned]
    summary = str(tmp_path / "summary")
    env = environment(tmp_path, TARGETS=json.dumps(targets), GITHUB_STEP_SUMMARY=summary)
    result = run_step(steps[ARRIVED], tmp_path, env, tmp_path)
    assert (result.returncode == 0) == published, result.stderr


@pytest.mark.parametrize(
    ("dist", "published", "named"),
    [
        pytest.param(["alpha", "beta", "base"], True, None, id="all-of-them"),
        pytest.param(["alpha", "base"], True, "beta is new", id="a-new-region-is-missing"),
        pytest.param(["beta", "base"], False, "alpha could not", id="another-one-is-missing"),
        pytest.param(["alpha", "beta"], False, "base could not", id="the-base-packs-are-missing"),
    ],
)
def test_only_a_new_region_may_be_missing_from_a_release(tmp_path, dist, published, named):
    for target in dist:
        (tmp_path / "dist" / target).mkdir(parents=True)
    ids = {"alpha": False, "beta": True, "base": False}
    targets = [{"id": i, "extracts": [], "optional": optional} for i, optional in ids.items()]
    summary = tmp_path / "summary"
    summary.touch()
    env = environment(tmp_path, TARGETS=json.dumps(targets), GITHUB_STEP_SUMMARY=str(summary))
    result = run_step(job_steps("build-maps.yml", "release")[ARRIVED], tmp_path, env, tmp_path)
    assert (result.returncode == 0) == published, result.stderr
    assert (named or "") in result.stderr and ("::error::" in result.stderr) == bool(named)
    assert ("beta could not be built" in summary.read_text(encoding="utf-8")) == (
        named == "beta is new"
    )


@pytest.mark.parametrize(
    ("planned", "chosen", "saved", "previous"),
    [
        pytest.param("data-2026-11", "data-2026-11", True, "the release's", id="the-month-s-own"),
        pytest.param("data-2026-10", "data-2026-10", True, "the release's", id="a-new-month"),
        pytest.param("data-2026-10", "data-2026-11", True, "the release's", id="published-since"),
        pytest.param("data-2026-11", "data-2026-10", True, "the plan's", id="the-month-lost-it"),
        pytest.param("data-2026-11", "data-2026-10", False, None, id="lost-and-no-copy"),
        pytest.param("", "data-2026-10", False, "the release's", id="lost-before-the-plan"),
        pytest.param("", "none", False, "", id="first-release"),
    ],
)
def test_the_release_never_falls_back_to_the_month_before(
    tmp_path, planned, chosen, saved, previous
):
    """The month lost its manifest when a run died in its last upload. Taken from the month before,
    the regions this run didn't build would come back with older files, as an update."""
    root = tmp_path / "repo"
    (root / "pipeline").mkdir(parents=True)
    if saved:
        (root / "planned").mkdir()
        plan = json.dumps({"release": planned, "from": "the plan's"})
        (root / "planned" / "manifest.json").write_text(plan, encoding="utf-8")
    stub(
        tmp_path,
        "uv",
        f"run maqs previous-manifest --releases {root}/releases.json --release data-2026-11",
        f"echo {chosen}",
    )
    body = shlex.quote(json.dumps({"release": chosen, "from": "the release's"}))
    gh = tmp_path / "stubs" / "gh"
    gh.write_text(
        f"""#!/bin/sh
case "$*" in
  "api repos/owner/maqs/releases --paginate") echo '[]' ;;
  "release download {chosen} "*) printf '%s' {body} > ../previous/manifest.json ;;
  *) echo "unexpected call: gh $*" >&2; exit 2 ;;
esac
""",
        encoding="utf-8",
    )
    gh.chmod(0o755)
    env = environment(
        tmp_path,
        GITHUB_WORKSPACE=str(root),
        GH_TOKEN="token",
        GH_REPO="owner/maqs",
        RELEASE="data-2026-11",
        PLANNED=planned,
    )
    step = job_steps("build-maps.yml", "release")["Fetch the latest published manifest"]
    result = run_step(step, root, env, tmp_path)
    if previous is None:
        assert result.returncode != 0 and "::error::data-2026-11 lost" in result.stderr
        return
    assert result.returncode == 0, result.stderr
    found = root / "previous" / "manifest.json"
    assert (json.loads(found.read_text(encoding="utf-8"))["from"] if previous else "") == previous


# build-maps.yml's upload: the step that compares the run's files with the ones on the release and
# the step that uploads. A stub `gh` answers the two reads with `live` and logs every write, and the
# comparison is maqs's own.

RELEASE = "data-2026-11"
COMPARE, UPLOAD = "Compare with the files on the release", "Upload the assets, then the manifest"


def run_upload(
    tmp_path: Path, doc: dict, pages: str
) -> tuple[subprocess.CompletedProcess[str], list[str]]:
    """Runs both steps on a dist holding every file of `doc`, with a `gh api` that runs `pages`;
    returns the last step run and the writes gh was asked for. Stops at a step that fails, as a job
    does."""
    root = tmp_path / "repo"
    (root / "pipeline").mkdir(parents=True)
    (root / "dist" / "manifest.json").write_text(json.dumps(doc), encoding="utf-8")
    maqs = shlex.quote(str(Path(sys.executable).with_name("maqs")))
    args = f"--dist {root}/dist --manifest {root}/dist/manifest.json --live {root}/live.json"
    stub(tmp_path, "uv", f"run maqs release-uploads {args}", f'shift 2; exec {maqs} "$@"')
    log = tmp_path / "gh-writes"
    log.touch()
    gh = tmp_path / "stubs" / "gh"
    gh.write_text(
        f"""#!/bin/sh
case "$*" in
  "release view {RELEASE} --json databaseId --jq .databaseId") echo 42 ;;
  "api repos/owner/maqs/releases/42/assets?per_page=100 --paginate") {pages} ;;
  "release upload {RELEASE} --clobber") echo "requires at least 2 arg(s)" >&2; exit 1 ;;
  "release upload {RELEASE} "*|"release edit {RELEASE} "*) echo "$*" >> {shlex.quote(str(log))} ;;
  *) echo "unexpected call: gh $*" >&2; exit 2 ;;
esac
""",
        encoding="utf-8",
    )
    gh.chmod(0o755)
    env = environment(
        tmp_path,
        GITHUB_WORKSPACE=str(root),
        GH_TOKEN="token",
        GH_REPO="owner/maqs",
        RELEASE=RELEASE,
    )
    steps = job_steps("build-maps.yml", "release")
    for name in (COMPARE, UPLOAD):
        result = run_step(steps[name], root, env, tmp_path)
        if result.returncode != 0:
            break
    return result, log.read_text(encoding="utf-8").splitlines()


MANIFEST_LAST = [
    f"release upload {RELEASE} dist/manifest.json --clobber",
    f"release edit {RELEASE} --latest --notes-file notes.md",
]


@pytest.fixture
def built(tmp_path):
    """A manifest whose files are all in the dist of run_upload, and each file's entry by path."""
    doc = json.loads(json.dumps(MANIFEST))
    write_assets(tmp_path / "repo" / "dist", doc)
    entries = {
        f"{region['id']}/{e['file']}": e
        for region in doc["regions"]
        for layer in region["layers"].values()
        for e in layer
    }
    entries |= {f"base/{e['file']}": e for p in doc["base"] for e in p["layers"]["basemap"]}
    return doc, entries


def test_a_new_release_gets_every_file_in_one_upload_then_its_manifest(tmp_path, built):
    doc, entries = built
    result, writes = run_upload(tmp_path, doc, "echo '[]'")
    assert result.returncode == 0, result.stderr
    files = " ".join(f"dist/{path}" for path in entries)
    assert writes == [f"release upload {RELEASE} {files} --clobber", *MANIFEST_LAST]


def test_a_second_run_uploads_new_files_then_changed_ones_then_the_manifest(tmp_path, built):
    """The release's files come on two pages; the first of the run's files changed, the second is
    not there yet and the others are the same."""
    doc, entries = built
    changed, new, *same = entries
    live = [live_asset(entries[changed], digest=f"sha256:{'0' * 64}")]
    live += [live_asset(entries[path]) for path in same]
    pages = [json.dumps(live[:2]), json.dumps([*live[2:], {"name": "manifest.json"}])]
    result, writes = run_upload(tmp_path, doc, f"printf '%s' {' '.join(map(shlex.quote, pages))}")
    assert result.returncode == 0, result.stderr
    assert writes == [
        f"release upload {RELEASE} dist/{new} --clobber",
        f"release upload {RELEASE} dist/{changed} --clobber",
        *MANIFEST_LAST,
    ]


def test_a_run_whose_files_are_all_there_uploads_only_the_manifest(tmp_path, built):
    doc, entries = built
    live = json.dumps([live_asset(e) for e in entries.values()])
    result, writes = run_upload(tmp_path, doc, f"echo {shlex.quote(live)}")
    assert result.returncode == 0, result.stderr
    assert writes == MANIFEST_LAST


@pytest.mark.parametrize(
    "pages",
    [
        pytest.param("echo 'HTTP 502' >&2; exit 1", id="gh-fails"),
        pytest.param("echo '[]'; exit 1", id="gh-fails-after-the-first-page"),
        pytest.param("echo '{}'", id="no-asset-list"),
    ],
)
def test_nothing_is_uploaded_when_the_release_s_files_cannot_be_read(tmp_path, built, pages):
    result, writes = run_upload(tmp_path, built[0], pages)
    assert result.returncode != 0
    assert writes == []


# pipeline.yml's smoke job: the cache key for the nord-est extract. The stub `curl` answers the md5
# request or fails as it did when Geofabrik refused the runner (2026-12-03); the stub `gh` prints
# the keys `gh cache list` would, newest first.

CHECKSUM = job_steps("pipeline.yml", "smoke")["Geofabrik extract checksum"]
CURL_MD5 = (
    "-fsSL --retry 8 --retry-all-errors --retry-max-time 300 --connect-timeout 20"
    " -A maqs-pipeline-ci (+https://github.com/lucavallin/maqs)"
    " https://download.geofabrik.de/europe/italy/nord-est-latest.osm.pbf.md5"
)
REFUSED = 'echo "curl: (7) Failed to connect to download.geofabrik.de port 443" >&2; exit 7'
GH_CACHES = (
    "cache list --key geofabrik-nord-est- --ref refs/heads/main --sort created_at --order desc"
    " --limit 100 --json key --jq .[].key"
)
TODAY, YESTERDAY = "d5250b5a182a22d467715f63c7a690d8", "a6018cf188e55aa46da55163e3d7baa2"


def run_checksum(
    tmp_path: Path, *, curl: str, gh: str
) -> tuple[subprocess.CompletedProcess[str], str]:
    """Runs the checksum step with `curl` and `gh` as the stubs' bodies and returns the result and
    what it wrote to GITHUB_OUTPUT."""
    stub(tmp_path, "curl", CURL_MD5, curl)
    stub(tmp_path, "gh", GH_CACHES, gh)
    github_output = tmp_path / "github_output"
    github_output.touch()
    env = environment(
        tmp_path, GITHUB_OUTPUT=str(github_output), GH_TOKEN="token", GH_REPO="owner/repo"
    )
    result = run_step(CHECKSUM, tmp_path, env, tmp_path)
    return result, github_output.read_text(encoding="utf-8")


def test_the_smoke_cache_is_keyed_on_the_published_md5(tmp_path):
    result, written = run_checksum(
        tmp_path,
        curl=f'echo "{TODAY}  nord-est-latest.osm.pbf"',
        gh='echo "gh must not be called while Geofabrik answers" >&2; exit 1',
    )
    assert result.returncode == 0, result.stderr
    assert outputs(written) == {"key": f"geofabrik-nord-est-{TODAY}"}
    assert "::warning::" not in result.stdout


def test_the_smoke_job_falls_back_to_the_newest_nord_est_cache_when_geofabrik_refuses(tmp_path):
    """The first key of the right shape in gh's newest-first list, with a warning that says so."""
    keys = [f"geofabrik-nord-est-{TODAY}-partial", f"geofabrik-nord-est-{YESTERDAY}"]
    result, written = run_checksum(
        tmp_path, curl=REFUSED, gh=f"printf '%s\\n' {' '.join(keys)} geofabrik-nord-est-{TODAY}"
    )
    assert result.returncode == 0, result.stderr
    assert outputs(written) == {"key": f"geofabrik-nord-est-{YESTERDAY}"}
    assert "::warning::Geofabrik is unreachable" in result.stdout
    assert f"geofabrik-nord-est-{YESTERDAY}" in result.stdout


@pytest.mark.parametrize(
    "gh",
    [
        pytest.param("true", id="no-cache"),
        pytest.param(f"echo geofabrik-nord-est-{TODAY}-partial", id="no-key-of-the-right-shape"),
        pytest.param('echo "HTTP 403: Resource not accessible" >&2; exit 1', id="gh-fails"),
    ],
)
def test_the_smoke_job_fails_when_geofabrik_refuses_and_nothing_is_cached(tmp_path, gh):
    result, written = run_checksum(tmp_path, curl=REFUSED, gh=gh)
    assert result.returncode != 0
    assert written == ""
    assert "no cached nord-est extract" in result.stderr


# swift.yml's guards, over a throwaway git tree of the package's shape. The patterns the MapLibre
# and MV guards share with the edit guard are compared by
# test_guard_and_swift_workflow_share_their_patterns. The spellings they miss (`@_spi(X) import`,
# `@MainActor public`, `open class`) are a known gap and have no case here.

GUARDS = job_steps("swift.yml", "guards")
MAPLIBRE = "MapLibre is imported only by MaqsUI's map layer and its test target"
MV = "SwiftUI code is MV, with no ViewModels or Combine-era observation"
REQUIRED_REASON = "No required-reason API in the package's sources"
SCAN = "The edit guard's checks hold for the whole tree"
SOURCES_JSON = "Bundled sources.json matches config/sources.json"
VERSION = "MaqsTerrain and MaqsCore carry the same version"
FIXTURES = "Fixtures stay under the cap"
BINARY = "No binary data outside the fixtures and the bundled glyphs"
MAPLIBRE_PIN = "The demo pins MapLibre to the root's version and revision"
SHELLCHECK = "Shell scripts pass shellcheck"
# These two run the pipeline's golden tests on the real tree, as pipeline.yml's unit job does, so
# they are not run over the throwaway tree; test_workflows.py pins their run lines.
PIPELINE_STEPS = {
    "Install the pipeline's dependencies",
    "The pipeline's golden tests pass against the committed fixtures",
}
assert GUARDS.keys() >= PIPELINE_STEPS, sorted(PIPELINE_STEPS - GUARDS.keys())
DEMO_RESOLVED = (
    "Examples/MaqsDemo/MaqsDemo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
)
MAPLIBRE_REVISION = "13e41ab3d77ff5113e7e5d4ee87803b1f81f5683"


def version_file(name: str, version: str) -> str:
    return f'enum {name} {{\n    static let string = "{version}"\n}}\n'


def resolved_file(*pins: tuple[str, str, str]) -> str:
    """A Package.resolved holding `pins`, each an (identity, version, revision)."""
    entries = [
        {
            "identity": identity,
            "kind": "remoteSourceControl",
            "location": f"https://github.com/maplibre/{identity}",
            "state": {"revision": revision, "version": version},
        }
        for identity, version, revision in pins
    ]
    return json.dumps({"originHash": "0" * 64, "pins": entries, "version": 3}, indent=2) + "\n"


MAPLIBRE_PINNED = resolved_file(("maplibre-gl-native-distribution", "6.31.0", MAPLIBRE_REVISION))


# Passes every guard: MapLibre only in MaqsUI's map layer and MaqsUITests, @Observable models,
# equal versions and sources.json copies, a small fixture, a binary glyph whose bytes spell a
# required-reason call (the grep's -I skips it), one MapLibre pin in both Package.resolved files
# and shell scripts shellcheck passes.
CLEAN_TREE: dict[str, str | bytes] = {
    ".claude/hooks/guard-edit.py": (REPO / ".claude" / "hooks" / "guard-edit.py").read_text(
        encoding="utf-8"
    ),
    "Package.resolved": MAPLIBRE_PINNED,
    DEMO_RESOLVED: MAPLIBRE_PINNED,
    "pipeline/bootstrap.sh": '#!/usr/bin/env bash\nset -euo pipefail\necho "tools: $#"\n',
    "scripts/update-fixtures.sh": '#!/usr/bin/env bash\nset -euo pipefail\ncd "$(dirname "$0")"\n',
    "config/sources.json": '{"version": 1}\n',
    "Sources/MaqsCore/Resources/sources.json": '{"version": 1}\n',
    "Sources/MaqsCore/MaqsVersion.swift": version_file("MaqsVersion", "0.1.0"),
    "Sources/MaqsTerrain/TerrainVersion.swift": version_file("TerrainVersion", "0.1.0"),
    "Sources/MaqsPMTiles/Reader.swift": "let end = lseek(descriptor, 0, SEEK_END)\n",
    "Sources/MaqsUI/MaqsState.swift": "import SwiftUI\n\n@Observable final class MaqsState {}\n",
    "Sources/MaqsUI/Map/MaqsMapView.swift": (
        "import MapLibre\nimport SwiftUI\n\nstruct MaqsMapView {\n    let view: MLNMapView\n}\n"
    ),
    "Sources/MaqsUI/MapAssets/glyphs/noto_sans_regular/0-255.pbf": b"\x0a\x04stat(\x00\x1a",
    "Tests/MaqsUITests/MapLoadingTests.swift": "import MapLibre\nimport Testing\n",
    "Tests/MaqsTestSupport/Fixtures/test/test-basemap.v1.pmtiles": b"PMTiles\x03\x00",
    "Examples/MaqsDemo/DemoModel.swift": "@Observable final class DemoModel {}\n",
}
OUTSIDE_UI = "import MapLibre outside Sources/MaqsUI and Tests/MaqsUITests"
INSIDE_UI = "inside MaqsUI only the map view layer under Map/ imports MapLibre"
NOT_MV = "a ViewModel or Combine-era observation"
REQUIRED = "a required-reason API in Sources"
GENERATED = "generated data outside Tests/MaqsTestSupport/Fixtures and the bundled glyphs"
OVER_THE_CAP = b"\xff" * (8 * 1024 * 1024 + 64 * 1024)  # du -sk reports more than 8192


def tree(tmp_path: Path, changes: dict[str, str | bytes]) -> Path:
    """The clean tree with `changes` on top, every file added to a new git index."""
    root = tmp_path / "repo"
    for rel, content in {**CLEAN_TREE, **changes}.items():
        path = root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(content, bytes):
            path.write_bytes(content)
        else:
            path.write_text(content, encoding="utf-8")
    for argv in (["git", "init", "-q"], ["git", "add", "-A"]):
        subprocess.run(
            argv, cwd=root, env=environment(tmp_path), capture_output=True, check=True, timeout=60
        )
    return root


@pytest.mark.parametrize(
    "name", [name for name, step in GUARDS.items() if "run" in step and name not in PIPELINE_STEPS]
)
def test_every_guard_passes_on_a_clean_tree(tmp_path, name):
    result = run_step(GUARDS[name], tree(tmp_path, {}), environment(tmp_path), tmp_path)
    assert result.returncode == 0, result.stdout + result.stderr


@pytest.mark.parametrize(
    ("name", "changes", "message"),
    [
        pytest.param(
            MAPLIBRE,
            {"Sources/MaqsCore/Leak.swift": "import MapLibre\n"},
            OUTSIDE_UI,
            id="maplibre-in-a-library",
        ),
        pytest.param(
            MAPLIBRE,
            {"Tests/MaqsCoreTests/LeakTests.swift": "@preconcurrency import MapLibre\n"},
            OUTSIDE_UI,
            id="maplibre-in-another-test-target",
        ),
        pytest.param(
            MAPLIBRE,
            {"Examples/MaqsDemo/MapScreen.swift": "public import MapLibre\n"},
            OUTSIDE_UI,
            id="maplibre-in-the-demo",
        ),
        pytest.param(
            MAPLIBRE,
            {"Sources/MaqsTerrain/Leak.swift": "import class MapLibre.MLNMapView\n"},
            OUTSIDE_UI,
            id="maplibre-by-import-kind",
        ),
        pytest.param(
            MAPLIBRE,
            {"Sources/MaqsUI/Style/StyleBuilder.swift": "import MapLibre\n"},
            INSIDE_UI,
            id="maplibre-in-maqsui-style",
        ),
        pytest.param(
            MAPLIBRE,
            {"Sources/MaqsUI/Map/MaqsMap.swift": "import MapLibre\n"},
            INSIDE_UI,
            id="maplibre-in-the-map-model",
        ),
        pytest.param(
            MAPLIBRE,
            {"Sources/MaqsUI/MaqsState.swift": "internal import MapLibre\n"},
            INSIDE_UI,
            id="maplibre-at-maqsui-top-level",
        ),
        pytest.param(
            MAPLIBRE,
            {
                "Sources/MaqsUI/Map/MaqsMapView.swift": (
                    "import MapLibre\n\npublic struct MaqsMapView {\n"
                    "    public let view: MLNMapView\n}\n"
                )
            },
            "a public MaqsUI declaration names a MapLibre type",
            id="a-public-maplibre-type",
        ),
        pytest.param(
            MV,
            {"Sources/MaqsUI/Model.swift": "final class Model: ObservableObject {}\n"},
            NOT_MV,
            id="observable-object-in-sources",
        ),
        pytest.param(
            MV,
            {"Tests/MaqsUITests/StateTests.swift": "@Published var count = 0\n"},
            NOT_MV,
            id="published-in-tests",
        ),
        pytest.param(
            MV,
            {"Examples/MaqsDemo/Root.swift": "let root = Root().environmentObject(model)\n"},
            NOT_MV,
            id="environment-object-in-the-demo",
        ),
        pytest.param(
            MV,
            {"Sources/MaqsCore/Catalog.swift": "struct CatalogViewModel {}\n"},
            NOT_MV,
            id="a-viewmodel-type",
        ),
        pytest.param(
            MV,
            {"Examples/MaqsDemo/MapVM.swift": "struct MapScreen {}\n"},
            "a Swift file named like a ViewModel",
            id="a-file-named-like-a-viewmodel",
        ),
        pytest.param(
            REQUIRED_REASON,
            {"Sources/MaqsPMTiles/Size.swift": "guard fstat(descriptor, &status) == 0 else {}\n"},
            REQUIRED,
            id="fstat-in-swift",
        ),
        pytest.param(
            REQUIRED_REASON,
            {"Sources/CShim/shim.c": "int found = stat(path, &info);\n"},
            REQUIRED,
            id="stat-in-c",
        ),
        pytest.param(
            REQUIRED_REASON,
            {"Sources/MaqsCore/Settings.swift": "let on = UserDefaults.standard.bool(forKey: k)\n"},
            REQUIRED,
            id="user-defaults",
        ),
        pytest.param(
            SCAN,
            {"Sources/MaqsCore/Load.swift": "let data = try! Data(contentsOf: url)\n"},
            "Sources/MaqsCore/Load.swift: S07",
            id="the-scan-finds-a-blocked-pattern",
        ),
        pytest.param(
            SOURCES_JSON,
            {"Sources/MaqsCore/Resources/sources.json": '{"version": 2}\n'},
            "differ",
            id="the-sources-json-copies-differ",
        ),
        pytest.param(
            VERSION,
            {"Sources/MaqsTerrain/TerrainVersion.swift": version_file("TerrainVersion", "0.2.0")},
            "MaqsVersion.string is '0.1.0' and TerrainVersion.string is '0.2.0'",
            id="the-versions-differ",
        ),
        pytest.param(
            VERSION,
            {"Sources/MaqsCore/MaqsVersion.swift": "enum MaqsVersion {}\n"},
            "MaqsVersion.string is '' and TerrainVersion.string is '0.1.0'",
            id="a-version-is-missing",
        ),
        pytest.param(
            FIXTURES,
            {"Tests/MaqsTestSupport/Fixtures/test/big.pmtiles": OVER_THE_CAP},
            "fixtures: ",
            id="fixtures-over-8-mib",
        ),
        pytest.param(
            FIXTURES,
            {"Tests/MaqsTestSupport/Fixtures/test/big.pmtiles": OVER_THE_CAP},
            "over the 8192 KB cap (ADR 0014): shrink the test region and rerun "
            "scripts/update-fixtures.sh",
            id="fixtures-over-8-mib-say-what-to-do",
        ),
        pytest.param(
            BINARY,
            {"Examples/MaqsDemo/Resources/veneto.pmtiles": b"PMTiles\x03\x00"},
            GENERATED,
            id="a-pmtiles-outside-the-fixtures",
        ),
        pytest.param(
            BINARY,
            {"Sources/MaqsUI/MapAssets/tiles/0.pbf": b"\x1a\x00"},
            GENERATED,
            id="a-pbf-outside-the-glyphs",
        ),
        pytest.param(
            MAPLIBRE_PIN,
            {DEMO_RESOLVED: resolved_file(("maplibre-gl-native-distribution", "6.31.0", "0" * 40))},
            f"MapLibre is 6.31.0 {MAPLIBRE_REVISION} in Package.resolved but 6.31.0 {'0' * 40}",
            id="the-demo-pins-another-revision",
        ),
        pytest.param(
            MAPLIBRE_PIN,
            {"Package.resolved": resolved_file(("other-package", "1.0.0", MAPLIBRE_REVISION))},
            "Package.resolved has no maplibre-gl-native-distribution pin",
            id="the-root-has-no-maplibre-pin",
        ),
        pytest.param(
            SHELLCHECK,
            {"scripts/update-data-golden.sh": "#!/usr/bin/env bash\ncd $1\n"},
            "SC2086",
            id="an-unquoted-expansion-in-a-script",
        ),
    ],
)
def test_a_guard_fails_on_its_violation(tmp_path, name, changes, message):
    result = run_step(GUARDS[name], tree(tmp_path, changes), environment(tmp_path), tmp_path)
    assert result.returncode != 0
    assert message in result.stdout + result.stderr


def failing_grep(tmp_path: Path) -> None:
    """A `grep` ahead of the real one that counts its calls in tmp_path/calls and exits 2, as grep
    does on an error, on call number $FAIL_AT; every other call runs the real grep."""
    real = shutil.which("grep")
    assert real
    path = tmp_path / "stubs" / "grep"
    path.parent.mkdir(exist_ok=True)
    calls = shlex.quote(str(tmp_path / "calls"))
    path.write_text(
        f'#!/bin/sh\nn=$(( $(cat {calls} 2>/dev/null || echo 0) + 1 ))\necho "$n" > {calls}\n'
        f'[ "$n" -eq "$FAIL_AT" ] && {{ echo "grep: error on call $n" >&2; exit 2; }}\n'
        f'exec {shlex.quote(real)} "$@"\n',
        encoding="utf-8",
    )
    path.chmod(0o755)


@pytest.mark.parametrize("name", [MAPLIBRE, MV, REQUIRED_REASON, BINARY])
def test_a_grep_guard_fails_when_any_of_its_greps_fails(tmp_path, name):
    """grep exits 2 on an error such as a bad pattern; a guard that read that as "no match" would
    pass while checking nothing. The clean run counts the step's greps, then each fails in turn."""
    root = tree(tmp_path, {})
    failing_grep(tmp_path)
    clean = run_step(GUARDS[name], root, environment(tmp_path, FAIL_AT="0"), tmp_path)
    assert clean.returncode == 0, clean.stdout + clean.stderr
    greps = int((tmp_path / "calls").read_text(encoding="utf-8"))
    assert greps >= 1
    for call in range(1, greps + 1):
        (tmp_path / "calls").unlink()
        result = run_step(GUARDS[name], root, environment(tmp_path, FAIL_AT=str(call)), tmp_path)
        assert result.returncode != 0, f"grep call {call} of {greps} failed and the step passed"
        assert f"grep: error on call {call}" in result.stderr


@pytest.mark.parametrize("name", [MV, BINARY])
def test_a_guard_fails_when_git_cannot_list_the_files(tmp_path, name):
    root = tree(tmp_path, {})
    stub(tmp_path, "git", "ls-files", 'echo "fatal: not a git repository" >&2; exit 128')
    result = run_step(GUARDS[name], root, environment(tmp_path), tmp_path)
    assert result.returncode != 0
    assert "fatal: not a git repository" in result.stderr


# The `changes` job of each gated workflow: scripts/ci-changes.sh over a throwaway git history,
# run by the step's own body with BASE and GITHUB_SHA as a push or a pull request sets them. The
# script is the repository's; test_workflows.py checks the answers for single paths with --files.

CHANGES_STEP = "Which workflows does the change concern?"
ALL_TRUE = {"pipeline": "true", "swift": "true", "claude": "true"}


def git(root: Path, tmp_path: Path, *argv: str) -> str:
    result = subprocess.run(
        ["git", "-c", "user.name=ci", "-c", "user.email=ci@example.invalid", *argv],
        cwd=root,
        env=environment(tmp_path),
        capture_output=True,
        text=True,
        encoding="utf-8",
        timeout=60,
        check=True,
    )
    return result.stdout.strip()


def history(tmp_path: Path, *commits: dict[str, str | None]) -> tuple[Path, list[str]]:
    """A repository holding scripts/ci-changes.sh, then one commit per mapping of path to content
    (None deletes the path); returns its root and every commit's SHA, the first one included."""
    root = tmp_path / "repo"
    script = root / "scripts" / "ci-changes.sh"
    script.parent.mkdir(parents=True)
    shutil.copy(REPO / "scripts" / "ci-changes.sh", script)
    git(root, tmp_path, "init", "-q")
    shas = []
    for files in ({}, *commits):
        for rel, content in files.items():
            if content is None:
                (root / rel).unlink()
            else:
                (root / rel).parent.mkdir(parents=True, exist_ok=True)
                (root / rel).write_text(content, encoding="utf-8")
        git(root, tmp_path, "add", "-A")
        git(root, tmp_path, "commit", "-q", "--allow-empty", "-m", f"commit {len(shas)}")
        shas.append(git(root, tmp_path, "rev-parse", "HEAD"))
    return root, shas


def run_changes(
    tmp_path: Path, workflow: str, root: Path, base: str, head: str
) -> tuple[subprocess.CompletedProcess[str], dict[str, str]]:
    step = job_steps(workflow, "changes")[CHANGES_STEP]
    github_output = tmp_path / "github_output"
    github_output.write_text("", encoding="utf-8")
    env = environment(tmp_path, BASE=base, GITHUB_SHA=head, GITHUB_OUTPUT=str(github_output))
    result = run_step(step, root, env, tmp_path)
    return result, outputs(github_output.read_text(encoding="utf-8"))


@pytest.mark.parametrize("workflow", ["pipeline.yml", "swift.yml", "claude-config.yml"])
def test_the_changes_step_answers_for_the_commits_between_base_and_head(tmp_path, workflow):
    root, shas = history(
        tmp_path,
        {"docs/architecture.md": "docs\n"},
        {"Sources/MaqsCore/MaqsVersion.swift": "enum MaqsVersion {}\n"},
        {"CLAUDE.md": "# CLAUDE.md\n", "pipeline/src/maqs/cli.py": "x = 1\n"},
    )
    expected = {
        (0, 1): {"pipeline": "false", "swift": "false", "claude": "false"},
        (1, 2): {"pipeline": "false", "swift": "true", "claude": "false"},
        (2, 3): {"pipeline": "true", "swift": "false", "claude": "true"},
        (0, 3): {"pipeline": "true", "swift": "true", "claude": "true"},
    }
    for (base, head), answer in expected.items():
        result, written = run_changes(tmp_path, workflow, root, shas[base], shas[head])
        assert result.returncode == 0, result.stderr
        assert written == answer, (base, head)
        assert result.stdout.splitlines() == [f"{k}={v}" for k, v in answer.items()]


def test_the_changes_step_sees_a_moved_file_at_its_old_path(tmp_path):
    # A file moved out of pipeline/ changes what pipeline.yml tests, as a deletion would.
    root, shas = history(
        tmp_path,
        {"pipeline/src/maqs/old.py": "x = 1\n"},
        {"pipeline/src/maqs/old.py": None, "docs/old.py": "x = 1\n"},
    )
    assert git(root, tmp_path, "diff", "--name-only", "-M", shas[1], shas[2]) == "docs/old.py"
    result, written = run_changes(tmp_path, "pipeline.yml", root, shas[1], shas[2])
    assert result.returncode == 0, result.stderr
    assert written["pipeline"] == "true"


@pytest.mark.parametrize(
    ("base", "head"),
    [
        pytest.param("", "HEAD", id="no-base"),  # a dispatch
        pytest.param("0" * 40, "HEAD", id="zero-base"),  # a branch's first push
        pytest.param("f" * 40, "HEAD", id="unreachable-base"),  # a force-pushed old tip
        pytest.param("HEAD~1", "f" * 40, id="failed-diff"),
    ],
)
def test_the_changes_step_runs_everything_when_it_cannot_tell(tmp_path, base, head):
    """No base, an unreachable base or a failed diff answers true for every workflow: the script
    fails towards running the checks, never towards skipping them."""
    root, _ = history(tmp_path, {"docs/architecture.md": "docs\n"})
    result, written = run_changes(tmp_path, "pipeline.yml", root, base, head)
    assert result.returncode == 0, result.stderr
    assert written == ALL_TRUE
