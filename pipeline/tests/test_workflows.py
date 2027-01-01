"""Shape assertions on the workflows: pinned actions, least privilege, no cancellation, locked uv
syncs, which jobs a change starts (scripts/ci-changes.sh) and the checks main's ruleset requires;
and on what CI installs beside them: the gate tools' pins and Dependabot's updates."""

import json
import re
import subprocess
import tomllib
from pathlib import Path

import pytest
import yaml

REPO = Path(__file__).resolve().parents[2]
WORKFLOWS = REPO / ".github" / "workflows"
# Every workflow on disk, so one added later is checked without editing a list. An empty glob would
# turn each test parametrized over it into a skip, so it fails collection instead.
ALL_WORKFLOWS = sorted(p.name for p in WORKFLOWS.glob("*.y*ml"))
assert ALL_WORKFLOWS, f"no workflow files in {WORKFLOWS}"
EVENTS = ("push", "pull_request")
CI_CHANGES = REPO / "scripts" / "ci-changes.sh"
# The workflows that run on every push and pull request, and the ci-changes.sh answer their jobs
# wait for. pipeline.yml's secret scan is the one job that runs whatever the answer.
GATED = {"pipeline.yml": "pipeline", "swift.yml": "swift", "claude-config.yml": "claude"}
UNGATED_JOBS = {"pipeline.yml": {"changes", "secrets"}}


def load(name: str) -> dict:
    return yaml.safe_load((WORKFLOWS / name).read_text(encoding="utf-8"))


def triggers(doc: dict) -> dict | list | str:
    """The workflow's `on` value; PyYAML reads the bare key `on` as the boolean True."""
    return doc[True] if True in doc else doc["on"]


def steps(doc: dict) -> list[dict]:
    """Every step of every job; a job that calls a reusable workflow has none."""
    return [step for job in doc["jobs"].values() for step in job.get("steps", [])]


@pytest.mark.parametrize("name", ALL_WORKFLOWS)
def test_every_action_is_pinned(name):
    """Every action, GitHub's own `actions/*` included, is pinned to a full commit SHA with its
    version in a comment on the same line: the repository refuses an action pinned any other way,
    and Dependabot moves the SHA and the comment together."""
    doc = load(name)
    uses = [s["uses"] for s in steps(doc) if "uses" in s]
    uses += [job["uses"] for job in doc["jobs"].values() if "uses" in job]
    assert uses, name
    lines = (WORKFLOWS / name).read_text(encoding="utf-8").splitlines()
    for ref in uses:
        assert re.fullmatch(r"[\w.-]+/[\w.-]+(/[\w.-]+)*@[0-9a-f]{40}", ref), ref
        on_lines = [ln for ln in lines if re.search(rf"\buses:\s*{re.escape(ref)}(\s|$)", ln)]
        assert on_lines, ref
        for line in on_lines:
            assert re.search(r"#\s*v\d", line), line


def test_gh_token_is_scoped_to_the_steps_that_call_gh():
    doc = load("build-maps.yml")
    assert "GH_TOKEN" not in doc.get("env", {})
    for job in doc["jobs"].values():
        assert "GH_TOKEN" not in job.get("env", {})
        for step in job["steps"]:
            calls_gh = re.search(r"\bgh\s", step.get("run", ""))
            assert bool(calls_gh) == ("GH_TOKEN" in step.get("env", {})), step.get("name")


# The jobs that declare their own permissions, and exactly what each gets; every other job keeps
# the workflow's `contents: read`, so a grant added anywhere else fails until it is listed here.
JOB_PERMISSIONS = {
    ("build-maps.yml", "release"): {"contents": "write"},  # gh release create, upload, edit
    ("pipeline.yml", "smoke"): {"contents": "read", "actions": "read"},  # gh cache list
}


@pytest.mark.parametrize("name", ALL_WORKFLOWS)
def test_token_is_read_only_unless_a_job_needs_more(name):
    doc = load(name)
    assert doc["permissions"] == {"contents": "read"}
    granted = {
        job: spec["permissions"] for job, spec in doc["jobs"].items() if "permissions" in spec
    }
    expected = {
        job: perms for (workflow, job), perms in JOB_PERMISSIONS.items() if workflow == name
    }
    assert granted == expected


@pytest.mark.parametrize("name", ALL_WORKFLOWS)
def test_no_workflow_runs_on_a_privileged_trigger(name):
    # Both run in the base repository's context, with its secrets and a token that can write, for
    # events a fork can start.
    on = triggers(load(name))
    events = {on} if isinstance(on, str) else set(on)
    assert not events & {"pull_request_target", "workflow_run"}


def test_build_maps_never_cancels_and_publishes_only_when_the_plan_says_so():
    doc = load("build-maps.yml")
    assert doc["concurrency"] == {"group": "build-maps", "cancel-in-progress": False}
    on = triggers(doc)
    assert "schedule" in on and "workflow_dispatch" in on
    release = doc["jobs"]["release"]
    assert "needs.prepare.outputs.publish == 'true'" in release["if"]
    assert set(release["needs"]) == {"prepare", "build"}
    run_text = "\n".join(s.get("run", "") for s in release["steps"])
    assert "manifest.json --clobber" in run_text and "--latest" in run_text
    assert run_text.index("release-check") < run_text.index("gh release upload")
    assert run_text.rindex("dist/manifest.json --clobber") > run_text.index("gh release upload")
    manifest_upload = run_text.index('gh release upload "$RELEASE" dist/manifest.json')
    assert run_text.rindex("gh release upload") == manifest_upload
    assert run_text.index('gh release edit "$RELEASE" --latest') > manifest_upload


@pytest.mark.parametrize("name", ALL_WORKFLOWS)
def test_steps_with_pipes_run_under_bash_pipefail(name):
    # Without `shell: bash` a step runs under `bash -e` alone, where a pipeline's status is its
    # last command's; `shell: bash` adds pipefail.
    for step in steps(load(name)):
        if "|" in step.get("run", ""):
            assert step.get("shell") == "bash", step.get("name") or step["run"]


@pytest.mark.parametrize("name", ALL_WORKFLOWS)
def test_checkouts_do_not_persist_credentials(name):
    for step in steps(load(name)):
        if step.get("uses", "").startswith("actions/checkout@"):
            assert step["with"]["persist-credentials"] is False, step.get("name") or name


def test_build_maps_run_bodies_take_matrix_values_through_env():
    for job in load("build-maps.yml")["jobs"].values():
        for step in job["steps"]:
            assert "${{ matrix." not in step.get("run", ""), step.get("name")


def test_one_job_downloads_every_extract_of_the_run():
    """Geofabrik refuses some of GitHub's runners, so a run asks from one address, not from one per
    extract, and sees each file asked for once: no other job calls `maqs fetch` (ADR 0013)."""
    jobs = load("build-maps.yml")["jobs"]
    assert jobs["prepare"]["outputs"]["extracts"] == "${{ steps.plan.outputs.extracts }}"
    extract = jobs["extract"]
    assert extract["needs"] == "prepare"
    assert "strategy" not in extract
    download = job_step("extract", "Download")
    assert download["env"] == {"EXTRACTS": "${{ needs.prepare.outputs.extracts }}"}
    fetching = [
        name
        for name, job in jobs.items()
        if any(re.search(r"maqs fetch|geofabrik\.de", s.get("run", "")) for s in job["steps"])
    ]
    assert fetching == ["extract"]


def test_the_downloads_have_five_hours():
    """Geofabrik can be slow: at the 0.45 MB/s of 2027-01-01 the 6 GB take almost four hours, and
    a job cut off on the way publishes nothing. GitHub stops a job after six (ADR 0013)."""
    assert load("build-maps.yml")["jobs"]["extract"]["timeout-minutes"] == 300


def test_no_extract_is_kept_in_the_actions_cache():
    """Two months' extracts would pass the repository's 10 GB of caches and evict the tools and
    pipeline.yml's extract with them; they travel as artifacts instead."""
    for step in steps(load("build-maps.yml")):
        if step.get("uses", "").startswith("actions/cache"):
            assert "geofabrik" not in str(step["with"])


def test_the_extracts_travel_as_one_artifact_kept_for_a_day():
    upload = job_step("extract", "Hand the extracts to the regions")
    assert upload["uses"].startswith("actions/upload-artifact@")
    assert upload["with"] == {
        "name": "osm-extracts",
        "path": "extracts/geofabrik",
        "retention-days": 1,
        "compression-level": 0,
        "if-no-files-found": "error",
    }
    # The action skips files under a hidden folder, so the job's cache isn't `.cache/`.
    assert '--cache "$GITHUB_WORKSPACE/extracts"' in job_step("extract", "Download")["run"]


def test_a_region_leg_takes_the_extracts_and_keeps_its_own():
    """test_workflow_steps.py runs the step that keeps them. `base` reads none and downloads none:
    in a run of its own there is no artifact, and a missing one fails the action."""
    build = load("build-maps.yml")["jobs"]["build"]
    download = job_step("build", "Take the run's extracts")
    assert download["uses"].startswith("actions/download-artifact@")
    assert download["if"] == "join(matrix.target.extracts) != ''"
    # Beside `.cache/`, so that what isn't the region's can be deleted as a whole.
    assert download["with"] == {"name": "osm-extracts", "path": "extracts"}
    keep = job_step("build", "Keep the region's extracts")
    assert keep["env"] == {"EXTRACTS": "${{ toJSON(matrix.target.extracts) }}"}
    assert "if" not in keep
    names = [s.get("name") for s in build["steps"]]
    # `maqs build` would download what is missing, so the check stands between the two.
    assert (
        names.index("Take the run's extracts")
        < names.index("Keep the region's extracts")
        < names.index("Build ${{ matrix.target.id }}")
    )


def test_a_run_without_extracts_still_builds():
    """`-f region=base` needs none. Without a file to upload `extract` would fail, so it is skipped,
    and `build` has to say that it runs after a skipped job, but not after a failed one."""
    jobs = load("build-maps.yml")["jobs"]
    assert jobs["extract"]["if"] == "needs.prepare.outputs.extracts != '[]'"
    assert " ".join(jobs["build"]["if"].split()) == (
        "${{ !cancelled() && needs.prepare.result == 'success'"
        " && (needs.extract.result == 'success' || needs.extract.result == 'skipped') }}"
    )


def test_a_failed_extract_stops_the_release():
    jobs = load("build-maps.yml")["jobs"]
    assert set(jobs["build"]["needs"]) == {"prepare", "extract"}
    assert "failure" not in jobs["build"]["if"] and "always()" not in jobs["build"]["if"]
    assert "build" in jobs["release"]["needs"]
    # `build` is skipped then, and `release` runs only after one that wasn't. After a failed leg it
    # does, and "Check that every region arrived" decides (test_workflow_steps.py runs it).
    condition = " ".join(jobs["release"]["if"].split())
    assert condition.endswith(
        "&& (needs.build.result == 'success' || needs.build.result == 'failure') }}"
    )


def test_the_regions_are_checked_before_anything_is_published():
    names = [s.get("name") for s in load("build-maps.yml")["jobs"]["release"]["steps"]]
    check = names.index("Check that every region arrived")
    assert names[check - 1] == "Lay out dist/"
    assert check < names.index("Create the release if the tag is new")
    env = release_step("Check that every region arrived")["env"]
    assert env == {"TARGETS": "${{ needs.prepare.outputs.targets }}"}


def test_the_plan_and_the_manifest_read_github_s_digests():
    listing = job_step("prepare", "List the published files")
    assert listing["if"] == "steps.previous.outputs.release != ''"
    assert "--paginate | jq -s 'add' > previous/releases.json" in listing["run"]
    names = [s.get("name") for s in load("build-maps.yml")["jobs"]["prepare"]["steps"]]
    assert names.index("List the published files") == names.index("Plan the run") - 1
    assert (
        '--releases "$GITHUB_WORKSPACE/releases.json"'
        in (release_step("Assemble the manifest")["run"])
    )


def test_build_legs_are_named_and_stored_by_target_id():
    build = load("build-maps.yml")["jobs"]["build"]
    assert build["strategy"]["matrix"] == {
        "target": "${{ fromJSON(needs.prepare.outputs.targets) }}"
    }
    assert build["name"] == "build (${{ matrix.target.id }})"
    upload = build["steps"][-1]["with"]
    assert upload["name"] == "dist-${{ matrix.target.id }}"
    assert upload["path"] == "dist/${{ matrix.target.id }}"
    for step in build["steps"]:
        if "TARGET" in step.get("env", {}):
            assert step["env"]["TARGET"] == "${{ matrix.target.id }}"


def release_step(name: str) -> dict:
    steps = load("build-maps.yml")["jobs"]["release"]["steps"]
    return next(s for s in steps if s.get("name") == name)


def test_previous_manifest_is_chosen_by_the_tested_command():
    step = release_step("Fetch the latest published manifest")
    run = step["run"]
    assert "GH_TOKEN" in step["env"] and step["shell"] == "bash"
    assert "gh api \"repos/$GH_REPO/releases\" --paginate | jq -s 'add'" in run
    assert "uv run maqs previous-manifest --releases" in run and '--release "$RELEASE"' in run
    assert 'gh release download "$prev" --pattern manifest.json' in run
    assert "gh release list" not in run and "|| true" not in run


def test_release_check_gets_the_previous_manifest_when_there_is_one():
    step = release_step("Check the assets and write the notes")
    run = step["run"]
    assert step["shell"] == "bash" and "set -euo pipefail" in run
    previous = '"$GITHUB_WORKSPACE/previous/manifest.json"'
    assert f"if [[ -s {previous} ]]; then args+=(--previous {previous}); fi" in run
    assert 'uv run maqs release-check "${args[@]}" | tee "$GITHUB_WORKSPACE/assets.txt"' in run


def test_the_extract_job_checks_the_disk_before_it_downloads():
    names = [s.get("name") for s in load("build-maps.yml")["jobs"]["extract"]["steps"]]
    assert names.index("Disk space") == names.index("Download") - 1


def test_the_release_job_checks_the_disk_before_it_downloads_every_region():
    steps = load("build-maps.yml")["jobs"]["release"]["steps"]
    downloads = [
        i for i, s in enumerate(steps) if s.get("uses", "").startswith("actions/download-artifact@")
    ]
    # The second is the manifest the plan read.
    assert [steps[i]["with"].get("pattern") for i in downloads] == ["dist-*", None]
    assert steps[downloads[0] - 1].get("name") == "Disk space"


def test_the_release_s_files_are_read_right_before_the_upload():
    """Anything between the two could take long enough for the answer to be out of date."""
    names = [s.get("name") for s in load("build-maps.yml")["jobs"]["release"]["steps"]]
    compare = names.index("Compare with the files on the release")
    assert names[compare - 1] == "Create the release if the tag is new"
    assert names[compare + 1] == "Upload the assets, then the manifest"


def test_upload_takes_the_compared_paths_under_dist():
    run = release_step("Upload the assets, then the manifest")["run"]
    assert 'files+=("dist/$path")' in run and "done < uploads.txt" in run
    assert "find " not in run


def test_summary_shows_how_many_entries_were_carried():
    run = release_step("Summary")["run"]
    assert "carried=$(grep '^carried ' assets.txt)" in run
    assert '"$carried"' in run and "$GITHUB_STEP_SUMMARY" in run


def job_step(job: str, name: str) -> dict:
    steps = load("build-maps.yml")["jobs"][job]["steps"]
    return next(s for s in steps if s.get("name") == name)


def test_the_build_legs_get_the_manifest_every_client_reads_without_a_token():
    """`prepare` reads the public URL, which needs neither a grant nor GH_TOKEN; the file travels
    as an artifact whose name no other download's pattern (`dist-*`) takes."""
    jobs = load("build-maps.yml")["jobs"]
    fetch = job_step("prepare", "Fetch the latest published manifest")
    assert "/releases/latest/download/manifest.json" in fetch["run"]
    assert set(fetch["env"]) == {"REUSE"} and "permissions" not in jobs["prepare"]
    assert jobs["prepare"]["outputs"]["reuse"] == f"${{{{ steps.{fetch['id']}.outputs.reuse }}}}"
    upload = job_step("prepare", "Hand on the manifest the plan read")
    assert upload["if"] == f"steps.{fetch['id']}.outputs.release != ''"
    download = job_step("build", "Take the previous manifest")
    assert download["if"] == "needs.prepare.outputs.reuse == 'true'"
    assert upload["with"]["name"] == download["with"]["name"] == "previous-manifest"
    assert upload["with"]["path"] == "previous/manifest.json"
    assert download["with"]["path"] == "previous"


def test_a_dispatch_can_turn_reuse_off_and_still_publish():
    """`reuse` is on unless a dispatch says otherwise, and only the manifest's fetch reads it: the
    plan, which decides whether a run publishes, doesn't. No leg passes `--force`, which would fetch
    and merge the extracts again (ADR 0036)."""
    doc = load("build-maps.yml")
    reuse = triggers(doc)["workflow_dispatch"]["inputs"]["reuse"]
    assert (reuse["type"], reuse["default"]) == ("boolean", True)
    readers = [s["name"] for s in steps(doc) if "inputs.reuse" in str(s)]
    assert readers == ["Fetch the latest published manifest"]
    fetch = job_step("prepare", "Fetch the latest published manifest")
    assert fetch["env"]["REUSE"] == "${{ inputs.reuse }}"
    assert not any("--force" in s.get("run", "") for s in steps(doc))


def test_a_lost_previous_manifest_never_fails_the_run():
    """Reuse only saves time: without the artifact a leg builds everything."""
    for job, name in [
        ("prepare", "Hand on the manifest the plan read"),
        ("build", "Take the previous manifest"),
    ]:
        assert job_step(job, name)["continue-on-error"] is True


def test_the_plan_reads_the_manifest_fetched_before_it():
    names = [s.get("name") for s in load("build-maps.yml")["jobs"]["prepare"]["steps"]]
    assert names.index("Fetch the latest published manifest") < names.index("Plan the run")


def test_a_dispatch_publishes_a_region_only_when_told_to():
    publish = triggers(load("build-maps.yml"))["workflow_dispatch"]["inputs"]["publish"]
    assert (publish["type"], publish["default"]) == ("boolean", False)
    assert job_step("prepare", "Plan the run")["env"]["PUBLISH"] == "${{ inputs.publish }}"


def test_release_runs_only_for_a_publishing_run_on_main():
    # test_workflow_steps.py runs the plan that sets `publish`; the job checks the ref again.
    # `!cancelled()` because `extract` is skipped when only the base packs are built, and a job
    # after a skipped one is skipped as well without a status function.
    release_if = " ".join(load("build-maps.yml")["jobs"]["release"]["if"].split())
    assert release_if.startswith(
        "${{ !cancelled() && needs.prepare.outputs.publish == 'true'"
        " && github.ref == 'refs/heads/main' && "
    )


def test_release_job_has_an_hour():
    assert load("build-maps.yml")["jobs"]["release"]["timeout-minutes"] == 60


def test_disk_space_is_checked_on_each_build_leg_between_its_extracts_and_the_build():
    jobs = load("build-maps.yml")["jobs"]
    assert not any("df " in s.get("run", "") for s in jobs["prepare"]["steps"])
    names = [s.get("name") for s in jobs["build"]["steps"]]
    disk = jobs["build"]["steps"][names.index("Disk space")]
    assert "df -BG --output=avail /" in disk["run"] and '[[ "$avail" -ge 9 ]]' in disk["run"]
    assert "if" not in disk
    assert (
        names.index("Keep the region's extracts")
        < names.index("Disk space")
        < names.index("Build ${{ matrix.target.id }}")
    )


def test_gh_release_create_is_off_latest_and_targets_the_built_commit():
    run = release_step("Create the release if the tag is new")["run"]
    line = next(ln for ln in run.splitlines() if "gh release create" in ln)
    assert "--latest=false" in line and '--target "$GITHUB_SHA"' in line


@pytest.mark.parametrize("name", ALL_WORKFLOWS)
def test_run_bodies_take_no_expressions(name):
    for step in steps(load(name)):
        assert "${{" not in step.get("run", ""), step.get("name") or step["run"]


@pytest.mark.parametrize("name", ALL_WORKFLOWS)
def test_uv_syncs_fail_on_a_stale_lock(name):
    """`--frozen` installs uv.lock without checking that it matches pyproject.toml, and the plain
    `uv run` after it relocks on the runner, so CI would test versions the repository does not hold.
    UV_LOCKED in the workflow's env (which uv refuses beside `--frozen`), or `--locked` on each
    sync, makes uv fail instead."""
    doc = load(name)
    runs = [s["run"] for s in steps(doc) if "run" in s]
    assert not [run for run in runs if "--frozen" in run]
    if str(doc.get("env", {}).get("UV_LOCKED")) != "1":
        syncs = [line for run in runs for line in run.splitlines() if "uv sync" in line]
        assert [line for line in syncs if "--locked" not in line] == []


def changes(*paths: str) -> dict[str, bool]:
    """What scripts/ci-changes.sh answers for a change to `paths`, by workflow."""
    result = subprocess.run(
        ["bash", str(CI_CHANGES), "--files"],
        input="".join(f"{path}\n" for path in paths),
        capture_output=True,
        text=True,
        encoding="utf-8",
        timeout=30,
        check=True,
    )
    pairs = [line.split("=", 1) for line in result.stdout.splitlines()]
    assert [key for key, _ in pairs] == list(GATED.values()), result.stdout
    assert {value for _, value in pairs} <= {"true", "false"}, result.stdout
    return {key: value == "true" for key, value in pairs}


@pytest.mark.parametrize("name", ALL_WORKFLOWS)
def test_no_workflow_is_path_filtered(name):
    """A workflow that a `paths` or `paths-ignore` filter skips leaves its checks Pending, and
    main's ruleset requires them, so the pull request can never merge; a job skipped by its `if`
    reports Success. ci-changes.sh decides which jobs run instead."""
    on = triggers(load(name))
    events = on if isinstance(on, dict) else {}
    for event, spec in events.items():
        # `schedule` is a list of crons; every other event is null or a mapping of its filters.
        if isinstance(spec, dict):
            assert not {"paths", "paths-ignore"} & set(spec), (name, event)


@pytest.mark.parametrize("name", GATED)
def test_gated_workflows_start_on_every_push_to_main_and_every_pull_request(name):
    assert triggers(load(name)) == {
        "push": {"branches": ["main"]},
        "pull_request": None,
        "workflow_dispatch": None,
    }


@pytest.mark.parametrize(("name", "answer"), GATED.items())
def test_every_job_but_the_secret_scan_waits_for_its_workflows_answer(name, answer):
    jobs = load(name)["jobs"]
    assert jobs["changes"]["outputs"] == {answer: f"${{{{ steps.diff.outputs.{answer} }}}}"}
    ungated = UNGATED_JOBS.get(name, {"changes"})
    for job_id, job in jobs.items():
        if job_id in ungated:
            assert "needs" not in job and "if" not in job, job_id
            continue
        needs = [job["needs"]] if isinstance(job["needs"], str) else job["needs"]
        assert "changes" in needs, job_id
        assert job["if"] == f"needs.changes.outputs.{answer} == 'true'", job_id


@pytest.mark.parametrize("name", GATED)
def test_the_changes_job_diffs_the_whole_history_with_the_base_through_env(name):
    """A pull request's base is its base branch's commit, a push's the previous tip of main; a
    dispatch has neither, and ci-changes.sh then runs every job. The SHA reaches the script through
    `env`, never an expression in the run body (test_run_bodies_take_no_expressions)."""
    job = load(name)["jobs"]["changes"]
    checkout, diff = job["steps"]
    assert checkout["uses"].startswith("actions/checkout@")
    assert checkout["with"] == {"fetch-depth": 0, "persist-credentials": False}
    assert diff["id"] == "diff" and diff["shell"] == "bash"
    assert diff["env"] == {
        "BASE": "${{ github.event.pull_request.base.sha || github.event.before }}"
    }
    assert diff["run"] == (
        'bash scripts/ci-changes.sh "$BASE" "$GITHUB_SHA" | tee -a "$GITHUB_OUTPUT"'
    )
    assert job["runs-on"] == "ubuntu-24.04"


@pytest.mark.parametrize("name", GATED)
def test_a_push_to_main_is_never_cancelled_by_a_later_run(name):
    """A push's `changes` job diffs that push alone, so a later push that cancelled its run, or
    replaced it while pending, could skip the jobs it needed (a docs-only push after a Swift one).
    Each push gets a concurrency group of its own; a pull request's runs still share one, since
    each diffs the whole pull request."""
    stem = name.removesuffix(".yml")
    group = load(name)["concurrency"]["group"]
    assert (
        group
        == f"{stem}-${{{{ github.event_name == 'pull_request' && github.ref || github.sha }}}}"
    )


@pytest.mark.parametrize("name", ALL_WORKFLOWS)
def test_pipeline_jobs_run_when_any_workflow_changes(name):
    # This file's tests read every workflow, and pipeline.yml's unit job is what runs them.
    assert changes(f".github/workflows/{name}")["pipeline"]


@pytest.mark.parametrize(
    "path",
    [
        ".github/dependabot.yml",
        ".github/rulesets/main.json",
        "scripts/ci-changes.sh",
        "DATA_LICENSE.md",
    ],
)
def test_pipeline_jobs_run_when_anything_else_these_tests_read_changes(path):
    assert changes(path)["pipeline"]


@pytest.mark.parametrize("path", ["config/sources.json", "config/schemas/sources.schema.json"])
def test_swift_jobs_run_when_a_config_file_their_tests_read_changes(path):
    assert changes(path)["swift"]


# One file of each kind claude-config.yml tests: settings, hooks, rules, CLAUDE.md and the rest.
CLAUDE_CONFIG_FILES = [
    ".claude/settings.json",
    ".claude/hooks/guard-edit.py",
    ".claude/rules/ci-release.md",
    "CLAUDE.md",
    ".gitignore",
    ".mcp.json",
]


def test_unit_tests_fail_on_a_text_call_without_an_encoding():
    """open, read_text, write_text and text subprocesses name encoding="utf-8"; one that falls back
    to the locale's warns, and the unit job's one pytest run makes that warning an error."""
    runs = [s["run"] for s in load("pipeline.yml")["jobs"]["unit"]["steps"] if "run" in s]
    tests = [run for run in runs if "pytest" in run]
    assert tests == [
        "uv run python -X warn_default_encoding -W error::EncodingWarning -m pytest -q"
    ]


@pytest.mark.parametrize("path", CLAUDE_CONFIG_FILES)
def test_claude_config_changes_do_not_start_the_smoke_build(path):
    # The smoke job makes Geofabrik and VersaTiles requests; these files need neither.
    assert not changes(path)["pipeline"]
    assert load("pipeline.yml")["jobs"]["smoke"]["if"] == "needs.changes.outputs.pipeline == 'true'"


@pytest.mark.parametrize("name", ALL_WORKFLOWS)
def test_every_setup_uv_step_installs_the_pinned_uv(name):
    """Without a version, setup-uv installs the latest uv, so CI would run a uv no one ran
    locally. Every step reads the exact pin from pipeline/pyproject.toml, which uv itself
    enforces locally; bumping uv is that one line."""
    setups = [s for s in steps(load(name)) if s.get("uses", "").startswith("astral-sh/setup-uv@")]
    for setup in setups:
        assert setup["with"]["version-file"] == "pipeline/pyproject.toml"
        assert "version" not in setup["with"]
    pins = tomllib.loads((REPO / "pipeline" / "pyproject.toml").read_text(encoding="utf-8"))
    assert re.fullmatch(r"==[0-9]+\.[0-9]+\.[0-9]+", pins["tool"]["uv"]["required-version"])


def test_the_build_backend_is_the_one_the_pinned_uv_carries():
    """uv carries its own uv_build backend and builds with it, offline and with no hashes needed,
    when the range holds the pinned uv; hatchling, which uv does not lock, was fetched unhashed on
    every sync, the release job's included (ADR 0024 change 4)."""
    pins = tomllib.loads((REPO / "pipeline" / "pyproject.toml").read_text(encoding="utf-8"))
    version = pins["tool"]["uv"]["required-version"].removeprefix("==")
    major, minor, _ = version.split(".")
    assert pins["build-system"] == {
        "requires": [f"uv_build>={version},<{major}.{int(minor) + 1}"],
        "build-backend": "uv_build",
    }


@pytest.mark.parametrize(("name", "job"), [("pipeline.yml", "smoke"), ("build-maps.yml", "build")])
def test_tools_are_reinstalled_when_bootstrap_changes(name, job):
    """The tools cache key hashes bootstrap.sh, so a change to it (a version, a digest, a commit,
    libosmium's pin) misses the cache and the job runs the verified install."""
    steps = load(name)["jobs"][job]["steps"]
    cache = next(s for s in steps if s.get("name") == "Cache tool binaries")
    assert cache["with"]["key"] == (
        "tools-${{ runner.os }}-${{ runner.arch }}-${{ env.TOOLS_KEY }}"
        "-${{ hashFiles('pipeline/bootstrap.sh') }}"
    )
    bootstrap = next(s for s in steps if s.get("name") == "Bootstrap tools")
    assert bootstrap["if"] == "steps.tools-cache.outputs.cache-hit != 'true'"
    assert bootstrap["run"] == "pipeline/bootstrap.sh"


def smoke_step(name: str) -> dict:
    steps = load("pipeline.yml")["jobs"]["smoke"]["steps"]
    return next(s for s in steps if s.get("name") == name)


def test_smoke_retries_the_geofabrik_checksum_instead_of_failing_the_gate():
    """A moment of Geofabrik refusing or resetting GitHub's runners must not turn a pull request
    red: curl retries with its doubling backoff for up to five minutes."""
    run = smoke_step("Geofabrik extract checksum")["run"]
    assert "--retry 8 --retry-all-errors --retry-max-time 300 --connect-timeout 20" in run
    assert "--retry-delay" not in run


def test_smoke_falls_back_to_the_newest_nord_est_cache_when_geofabrik_is_unreachable():
    """Geofabrik refused GitHub's runners on 2026-12-03 while it answered elsewhere, and with no
    md5 the job had no cache key. Then the step takes the newest of this workflow's own nord-est
    caches saved on main, the one scope every run can restore, says so, and fails only without one.
    Only that step holds the token."""
    doc = load("pipeline.yml")
    smoke = doc["jobs"]["smoke"]
    assert smoke["permissions"] == {"contents": "read", "actions": "read"}
    assert "GH_TOKEN" not in doc.get("env", {}) and "GH_TOKEN" not in smoke.get("env", {})
    step = smoke_step("Geofabrik extract checksum")
    assert step["env"]["GH_TOKEN"] == "${{ github.token }}"
    assert step["env"]["GH_REPO"] == "${{ github.repository }}"
    holders = [s.get("name") for s in smoke["steps"] if "GH_TOKEN" in s.get("env", {})]
    assert holders == ["Geofabrik extract checksum"]
    run = step["run"]
    assert (
        "gh cache list --key geofabrik-nord-est- --ref refs/heads/main"
        " --sort created_at --order desc" in run
    )
    assert "grep -E '^geofabrik-nord-est-[0-9a-f]{32}$'" in run
    assert "::warning::" in run
    assert "no cached nord-est extract" in run
    cache = smoke_step("Cache the Geofabrik extract")
    assert cache["with"]["key"] == "${{ steps.geofabrik.outputs.key }}"


def test_smoke_shows_the_build_report_after_a_failed_build():
    # A failed build still writes the report and its error says to read it; a step without a
    # condition is skipped once an earlier one has failed.
    step = smoke_step("Show the build report")
    assert step["if"] == "${{ !cancelled() }}"
    assert step["run"] == "cat dist/test/build-report.json"


@pytest.mark.parametrize("path", [*CLAUDE_CONFIG_FILES, ".github/workflows/claude-config.yml"])
def test_claude_config_workflow_runs_when_those_files_change(path):
    assert changes(path)["claude"]


@pytest.mark.parametrize(
    "path", ["pipeline/src/maqs/cli.py", "Sources/MaqsCore/MaqsVersion.swift", "README.md"]
)
def test_claude_config_workflow_skips_other_changes(path):
    assert not changes(path)["claude"]


def test_claude_config_workflow_runs_only_the_config_tests():
    config = load("claude-config.yml")["jobs"]["config"]
    assert [s["run"] for s in config["steps"] if "run" in s] == [
        "uv sync",
        "uv run pytest -q tests/test_claude_config.py tests/test_claude_hooks.py",
    ]


def test_swift_guards_run_the_edit_guard_scan():
    # Bash and human edits never meet the edit guard; the scan applies its block checks.
    steps = load("swift.yml")["jobs"]["guards"]["steps"]
    assert {
        "name": "The edit guard's checks hold for the whole tree",
        "run": "python3 .claude/hooks/guard-edit.py --scan",
    } in steps


REQUIRED_REASON_CALLS = [
    "var status = stat()",
    "guard fstat(descriptor, &status) == 0",
    "fstatat(dir, name, &info, 0)",
    "lstat(path, &info)",
    "getattrlist(path, &list, &buffer, size, 0)",
    "statfs(path, &info)",
    "statvfs(path, &info)",
    "let date = attributes.creationDate",
    "values.modificationDate",
    "[.contentModificationDateKey]",
    "[.volumeAvailableCapacityForImportantUsageKey]",
    "[.volumeTotalCapacityKey]",
    "ProcessInfo.processInfo.systemUptime",
    "let start = mach_absolute_time()",
    "UserDefaults.standard.bool(forKey: key)",
    "UITextInputMode.activeInputModes",
]
ALLOWED_CALLS = [
    "let end = lseek(descriptor, 0, SEEK_END)",
    "pread(file.descriptor, buffer, length, offset)",
    "guard end >= 0, status.st_size >= 0",
    "[.fileSizeKey]",
    "row.modificationDateText = text",
    "try FileManager.default.attributesOfItem(atPath: path)[.size]",
    "// lseek, not fstat, which is on Apple's required-reason list",
]


def test_swift_guards_refuse_required_reason_apis():
    # No Maqs target ships a PrivacyInfo.xcprivacy, so Sources may call nothing on Apple's list.
    # Python's re reads this pattern (alternation, \b, \w, escaped "(" and ".") as grep -E does.
    steps = {
        s.get("name"): s["run"] for s in load("swift.yml")["jobs"]["guards"]["steps"] if "run" in s
    }
    run = steps["No required-reason API in the package's sources"]
    assert 'hits=$(grep -rnIE "$api_re" Sources) || [ "$?" -eq 1 ]' in run
    pattern = re.search(r"^\s*api_re='([^']+)'$", run, re.MULTILINE)
    assert pattern
    api_re = re.compile(pattern.group(1))
    assert [line for line in REQUIRED_REASON_CALLS if not api_re.search(line)] == []
    assert [line for line in ALLOWED_CALLS if api_re.search(line)] == []


def guards_step(name: str) -> dict:
    steps = load("swift.yml")["jobs"]["guards"]["steps"]
    return next(s for s in steps if s.get("name") == name)


def test_swift_guards_never_read_a_grep_error_as_a_pass():
    """grep's status 2 is an error; inside an `if`, or behind 2>/dev/null, it reads as "no match".
    test_workflow_steps.py fails each grep of the grep guards in turn."""
    for step in load("swift.yml")["jobs"]["guards"]["steps"]:
        run = step.get("run", "")
        assert "2>/dev/null" not in run, step.get("name")
        assert not re.search(r"^\s*(el)?if\b.*\bgrep\b", run, re.MULTILINE), step.get("name")


def test_swift_guards_compare_the_demo_maplibre_pin_with_the_root():
    """Xcode keeps the demo's pin while it fits the range, so a root bump needs this check."""
    step = guards_step("The demo pins MapLibre to the root's version and revision")
    run = step["run"]
    assert step["shell"] == "bash"
    assert (
        'jq -er \'.pins[] | select(.identity == "maplibre-gl-native-distribution")'
        ' | "\\(.state.version) \\(.state.revision)"\' "$1"'
    ) in run
    assert (
        "demo=Examples/MaqsDemo/MaqsDemo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/"
        "Package.resolved"
    ) in run
    assert "root_pin=$(pin Package.resolved)" in run and 'demo_pin=$(pin "$demo")' in run
    assert 'if [ "$root_pin" != "$demo_pin" ]; then' in run
    assert (
        "xcodebuild -resolvePackageDependencies -project Examples/MaqsDemo/MaqsDemo.xcodeproj"
        in run
    )


def test_swift_guards_lint_the_shell_scripts():
    assert guards_step("Shell scripts pass shellcheck") == {
        "name": "Shell scripts pass shellcheck",
        "run": "shellcheck pipeline/bootstrap.sh scripts/*.sh",
    }


def test_swift_guards_run_the_pipeline_golden_tests_with_pipeline_yml_setup():
    """pipeline.yml's jobs do not run for Tests/**, so a fixture-only change runs the golden tests
    here. The run lines carry their own cd: no working-directory, defaults or env, so a replay of
    the run bodies from the repository root runs them as CI does."""
    guards = load("swift.yml")["jobs"]["guards"]
    steps = guards["steps"]
    setup = [s for s in steps if s.get("uses", "").startswith("astral-sh/setup-uv@")]
    unit = load("pipeline.yml")["jobs"]["unit"]["steps"]
    pinned = next(s for s in unit if s.get("uses", "").startswith("astral-sh/setup-uv@"))
    assert [s["uses"] for s in setup] == [pinned["uses"]]
    sync = guards_step("Install the pipeline's dependencies")
    golden = guards_step("The pipeline's golden tests pass against the committed fixtures")
    assert sync["run"] == "cd pipeline && uv sync --locked"
    assert golden["run"] == (
        "cd pipeline && uv run pytest -q tests/test_terrain_golden.py tests/test_data_golden.py"
    )
    assert steps.index(setup[0]) < steps.index(sync) < steps.index(golden)
    assert "defaults" not in guards and "env" not in guards
    assert not any("working-directory" in s or "env" in s for s in steps)
    assert guards["timeout-minutes"] == 5


def test_ios_simulator_step_picks_the_scheme_and_checks_the_log_strictly():
    steps = load("swift.yml")["jobs"]["ios-simulator"]["steps"]
    run = next(s["run"] for s in steps if "xcodebuild -scheme" in s.get("run", ""))
    # The scheme comes from the listing, and a failed listing or a missing scheme fails the step.
    assert "set -o pipefail" in run
    assert "xcodebuild -list -json | jq -e" in run
    assert '"Maqs-Package"' in run and '"Maqs"' in run
    assert 'xcodebuild -scheme "$scheme"' in run
    # The test run's status is captured, not acted on by `set -e`.
    test_call = run.index('xcodebuild -scheme "$scheme"')
    assert run.rindex("set +e", 0, test_call) < test_call < run.index("status=$?")
    # Compiler errors, failed tests and a missing passing summary each fail the step.
    assert 'grep -qE "$ERRORS" xcodebuild.log' in run
    assert "Test run with .* failed" in run and "TEST FAILED" in run
    assert "Test run with [1-9][0-9]* tests.* passed" in run
    assert "tail -50 xcodebuild.log" in run
    # A failure prints what the log says around each issue, not only the end of the log.
    errors = run.index('grep -m 20 -A 4 -E "$ERRORS" xcodebuild.log')
    issues = run.index("grep -m 5 -B 60 -A 10 'recorded an issue' xcodebuild.log")
    assert run.index("fail() {") < errors < issues < run.index("tail -50 xcodebuild.log")
    assert run.rstrip().endswith('exit "$status"')


@pytest.mark.parametrize(
    ("line", "is_error"),
    [
        ("/x/Sources/MaqsUI/A.swift:93:20: error: value of type 'A' has no member 'b'", True),
        ("/x/Tests/MaqsUITests/A.swift:12: error: -[A b] : failed", True),
        ("macro expansion #expect:2:6: error: '$0' is immutable", True),
        ("<unknown>:0: error: unable to load a module", True),
        ("/x/A.h:3:9: fatal error: 'B.h' file not found", True),
        ("xcodebuild: error: Unable to find a destination", True),
        ("error: Build input file cannot be found", True),
        ("/x/A.swift:93:20: warning: variable 'error' was never used", False),
        ("SwiftCompile normal arm64 /x/PMTilesReadError.swift (in target 'MaqsPMTiles')", False),
        ("    cd /x && builtin-swiftc -warnings-as-errors -module-name MaqsUI", False),
        ("2026-12-27 11:39:46.275+0100 xctest[1:2] [ui] map style: error: no layers", False),
        ("✔ Test everyMapErrorSaysWhatWentWrong(error:wentWrong:) passed", False),
    ],
)
def test_ios_simulator_job_knows_the_line_that_says_what_is_wrong(line, is_error):
    pattern = load("swift.yml")["jobs"]["ios-simulator"]["env"]["ERRORS"]
    grep = subprocess.run(["grep", "-qE", pattern], input=line, encoding="utf-8", check=False)
    assert grep.returncode == (0 if is_error else 1)


def test_ios_simulator_job_builds_the_demo_and_runs_its_tests():
    """The demo is the package's only consumer here: building it keeps it from rotting, and its own
    unit tests (the sight line, the stored requests) run on the simulator the package tests
    booted."""
    steps = load("swift.yml")["jobs"]["ios-simulator"]["steps"]
    run = next(s for s in steps if s.get("name") == "Build and test the demo app")["run"]
    assert "-scheme MaqsDemo" in run
    assert "-destination 'platform=iOS Simulator,name=iPhone 17'" in run
    assert "-collect-test-diagnostics never" in run
    assert "CODE_SIGNING_ALLOWED=NO test > demo.log" in run
    assert "TEST FAILED" in run
    assert "grep -q 'Test run with [1-9][0-9]* tests.* passed' demo.log" in run
    assert 'grep -m 20 -A 4 -E "$ERRORS" demo.log' in run and 'grep -qE "$ERRORS" demo.log' in run


def test_swift_jobs_print_the_toolchain_before_building():
    jobs = load("swift.yml")["jobs"]
    macos = [s.get("run", "") for s in jobs["macos"]["steps"]]
    assert macos.index("swift --version") < macos.index("swift build -Xswiftc -warnings-as-errors")
    ios = [s.get("run", "") for s in jobs["ios-simulator"]["steps"]]
    scheme_step = next(i for i, run in enumerate(ios) if "xcodebuild -list" in run)
    assert ios.index("xcodebuild -version") < scheme_step


def test_swift_jobs_make_warnings_errors():
    # Package.swift sets no warning flag (ADR 0018): only these commands fail CI on a warning.
    jobs = load("swift.yml")["jobs"]
    macos = [s.get("run", "") for s in jobs["macos"]["steps"]]
    assert "swift build -Xswiftc -warnings-as-errors" in macos
    assert "swift test -Xswiftc -warnings-as-errors" in macos
    ios = [s.get("run", "") for s in jobs["ios-simulator"]["steps"]]
    test_run = next(run for run in ios if 'xcodebuild -scheme "$scheme"' in run)
    assert "SWIFT_TREAT_WARNINGS_AS_ERRORS=YES test" in test_run


@pytest.mark.parametrize(
    "path",
    [
        "Package.swift",
        "Package.resolved",
        "Sources/MaqsCore/MaqsVersion.swift",
        "Tests/MaqsTestSupport/Fixtures/test/manifest.json",
        "Examples/MaqsDemo/MaqsDemo.xcodeproj/project.pbxproj",
        "config/sources.json",
        ".github/workflows/swift.yml",
    ],
)
def test_swift_jobs_run_when_the_package_changes(path):
    # Its permissions and checkouts are checked with every workflow's, above.
    assert changes(path)["swift"]


@pytest.mark.parametrize(
    "path",
    [
        "pipeline/src/maqs/cli.py",
        "pipeline/bootstrap.sh",
        "config/regions.yaml",
        "docs/architecture.md",
        "README.md",
        ".github/workflows/build-maps.yml",
        ".claude/settings.json",
    ],
)
def test_swift_jobs_skip_data_and_docs_changes(path):
    # macOS runners are slow and queue; a change the package cannot see spends none of them.
    assert not changes(path)["swift"]


@pytest.mark.parametrize(
    "path",
    [
        "scripts/update-fixtures.sh",
        "scripts/update-terrain-golden.sh",
        "scripts/update-data-golden.sh",
        "scripts/update-map-assets.sh",
    ],
)
def test_swift_jobs_run_when_a_script_that_writes_what_they_check_changes(path):
    # Each rewrites files the Swift tests or the guards read; the guards also shellcheck them.
    assert changes(path)["swift"]


def test_a_change_to_nothing_any_workflow_tests_starts_no_gated_job():
    assert changes("docs/decisions.md", "README.md", "LICENSE", ".github/CODEOWNERS") == {
        "pipeline": False,
        "swift": False,
        "claude": False,
    }


@pytest.mark.parametrize("name", ALL_WORKFLOWS)
def test_every_job_has_a_timeout(name):
    for job_id, job in load(name)["jobs"].items():
        assert isinstance(job.get("timeout-minutes"), int), (name, job_id)


def test_main_ruleset_requires_every_gated_job_by_its_name():
    """Required checks are matched by job name, so every job of the gated workflows has a name of
    its own, and main's ruleset lists exactly those names: a renamed job would otherwise leave the
    ruleset waiting for a check that never reports, and every pull request Pending."""
    names = [job.get("name") for name in GATED for job in load(name)["jobs"].values()]
    assert all(names) and len(names) == len(set(names)), names
    ruleset = json.loads((REPO / ".github" / "rulesets" / "main.json").read_text(encoding="utf-8"))
    assert ruleset["target"] == "branch"
    assert ruleset["conditions"]["ref_name"]["include"] == ["refs/heads/main"]
    rule = next(r for r in ruleset["rules"] if r["type"] == "required_status_checks")
    required = rule["parameters"]["required_status_checks"]
    assert sorted(check["context"] for check in required) == sorted(names)
    # 15368 is GitHub Actions: a status from anything else cannot satisfy the check.
    assert {check["integration_id"] for check in required} == {15368}


def test_the_secret_scan_reads_the_whole_history_on_every_run():
    secrets = load("pipeline.yml")["jobs"]["secrets"]
    assert secrets["name"] == "Secret scan (gitleaks)"
    checkout, install, scan = secrets["steps"]
    assert checkout["with"] == {"fetch-depth": 0, "persist-credentials": False}
    # The release is pinned and checked against its published digest before it runs.
    assert install["name"] == "Install gitleaks 8.30.1" and install["shell"] == "bash"
    assert (
        "https://github.com/gitleaks/gitleaks/releases/download/v8.30.1/"
        "gitleaks_8.30.1_linux_x64.tar.gz" in install["run"]
    )
    assert re.search(r'echo "[0-9a-f]{64}  gitleaks.tar.gz" \| sha256sum -c -', install["run"])
    assert install["run"].index("sha256sum -c") < install["run"].index("tar -xzf")
    assert scan["run"] == "./gitleaks git --redact --no-banner ."


def test_gate_tools_are_pinned_exactly():
    """pytest and ruff decide whether CI passes, so `uv lock --upgrade` must not move them: each is
    raised in its own commit (ruff promotes rules in minor releases)."""
    pyproject = tomllib.loads((REPO / "pipeline" / "pyproject.toml").read_text(encoding="utf-8"))
    dev = pyproject["dependency-groups"]["dev"]
    assert {re.split(r"[=<>!~ ]", spec)[0] for spec in dev} >= {"pytest", "ruff"}
    assert [spec for spec in dev if not re.fullmatch(r"[\w.-]+==[\w.]+", spec)] == []


def test_dependabot_proposes_weekly_grouped_updates_for_every_pinned_ecosystem():
    """A SHA-pinned action gets no Dependabot alert, so version updates are the only signal for it.
    Weekly, as in the owner's other repositories, with an ecosystem's minor and patch updates in
    one pull request, so a week starts the macOS jobs at most once per ecosystem; a major update
    still comes alone. pytest and ruff stay out of the uv group, because they decide whether CI
    passes: each arrives in a pull request of its own (test_gate_tools_are_pinned_exactly). No
    workflow can merge them: only the release job, which never runs on a pull request, gets more
    than `contents: read` (test_token_is_read_only_unless_a_job_needs_more)."""
    doc = yaml.safe_load((REPO / ".github" / "dependabot.yml").read_text(encoding="utf-8"))
    assert doc["version"] == 2
    updates = {(u["package-ecosystem"], u["directory"]): u for u in doc["updates"]}
    assert len(updates) == len(doc["updates"])
    assert set(updates) == {("swift", "/"), ("uv", "/pipeline"), ("github-actions", "/")}
    for (ecosystem, _), update in updates.items():
        assert update["schedule"] == {"interval": "weekly"}
        assert update["open-pull-requests-limit"] == 5
        [group] = update["groups"].values()
        expected = {"update-types": ["minor", "patch"]}
        if ecosystem == "uv":
            expected["exclude-patterns"] = ["pytest", "ruff"]
        assert group == expected, ecosystem
    assert changes(".github/dependabot.yml")["pipeline"]
