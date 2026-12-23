# First Checks and Regions Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Settle whether on-device routing is feasible, and publish fourteen more regions without straining the free providers.

**Architecture:** Two throwaway spikes answer the routing unknowns and leave only an ADR behind. The pipeline then learns regions made of several extracts, downloads each extract once per run in its own job, and takes a tile file from the previous release when nothing behind it changed.

**Tech Stack:** Python 3.12+ with uv, pytest, ruff, click; osmium, versatiles; GitHub Actions; pyvalhalla 3.9.3 and valhalla-mobile 0.6.6 in the spikes only.

**Spec:** `docs/superpowers/specs/2026-12-23-regions-roads-and-routing-design.md` (approved 2026-12-23), sections 1 and 5 and *Order* steps 1 and 2. The map half of step 2 is `2026-12-23-fuller-map.md`.

## Global Constraints

- Nothing about the consuming apps in code, docs, tests or commits.
- The owner approved committing, pushing to `main` and the full `build-maps.yml` run on 2026-12-23. Tagging a version still needs the owner's word.
- Simulator first (owner, 2026-12-23): no task waits for the phone. What only a phone can tell is measured when one is reachable, and until then is written down as not measured.
- `download.versatiles.org` and `download.geofabrik.de` see each file at most once per run; no reruns for convenience.
- Release assets under 1.9 GiB each. `test` region end to end under 5 minutes.
- Region ids are permanent once released.
- Adding a manifest field keeps `manifest_version`; adding a column keeps `layer_schema_version`. Each goes into the schema and `docs/data-format.md` in the same commit.
- Before every commit, from `pipeline/`: `uv run pytest && uv run ruff check . && uv run ruff format --check .`
- Spike code stays in the session scratchpad and is never committed.

## Review Focus

- The previous release's file is missing or damaged when a job wants to reuse it: the job builds the file normally and says so. (Task 5)
- VersaTiles gives no ETag: the file is rebuilt, never assumed unchanged. (Task 5)
- Two extracts of one region carry different dates, so a road at the border exists in two versions: the build stops with a clear message. (Task 3)
- One extract job fails while Geofabrik refuses the runner: rerunning the failed jobs fetches only that extract, and nothing is published meanwhile. (Task 4)
- A places file made before `name_fr` existed: `MaqsData` still opens it. (Task 6)

---

### Task 1: Routing gate on the iPhone (spike)

**Files:** scratchpad only. Deliverable: a results table for Task 2's ADR.

- [ ] **Step 1:** Make a one-screen iOS app linking `valhalla-mobile` 0.6.6. Bundle id `dev.maqs.routing-spike`, Release configuration, automatic signing. Copy in the Trentino-South Tyrol tiles built with pyvalhalla 3.9.3.
- [ ] **Step 2:** On launch it computes seven trips, each five times, with costing `motorcycle`, once with default options and once with `use_highways: 0, use_curvature: 1`: Trento–Bolzano, Bolzano–Cortina, Riva–Bolzano, Merano–Bressanone, Rovereto–Feltre, Trento–Canazei, Cles–Riva. It shows and logs the first and the median time per trip and the `phys_footprint` before and at the peak.
- [ ] **Step 3:** Build the same app without the package and compare the two thinned sizes: `xcodebuild -exportArchive` with `thinning` set to the phone's model, reading `App Thinning Size Report.txt`.
- [ ] **Step 4:** Run it on the simulator first: every trip must compute and match the Mac's distances. Then install on the phone with `xcrun devicectl device install app`, launch, and read the results. If the phone isn't reachable, record the simulator's results as correctness only, mark speed and memory as open, and go on with Task 2.
- [ ] **Step 5:** Compare with the gate: every median under 0.3 s, under 200 MB extra memory, under 20 MB added size. Check that curvy distances match the Mac's within 1 %. Uninstall the spike app from the phone.

### Task 2: One routing graph for all regions (spike), and the ADR

**Files:**
- Modify: `docs/decisions.md` (append ADR 0035, *On-device routing: Valhalla, one graph for all regions*)

- [ ] **Step 1:** Download the twelve own extracts of Task 6's table into the scratchpad cache, each once. Filter each with `osmium tags-filter <in> w/highway w/route=ferry r/type=restriction n/barrier n/highway`, then `osmium merge`.
- [ ] **Step 2:** Run `valhalla_build_tiles` with `mjolnir.concurrency 4` under `/usr/bin/time -l`, while sampling the size of its work folder every 5 s. Record filtered size, wall time, peak memory, peak disk and tile size.
- [ ] **Step 3:** Compare with a standard `ubuntu-24.04` runner: 16 GB memory and 14 GB guaranteed disk. It passes with peak memory under 12 GB and peak disk, input included, under 11 GB. If not, build three groups (Italy, Slovenia and Austria; Switzerland and France; Germany) and record what each needs.
- [ ] **Step 4:** Cut the tiles for `trentino-alto-adige` and `austria-west` by box and compute Bolzano–Innsbruck with both installed. Expected: the same length as on the full graph.
- [ ] **Step 5:** Write ADR 0035: context, the engines compared (from the spec), both spikes' numbers, the decision or the owner's question if a gate failed, consequences. State plainly that a real runner has not built it yet.
- [ ] **Step 6:** Commit: `docs(adr): on-device routing measured on an iPhone and as one graph`

### Task 3: Regions made of several extracts

**Files:**
- Modify: `config/schemas/regions.schema.json`, `pipeline/src/maqs/config.py`, `pipeline/src/maqs/osm/extract.py`, `pipeline/src/maqs/cli.py`
- Test: `pipeline/tests/test_config.py`, `pipeline/tests/test_osm_extract.py`, `pipeline/tests/test_cli.py`

**Interfaces:**
- Produces: `osm.geofabrik` accepts a string or a non-empty list of unique strings. `Region.extracts: tuple[str, ...]` replaces every read of `region.osm["geofabrik"]`. `region_extract_ids(ctx: BuildContext) -> tuple[str, ...]` replaces `region_extract_id`. `geofabrik_pbf(ctx) -> Path` keeps its signature. `maqs regions --json` gives each region `"extracts": [...]` (own, then places neighbours) in place of `"geofabrik"`.

- [ ] **Step 1: Failing tests**
  - `test_a_region_names_one_or_several_extracts`: a string gives a one-item tuple, `[europe/switzerland, europe/liechtenstein]` both in order, `[]` a ConfigError.
  - `test_geofabrik_pbf_of_one_extract_is_the_download_itself`: the path is the cached download and osmium isn't called.
  - `test_geofabrik_pbf_merges_several_extracts_into_the_regions_cache`: with two fixture extracts sharing a node, the result is `<cache>/<region>/source.osm.pbf` and holds the node once.
  - `test_extracts_of_different_dates_are_refused`: two different `osmosis_replication_timestamp`s raise `FetchError` naming both extracts and dates.
  - `test_hiking_pbf_of_a_merged_region_sits_in_the_regions_cache`: `<cache>/<region>/source-hiking.osm.pbf`.
  - `test_regions_json_lists_each_regions_extracts`: `veneto` gives nord-est, austria, nord-ovest.
- [ ] **Step 2:** `uv run pytest tests/test_config.py tests/test_osm_extract.py tests/test_cli.py`. Expected: the new tests fail.
- [ ] **Step 3:** Implement. `places_pbf` iterates `region_extract_ids(ctx) + places_neighbours`.
- [ ] **Step 4:** Whole suite and ruff pass.
- [ ] **Step 5:** Commit: `feat(pipeline): a region may be cut from several Geofabrik extracts`

### Task 4: Each extract downloaded once, each job given only its own

**Files:**
- Modify: `.github/workflows/build-maps.yml`, `.claude/rules/ci-release.md`, `.claude/skills/add-region/SKILL.md`, `docs/decisions.md` (amend ADR 0013 and ADR 0020)
- Test: `pipeline/tests/test_workflows.py`, `pipeline/tests/test_workflow_steps.py`

**Interfaces:**
- Consumes: `extracts` per region from Task 3.
- Produces: `prepare` outputs `targets` as `[{"id": "...", "extracts": ["..."]}]` and `extracts` as the unique list for this run's targets. A new `extract` matrix job (`max-parallel: 3`) uploads `osm-<extract with - for />` with one-day retention, holding the `.osm.pbf` and its `.md5`.

- [ ] **Step 1: Failing tests**
  - `test_each_extract_is_downloaded_by_one_job`: the matrix is `prepare`'s `extracts` and no other job calls `maqs fetch`.
  - `test_a_region_job_takes_only_its_own_extracts`: the plan step, run on the committed config with `REGION=trentino-alto-adige`, plans four extracts; with `REGION=base`, none.
  - `test_a_failed_extract_stops_the_release`: `build` needs `extract`, and `release` needs `build`.
- [ ] **Step 2:** `uv run pytest tests/test_workflows.py tests/test_workflow_steps.py`. Expected: FAIL.
- [ ] **Step 3:** Implement. Remove the shared extract cache and its newest-cache fallback: with these extracts it would pass GitHub's 10 GB cache limit. Keep the download's retry and backoff. Fetching runs `maqs fetch`; each region job downloads its artifacts into `.cache/geofabrik/`. Raise the disk check to 9 GB after the artifacts are in place.
- [ ] **Step 4:** Tests pass, and `actionlint` if installed.
- [ ] **Step 5:** Amend the ADRs with the reason and how to recover: *Re-run failed jobs*, which reuses the extracts already uploaded. Update the rule and the skill's step 2.
- [ ] **Step 6:** Commit: `ci(build-maps): download each extract once and hand jobs only their own`

### Task 5: Reuse a tile file whose source did not change

**Files:**
- Create: `pipeline/src/maqs/reuse.py`, `pipeline/tests/test_reuse.py`
- Modify: `pipeline/src/maqs/context.py`, `steps/base.py`, `steps/tiles.py`, `validate.py`, `manifest.py`, `cli.py`, `config/schemas/manifest.schema.json`, `docs/data-format.md`, `.github/workflows/build-maps.yml`, `docs/decisions.md` (ADR 0036)
- Test: also `test_steps_base.py`, `test_steps_tiles.py`, `test_manifest.py`, `test_cli.py`

**Interfaces:**
- Produces:
  - `source_version(url: str) -> str | None`: the ETag of a HEAD request after redirects, None without one or on any network error.
  - `build_key(*, layer: str, schema_version: int, source: str, version: str, settings: Sequence[str]) -> str`: SHA-256 hex of the canonical JSON.
  - `fetch_previous(entry: dict, dst: Path) -> bool`: downloads `entry["url"]`, checks `bytes` and `sha256`, renames into place; False and nothing left behind on any failure.
  - `BuildContext.previous: dict | None = None`; `maqs build --previous PATH`.
  - `Step.build_key(ctx) -> str | None`, None by default; the four `_VersatilesStep` layers return one, whose `settings` are the arguments except the output path, plus the versatiles version.
  - `StepResult.status` gains `"reused"`. `OutputInfo.build_key: str | None`. Manifest file entries gain optional `build_key`, a 64-character hex string.

- [ ] **Step 1: Failing tests**
  - `test_the_key_changes_with_each_input`: layer, schema version, source, version and settings each give a new key; the same inputs give the same one.
  - `test_no_etag_means_no_key_and_a_build`
  - `test_an_unchanged_file_is_taken_from_the_previous_release`: status `reused`, `build` not called, `data_date` is the previous entry's and the file still passes `validate_output`.
  - `test_a_changed_box_or_source_builds`
  - `test_a_missing_or_damaged_previous_file_builds`: 404, wrong size and wrong hash each end as `built`, with a warning and no partial file.
  - `test_force_never_reuses`
  - `test_a_reused_file_is_published_under_the_new_release`: the entry's URL has the new tag; hash, date and key are unchanged.
  - `test_a_manifest_without_keys_builds_everything`
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement. Reuse sits in `run_step`, between the outputs-present check and `build`. `build-maps.yml` fetches the previous manifest in `prepare`, passes it as an artifact, and calls `maqs build --previous`.
- [ ] **Step 4:** Suite, ruff, and `uv run maqs build --region test` in under 5 minutes.
- [ ] **Step 5:** Document the field and the rule. ADR 0036 says why files are copied rather than linked (the one-release window stays) and that clients compare SHA-256, so a reused file is not an update for anyone.
- [ ] **Step 6:** Commit: `feat(pipeline): take unchanged tile files from the previous release`

### Task 6: French place names

**Files:**
- Modify: `pipeline/src/maqs/sqlite_out.py`, `pipeline/src/maqs/places/step.py`, `docs/data-format.md`, `Sources/MaqsData/Places/Places.swift`, `Sources/MaqsData/Store/LayerFile.swift`, the public place record in `Sources/MaqsData/Public/`
- Test: `pipeline/tests/test_steps_places.py`, `Tests/MaqsDataTests/` (the places suites and `Support/LayerFileWriter.swift`)

**Interfaces:**
- Produces: `places.name_fr` and an FTS column of the same name; the French name under the key `fr` of the public place record's `localizedNames`, like the other languages. `LayerFile.hasFrenchNames: Bool`, found like `hasJunctions`. `layer_schema_version` stays 1.

- [ ] **Step 1: Failing tests:** `name:fr` is stored and found by search (pipeline and Swift); a places file without the column opens, searches and returns nil for it (Swift).
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement; the SELECT uses `NULL` when the column is absent.
- [ ] **Step 4:** Pipeline suite, `swift build` and `swift test`, both with `-Xswiftc -warnings-as-errors`. Leave the fixtures alone: they are the old-file case until the next `/update-fixtures`.
- [ ] **Step 5:** Commit: `feat(places): French names`

### Task 7: The fourteen regions

**Files:**
- Modify: `config/regions.yaml`, `README.md`, `docs/architecture.md`, `docs/decisions.md` (ADR 0037)
- Test: `pipeline/tests/test_config.py`

**Interfaces:** ids follow Geofabrik's spelling, except the Italian regions, which use their own names as the existing ones do. Boxes are the relations' bounds rounded outward to four decimals. Relation ids and bounds were read from Nominatim on 2026-12-23.

| id | en / it | `osm.geofabrik` | `clip.admin` | bbox | `places.neighbours` |
|---|---|---|---|---|---|
| `lombardia` | Lombardy / Lombardia | italy/nord-ovest | 44879 | 8.4978, 44.6799, 11.4277, 46.6354 | italy/nord-est, switzerland |
| `piemonte-valle-d-aosta` | Piedmont and Aosta Valley / Piemonte e Valle d'Aosta | italy/nord-ovest | 44874, 45155 | 6.6272, 44.0597, 9.2143, 46.4643 | switzerland, france/rhone-alpes, france/provence-alpes-cote-d-azur |
| `liguria` | Liguria / Liguria | italy/nord-ovest | 301482 | 7.4951, 43.7756, 10.0716, 44.6765 | italy/centro, italy/nord-est, france/provence-alpes-cote-d-azur |
| `emilia-romagna` | Emilia-Romagna / Emilia-Romagna | italy/nord-est, italy/centro | 42611 | 9.1979, 43.7308, 12.7560, 45.1396 | italy/nord-ovest |
| `toscana` | Tuscany / Toscana | italy/centro | 41977 | 9.6867, 42.2376, 12.3723, 44.4726 | italy/nord-est, italy/nord-ovest |
| `austria-west` | Western Austria / Austria occidentale | austria | 74942, 52343, 86539 | 9.5307, 46.6513, 13.9962, 48.0415 | switzerland, liechtenstein, germany/bayern, germany/baden-wuerttemberg, italy/nord-est |
| `austria-east` | Eastern Austria / Austria orientale | austria | 52345, 35183, 102303, 77189, 109166, 76909 | 12.6568, 46.3722, 17.1608, 49.0206 | slovenia, germany/bayern, italy/nord-est |
| `switzerland` | Switzerland and Liechtenstein / Svizzera e Liechtenstein | switzerland, liechtenstein | 51701, 1155955 | 5.9559, 45.8179, 10.4922, 47.8085 | austria, italy/nord-ovest, italy/nord-est, germany/baden-wuerttemberg, germany/bayern, france/rhone-alpes |
| `slovenia` | Slovenia / Slovenia | slovenia | 218657 | 13.3754, 45.4214, 16.5968, 46.8767 | italy/nord-est, austria, croatia |
| `bayern` | Bavaria / Baviera | germany/bayern | 2145268 | 8.9763, 47.2701, 13.8397, 50.5648 | austria, germany/baden-wuerttemberg, switzerland |
| `baden-wuerttemberg` | Baden-Württemberg / Baden-Württemberg | germany/baden-wuerttemberg | 62611 | 7.5117, 47.5324, 10.4957, 49.7913 | germany/bayern, germany/rheinland-pfalz, switzerland, austria |
| `rheinland-pfalz` | Rhineland-Palatinate / Renania-Palatinato | germany/rheinland-pfalz | 62341 | 6.1122, 48.9664, 8.5084, 50.9424 | germany/baden-wuerttemberg |
| `rhone-alpes` | Rhône-Alpes / Rodano-Alpi | france/rhone-alpes | 7387, 7430, 7434, 7437, 7420, 7378, 7425, 7407 | 3.6884, 44.1151, 7.1860, 46.5200 | switzerland, italy/nord-ovest, france/provence-alpes-cote-d-azur |
| `provence-alpes-cote-d-azur` | Provence-Alpes-Côte d'Azur / Provenza-Alpi-Costa Azzurra | france/provence-alpes-cote-d-azur | 8654 | 4.2301, 42.9820, 7.7190, 45.1267 | france/rhone-alpes, italy/nord-ovest |

Extract names are under `europe/`. All use `places.extent: bbox`. Neighbours are only extracts some region already needs, so places in a box's corner beyond them are missing; ADR 0037 records that choice and withdraws ADR 0008's 30 MB target.

- [ ] **Step 1: Failing test** `test_the_published_regions`: the eighteen non-fixture ids in file order; every new region has a clip, `places_extent == "bbox"`, and neighbours that are some region's own extract or `europe/croatia`.
- [ ] **Step 2:** Run it. Expected: FAIL. Add the entries without `expect`; it passes, as do `maqs check-config` and `maqs regions`.
- [ ] **Step 3:** Build three locally, reusing Task 2's extracts: `switzerland` (two extracts), `austria-east` (the second largest box, after `bayern`) and `rhone-alpes` (eight clip relations). Expected: every step ok, every file under 1.9 GiB, and the clip holding every relation's outline. A larger file means a split by ADR and a stop to ask.
- [ ] **Step 4:** Open the three in the demo on the simulator and check the map, the places and the hillshade at one border and one pass.
- [ ] **Step 5:** README region list, `docs/architecture.md`, ADR 0037 with the three measured sizes.
- [ ] **Step 6:** Commit: `feat(regions): the Alps, southern Germany, northern Italy, Slovenia and south-eastern France`

### Task 8: First published build

- [ ] **Step 1:** Push, wait for the three CI workflows, then dispatch.
- [ ] **Step 2:** Check that all nineteen jobs passed, the release is `latest`, and Geofabrik was asked once per extract. Record total size and run time.
- [ ] **Step 3:** Add `expect` ranges from the build reports, 0.6 and 2 times each count, as the existing regions have.
- [ ] **Step 4:** Dispatch `region=triveneto` and check that its basemap, land cover and terrain report `reused`.
- [ ] **Step 5:** Delete the *More regions* item from the README roadmap. Commit: `feat(regions): expected row counts from the first build`
