---
paths:
  - ".github/**"
  - "pipeline/tests/test_workflows.py"
  - "pipeline/src/maqs/release.py"
  - "pipeline/src/maqs/manifest.py"
---

# CI workflows and the data release

The four workflows: `pipeline.yml`, `build-maps.yml`, `swift.yml` and `claude-config.yml`; `build-maps.yml` publishes to the endpoint every installed app reads.

## Rules

- The release workflow (security-critical) publishes to the endpoint every installed app reads. The asset size limit, schema validation, checksums and the manifest's compatibility rule all run before `gh release` is called; a failed region must not produce a partial "latest". Only a full run on `main` publishes; a release is never uploaded, edited or deleted by hand.
- `build-maps.yml`: monthly cron plus `workflow_dispatch` (optional `region`, `layers`); `prepare` downloads each Geofabrik extract once and caches it, and the region legs restore that cache; a matrix job per region from `regions.yaml`; a final job assembles `manifest.json`, creates or updates the `data-YYYY-MM` release with `gh`, uploads the assets and marks it latest. Check free disk space first. Third-party actions are pinned to a commit SHA and GitHub's own `actions/*` stay at major tags (ADR 0013, `test_every_action_is_pinned`). Re-running a month replaces assets. Only `GITHUB_TOKEN`; inputs reach `run:` scripts through `env:`, never `${{ }}` inside a `run:` body.
- `swift.yml`: guards (among them `guard-edit.py --scan`, which holds Bash and human edits to the edit guard's block-level checks), then build and tests on macOS runners for the iOS Simulator and macOS using the `test`-region fixtures; `paths` filters so data-only and docs-only changes do not spend macOS minutes. For workflow patterns use the `cicd-automation:github-actions-templates` skill where installed, then verify against the current Actions docs; use `gh` for GitHub (the GitHub MCP plugin is disabled for this repo).
- `claude-config.yml` runs only the Claude Code configuration's two test files, on Ubuntu, when `.claude/**`, `CLAUDE.md`, `.gitignore` or `.mcp.json` change. Those paths stay out of `pipeline.yml`, whose smoke job requests the Geofabrik md5 and VersaTiles extracts on every run (`test_claude_config_changes_do_not_start_the_smoke_build`).

## Traps

- **`releases/latest/download/<asset>` resolves "latest" by GitHub's rules**: the most recent non-draft, non-prerelease release ordered by `created_at`, which is the tagged commit's date, not the publish date (ADR 0013). After re-uploading a month's assets, call `gh release edit <tag> --latest` explicitly. Re-running a month updates the existing release's assets with `--clobber`; it never creates a second release with the same tag or a prerelease.
- **GitHub Release assets are capped at 2 GiB**; we enforce 1.9 GiB. A region that exceeds it needs a split or a lower max zoom — decided by ADR, never by raising the limit.
- **macOS CI runners are slow and scarce.** `swift.yml` must not run on data-only or docs-only changes; use `paths` filters. Diagnose locally, batch fixes, never re-run CI casually.
- **`pipeline/tests/test_workflows.py` checks every workflow, `swift.yml` included,** and pins chosen steps, some to their exact `run:` text. A multi-line guard body is checked by content, so a comment line inside it is not pinned; `test_workflow_steps.py` runs those bodies against stubs. `pipeline.yml` runs when `swift.yml` changes. A `swift.yml` edit needs `uv run pytest` from `pipeline/` as well as the Swift checks.
- **Disk space on the Ubuntu runner is checked, not freed** (ADR 0013 has the measured figures); each `build` leg fails under 9 GB, the extracts it restores taking about 3 GB (ADR 0020). The matrix legs must not download the PBF per region: they restore the cache `prepare` warms, with `fail-on-cache-miss` (ADR 0013).
- **`gh release upload --clobber` deletes before it uploads.** If the upload fails, the old asset is gone, so on a same-month re-run the published manifest can name a file that is not there (a 404) as well as one whose SHA-256 no longer matches. `build-maps.yml` uploads `manifest.json` last; clients keep their installed data and re-fetch the manifest later (ADR 0013).
- **`gh release create` tags the default branch head — pass `--target $GITHUB_SHA`.** Without `--target`, a missing tag is created from the latest state of the default branch, not from the commit the data was built from.
- **Subset dispatches never publish; only a full run on `main` assembles the manifest.** A dispatch with `region` or `layers` builds and uploads `dist-<target>` artifacts and skips the `release` job. Publishing takes the cron or a dispatch on `main` with both inputs empty; on any other ref `prepare` logs `not on main: build only`.
- **A data release without `manifest.json` stops the next month's run.** When the newest `data-YYYY-MM` release has no manifest and is not this run's month, `maqs previous-manifest` fails the release job, because carrying over from an older manifest would end the compatibility window silently. Only the owner resolves it: a re-run while that month lasts, or `gh release delete <tag> --cleanup-tag`. The workflow never deletes a release, and deleting one is the owner's call (`CLAUDE.md`, hard rule 2).
- **A public repository's schedule stops after 60 days without activity.** GitHub then disables the cron of `build-maps.yml` until `gh workflow enable build-maps.yml`; failed scheduled runs notify whoever last changed the cron line (ADR 0013).
- **`build-maps.yml` restores every extract on every region leg** (about 3 GB since ADR 0020), whatever that region needs: the legs' disk check counts it. `pipeline.yml` caches only the nord-est extract, under its own key.
- **A cache saved by a pull request's run is scoped to `refs/pull/<n>/merge`**, and only that pull request's runs can restore it; `gh cache list` shows it beside `main`'s, often under the same key. A key picked from that list must come from a ref the run can restore: the smoke job's Geofabrik fallback lists `--ref refs/heads/main` only.
