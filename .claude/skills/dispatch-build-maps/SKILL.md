---
description: Dispatch build-maps.yml, as a subset build or as the full monthly data release, and check the result. Use only when the user asks to build or publish map data on GitHub Actions.
disable-model-invocation: true
---

# Dispatch build-maps.yml

Only `build-maps.yml` publishes data; a release is never uploaded, edited or deleted by hand.

1. Don't start a run shortly before about 23:30 UTC, when Geofabrik publishes its daily update, nor in the five hours before it when Geofabrik has been slow: extracts downloaded across it have two dates, and the regions that merge extracts refuse the mix. Choose the run. A subset run never publishes and uploads `dist-<target>` artifacts:
   ```sh
   gh workflow run build-maps.yml -f region=<id>      # or -f layers=basemap,terrain
   ```
   A full run publishes `data-YYYY-MM` for the current month, and only from `main` with `region` and `layers` empty (on any other ref `prepare` logs `not on main: build only`). The cron runs it at 03:00 UTC on the 1st:
   ```sh
   gh workflow run build-maps.yml
   ```
   Any run copies the tile files whose source and settings have not changed from the latest release (ADR 0036). When a published tile file is bad although it passed validation, add `-f reuse=false`: everything is cut again, and a full run still publishes. Use it only for that, because it asks VersaTiles for every tile again:
   ```sh
   gh workflow run build-maps.yml -f reuse=false
   ```
2. Follow it: `gh run list --workflow build-maps.yml --limit 5`, then `gh run view <id>` (add `--log-failed` for a failure). Diagnose locally before any re-run; never re-run casually. When `extract` failed because Geofabrik refused the runner, nothing was published. Report it and let the user decide: `gh run rerun <id> --failed` downloads all of the run's extracts again on a new runner, and repeating that is moving around a block, because Geofabrik blocks address ranges for abuse. When the refusals go on, the way to ask is a mail to info@geofabrik.de with the runner's address, which the user sends. For a leg that says its region "needs extracts of one date", start a fresh run instead: a rerun would reuse the same files. A failed leg can be rerun within a day of the run, while the extracts' artifact is kept (ADR 0013).
3. After a full run, check the release: `gh release view --json tagName,assets`. The release job uploads `manifest.json` last and marks the release latest last; clients fetch `releases/latest/download/manifest.json`.
4. If the newest `data-YYYY-MM` release has no `manifest.json` and is not this month's, the next run's release job fails on purpose. Only the maintainer resolves it, by a re-run within that month or by deleting that release; never delete a release yourself.
