"""Pre-publish checks for a data release and its release notes (docs/architecture.md)."""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path

from maqs.credits import credits_section
from maqs.manifest import RELEASE_TAG, iter_entries, url_tag
from maqs.validate import sha256

MANIFEST_ASSET = "manifest.json"
RELEASE_FIELDS = ("tag_name", "draft", "prerelease", "created_at", "assets")


class ReleaseError(ValueError):
    """A file the manifest names for this release is missing or differs from the manifest."""


class ReleaseStateError(ValueError):
    """The published releases are in a state the workflow must not build on without the owner."""


@dataclass(frozen=True)
class Asset:
    """A file this release uploads: its dist label, file name, local path and size in bytes."""

    label: str
    file: str
    path: Path
    bytes: int


def carried_count(manifest: dict) -> int:
    """How many entries come from earlier releases: those whose URL names another tag."""
    release = manifest["release"]
    return sum(1 for _, e in iter_entries(manifest) if url_tag(e["url"]) != release)


def _already_on(release: str, previous: dict | None) -> set[tuple[str, str]]:
    """(file, sha256) of every entry the previous manifest names under this release's tag."""
    if previous is None:
        return set()
    return {
        (e["file"], e["sha256"]) for _, e in iter_entries(previous) if url_tag(e["url"]) == release
    }


def local_assets(manifest: dict, dist: Path, previous: dict | None = None) -> list[Asset]:
    """Every file this release must upload, checked against the manifest's bytes and sha256.

    An entry under this release's tag whose file is not in `dist` passes only when `previous`,
    the manifest this run carried over from, names the same file with the same sha256 under
    this tag: an earlier run of the month uploaded it (that run built the region and this one
    didn't, or this one carries the old version after a schema bump). It is not uploaded again.
    File names must be unique in the release, which is one flat list of assets.
    """
    release = manifest["release"]
    on_release = _already_on(release, previous)
    names: set[str] = set()
    assets: list[Asset] = []
    for label, entry in iter_entries(manifest):
        if url_tag(entry["url"]) != release:
            continue  # carried from an earlier release; its file lives there
        name = entry["file"]
        if name in names:
            raise ReleaseError(f"{name}: named twice in {release}; asset names must be unique")
        names.add(name)
        path = dist / label / name
        if not path.exists():
            if (name, entry["sha256"]) in on_release:
                continue
            raise ReleaseError(f"{name}: missing (expected at {path})")
        size = path.stat().st_size
        if size != entry["bytes"]:
            raise ReleaseError(f"{name}: {size} bytes, manifest says {entry['bytes']}")
        if sha256(path) != entry["sha256"]:
            raise ReleaseError(f"{name}: sha256 mismatch")
        assets.append(Asset(label, name, path, size))
    return assets


@dataclass(frozen=True)
class Uploads:
    """This release's files as `<label>/<file>` paths, by what the upload does with each: `new`
    ones the release doesn't have, `changed` ones to replace, `unchanged` ones to leave alone."""

    new: list[str]
    changed: list[str]
    unchanged: list[str]


def _check_live(live: object) -> dict[str, dict]:
    """The release's assets by name, from the list `gh api …/releases/<id>/assets` returns."""
    if not isinstance(live, list) or not all(isinstance(a, dict) and "name" in a for a in live):
        raise ReleaseStateError("assets: expected a JSON array of release assets with names")
    return {a["name"]: a for a in live}


def _same_content(asset: dict, entry: dict) -> bool:
    """Whether GitHub says the asset is fully uploaded and has the entry's bytes and sha256."""
    return (
        asset.get("state") == "uploaded"
        and asset.get("size") == entry["bytes"]
        and asset.get("digest") == f"sha256:{entry['sha256']}"
    )


def damaged_files(manifest: dict, releases: object) -> dict[str, list[str]]:
    """The files `manifest` names that GitHub does not have as it describes them, by dist label.

    `releases` is the list `gh api repos/<owner>/<repo>/releases` returns; every entry is looked up
    on the release its URL names. A run that died while it replaced a region's files leaves some of
    them new and the manifest old, and a release somebody deleted leaves none. A client refuses
    such a file, so the region has to be built again: its entries must not go into the next
    manifest. A file without a digest counts as damaged too.
    """
    live = {r["tag_name"]: {a["name"]: a for a in r["assets"]} for r in _check_releases(releases)}
    damaged: dict[str, list[str]] = {}
    for label, entry in iter_entries(manifest):
        asset = live.get(url_tag(entry["url"]), {}).get(entry["file"])
        if asset is None or not _same_content(asset, entry):
            damaged.setdefault(label, []).append(entry["file"])
    return damaged


def plan_uploads(manifest: dict, dist: Path, live: object) -> Uploads:
    """Which of this release's files to upload, given the assets the release has now (`live`).

    Replacing an asset deletes it first, and the old manifest names it until the new one is up. So
    a file whose live asset has the same content stays, and new files are kept apart from changed
    ones, to go first: they break nothing for a client. The answer comes from the digest GitHub
    computed, not from the previous manifest, because a run that failed halfway may have replaced
    files that manifest describes. Any doubt (no digest, an unfinished upload) means an upload.

    `local_assets` has checked the files in `dist` already. One that is only on the release was
    accepted there from the previous manifest, and stays. When GitHub's content isn't the entry's,
    nothing is uploaded: there is no file to replace it with, and a client would refuse it.
    """
    on_release = _check_live(live)
    plan = Uploads([], [], [])
    for label, entry in iter_entries(manifest):
        if url_tag(entry["url"]) != manifest["release"]:
            continue
        name = entry["file"]
        path = f"{label}/{name}"
        asset = on_release.get(name)
        in_dist = (dist / path).exists()
        if asset is None:
            if not in_dist:
                raise ReleaseError(f"{name}: missing in {dist} and on {manifest['release']}")
            plan.new.append(path)
        elif not in_dist:
            if not _same_content(asset, entry):
                raise ReleaseError(
                    f"{name}: {manifest['release']} has {asset.get('digest')}, the manifest names"
                    f" sha256:{entry['sha256']}, and this run has no file to replace it"
                )
            plan.unchanged.append(path)
        elif _same_content(asset, entry):
            plan.unchanged.append(path)
        else:
            plan.changed.append(path)
    return plan


def release_notes(manifest: dict, carried: int) -> str:
    """The release notes, in Markdown.

    Each region's layers with their OSM timestamps and, for one kept from an earlier release, that
    release, the base packs, the number of carried entries, the manifest's attribution and the
    credits of DATA_LICENSE.md for the regions; CreditsError when that file lacks one.
    """
    month = manifest["release"].removeprefix("data-")
    lines = [f"# Map data {month}", "", f"Built {manifest['created_at']}.", "", "## Regions", ""]
    for region in manifest["regions"]:
        parts = []
        for layer, entries in region["layers"].items():
            stamp = entries[0]["osm_timestamp"] or "n/a"
            parts.append(f"{layer} {stamp}")
        # A region this run didn't build says which release has its files.
        tag = max(url_tag(e["url"]) for entries in region["layers"].values() for e in entries)
        since = "" if tag == manifest["release"] else f" (files of {tag})"
        lines.append(f"- {region['id']}{since}: " + ", ".join(parts))
    if manifest["base"]:
        lines += ["", "## Base packs", ""]
        lines += [
            f"- base pack {p['id']} (z0–{p['max_zoom']}): {', '.join(p['regions'])}"
            for p in manifest["base"]
        ]
    lines += [
        "",
        f"{carried} entries carried from earlier releases.",
        "",
        "Attribution: " + "; ".join(a["text"] for a in manifest["attribution"]) + ".",
        "",
        credits_section([region["id"] for region in manifest["regions"]]),
    ]
    return "\n".join(lines)


def _check_releases(releases: object) -> list[dict]:
    """The shape `gh api repos/<owner>/<repo>/releases` returns, for the fields read here."""
    if not isinstance(releases, list):
        raise ReleaseStateError("releases: expected a JSON array of releases")
    for i, r in enumerate(releases):
        if not isinstance(r, dict) or any(key not in r for key in RELEASE_FIELDS):
            raise ReleaseStateError(f"releases[{i}]: needs {', '.join(RELEASE_FIELDS)}")
        assets = r["assets"]
        if not isinstance(assets, list) or not all(
            isinstance(a, dict) and "name" in a for a in assets
        ):
            raise ReleaseStateError(f"releases[{i}]: every asset needs a name")
    return releases


def _has_manifest(release: dict) -> bool:
    return any(a["name"] == MANIFEST_ASSET for a in release["assets"])


def choose_previous(releases: object, release: str) -> tuple[str | None, list[str]]:
    """The data release whose manifest.json this run carries over from, and warnings.

    `releases` is the list the REST API returns. Candidates are the published (non-draft,
    non-prerelease) `data-YYYY-MM` releases, newest tag first; the previous release is the
    newest candidate with a `manifest.json` asset. A candidate newer than that one has no
    manifest because a run failed before its last upload. When it is this run's own tag, this
    run repairs it (a warning). When it is the newest candidate and another month, the
    workflow stops (`ReleaseStateError`): carrying over from an older manifest would silently
    end ADR 0012's window, so the owner re-runs that month or deletes the release. An older
    one is an orphan clients never read (a warning).

    The API payload does not say which release is marked latest. GitHub picks the newest
    published release by `created_at` unless one is marked explicitly, so a release that is
    newest by `created_at` and is not a data release gets a warning: clients would read
    `releases/latest/download/manifest.json` from it and find nothing.
    """
    published = [r for r in _check_releases(releases) if not r["draft"] and not r["prerelease"]]
    warnings: list[str] = []
    if published:
        newest_created = max(r["created_at"] for r in published)
        for r in published:
            if r["created_at"] == newest_created and not RELEASE_TAG.fullmatch(r["tag_name"]):
                warnings.append(
                    f"{r['tag_name']} is the newest release by created_at;"
                    " clients would see a non-data release as latest"
                )
    candidates = sorted(
        (r for r in published if RELEASE_TAG.fullmatch(r["tag_name"])),
        key=lambda r: r["tag_name"],
        reverse=True,
    )
    previous = next((r["tag_name"] for r in candidates if _has_manifest(r)), None)
    for position, r in enumerate(candidates):
        tag = r["tag_name"]
        if tag == previous:
            break
        if tag == release:
            warnings.append(f"{tag} has no manifest.json; this run repairs it")
        elif position == 0:
            raise ReleaseStateError(
                f"latest data release {tag} has no manifest.json; re-run that month or have"
                f" the owner remove it with `gh release delete {tag} --cleanup-tag`"
            )
        else:
            warnings.append(f"{tag} has no manifest.json; skipped, an orphan clients never saw")
    return previous, warnings
