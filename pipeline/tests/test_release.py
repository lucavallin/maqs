import copy
import hashlib
import json
import re
from pathlib import Path

import pytest

from maqs.credits import credits_section
from maqs.manifest import iter_entries, url_tag
from maqs.release import (
    Asset,
    ReleaseError,
    ReleaseStateError,
    carried_count,
    choose_previous,
    damaged_files,
    local_assets,
    plan_uploads,
    release_notes,
)
from tests.test_schemas import ENTRY, MANIFEST


def write_assets(dist: Path, manifest: dict) -> None:
    """Write a file for every entry of this manifest's release with the right bytes and sha256."""
    for region in manifest["regions"]:
        for entries in region["layers"].values():
            for e in entries:
                _write(dist / region["id"] / e["file"], e)
    for pack in manifest["base"]:
        for e in pack["layers"]["basemap"]:
            _write(dist / "base" / e["file"], e)


def _write(path: Path, entry: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    data = b"x" * entry["bytes"]
    path.write_bytes(data)
    entry["sha256"] = hashlib.sha256(data).hexdigest()


@pytest.fixture
def doc():
    return copy.deepcopy(MANIFEST)


def test_local_assets_lists_every_entry_of_this_release(tmp_path, doc):
    write_assets(tmp_path, doc)
    assets = local_assets(doc, tmp_path)
    expected = [e["file"] for r in doc["regions"] for es in r["layers"].values() for e in es]
    expected += [e["file"] for p in doc["base"] for e in p["layers"]["basemap"]]
    assert sorted(a.file for a in assets) == sorted(expected)
    assert {a.label for a in assets} == {"veneto", "base"}
    assert all(
        isinstance(a, Asset) and a.path.exists() and a.bytes == a.path.stat().st_size
        for a in assets
    )


def test_missing_file_fails(tmp_path, doc):
    write_assets(tmp_path, doc)
    (tmp_path / "veneto" / "veneto-trails.v1.sqlite").unlink()
    with pytest.raises(ReleaseError, match="veneto-trails.v1.sqlite: missing"):
        local_assets(doc, tmp_path)


def test_wrong_size_and_wrong_sha_fail(tmp_path, doc):
    write_assets(tmp_path, doc)
    target = tmp_path / "veneto" / "veneto-places.v1.sqlite"
    target.write_bytes(b"y" * 1234)  # same size as the fixture entry, different content
    with pytest.raises(ReleaseError, match="veneto-places.v1.sqlite: sha256 mismatch"):
        local_assets(doc, tmp_path)
    target.write_bytes(b"short")
    with pytest.raises(ReleaseError, match=r"veneto-places.v1.sqlite: 5 bytes, manifest says 1234"):
        local_assets(doc, tmp_path)


def test_carried_entries_are_not_required_locally(tmp_path, doc):
    write_assets(tmp_path, doc)
    carried = copy.deepcopy(doc["regions"][0]["layers"]["curvature"][0])
    carried["url"] = carried["url"].replace("data-2026-11", "data-2026-10")
    doc["regions"][0]["layers"]["curvature"].append(carried)
    assets = local_assets(doc, tmp_path)  # does not raise; the carried file is on an older release
    assert sum(a.file == "veneto-curvature.v1.sqlite" for a in assets) == 1
    assert carried_count(doc) == 1


def test_every_layer_of_a_base_pack_is_checked_not_only_its_basemap(tmp_path, doc):
    # The schema allows a base pack only basemap today; a layer added later must not be named by
    # the manifest and missing from the release.
    write_assets(tmp_path, doc)
    landcover = copy.deepcopy(doc["base"][0]["layers"]["basemap"][0])
    landcover["file"] = "base-triveneto-landcover.v1.pmtiles"
    landcover["url"] = landcover["url"].replace("-basemap.", "-landcover.")
    doc["base"][0]["layers"]["landcover"] = [landcover]
    with pytest.raises(ReleaseError, match="base-triveneto-landcover.v1.pmtiles: missing"):
        local_assets(doc, tmp_path)


def bumped(doc: dict, tmp_path: Path) -> tuple[dict, dict]:
    """A same-month re-run after a curvature bump: v2 built now, v1 carried at this tag.

    Returns the new manifest and the previous one (this month's first run, which built v1).
    """
    previous = copy.deepcopy(doc)
    curvature = doc["regions"][0]["layers"]["curvature"]
    v1 = copy.deepcopy(curvature[0])
    v2 = curvature[0]
    v2["layer_schema_version"] = 2
    v2["file"] = "veneto-curvature.v2.sqlite"
    v2["url"] = v2["url"].replace(".v1.", ".v2.")
    write_assets(tmp_path, doc)  # writes v2 and every other file built this run
    curvature.append(v1)  # carried from the first run: this tag, not in dist
    return doc, previous


def test_a_file_already_on_this_release_is_accepted_and_not_uploaded(tmp_path, doc):
    doc, previous = bumped(doc, tmp_path)
    assets = local_assets(doc, tmp_path, previous=previous)
    names = [a.file for a in assets]
    assert "veneto-curvature.v2.sqlite" in names and "veneto-curvature.v1.sqlite" not in names
    with pytest.raises(ReleaseError, match="veneto-curvature.v1.sqlite: missing"):
        local_assets(doc, tmp_path)  # without the previous manifest it is just missing


def test_a_file_the_previous_manifest_lists_with_another_sha_is_missing(tmp_path, doc):
    doc, previous = bumped(doc, tmp_path)
    previous["regions"][0]["layers"]["curvature"][0]["sha256"] = "c" * 64
    with pytest.raises(ReleaseError, match="veneto-curvature.v1.sqlite: missing"):
        local_assets(doc, tmp_path, previous=previous)


def test_a_file_the_previous_manifest_lists_on_another_release_is_missing(tmp_path, doc):
    doc, previous = bumped(doc, tmp_path)
    previous = json.loads(json.dumps(previous).replace("data-2026-11", "data-2026-10"))
    with pytest.raises(ReleaseError, match="veneto-curvature.v1.sqlite: missing"):
        local_assets(doc, tmp_path, previous=previous)


def test_asset_names_must_be_unique_in_the_release(tmp_path, doc):
    doc["regions"][0]["layers"]["places"].append(copy.deepcopy(ENTRY))
    write_assets(tmp_path, doc)
    with pytest.raises(ReleaseError, match="veneto-trails.v1.sqlite: named twice"):
        local_assets(doc, tmp_path)


def live_asset(entry: dict, **changes: object) -> dict:
    """The entry's file as `gh api repos/<owner>/<repo>/releases/<id>/assets` lists it once it is
    up (the fields read), with `changes` on top."""
    return {
        "name": entry["file"],
        "size": entry["bytes"],
        "state": "uploaded",
        "digest": f"sha256:{entry['sha256']}",
        **changes,
    }


def published(manifest: dict) -> list[dict]:
    """The releases as `gh api repos/<owner>/<repo>/releases` lists them when every file is where
    `manifest` says and as it says."""
    tags: dict[str, list[dict]] = {}
    for _, e in iter_entries(manifest):
        tags.setdefault(url_tag(e["url"]), []).append(live_asset(e))
    return [rel(tag) | {"assets": assets} for tag, assets in tags.items()]


def test_no_file_is_damaged_when_every_release_has_what_the_manifest_names(doc):
    old = doc["regions"][0]["layers"]["trails"][0]
    old["url"] = old["url"].replace("data-2026-11", "data-2026-09")
    assert damaged_files(doc, published(doc)) == {}


@pytest.mark.parametrize(
    "changes",
    [
        pytest.param({"digest": "sha256:" + "0" * 64}, id="replaced"),
        pytest.param({"digest": None}, id="no-digest"),
        pytest.param({"state": "starter"}, id="an-upload-that-never-finished"),
        pytest.param({"name": "gone"}, id="gone"),
    ],
)
def test_a_file_that_is_not_as_the_manifest_names_it_is_damaged(doc, changes):
    releases = published(doc)
    next(a for a in releases[0]["assets"] if a["name"] == "veneto-trails.v1.sqlite").update(changes)
    assert damaged_files(doc, releases) == {"veneto": ["veneto-trails.v1.sqlite"]}


def test_every_file_of_a_deleted_release_is_damaged(doc):
    assert set(damaged_files(doc, [])) == {"veneto", "base"}


TRAILS = "veneto/veneto-trails.v1.sqlite"


def trails_entry(doc: dict) -> dict:
    return doc["regions"][0]["layers"]["trails"][0]


def test_every_file_is_new_on_a_release_without_assets(tmp_path, doc):
    write_assets(tmp_path, doc)
    plan = plan_uploads(doc, tmp_path, [])
    assert plan.new == [f"{a.label}/{a.file}" for a in local_assets(doc, tmp_path)]
    assert (plan.changed, plan.unchanged) == ([], [])


def test_a_file_the_release_already_has_is_not_uploaded_again(tmp_path, doc):
    write_assets(tmp_path, doc)
    plan = plan_uploads(doc, tmp_path, [live_asset(trails_entry(doc))])
    assert plan.unchanged == [TRAILS]
    assert TRAILS not in plan.new and plan.changed == []


@pytest.mark.parametrize(
    "changes",
    [
        pytest.param({"digest": f"sha256:{'0' * 64}"}, id="other-content"),
        pytest.param({"digest": None}, id="no-digest"),
        pytest.param({"digest": "sha512:abc"}, id="another-kind-of-digest"),
        pytest.param({"state": "starter"}, id="an-upload-that-never-finished"),
        pytest.param({"size": 1}, id="another-size"),
    ],
)
def test_a_live_file_that_may_differ_is_uploaded_again(tmp_path, doc, changes):
    write_assets(tmp_path, doc)
    plan = plan_uploads(doc, tmp_path, [live_asset(trails_entry(doc), **changes)])
    assert plan.changed == [TRAILS]
    assert TRAILS not in plan.new and plan.unchanged == []


@pytest.mark.parametrize("field", ["digest", "state", "size"])
def test_a_live_file_without_a_field_is_uploaded_again(tmp_path, doc, field):
    write_assets(tmp_path, doc)
    asset = live_asset(trails_entry(doc))
    del asset[field]
    assert plan_uploads(doc, tmp_path, [asset]).changed == [TRAILS]


def test_files_the_manifest_does_not_name_under_this_tag_are_left_out(tmp_path, doc):
    """manifest.json has its own upload, and a carried file lives on an older release."""
    write_assets(tmp_path, doc)
    carried = copy.deepcopy(trails_entry(doc))
    carried["file"] = "veneto-trails.v0.sqlite"
    carried["url"] = carried["url"].replace("data-2026-11", "data-2026-10")
    doc["regions"][0]["layers"]["trails"].append(carried)
    plan = plan_uploads(doc, tmp_path, [{"name": "manifest.json"}, {"name": "old.sqlite"}])
    assert len(plan.new) == len(local_assets(doc, tmp_path))
    assert (plan.changed, plan.unchanged) == ([], [])


def test_a_file_only_the_release_has_is_left_there(tmp_path, doc):
    """After a schema bump release-check accepts the month's first v1 without it being in dist."""
    doc, _ = bumped(doc, tmp_path)
    v1 = doc["regions"][0]["layers"]["curvature"][1]
    plan = plan_uploads(doc, tmp_path, [live_asset(v1)])
    assert plan.unchanged == ["veneto/veneto-curvature.v1.sqlite"]
    assert "veneto/veneto-curvature.v2.sqlite" in plan.new and plan.changed == []


@pytest.mark.parametrize(
    "changes",
    [
        pytest.param({"digest": "sha256:" + "0" * 64}, id="other-content"),
        pytest.param({"digest": None}, id="no-digest"),
        pytest.param({"state": "starter"}, id="an-upload-that-never-finished"),
    ],
)
def test_a_file_only_the_release_has_must_be_the_one_the_manifest_names(tmp_path, doc, changes):
    """There is nothing to replace it with, and a client would refuse it: no manifest names it."""
    doc, _ = bumped(doc, tmp_path)
    v1 = doc["regions"][0]["layers"]["curvature"][1]
    with pytest.raises(ReleaseError, match=r"veneto-curvature.v1.sqlite: .*no file to replace it"):
        plan_uploads(doc, tmp_path, [live_asset(v1, **changes)])


def test_a_file_neither_in_dist_nor_on_the_release_stops_the_upload(tmp_path, doc):
    write_assets(tmp_path, doc)
    (tmp_path / TRAILS).unlink()
    with pytest.raises(ReleaseError, match=r"veneto-trails.v1.sqlite: missing"):
        plan_uploads(doc, tmp_path, [])


@pytest.mark.parametrize("live", [None, {"message": "Not Found"}, [{"size": 1}], ["x"]])
def test_an_answer_that_is_no_asset_list_is_refused(tmp_path, doc, live):
    write_assets(tmp_path, doc)
    with pytest.raises(ReleaseStateError, match="assets"):
        plan_uploads(doc, tmp_path, live)


def test_release_notes_name_regions_layers_timestamps_and_carried(doc):
    text = release_notes(doc, carried=2)
    assert text.startswith("# Map data 2026-11")
    assert (
        "- veneto: basemap 2026-06-07T23:59:58Z, terrain n/a, trails 2026-10-31T20:21:00Z" in text
    )
    assert "base pack triveneto" in text and "2 entries carried from earlier releases" in text


def test_release_notes_name_the_release_that_holds_a_kept_region(doc):
    for entries in doc["regions"][0]["layers"].values():
        for e in entries:
            e["url"] = e["url"].replace("/data-2026-11/", "/data-2026-09/")
    text = release_notes(doc, carried=carried_count(doc))
    assert "- veneto (files of data-2026-09): basemap 2026-06-07T23:59:58Z" in text


def test_release_notes_end_with_the_credits_of_their_regions(doc):
    text = release_notes(doc, carried=0)
    assert text.endswith("\n\n" + credits_section(["veneto"]))


def test_nothing_of_a_kept_region_is_asked_for_or_uploaded(tmp_path, doc):
    kept = copy.deepcopy(doc["regions"][0]) | {"id": "liguria"}
    for entries in kept["layers"].values():
        for e in entries:
            e["file"] = e["file"].replace("veneto-", "liguria-")
            e["url"] = e["url"].replace("veneto-", "liguria-").replace("2026-11", "2026-09")
    write_assets(tmp_path, doc)
    doc["regions"].append(kept)
    assert {a.label for a in local_assets(doc, tmp_path)} == {"veneto", "base"}


def rel(
    tag: str,
    *,
    manifest: bool = True,
    draft: bool = False,
    prerelease: bool = False,
    created: str | None = None,
) -> dict:
    """One release as `gh api repos/<owner>/<repo>/releases` returns it (the fields used)."""
    assets = [{"name": "veneto-trails.v1.sqlite"}]
    if manifest:
        assets.append({"name": "manifest.json"})
    month = tag.removeprefix("data-") if re.fullmatch(r"data-\d{4}-\d{2}", tag) else "2026-01"
    return {
        "tag_name": tag,
        "draft": draft,
        "prerelease": prerelease,
        "created_at": created or f"{month}-01T03:00:00Z",
        "assets": assets,
    }


THIS = "data-2026-11"


@pytest.mark.parametrize(
    ("releases", "expected", "warned"),
    [
        pytest.param([], None, [], id="no-releases"),
        pytest.param(
            [rel(THIS, manifest=False)],
            None,
            [f"{THIS} has no manifest.json"],
            id="only-this-tag-without-manifest",
        ),
        pytest.param(
            [rel(THIS, manifest=False), rel("data-2026-10")],
            "data-2026-10",
            [f"{THIS} has no manifest.json"],
            id="this-tag-newest-without-manifest",
        ),
        pytest.param(
            [rel(THIS, manifest=False), rel("data-2026-10", manifest=False), rel("data-2026-09")],
            "data-2026-09",
            [f"{THIS} has no manifest.json", "data-2026-10 has no manifest.json"],
            id="older-orphan-without-manifest-is-skipped",
        ),
        pytest.param(
            [rel("data-2026-09"), rel("data-2026-10"), rel("data-2026-08")],
            "data-2026-10",
            [],
            id="ordered-by-tag-name-not-list-order",
        ),
        pytest.param(
            [
                rel("data-2026-12", manifest=False, draft=True),
                rel("data-2026-10", draft=True),
                rel("data-2026-09", prerelease=True),
                rel("data-2026-08"),
            ],
            "data-2026-08",
            [],
            id="drafts-and-prereleases-ignored",
        ),
        pytest.param(
            [rel("data-2026-10"), rel("data-2026-07-hotfix", manifest=False), rel("data-ci")],
            "data-2026-10",
            [],
            id="non-monthly-tags-are-not-candidates",
        ),
        pytest.param(
            [rel("v2.0.0", manifest=False, created="2026-10-20T09:00:00Z"), rel("data-2026-10")],
            "data-2026-10",
            ["clients would see a non-data release as latest"],
            id="package-release-newest",
        ),
        pytest.param(
            [rel("v2.0.0", manifest=False, created="2026-09-20T09:00:00Z"), rel("data-2026-10")],
            "data-2026-10",
            [],
            id="older-package-release-is-fine",
        ),
    ],
)
def test_choose_previous(releases, expected, warned):
    tag, warnings = choose_previous(releases, THIS)
    assert tag == expected
    assert len(warnings) == len(warned)
    for text, warning in zip(warned, warnings, strict=True):
        assert text in warning


def test_choose_previous_warns_that_this_run_repairs_its_own_release():
    _, warnings = choose_previous([rel(THIS, manifest=False), rel("data-2026-10")], THIS)
    assert "this run" in warnings[0]


def test_choose_previous_says_an_older_orphan_was_never_seen():
    releases = [rel(THIS, manifest=False), rel("data-2026-10", manifest=False), rel("data-2026-09")]
    _, warnings = choose_previous(releases, THIS)
    assert "orphan" in warnings[1]


@pytest.mark.parametrize(
    ("release", "releases"),
    [
        pytest.param(THIS, [rel("data-2026-12", manifest=False), rel("data-2026-10")], id="later"),
        pytest.param(
            "data-2026-12", [rel(THIS, manifest=False), rel("data-2026-10")], id="earlier-month"
        ),
        pytest.param("data-2026-12", [rel(THIS, manifest=False)], id="no-manifest-anywhere"),
    ],
)
def test_choose_previous_refuses_a_newest_release_without_manifest(release, releases):
    newest = max(r["tag_name"] for r in releases)
    with pytest.raises(ReleaseStateError) as exc:
        choose_previous(releases, release)
    message = str(exc.value)
    assert f"latest data release {newest} has no manifest.json" in message
    assert "re-run that month" in message
    assert f"gh release delete {newest} --cleanup-tag" in message


@pytest.mark.parametrize(
    "releases",
    [
        pytest.param({"tag_name": THIS}, id="not-a-list"),
        pytest.param(None, id="null"),
        pytest.param(["data-2026-10"], id="not-an-object"),
        pytest.param([{"tag_name": "data-2026-10", "draft": False}], id="missing-fields"),
        pytest.param([{**rel("data-2026-10"), "assets": [{}]}], id="asset-without-name"),
        pytest.param([{**rel("data-2026-10"), "assets": None}], id="assets-not-a-list"),
    ],
)
def test_choose_previous_rejects_input_that_is_not_a_releases_list(releases):
    with pytest.raises(ReleaseStateError, match="releases"):
        choose_previous(releases, THIS)
