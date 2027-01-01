# Decisions

Architecture decision records for maqs, newest at the bottom. Each entry is short: context, decision, consequences, and anything it contradicts in `BRIEF.md`. Facts were verified against live sources on the date given; re-verify before relying on a number that is more than a few months old.

Status values: **accepted**, **proposed** (needs the owner's go-ahead), **superseded by NNNN**.

---

## 0001 — Phase 0 verification of the brief's locked decisions

**Date:** 2026-10-07 · **Status:** accepted (findings); amended 2026-12-03: VersaTiles now sends `Retry-After` and ETags (*Amendment*, below) · **Scope:** every item under "Decisions already made" in `BRIEF.md`.

Everything was checked against the live source on 2026-10-07 (web pages, GitHub APIs, release assets, and local runs on this machine: macOS 27, Xcode 27, iOS 27 simulator, Swift 6.4). Items marked **CONTRADICTS BRIEF** need an owner decision before the phase that depends on them.

### Basemap (brief item 1)

| Fact | Verified value | Source |
|---|---|---|
| VersaTiles public server | `https://tiles.versatiles.org/tiles/osm/{z}/{x}/{y}`, TileJSON at `/tiles/osm/tiles.json`, `tile_schema: shortbread@1.0`, max zoom 14 | tiles.versatiles.org/tiles/osm/tiles.json; docs.versatiles.org/guides/use_tiles_versatiles_org.html |
| VersaTiles terms | A demo server: "free and open to everyone, but it comes without any guarantees"; per-IP rate limit (unpublished number, 429 without Retry-After); `Cache-Control: public, max-age=21600`; no ETag/Last-Modified, so every revalidation is a full download; "If you rely on a stable map server, we highly recommend hosting it yourself" | same guide |
| VersaTiles hosted `osm` is **OSM + ESA WorldCover landcover** (beta) | Required attribution: `© OpenStreetMap contributors` (ODbL) **and** `CC BY 4.0 ESA WorldCover 2021` | TileJSON `attribution`; docs.versatiles.org/basics/tilesets.html |
| VersaTiles planet download | `https://download.versatiles.org/osm.versatiles`, 66,534,652,244 bytes (62.0 GB), `Accept-Ranges: bytes`, Shortbread 1.0, OSM data of 2026-06-07 (planetiler build 2026-06-18). Dated builds roughly **quarterly** (20240101 … 20260608); `osm.versatiles` always points at the newest; pin a dated file for reproducibility | download.versatiles.org; feed-osm.xml; `versatiles probe` of the remote file |
| `versatiles convert --bbox … <https URL> out.pmtiles` is a remote range-request extract | **Measured:** test bbox (12.23,46.09,12.27,46.12) 26 tiles z0–14, 1.09 MB in 7.7 s; Veneto bbox 19,235 tiles z0–14, **238 MB in 29 s**. No planet download | local run, versatiles 5.0.0 |
| versatiles CLI | v5.0.0 (released 2026-10-04). macOS: `brew tap versatiles-org/versatiles && brew install versatiles` (installed here). Ubuntu: `.deb` and tarballs in the GitHub release, `install-unix.sh`, or `cargo install versatiles` | github.com/versatiles-org/versatiles-rs/releases |
| OSMF vector tiles | `https://vector.openstreetmap.org/shortbread_v1/{z}/{x}/{y}.mvt`, TileJSON at `/shortbread_v1/tilejson.json`, serving **Shortbread 1.1** since 2026-08-25 under the same `shortbread_v1` path; not marked experimental; `cache-control: max-age=300, stale-while-revalidate=3600` | vector.openstreetmap.org; community.openstreetmap.org/t/now-serving-shortbread-1-1-tiles/146864 |
| OSMF usage policy (operations.osmfoundation.org/policies/vector/) | Verbatim requirements: bulk downloading "is prohibited"; "Valid HTTP User-Agent identifying application. Faking another app's User-Agent WILL get you blocked. Using a library's default User-Agent is NOT recommended"; no `no-cache` headers; cache tiles per the Expiry header or at least 7 days; "Clearly display license attribution, normally in the bottom-right corner"; "Recommended: Do not hardcode any URL to vector.openstreetmap.org … switching should be possible without requiring a software update"; recommended contact email on the app store page; old tiles kept one month with updates plus two months without after a new major Shortbread version; "access may be withdrawn at any point" | policy page, fetched 2026-10-07 |
| Shortbread schema | 1.0 and 1.1 published, 1.2 draft; "A style written for version X.Y of the schema should work on any tilesets with the same MAJOR version and an equal or greater MINOR version". VersaTiles serves 1.0, OSMF serves 1.1 — same MAJOR, so a **1.0 style** works on both; 1.1-only fields (`name_xx`, access attributes) are absent on VersaTiles | shortbread-tiles.org/schema/versioning/ |

**CONTRADICTS BRIEF (minor):** the brief says both online providers "serve the same schema". They serve the same *major* version only. Decision: pin the manifest's `shortbread_version` to **1.0** and write the default style against 1.0.

**New constraint:** MapLibre Native reads PMTiles with `tile_compression` **gzip or none only**; brotli and zstd throw "Compression method not supported" (`pmtiles_file_source.cpp`, ios-v6.31.0). VersaTiles writes **brotli** by default, so the pipeline must pass `--compress gzip`. Measured cost on the test region: 1,086,226 → 1,150,240 bytes (+6 %).

**Observation:** the VersaTiles planet is roughly quarterly and currently four months behind OSM. A monthly `data-YYYY-MM` release will often ship the same basemap as the previous month while trails, places, and curvature move with Geofabrik's daily extract. Acceptable; the manifest records the basemap's `osm_timestamp` separately.

### Terrain (brief item 2)

| Fact | Verified value | Source |
|---|---|---|
| AWS Open Data Terrain Tiles | `https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png`, zoom 0–15, served today (HTTP 200, `Accept-Ranges`), but tiles carry `Last-Modified` **Nov/Dec 2017**: effectively frozen | registry.opendata.aws/terrain-tiles/; live HEAD requests; tilezen/joerd docs/use-service.md |
| Terrarium decoding | `(red * 256 + green + blue / 256) - 32768`, metres | tilezen/joerd docs/formats.md |
| Attribution | The brief's "Mapzen, USGS, NASA SRTM, EEA" is wrong. The required text is the full list in tilezen/joerd `docs/attribution.md` (ArcticDEM/NSF, Geoscience Australia, Austria DGM, Canada OGL, Copernicus EU-DEM, NOAA ETOPO1, INEGI, LINZ, Kartverket, UK Environment Agency, USGS 3DEP/GMTED2010/SRTM) plus Mapzen for the hosted service; copy it verbatim into `DATA_LICENSE.md` | github.com/tilezen/joerd/blob/master/docs/attribution.md |
| Protomaps "terrarium-z12.pmtiles (preview)" | Exists at `https://r2-public.protomaps.com/protomaps-sample-datasets/terrarium-z12.pmtiles`: 159.8 GB, z0–12, 256 px PNG, `Last-Modified` 2023-02-21, scraped from the AWS tiles, no `attribution` key, **no longer linked from the Protomaps docs** (removed in favour of Mapterhorn). A sample under a "sample-datasets" path with no update cadence | github.com/orgs/protomaps/discussions/22; docs.protomaps.com/basemaps/downloads |
| Mapterhorn (what Protomaps now links) | `https://download.mapterhorn.com/planet.pmtiles`: z0–12, 355.6 GB, `Last-Modified` 2026-09-11, **512 px WebP terrarium**, attribution `© Mapterhorn` plus per-source credits in `https://download.mapterhorn.com/attribution.json` (151 sources; for our area: TINITALY 10 m INGV CC BY 4.0, Trentino LiDAR 5 m CC BY 2.5, Bolzano 2.5 m CC0, Slovenia 1 m CC BY 4.0, Austria 1 m CC BY 4.0, Copernicus GLO-30). Zoom 13–17 in regional archives named by z6 tile (`6-34-22.pmtiles` covers the test region) | mapterhorn.com/data-access/; attribution.json; live HEAD |
| `pmtiles extract` from a remote archive is a range-request extract | **Measured, test bbox z0–12:** Protomaps sample 13 tiles, 1.0 MB; Mapterhorn 13 tiles, 2.4 MB, both ~1–2 s. **Veneto bbox z0–12:** Protomaps sample **45 MB in 10 s**; Mapterhorn **105 MB in 5 s** (1,331 tiles). Mapterhorn z13–15 for the whole Veneto bbox would be ~2.7 GB across four regional archives (dry-run), i.e. above the asset limit as one file | local runs, pmtiles 1.31.2 |
| pmtiles CLI | v1.31.2 (2026-07-22); `brew install pmtiles` (installed); Linux release tarball `go-pmtiles_1.31.2_Linux_x86_64.tar.gz`. Flags: `--bbox`, `--region`, `--minzoom`, `--maxzoom`, `--download-threads`, `--dry-run`, `--overfetch`. Source must be clustered (both candidates are) | docs.protomaps.com/pmtiles/cli; go-pmtiles main.go |
| PMTiles v3 spec | 127-byte header; varint directories (delta tile ids, run lengths, lengths, offsets); compression enum 0 unknown / 1 none / 2 gzip / 3 brotli / 4 zstd; tile types 1 MVT, 2 PNG, 3 JPEG, 4 WebP, 5 AVIF, **6 MapLibre Vector Tile** (new); header + root directory ≤ 16,384 bytes | github.com/protomaps/PMTiles/blob/main/spec/v3/spec.md |
| MapLibre and WebP DEM | On Darwin, raster-dem tiles decode through ImageIO, which decodes WebP since iOS 14 / macOS 11; `encoding: terrarium` is parsed; **hillshade is supported, 3D terrain is not** (maplibre-native #252) | `raster_dem_tile_worker.cpp`, `image.mm` at ios-v6.31.0; maplibre.org/maplibre-style-spec/terrain/ |

**CONTRADICTS BRIEF:** the Protomaps terrarium file the brief names is an unmaintained 2023 sample that Protomaps has already de-listed. See ADR 0002 for the proposed replacement.

### OSM source data (brief item 3)

| Fact | Verified value | Source |
|---|---|---|
| Geofabrik nord-est | `https://download.geofabrik.de/europe/italy/nord-est-latest.osm.pbf` (HTTP redirect since 2025-09-01: use `curl -L`), rebuilt daily ~21:00 CET. **Measured:** 624,844,779 bytes, downloaded in 19 s; data up to 2026-10-06T20:21:06Z; 71.9 M nodes, 8.2 M ways, 128 k relations | download.geofabrik.de/europe/italy/nord-est.html; local run |
| Geofabrik politeness | No numeric limit; a 2025-09-10 blog post asks for no piecemeal planet downloads, monitored scripts, and `pyosmium-up-to-date` for refreshes; abusive IP ranges get blocked. One download per monthly run is well within this | blog.geofabrik.de/index.php/2025/09/10/download-responsibly/ |
| osmium-tool | 1.19.1 (Homebrew, installed). Ubuntu 24.04 apt ships only **1.16.0**; `bootstrap.sh` must take a newer path on Linux (build from source or a prebuilt). `osmium tags-filter` adds referenced members **by default** (there is no `-r`; `-R` omits them). `osmium export` assembles only multipolygon and boundary relations: **route relations are not exported as linestrings**, only their member ways with the ways' own tags | docs.osmcode.org/osmium/latest/; local run |
| Per-region cut by admin polygon | Veneto, Friuli-Venezia Giulia, and Trentino-Alto Adige/Südtirol `admin_level=4` boundaries extracted from the PBF itself and used as `osmium extract --polygon`. **Measured:** Veneto 242.7 MB in 10.4 s; FVG 82.6 MB in 6.1 s; TAA 113.4 MB in 6.8 s; test bbox 173 kB in 3.5 s. Derived bboxes: Veneto 10.6231,44.7923,13.1021,46.6806; FVG 12.3214,45.5809,13.9187,46.6480; TAA 10.3818,45.6729,12.4780,47.0921 | local runs |
| tippecanoe | felt/tippecanoe 2.79.0 (Homebrew, installed); writes PMTiles directly with `-o out.pmtiles` (verified on the test trails: gzip-compressed MVT, z0–11). Ubuntu apt has 2.49.0; build from source on Linux | local run; github.com/felt/tippecanoe |

### Trails (brief item 4)

| Fact | Verified value | Source |
|---|---|---|
| CAI–Wikimedia Italia agreement | Signed 2016-10-08, renewed Feb 2021 and Feb 2024. Mandatory relation tags: `type=route`, `route=hiking`, `network=lwn/rwn/nwn/iwn`, `ref`, `source`, `cai_scale`; relevant: `operator`, `name`, `ref:REI`, `osmc:symbol`, `source:ref`. `cai_scale` values: T, E, EE, EEA (with `:F`, `:PD`, `:D`, `:MD`, `:ED`), EAI. OSM2CAI: `https://osm2cai.cai.it/` | wiki.openstreetmap.org/wiki/IT:CAI; Key:cai_scale |
| `osmItalia/cai_scripts` (`caiosm`) | GPL-3.0, Overpass-driven, 2020-pinned dependencies, last commit 2021-06. **Decision: do not reuse.** Its tag conventions are the useful part | github.com/osmItalia/cai_scripts |
| Coverage counts (relations with `route=hiking` inside the admin polygon) | **Veneto** 1,955 relations: 1,199 with `cai_scale` (61 %), 1,663 with `ref` (85 %), 1,148 with both, 1,641 with `osmc:symbol`. **Friuli-Venezia Giulia** 1,271: 760 `cai_scale` (60 %), 917 `ref` (72 %), 690 both, 951 `osmc:symbol`. **Trentino-Alto Adige** 5,794: 1,477 `cai_scale` (25 %), 4,954 `ref` (86 %), 1,432 both, 4,903 `osmc:symbol`. `cai_scale` distribution is dominated by E, then T/EE, with a few dozen EEA variants per region. **Test bbox:** 3 relations | local runs on the 2026-10-06 extract |
| Relation completeness | Route relations cross region borders. After the polygon cut, **10.5 %** of Veneto hiking relations are missing at least one member way; even in the uncut nord-est file **5.1 %** are incomplete (members outside nord-est). Veneto has 39 superroutes (relation members) | `osmium check-refs -r` and a pyosmium count |

**Design consequence (Phase 1):** trail geometry must be assembled by our own small pyosmium step (ordered merge of member ways, gap/reversal detection, flagging), reading relations from the **uncut nord-est file** and assigning them to regions by intersection, not from the clipped region PBF. Incomplete relations are flagged in `build-report.json`, never dropped silently, as the brief requires.

### Places (brief item 5)

Quick count on the Veneto polygon with the brief's tag set (`natural=peak|volcano|saddle`, `mountain_pass=yes`, `tourism=alpine_hut|wilderness_hut`, `amenity=shelter`, `place=village|hamlet|isolated_dwelling`, nodes only): **13,408** nodes, 5,509 with `wikidata` (41 %), 4,261 with `ele` (32 %). Enough signal for the `rank_score` formula to use both inputs; the formula itself is a Phase 1 ADR.

### Road curvature (brief item 6)

| Fact | Verified value | Source |
|---|---|---|
| Licence | GPL **v3 or later**, stated in the README only (no LICENSE file, so GitHub shows none). Running it in the pipeline and distributing only its output is fine; its code is never vendored into this repo or linked into the package | github.com/adamfranco/curvature README |
| Maintenance | Last commit 2022-01-12; "tested on Python 3.5"; depends on the deprecated `msgpack-python` and pyosmium | repo API; README |
| Does it still run? | **Yes, with two dependency fixes.** `uv tool install` fails (no console entry points: the tools are scripts in `bin/`). From a clone with Python 3.12, `osmium` 4.3.1, `msgpack<1` (the scripts pass the removed `encoding=` argument) and `geojson`, the `adams_default.sh` chain (`curvature-collect | curvature-pp add_segments | add_segment_length_and_radius | add_segment_curvature | filter_segment_deflections | split_collections_on_straight_segments | roll_up_length | roll_up_curvature | filter_collections_by_curvature --min 300 | curvature-output-geojson`) produced 19 features for the test bbox in 1 s and **24,403 features (45 MB GeoJSON) for Veneto in 169 s** | local run |
| What it gives us | Per-way curvature score and length, and per-segment length/radius inside its MessagePack stream (`curvature-pp add_segment_length_and_radius`). The `corners` table (apex, minimum radius, direction, entry/exit) is **not** produced by it; we derive it from the segment radii or from the way geometry ourselves | README; stream inspection |

**Decision:** use `curvature` as a pinned-commit, patched tool installed by `bootstrap.sh` (clone at commit `140907ba`, Python 3.12 venv, `osmium`, `msgpack<1`, `geojson`), not as a pip dependency. If the patches grow beyond the two above, fall back to the brief's alternative: a minimal Python implementation, documented here.

### Distribution and CI (brief item 7)

| Fact | Verified value | Source |
|---|---|---|
| Release assets | "Each file included in a release must be under 2 GiB"; no limit on total release size or bandwidth; up to 1,000 assets per release | docs.github.com/…/about-releases |
| `releases/latest/download/<asset>` | "the most recent non-prerelease, non-draft release, sorted by the `created_at` attribute", and `created_at` is the **tagged commit's date**, not the publish date. Consequence: after a re-run, call `gh release edit <tag> --latest` explicitly | docs.github.com/…/linking-to-releases; REST docs |
| Unauthenticated REST limit | 60 requests/hour. Release-download redirects and raw.githubusercontent.com have no published numeric limit (a May 2025 changelog says unauthenticated raw downloads are throttled, no figures). Clients still never call the API | docs.github.com/…/rate-limits-for-the-rest-api |
| Actions | Free on standard runners for public repos. `ubuntu-latest` = Ubuntu 24.04, 4 vCPU / 16 GB, ~20 GB free at job start (`jlumbroso/free-disk-space` reclaims up to ~31 GB). `macos-latest` = macOS 26 arm64, 3 vCPU / 7 GB. Cache 10 GB per repo; artifacts have no documented per-file cap. Release job needs `permissions: contents: write` | docs.github.com; actions/runner-images |
| `gh` | v2.102.0: `gh release create <tag> --latest`, `gh release upload <tag> <files> --clobber` ("Delete and re-upload existing assets of the same name"), `gh release edit <tag> --latest` all exist | cli.github.com/manual |

### Rendering (brief item 8)

| Fact | Verified value | Source |
|---|---|---|
| MapLibre Native iOS | Current stable **ios-v6.31.0** (2026-09-11); SPM `https://github.com/maplibre/maplibre-gl-native-distribution`, product `MapLibre`; xcframework `MinimumOSVersion` 12.0. A `7.0.0-pre0` prerelease raises the minimum to iOS 15.5. Pin `6.31.0` with an upper bound `< 7.0.0` | distribution Package.swift; release assets |
| `pmtiles://file://…` | Supported since **6.10.0** ("Add support for PMTiles with `pmtiles://` URL scheme"); works for vector, raster and raster-dem sources | MapLibre iOS docs, PMTiles page; CHANGELOG |
| Offline packs / ambient cache | Offline packs still unsupported for PMTiles sources. **Changed since the brief:** an ambient cache for remote PMTiles sources shipped in 6.27.0 (#4290); the docs' "no caching" note is stale. Our design (own downloaded PMTiles) stands | PMTiles.md; PR #4290 |
| User-Agent | `MLNNetworkConfiguration.sharedManager.sessionConfiguration.HTTPAdditionalHeaders["User-Agent"]`, set before any `MLNMapView` or `MLNOfflineStorage` exists; applies to every HTTP resource (tiles, style, TileJSON, glyphs, sprites, remote PMTiles). Background sessions are not supported there | `MLNNetworkConfiguration.h`, `http_file_source.mm` |
| Glyphs and sprites offline | `file://` and bundle (`asset://`) URLs are routed to local file sources for every resource kind | `MLNMapView.h`, `local_file_source.cpp` |
| **macOS** | **CONTRADICTS BRIEF.** The SPM binary is **iOS-only** (device and simulator slices, no macOS, no Catalyst slice). MapLibre's AppKit build is source-only, "mostly used for development", minimum macOS 14.3, not actively maintained | xcframework `Info.plist`; maplibre.org/maplibre-native/docs/book/platforms/macos/ |

See ADR 0003 for the macOS question.

### SQLite on Apple platforms

`PRAGMA compile_options` and a functional FTS5 (`unicode61 remove_diacritics 2`) + R\*Tree probe, compiled against the system `libsqlite3`:

| Where | SQLite | FTS5 | R\*Tree | JSON |
|---|---|---|---|---|
| macOS 27 (this machine), deployment target 15.0 | 3.54.0 | yes | yes | yes |
| iOS 27 simulator, deployment target 18.0 | 3.54.0 | yes | yes | yes |

iOS 18 and macOS 15 runtimes are not installed here; the public record (community compile-option tables) shows FTS5 since iOS 11.4 and R\*Tree since at least iOS 10, and Apple has never removed either. `SQLITE_OMIT_LOAD_EXTENSION` is set, so no loadable extensions. **Decision: FTS5 and R\*Tree on the system library are safe to build on.** Re-run the probe on an iOS 18 simulator before the first package release if one is installed by then.

### Pipeline timings on this machine (Apple Silicon, home fibre)

| Step | Test region | Veneto |
|---|---|---|
| Geofabrik nord-est download (625 MB) | shared | 19 s |
| `osmium extract --polygon` | 3.5 s (bbox) | 10.4 s |
| Basemap `versatiles convert` from remote planet (z0–14) | 7.7 s, 1.1 MB | 29 s, 238 MB |
| Terrain `pmtiles extract` z0–12 (Mapterhorn / Protomaps sample) | ~1 s, 2.4 MB / 1.0 MB | 5 s, 105 MB / 10 s, 45 MB |
| `osmium tags-filter r/route=hiking` | <1 s | ~2 s |
| `curvature` chain (Python 3.12) | 1 s, 19 features | 169 s, 24,403 features |
| `tippecanoe` trails overlay | <1 s, 7.7 kB | not measured |

The test region's 5-minute budget is met with a wide margin; the dominant cost per real region is network, not CPU. The `curvature` chain is the only CPU-bound step and the slowest per region; it is single-threaded Python.

**Test region note:** the bbox around Nevegal (12.23,46.09,12.27,46.12, ~10 km²) holds only 3 hiking relations. Phase 1 may widen it slightly so the fixtures exercise more than a trivial trail set while staying under a few MB.

**Amendment (2026-12-03): VersaTiles' `Retry-After` and ETags.** The *VersaTiles terms* row above no longer holds on two points. The terms (last changed 2026-11-23) ask clients to "Respect 429 answers and their Retry-After header", and the guide says that requests beyond the rate limit "are answered with 429 Too Many Requests and a Retry-After header" and that "tiles and all other files carry an ETag" (both fetched 2026-11-27). The operator's published proxy configuration (`nginx/templates/proxy.conf.template` in `github.com/versatiles-org/tiles.versatiles.org`, checked 2026-11-28) sends `Retry-After: 1` with every 429. Neither the tile gateway's pause (`RateLimitPause`, ADR 0017) nor `MaqsTerrain`'s (`CoolDown`, ADR 0015) reads the header; both wait at least 60 s after a 429, longer than the server asks, so the package keeps to the terms as they stand. Honouring a larger `Retry-After` needs a code change that has not been made. With ETags, a revalidation can end in a 304 instead of a full download, as ADR 0012 saw for one tile on 2026-10-16. The row above stays as it was verified on 2026-10-07.

---

## 0002 — Terrain source: Mapterhorn instead of the Protomaps terrarium sample

**Date:** 2026-10-07 · **Status:** superseded by 0004 (same data, obtained through VersaTiles)

**Context.** The brief's offline terrain source, `terrarium-z12.pmtiles (preview)`, is a 2023 scrape of the (2017-frozen) AWS terrain tiles that Protomaps hosts as a sample and no longer links. Protomaps' docs now point to Mapterhorn, a maintained terrarium-encoded PMTiles build (planet z0–12, updated 2026-09) assembled from national open DEMs with per-source attribution; for north-east Italy that means TINITALY 10 m, Trentino 5 m LiDAR, Bolzano 2.5 m, Slovenia 1 m, Austria 1 m, instead of 30 m-class SRTM/EU-DEM. Tiles are 512 px WebP rather than 256 px PNG, which doubles the Veneto z12 extract (105 MB vs 45 MB) but quadruples the pixels per tile.

**Decision (proposed).** Offline terrain comes from `https://download.mapterhorn.com/planet.pmtiles` at z0–12. Online terrain stays the AWS terrarium PNG tiles (z0–15, frozen but free and reliable), so the two paths differ in resolution and container format but share the terrarium encoding. The Swift sampler decodes both through ImageIO (WebP needs iOS 14+, far below our iOS 18 floor), so the "one code path" requirement holds at the pixel level. `DATA_LICENSE.md` carries both the Joerd attribution text and Mapterhorn's `© Mapterhorn` plus the per-source credits for the sources that intersect our regions.

**Rejected.** (a) The Protomaps sample: unmaintained, could vanish, no attribution metadata, older and coarser data. (b) Mapterhorn z13–15 for whole regions: ~2.7 GB for Veneto, over the asset limit; could become an optional `terrain-hd` layer per z6 archive later. (c) Serving terrain online from Mapterhorn's planet file via range requests: possible in MapLibre, but it is a download server, not a tile server, and the brief's online source is AWS.

**Consequences.** `MaqsTerrain` must decode WebP and PNG; the PMTiles reader accepts tile type 4 (WebP) and 2 (PNG). The brief's "same encoding" promise is kept; the "same source" assumption is not, and should be amended in `BRIEF.md`.

---

## 0003 — `MaqsUI` and macOS

**Date:** 2026-10-07 · **Status:** accepted (owner, 2026-10-07: maqs is mobile-first; option 1)

**Context.** The brief targets iOS 18+ and macOS 15+ for the whole package and makes `MaqsUI` the MapLibre wrapper. MapLibre's SwiftPM distribution ships an iOS-only xcframework (no macOS or Catalyst slice). The AppKit port exists in the source tree but is documented as a development aid, minimum macOS 14.3, not actively maintained, and would have to be built from source in CI and shipped as our own binary.

**Options.**
1. **`MaqsUI` is iOS/iPadOS-only; `MaqsCore`, `MaqsData`, `MaqsTerrain` stay cross-platform.** A macOS app gets data, downloads, queries and elevation from maqs but renders maps some other way (MapKit for display, or a Catalyst build of the iOS app). Smallest change, no unmaintained dependency.
2. **Mac Catalyst.** The iOS xcframework has no Catalyst slice either; it would need verification that MapLibre builds for Catalyst at all. Untested; likely the same source-build burden as option 3.
3. **Build MapLibre for macOS from source** in `swift.yml` and vendor the resulting xcframework. Weeks of toolchain work against an unmaintained target; contradicts "reuse, don't build" and the one-dependency rule.

**Recommendation.** Option 1, with `Package.swift` declaring `MaqsUI` for iOS only and a note in the README. Revisit if MapLibre ships a macOS slice (7.x does not announce one).

**Consequences.** The brief's "Rendering" decision is amended: MapLibre renders on iOS and iPadOS; macOS rendering is out of this package's scope. The demo app is iOS-only. The design-system follow-ups recorded for Phase 4 (attribution slot, label font, hillshade) are unchanged; 3D terrain is off the table entirely since MapLibre Native does not implement it.

---

## 0004 — One map provider for online and offline: VersaTiles

**Date:** 2026-10-07 · **Status:** accepted (owner decision)

**Context.** The owner's rule after Phase 0: online and offline maps from one provider if at all possible, as few providers as possible, nothing unmaintained. Phase 0 had already shown the brief's mix (VersaTiles + OSMF for the basemap, AWS + a de-listed Protomaps sample for terrain) was partly stale. Checking VersaTiles' own catalogue: besides the Shortbread basemap it hosts an `elevation` tileset — Mapterhorn's terrarium build, 512 px WebP, z0–12 — on `tiles.versatiles.org/tiles/elevation` and as `elevation.versatiles` (407 GB, range-request extracts) on the download server. VersaTiles is actively maintained (v5.0.0 on 2026-10-04).

**Decision.**
- Basemap online: `https://tiles.versatiles.org/tiles/osm/{z}/{x}/{y}` (Shortbread 1.0, OSM + ESA WorldCover landcover). Offline: `versatiles convert --bbox … --compress gzip https://download.versatiles.org/osm-landcover.versatiles`. Landcover variant offline too, so the two match.
- Terrain online: `https://tiles.versatiles.org/tiles/elevation/{z}/{x}/{y}`. Offline: `versatiles convert --bbox … https://download.versatiles.org/elevation.versatiles`.
- One CLI (`versatiles`) produces both tile layers; `pmtiles` stays only as an inspection tool.
- `config/sources.json` lists exactly one provider per layer. OSMF, AWS terrain tiles, the Protomaps sample and Mapterhorn-direct are dropped.
- Attribution set: OpenStreetMap contributors (ODbL), ESA WorldCover 2021 (CC BY 4.0), Mapterhorn and its per-source credits.

**Risk and mitigation.** tiles.versatiles.org is a demo server: no SLA, per-IP rate limiting, data refreshed roughly quarterly. Mitigations, neither built now: (1) `sources.json` can point at another provider without an app update; (2) our own release assets can be an online source for the covered regions — GitHub release downloads honour range requests (verified: `206`, `Accept-Ranges: bytes`) and MapLibre streams remote `pmtiles://` with an ambient cache since 6.27, so it is one config entry when wanted.

**Consequences.** Brief items 1 and 2 rewritten. The OSMF-specific policy work disappears, but the same etiquette (identifying User-Agent, no `no-cache`, honour `Cache-Control`) applies to VersaTiles and stays in the package rules. The manifest records the basemap's OSM timestamp separately from the Geofabrik-derived layers, since the basemap lags.

---

## 0005 — Road curvature: own implementation, not the `curvature` tool

**Date:** 2026-10-07 · **Status:** accepted (owner decision)

**Context.** `curvature` is feature-complete and still runs (ADR 0001), but it has had no commit since 2022, targets Python 3.5, needs `msgpack<1` pinned, and its GPLv3 licence lives in the README only. The owner's rule is to avoid dormant tools when the replacement is small.

**Decision.** Implement the scoring in `pipeline/` ourselves: per way, segments between consecutive nodes; per segment, radius by the three-point circle method; classify radii into the same bands `curvature` uses and sum the per-way score the same way, so the numbers remain comparable with the published ones. The `corners` table (apex, minimum radius, direction, entry/exit distance) is derived from the same per-segment radii, which the GPL tool would not have given us anyway. Highway-class and surface filters are configuration. Tested against hand-built fixtures (a straight road scores 0; a circular arc of known radius scores the expected band) and sanity-checked against `curvature`'s output for the test region (19 features, Phase 0).

**Rejected.** Pinning `curvature` at a commit with patches: works today, but it is a GPL tool nobody maintains, and we would be its maintainer in all but name.

**Consequences.** `curvature` leaves `bootstrap.sh`; the pipeline's only external CLIs are `versatiles`, `osmium`, `tippecanoe`. The Veneto run will be faster than the 169 s measured for the GPL chain if we use pyosmium directly, but that is not a goal.

---

## 0006 — Trails come from multiple sources through adapters

**Date:** 2026-10-07 · **Status:** accepted (owner decision); adapter sources beyond OSM each get their own ADR

**Context.** Italian trail stewardship is split: CAI sections across most of the country, the Alpenverein Südtirol in South Tyrol, SAT in Trentino, plus regional networks. OSM tagging follows the steward, so a CAI-only tag set misses South Tyrol almost entirely (25 % `cai_scale` coverage in Trentino-Alto Adige vs ~60 % in Veneto and Friuli). The owner wants trail data fetchable from more than one source, starting with AVS.

**Decision.**
- The trails layer is built from **adapters**. Each adapter turns one source into the same normalised record: id, `ref`, name, difficulty (a normalised scale plus the original value and its scheme — `cai_scale`, `sac_scale`, an AVS grade), operator, network, symbol, geometry, and provenance (`source`, `source_id`, `source_licence`, `source_date`). Downstream steps see only this format.
- `config/regions.yaml` declares the sources per region in priority order. Duplicate trails across sources are matched by `ref` and geometric overlap; the higher-priority source wins, the other is kept as a secondary reference row.
- The SQLite `trails` schema carries the provenance columns from version 1, and the manifest's attribution list is assembled from the sources actually used.
- **Adapter 1: OSM** (Phase 1). Our own pyosmium step reads `route=hiking` relations from the uncut Geofabrik file, assembles ordered geometry from member ways, flags gaps and reversals, and assigns relations to regions by intersection. Both `cai_scale` and `sac_scale` are kept.
- **Later adapters** are architected for, not built: the first release ships the OSM adapter only (owner, 2026-10-07). First candidate is the Alpenverein Südtirol (AVS itself or the Province of Bolzano open data); then SAT/Trentino, the Veneto and Friuli-Venezia Giulia regional networks, OSM2CAI. Each gets a source ADR (format, licence, attribution) before implementation; the candidate-source survey from Phase 0 is kept for that purpose.

**Rejected.** Hard-wiring OSM with CAI tags only (the brief's original wording): simplest, but demonstrably incomplete for one of the three launch regions.

**Consequences.** Brief item 4 rewritten. The pipeline grows a `trails/sources/` package with one module per adapter and a merge step; the first release ships with the OSM adapter alone, and the merge step is exercised in tests with a synthetic second source so the seam is proven before a real one arrives.

### Candidate trail sources (surveyed 2026-10-07, not implemented)

Verified live on 2026-10-07 for the future adapters. Each still needs its own short ADR before implementation.

| Source | What | Access | Licence | Carries | Notes |
|---|---|---|---|---|---|
| **Province of Bolzano, hiking routes** (the AVS-surveyed network; AVS handed its data to the Province and publishes nothing open itself) | `p_bz-TransportNetwork:Routes-HikingTrails`, 4,609 routes, updated daily | WFS 2.0 at `https://geoservices1.civis.bz.it/geoserver/p_bz-TransportNetwork/ows` (GeoJSON, SHAPE-ZIP, GML, CSV; EPSG:25832) | **CC0** per `https://data.civis.bz.it/dataset/percorsi-escursionistici` | ID, CODE (trail number, e.g. `2B`), NAME, MODIFY_DATE, LENGTH_GEOM — **no difficulty** | Maintainer per segment from the sibling CC0 layer `Routes-HikingTrailsSustainers` (14,786 segments: AVS 5,636 km, tourism boards 5,975 km, nature parks 3,367 km, CAI 591 km, SAT 121 km) via a spatial join. The Open Data Hub mirror of the same routes is flagged "closed", so use the WFS. The Euregio DIGIWAY dataset returns 403 and has no published licence: ignore |
| **SAT, Trentino** | 1,082 trails, monthly | `https://sentieri.sat.tn.it/download/sentierisat.shp.zip` (also GPX, KML) | **ODbL + DbCL**, attribution `© Società degli Alpinisti Tridentini (SAT)`; share-alike applies to the derived database | number (`E101`), difficulty T/E/EE/EEA-F/PD/D/MD, times, elevations | Best-attributed source of the lot; `dati.trentino.it` has no trail dataset |
| **Regione del Veneto, Sentieri Alpini** | `rv:c1013172_sentalpini`, 889 features | WFS on `idt2-geoserver` (SHAPE-ZIP) | IODL 2.0 (attribution) | number, difficulty E/EE, times, elevations | Update "notPlanned", last 2019: stale, use only to fill gaps |
| **Regione FVG, Sentieri CAI** | `SENTIERI_CAI_CTRN_ED1`, 440 features, self-declared incomplete | `serviziogc.regione.fvg.it` RETI_TRASP WFS / IRDAT shapefile | IODL 2.0 | `CODICE_SENTIERO` (`CAI 453`), no difficulty | No true regional network dataset found |
| **OSM2CAI** | CAI's validated routes, OSM-derived | Open JSON API: `https://osm2cai.cai.it/api/v2/hiking-routes/list`, `/api/v2/hiking-route/{id}` (GeoJSON with `ref`, `cai_scale`, `osm_id`, `validation_date`), bulk `/api/v2/export/hiking-routes/list`, GPX/shapefile endpoints | ODbL (OSM-derived); credit OSM contributors and "INFOMONT (© Club Alpino Italiano)" | ref, cai_scale, validation status | Useful as a *validation* overlay on the OSM adapter rather than a geometry source |

OSM tagging in South Tyrol (live Overpass, IT-BZ): 4,239 `route=hiking` relations; `ref` on 3,569; `osmc:symbol` on 3,573; `operator` on 1,104, of which 703 name AVS in four spellings; `cai_scale` on only 296; `sac_scale` on 7 relations but on 11,479 path *ways*. Consequence for the OSM adapter: normalise `operator` spellings, read `sac_scale` from member ways when the relation has none, and treat the Bolzano WFS as the authoritative geometry for that province once its adapter exists.

---

## 0007 — A bundled low-zoom base pack

**Date:** 2026-10-07 · **Status:** in use: the pipeline builds the packs (0009), `MaqsCore` registers or downloads them (0014) and `MaqsUI` draws them below online tiles (0017); output named `base-<pack>-basemap.pmtiles` by 0009

**Context.** Apps should show *something* offline before any region pack is downloaded. Measured from the same VersaTiles file the real packs use, gzip, over the bbox of all three regions:

| Content | Size | Extract time |
|---|---|---|
| Basemap z0–9 | 5.7 MB | 5 s |
| Basemap z0–10 | 13.2 MB | 9 s |
| Basemap z0–11 | 32.5 MB | 9 s |
| Terrain z0–8 / z0–9 | 3.0 MB / 7.7 MB | 5 s |
| World basemap z0–5 (context outside the bbox) | 15.7 MB | 3 s |

**Decision (proposed).** The pipeline builds one extra asset per data release, `base-nordest-basemap.pmtiles`: basemap only, z0–10, all regions in one bbox, about 13 MB. No terrain (too coarse at those zooms to be useful for profiles) and no world layer (the landcover polygons make low zooms expensive). Apps include the file in their own bundle and register its URL with `MaqsCore`; the map view uses it as the lowest-priority tile source, below downloaded packs and online tiles. The file is **not** committed to this repo (no data in git) and is not a package resource (SwiftPM cannot fetch files at build time); a yearly refresh in the apps is enough, since the low-zoom basemap changes slowly.

**Consequences.** One more pipeline output and manifest entry (`base` pseudo-region, basemap layer only); one `MaqsCore` API to register a bundled pack; the style assembly in `MaqsUI` gains a third source tier.

---

## 0008 — Requirements from the consuming apps' corner alert, elevation, and privacy needs

**Date:** 2026-10-08 · **Status:** accepted (owner decision); the opt-out of decision 3 is the `onlineTiles` setting of 0014, not an empty `sources.json`; decision 4's 30 MB curvature target is withdrawn by 0037; decision 5's "~27 m per pixel" at z12 is about 13.3 m with 512 px tiles (0009, 0015); how tight a bend ahead is comes from its line and not from `min_radius_m` (0046)

**Context.** A survey of the consuming apps' plans (kept outside this repo) shows what they need from maqs: not rendering or routing, but **offline data** for a free-drive tight-corner alert (map-match position and heading to the road, look ahead over precomputed corners, sensitivity bands, cards like "tight left · R 64 m · 400 m"), offline elevation for ride profiles and spot elevations, and mountain passes for crossing events. One app has a strict "no coordinates leave the device" privacy stance; another already defines corners and a twist score on recorded GPS tracks. The owner decided that maqs's requirements supersede the apps' existing internal rules where they conflict.

**Decisions.**
1. **Curvature schema carries what a lookahead needs.** Segments store their end-node ids (adjacency at junctions, so a lookahead can continue along the same `ref`/`name` across OSM way splits), `oneway`, `maxspeed` when tagged, `highway`, `surface`, `ref`, `name`. Corners are stored in way order with direction and entry/exit distances; the query API flips them for reverse travel. R\*Tree indexes both tables.
2. **One corner definition, shared.** The pipeline's road corners and the package's track analysis use the same documented formula: curvature from the three-point circle over consecutive points, corners as runs where |curvature| exceeds a threshold, radius from the circumcircle of entry, apex, and exit, a saturation radius, and the same aggregates (corner count, tightest radius, turning share). `docs/data-format.md` is the normative text; the package exposes the math as a pure, dependency-free function over coordinate arrays so an app's recorded-track metrics and the road corners agree by construction. This replaces the "curvature-compatible bands" wording in ADR 0005: compatibility with the GPL tool's numbers is no longer a goal.
3. **Online sources are optional per app.** An app may run with no online provider at all (empty `sources.json` or an explicit opt-out), using bundled and downloaded packs only, so a "data not collected" app never sends tile or DEM coordinates off-device. Every online request the package makes is attributable to a layer the app enabled.
4. **Bundled packs have a size target.** The curvature SQLite for all three launch regions should stay **under 30 MB**, and the base pack (ADR 0007) under 15 MB, so an app can ship both inside the app bundle without a download step. Phase 1 measures and reports; if the target is missed, geometry simplification or a per-region split is decided then, not by relaxing the target silently.
5. **Terrain API shape.** Besides single-point sampling and profiles, `MaqsTerrain` offers a batch sampler for a coordinate array (a whole route) and a grid sampler for a bbox (contour cards). z12 terrain (~27 m per pixel at 46° N) is the stated resolution; apps that need better wait for a higher-zoom layer.

**Consequences.** `docs/data-format.md` gains the adjacency and direction rules and the corner formula; `MaqsData`'s curvature query becomes "corners ahead along the road from a matched segment and direction", which needs adjacency; the places layer keeps `mountain_pass`/`natural=saddle` with `ele` as a first-class query for crossing detection. Routing stays out of scope: apps use the platform's directions and may rescore alternatives with the shared curvature function.

---

## 0009 — Regions as the smallest pack unit, the `triveneto` region, and the test-region fixtures

**Date:** 2026-10-15 · **Status:** accepted; decision 5 replaced by 0014 (the Swift fixtures are committed); amended 2026-12-23: the box is written into each tile file's header (*Amendment*, below)

**Context.** The owner needs Veneto, Trentino-Alto Adige and Friuli-Venezia Giulia together and will not use anything smaller than a region (owner rule, 2026-10-08). Tile extracts are cut by bbox, and the three regional bboxes overlap heavily (Veneto's already contains most of the other two), so three separate packs would cost an estimated 1 GB where the one combined pack measured about 720 MB (only Veneto and Triveneto were measured). The Swift tests need realistic fixtures, but nothing generated may be committed, and the `test` region's basemap plus terrain should stay under about 5 MB.

**Decisions.**
1. A region is the smallest unit a pack is cut at; there are no sub-region packs. `test` is `fixture: true`: built for CI and tests, never listed to apps, never released, never in a base pack.
2. `triveneto` is a first-class region with the union bbox (10.3818,44.7923,13.9187,47.0921). Measured on 2026-10-08: basemap 431 MB (z0–14, gzip, border 1, 48 s), terrain 291 MB (z0–12, 21 s). These figures predate the final pipeline code. That code was measured on Veneto (below), which takes the same code path, so the triveneto pack was not rebuilt; the first real build will re-measure it. The single regions stay for users who want less.
3. Each region sets its own tile border with `bbox_border` in `regions.yaml` (default 1); the basemap and terrain steps pass `--bbox-border` only when it is above 0. Base packs never have a border. The one-tile ring costs at least about 15 MB at z0–11, however small the bbox: with a border the `test` bbox came to 18,919,607 bytes, and even a 200 m bbox to 17.4 MB. So `test` sets `bbox_border: 0`; real regions keep 1.
4. The `test` bbox is 12.21,46.08,12.29,46.13, about 34 km² around Nevegal. Measured on 2026-10-15 without a border: basemap 1,617,480 bytes (40 tiles), terrain 1,496,730 bytes (14 tiles), 3,114,210 bytes together, under the 5 MB warning line. The local build takes 18.8 s.
5. Fixtures are not committed. The `pipeline` workflow builds the test region on every push or pull request that touches the pipeline or its configuration and uploads `dist/test` as the `test-region-fixtures` artifact; the Swift workflow (Phase 4) will download it. Only tiny hand-made corrupt-input files live in git; the pipeline's own tests generate their archives in code.
6. Regions can be anywhere in the world: each names its Geofabrik extract and an optional admin-relation clip. Base packs are named lists of regions, not "everything".

**Other measurements (2026-10-15, versatiles 5.0.0, macOS).** ADR 0001's Phase 0 figures for Veneto (238 MB basemap, 105 MB terrain) were low. With border 1, Veneto measures basemap 273,130,150 bytes (20,296 tiles, 31.8 s) and terrain 163,675,404 bytes (1,664 tiles, 15.4 s). The border adds about 1,060 basemap and 330 terrain tiles, and VersaTiles' elevation tiles weigh about a quarter more per tile than the Mapterhorn extract Phase 0 measured: 133 MB against 105 MB for the same 1,331 tiles. The base pack `triveneto` (z0–10, no border) measures 13,165,829 bytes (186 tiles, 7.6 s), under ADR 0008's 15 MB target.

**CONTRADICTS BRIEF (minor):** the brief's `test` region is "a few km²". The 34 km² bbox is expected to hold more than the three trails the Phase 0 probe bbox held; the count will be known once the trails layer is built.

**Consequences.** `config/regions.yaml` carries five entries; adding a region elsewhere is one more. ADR 0007's single `base-nordest` file becomes one `base-<pack>-basemap.pmtiles` per configured base pack, today `base-triveneto-basemap.pmtiles`. The release workflow (Phase 3) will skip fixture regions. The fixtures do not exercise the border; the step unit tests check the `--bbox-border` argument instead. ADR 0008's "~27 m per pixel" at z12 assumed 256 px tiles; the measured terrain archives are 512 px, so z12 is about 13 m per pixel at 46° N.

**Verification of `terrain-hd` (2026-10-15, macOS, Homebrew `pmtiles` 1.31.2, which reports `dev`).** One live run on a scratch region with bbox 11.24,46.0,11.26,46.02, which straddles the zoom-6 boundary at 11.25° E, at `hd_max_zoom` 13. The step picked archives `6-33-22` and `6-34-22`. Each `--dry-run` printed `fetching 2 tiles, …`, the line the step parses. `pmtiles extract` accepted the argv as built (`--bbox=… --minzoom=13 --maxzoom=13`), and `pmtiles merge` joined the two parts. The output validated: WebP, tile compression none, zoom 13–13, 4 tiles, 412,663 bytes, clustered, attribution "© Mapterhorn". The step took 7.2 s, the whole command 8 s, and needed no code change. Two edge cases were probed by hand. A published archive with no tiles in the bbox prints `fetching 0 tiles` and exits 0, so the step skips it. An archive Mapterhorn does not publish answers HTTP 404: `pmtiles extract` exits 1 and the step fails instead of skipping it. The four archives under the launch regions (`6-33-22`, `6-33-23`, `6-34-22`, `6-34-23`) all answer 200, so that only matters for a region elsewhere. The Linux release binary was not run against Mapterhorn.

**Amendment (2026-12-23): the box is written into the header.** Every published region file blanks the regions installed beside it.

*What went wrong.* A PMTiles header names the area its file covers, and `MaqsUI` answers every tile in that area from the file. For a cut with `--bbox-border 1`, `versatiles` 5.16.0 writes 0–90° E and 0–66.5° N there, whatever the box is, and puts the centre at 45° E, 9.3° N. So one installed region claims every tile between the Greenwich meridian and 90° E and from the equator to 66.5° N. Of several installed regions, one is asked for all of those tiles, and the others show no roads, water or land cover. Outside every region those tiles are answered empty instead of coming from online. All twelve region files of `data-2026-11` and all twelve of `data-2026-12` have these bounds. No test saw it: the fixtures and the base pack are cut without a border, and `versatiles` then writes the box.

*Decision.*
- After each cut the step writes the box into the header's bounds and its middle into the centre: the region's box for the basemap, the land cover and the terrain, and the union of its regions' boxes for a base pack. There is no exception for files cut without a border, where the bounds were already right.
- The step cuts into a part file and moves it into place once the header is written, so an interrupted build leaves no output with the wrong bounds.
- Validation refuses one of these files when its bounds aren't its box.
- The change is part of the build key (ADR 0036). No release had published keys when it changed, so nothing extra was cut for it.
- The routing in `MaqsUI` stays: it reads the bounds correctly, and the files were wrong.

*Consequences.*
- The files of `data-2026-11` stay as they are. `data-2026-12` was built again on 2026-12-24 (run 51468429290): the 54 basemap, land cover and terrain files on it have their region's box in the header, read back from the release. That needs no app update; every tile file has a new hash, so a client sees an update for each region.
- The region is complete to its edge, because every tile that touches the box is answered locally. Outside every box a tile comes from online, also when a region's ring holds it.
- When online can't be asked or has failed, the map uses the ring (since 2026-12-24), as the design of 2026-10-08 meant: offline it draws to the edge of what is on the phone. The gateway tries the archives of the layer whose box is at most one tile away, in the ranking they have inside their boxes, then the base packs that cover the tile. An archive that lacks the tile or can't be read passes it on, because only a read tells whether a file was cut with a ring. The ring comes before a base pack because it has the region's own detail, where a base pack stops at a lower zoom. Its answers carry no expiry, as a base pack's don't, so the online tile shows once the map asks for it again with a connection. If nothing holds the tile, a base pack that covers it answers 204; with none the request fails as not connected.
- So the basemap and the land cover keep their ring. `MaqsTerrain` finds tiles by their number, not by the bounds, and uses the ring's terrain either way.
- The `bounds` in the archive's JSON metadata stay as `versatiles` writes them. The package doesn't read them.

*Rejected:* routing by the catalog's box in `MaqsUI`, which would repair the published files only in apps that update, and leave the header wrong for every other reader; no border at all, which would also take the terrain beyond the edge from sight lines.

---

## 0010 — Geometry encoding and the Python libraries for the data layers

**Date:** 2026-10-15 · **Status:** accepted; amended 2026-12-03: build vs adopt for the PMTiles reader, the polyline codec and the geometry helpers, and Pillow 13.0.0 (*Amendment*, below)

**Context.** The brief asks for one compact geometry encoding for every layer, encoded polyline or float32 blobs, chosen by ADR. Size matters most for curvature: ADR 0008 wants the curvature file for the three launch regions under 30 MB so apps can bundle it. The Swift package decodes every geometry it reads on the device, with system frameworks only. The data layers also need two things the CLIs do not do: assembling hiking relations from their member ways (`osmium export` skips route relations, ADR 0001) and reading terrain tiles for ascent and descent.

**Decision.**
- Every line is a Google encoded polyline at precision 6, stored as TEXT; a trail's legs are joined by `;`. Points are plain `lon`/`lat` REAL columns. `docs/data-format.md` specifies the format.
- Two Python libraries become runtime dependencies of the pipeline, pinned in `uv.lock`. pyosmium (`osmium` 4.3.1, BSD-2-Clause) reads the OSM cuts with node locations for all three layers. Pillow (12.3.0, MIT-CMU) decodes the WebP terrain tiles. Both publish Python 3.12 wheels for macOS (arm64, x86_64) and manylinux (x86_64, aarch64), so CI installs them without a compiler, and both are maintained (the pinned releases are from 2026-04-02 and 2026-07-01). pyosmium brings `requests` and its four dependencies (`certifi`, `charset-normalizer`, `idna`, `urllib3`); Pillow brings none. Neither reaches the Swift package.
- The pipeline reads PMTiles tiles itself (`pmtiles_reader.py`, next to the header reader) and uses no GIS library: osmium does the spatial cut.

**Rejected.**
- float32 blobs: every vertex costs 8 bytes. A polyline6 vertex costs one character per five bits of each zigzagged delta, so at 46° N a vertex less than 1.2 km from the previous one takes at most 6 characters; only the first vertex of a line takes more (11 for the example in `data-format.md`). The text also stays readable in the `sqlite3` shell.
- `|` between trail legs: it is a polyline character (the example point encodes as `_av|vA_xtjV`), so it cannot separate polylines. `;` is outside the alphabet.
- `pmtiles tile` as a subprocess for every terrain tile: one process per tile, where a small bounds-checked reader runs in-process and is unit-tested.
- shapely: nothing needs it. osmium cuts by polygon, and the geometry the layers use (distances, circles, resampling) is a few functions in `geometry.py`.

**Consequences.** `MaqsData` decodes polyline6 and splits trail geometry on `;`; the worked example in `data-format.md` is ready-made test data. The Swift products link nothing new. The pipeline goes from two direct runtime dependencies (`click`, `pyyaml`) to four. ADR 0008's curvature size result is in ADR 0011.

**Amendment (2026-12-03): build vs adopt for the PMTiles reader, the polyline codec and the geometry helpers; Pillow 13.0.0.** The pipeline keeps its own code for all three. The packages were read on PyPI and in their sources on 2026-12-02 (ADR 0022, rows 5, 7–9, 14 and 15).
- PMTiles reader: PyPI `pmtiles` 3.8.1 (BSD-3-Clause, uploaded 2026-09-16, no dependencies) inflates every directory with `gzip.decompress` and no cap, reads varints of any length, checks no offset against the file or its section, and inflates metadata with no cap. `pmtiles_header.py` and `pmtiles_reader.py` cap and bounds-check all of that, and `validate.py` reads the header and metadata of every archive through `pmtiles_header.py` before a release, so the package would weaken the release gate, and wrapping it would mean adding every check back. Exit cost had it been adopted: about 300 lines, mirrored by the Swift reader in `MaqsPMTiles`.
- Polyline codec: `polyline` 2.0.5 (MIT, 2026-11-09) rounds half away from zero, while `encode_polyline` rounds half to even, as Python's `round` does and as the Swift test encoder (`Polyline6Encoder`) copies. For a million random latitudes between 45° and 47°, given as OSM stores them, the two differ in about 5 % of values, by 1e-6° (0.11 m), so a switch would change every released geometry, the fixtures and `data-golden.json`, to save 44 lines. The Swift packages (raphaelmor/Polyline, gis-tools) also round half away from zero, and their decoders accept input cut off in the middle of a value. No test pins the rounding of a tie yet: 46.1234565 encodes as `_{c~vA` half to even and as `a{c~vA` half away from zero.
- Geometry helpers: `haversine` 2.9.0 (2024-11-28) uses the same radius and formula but had no commit after 2025-04-24, which fails the maintenance bar of ADR 0022; pyproj and geographiclib solve distances on an ellipsoid, which the format does not use; no package computes the three-point circle in the pipeline's local plane, and `data-golden.json` ties the Python and Swift versions together.
- Pillow: `pipeline/uv.lock` holds 13.0.0 (released 2026-10-16) since 9a933ff (2026-10-28). The "12.3.0" above, and its date, are as of 2026-10-15. ADR 0023 lists the pipeline's dependencies as of 2026-12-03.

---

## 0011 — Data-layer formulas, thresholds and the first measurements

**Date:** 2026-10-15 · **Status:** accepted (formulas and thresholds); open for the owner: the ascent rule for partly covered trails (the curvature size against ADR 0008 was settled by 0037); the corner formula stays, and the bends ahead follow another (0046)

**Context.** The data layers need numbers the brief leaves open: how finely to sample a trail for ascent, how much terrain noise to ignore, how to rank places, when two road vertices count as one, what a corner is. ADR 0008 sets a 30 MB target for the bundled curvature file. The first builds of the real regions were also the first check of the cuts and counts against Phase 0.

**Decision.** `docs/data-format.md` has the normative text of every formula; this records the constants and the reasons.

- Hiking cut: trails read a per-region `osmium extract -s smart -S types=route` of the `route=hiking` filter of the whole Geofabrik extract. It keeps every relation with a member in the region, with all its members. That is how the brief's "relations from the uncut file" works per region: a relation that crosses the region's border stays whole. Relations missing member ways that lie outside the Geofabrik extract itself still show as `incomplete`. In Veneto 44 of 1,953 trails (2.3 %) are `incomplete`; ADR 0001's 5.1 % counted missing members of every type.
- Ascent and descent: a trail is sampled every 25 m, about two pixels of z12 terrain at 46° N, with a 5 m hysteresis so that small elevation differences between neighbouring samples do not add up. Only samples over the region's terrain archive count. Open for the owner: a trail partly outside the archive keeps the value over the covered part, with a `terrain_gap` anomaly, and is null only when nothing is covered. The row itself does not say the value is partial; the build report does. Keeping the partial value gives an ascent to the relations that leave the region (the brief puts those at 5–10 %); the alternative is null whenever any sample lacks a tile.
- Places: `rank_score` = 1000 × [wikidata present] + ele. A `wikidata` tag weighs as much as 1,000 m of height: a notable village or hut ranks with the high peaks, and among peaks the height decides. In Phase 0, 41 % of Veneto's place nodes had `wikidata` and 32 % had `ele`, so both inputs carry signal. The brief asks for a simple formula, and this one has two inputs.
- Curvature: vertices closer than 5 m are merged, from both ends of the way. Without the end pass, a way whose last node sits 2 m past the previous one and 1 m off the line, as junction nodes often do, scores a 58 m corner. The bands are those of `curvature`: weight 4, 3, 2, 1 under 30, 60, 100, 175 m. A corner is a run of same-direction vertices under 500 m, and its radius is the circle through entry, apex and exit (ADR 0008).
- Score attribution: each vertex's band weight covers half of each adjacent segment, instead of the segment after it as in `curvature`. The per-segment rule made the score depend on the direction the way was drawn in: a hook-shaped test road scored 236.5 one way and 54.1 the other. On a two-way road the drawing direction means nothing.
- Two-node and straight ways are kept with score 0 and no corners. They carry the node adjacency a lookahead follows across straight connectors (ADR 0008). Rejected: skipping ways with fewer than three nodes, which breaks that chain. `oneway` comes from the explicit tag only.
- Difficulty: one 1–6 scale built on SAC's six grades, with CAI's grades placed against it (the table is in `data-format.md`). The relation's `cai_scale` wins, then its `sac_scale`, then the hardest `sac_scale` of its member ways, because South Tyrol grades ways, not relations (ADR 0006).
- Trail merge: a lower-priority record becomes a secondary when its `ref` matches and more than half of it, resampled every 25 m, lies within 50 m of the winner (plus half the sample step, since points are compared with points). Records from one source are never merged with each other. Only OSM exists today, so every row is a primary.
- The `expect` ranges in `config/regions.yaml` are the measured counts below times 0.6 to 2, rounded. Veneto keeps the trails and places ranges derived from Phase 0. The `test` region has no `expect` block; the network test asserts about 60–200 % of its counts instead.

**Measurements (2026-10-15, macOS, the nord-est extract downloaded that day, 625,529,465 bytes).**

The `test` region with all five layers took 64.5 s, which probably includes the extract download; a rerun with nothing to do took 0.8 s.

| Step | Seconds | Outputs (bytes) | Rows |
|---|---|---|---|
| basemap | 10.9 | 1,617,480 (40 tiles) | |
| terrain | 10.2 | 1,496,730 (14 tiles) | |
| trails | 32.9 | SQLite 126,976; overlay 191,218 (442 tiles) | 10 trails |
| places | 4.0 | SQLite 40,960; overlay 4,388 (23 tiles) | 22 places |
| curvature | 5.7 | SQLite 176,128 | 136 segments, 623 corners |

Of the 10 test trails, 7 are `ordered`, 2 `incomplete` and 1 `gaps`; 6 are graded by `cai_scale`, 3 by `sac_scale:ways`, 1 not at all. All 10 have an ascent. The longest, the 353.6 km Traumpfad München–Venedig, reports 303 m: only its samples over the test region's terrain count.

The real regions were built with trails, places and curvature only. Without terrain in those runs, `ascent_m` is null throughout, with one `terrain_missing` anomaly per build.

| Region | Trails (`expect`) | Places (`expect`) | Segments (`expect`) | Corners | Seconds: trails / places / curvature |
|---|---|---|---|---|---|
| veneto | 1,953 (1,500–3,000) | 13,400 (10,000–18,000) | 128,590 (75,000–250,000) | 227,742 | 19.9 / 14.5 / 18.8 |
| triveneto | 8,686 (5,000–17,000) | 29,198 (17,000–58,000) | 221,044 (130,000–440,000) | 460,364 | 39.0 / 37.9 / 39.9 |
| friuli-venezia-giulia | 1,267 (750–2,500) | 5,830 (3,500–11,500) | 47,015 (28,000–94,000) | 88,929 | 10.4 / 6.4 / 6.0 |
| trentino-alto-adige | 5,786 (3,500–11,500) | 10,150 (6,000–20,000) | 45,600 (27,000–91,000) | 144,520 | 20.2 / 6.7 / 7.3 |

| Region | trails.sqlite | trails.pmtiles | places.sqlite | places.pmtiles | curvature.sqlite |
|---|---|---|---|---|---|
| veneto | 5,099,520 | 6,712,772 | 1,998,848 | 1,452,413 | 58,818,560 |
| triveneto | 18,939,904 | 22,451,583 | 4,648,960 | 3,399,942 | 111,792,128 |
| friuli-venezia-giulia | 4,329,472 | 4,246,707 | 1,007,616 | 704,302 | 22,237,184 |
| trentino-alto-adige | 11,309,056 | 13,993,920 | 1,699,840 | 1,285,656 | 30,420,992 |

The places overlays above were built before the places step passed `-r1`, so tippecanoe had thinned their points below z14. With `-r1` Triveneto's places overlay keeps all 29,198 places at every zoom and is 7,515,620 bytes (15,410 tiles), 2.2 times the size above.

| Region | `geometry_status`: ordered / gaps / incomplete | `difficulty_scheme`: none / cai_scale / sac_scale / sac_scale:ways |
|---|---|---|
| veneto | 1,596 / 313 / 44 | 282 / 1,199 / 2 / 470 |
| triveneto | 7,156 / 1,331 / 199 | 2,128 / 3,240 / 11 / 3,307 |
| friuli-venezia-giulia | 1,103 / 82 / 82 | 186 / 761 / 0 / 320 |
| trentino-alto-adige | 4,701 / 971 / 114 | 1,702 / 1,477 / 9 / 2,598 |

Veneto matches Phase 0: 1,953 trails against 1,955 relations, 13,400 places against 13,408 nodes. Triveneto's 8,686 trails are fewer than the three regions' 9,006 because a relation that spans regions counts once. In Trentino-Alto Adige 2,598 of 5,786 trails (45 %) are graded from their ways' `sac_scale`, as ADR 0006 expected.

The trails steps recorded 20,050 anomalies for Veneto, 72,857 for Triveneto, 16,687 for Friuli-Venezia Giulia, 43,392 for Trentino-Alto Adige and 1,427 for `test`, listing every reversed member way on its own. The build now writes one `reversed` entry per relation and counts every kind (`anomaly_kinds`). Veneto and Triveneto were rebuilt that way the same day (trails only, same extract, no terrain):

| Region | Total | `missing_member` | `reversed` (relations) | `gap` | `role` | `relation_member` | `no_geometry` | `difficulty` | `terrain_missing` |
|---|---|---|---|---|---|---|---|---|---|
| veneto | 3,319 | 840 | 1,421 | 639 | 341 | 39 | 38 | 0 | 1 |
| triveneto | 19,657 | 9,411 | 6,368 | 2,228 | 1,474 | 90 | 84 | 1 | 1 |

Friuli-Venezia Giulia, Trentino-Alto Adige and `test` have not been rebuilt, so their per-kind counts are not measured. The rebuild also orients every leg by member order (`data-format.md`), and the first point moved for 563 of Veneto's 1,915 trails with geometry and 2,371 of Triveneto's 8,602: in Veneto 507 first legs now run the other way, 45 loops are walked the other way round and 11 loops only start elsewhere, so the first build had more than a quarter of the trails backwards, with ascent and descent swapped. Without the old first-way flip, a way that closes a loop can be chained at the other end of the leg, which adds one leg to 3 Veneto and 5 Triveneto trails; one Veneto trail moves from `ordered` to `gaps` (the status table above is from the first build). The places steps recorded one `ele` anomaly each in Triveneto and Trentino-Alto Adige.

The `test` build meets its 5-minute budget with a wide margin, in CI too; the CI timings are in `docs/architecture.md`.

**Curvature size against ADR 0008.** `triveneto-curvature.sqlite` is 111,792,128 bytes (111.8 MB). Veneto, Friuli-Venezia Giulia and Trentino-Alto Adige together are 58,818,560 + 22,237,184 + 30,420,992 = 111,476,736 bytes (111.5 MB). The 30 MB target is missed by 3.7×. A per-region split does not help: the three files add up to the combined one within 0.3 %, and only Trentino-Alto Adige alone comes close (30.4 MB). As ADR 0008 asks, the target is not relaxed silently. The build report records every file's size; nothing enforces the target. The options, none of them chosen:

- fewer highway classes (`curvature.highways` is configuration), for example without `unclassified` or the `_link` classes;
- dropping zero-score segments, which also drops the adjacency a lookahead follows across straight connectors;
- dropping the `corners_rtree` table; corners stay reachable through their segment and the `corners_segment` index;
- moving the corners into a separate file;
- simplifying the stored geometry after scoring, so corner distances no longer match the stored line exactly;
- revising the target.

How the bytes split between tables and indexes has not been measured. The decision is the owner's. Nothing in the release path depends on it: the target is about bundling the file inside an app.

**CONTRADICTS BRIEF (minor):** brief item 6 asks for the per-way score summed "the way `curvature` does", so the numbers stay comparable. ADR 0008 already dropped comparability as a goal. The bands are the same, but the half-segment attribution gives different scores from `curvature`'s; item 6 should be amended.

**Consequences.** The Swift package mirrors these formulas from `data-format.md` (ADR 0008). A release build must include terrain whenever it builds trails; the fixed step order runs terrain first. Open: the owner's decisions on the curvature size and on the ascent rule for partly covered trails, and the per-kind anomaly counts of Friuli-Venezia Giulia and Trentino-Alto Adige.

---

## 0012 — Manifest, sources and the compatibility rule

**Date:** 2026-10-16 · **Status:** accepted (owner decision 2026-10-16); the open question on the online opt-out of ADR 0008 is closed by 0014 (an app-side setting, `onlineTiles`); amended 2026-12-03: what MaqsCore does with an unreadable layer, and the ECMA dot (*Amendment*, below)

**Context.** Phase 2 of the brief defines the two files every client reads: `manifest.json`, one per data release, and `config/sources.json` on `main`. Shipped apps parse both, and an app on someone's phone keeps reading new releases for months without an update, so the two formats are a public API. Each layer's schema will change on its own schedule, and some changes will come before the Swift package (Phase 4) exists. The manifest also has to list the base pack (ADR 0007) and give each layer's OSM date separately, because the VersaTiles basemap lags Geofabrik by months (ADR 0004).

**Decision.** `docs/data-format.md` has both formats and the full compatibility rule. In short:

- Old and new schema versions sit side by side for one release. When a layer's schema changes incompatibly, the next release ships the new files and the previous version's files. The manifest lists every version of a layer, highest first; a client takes the newest it can read, and a layer it cannot read is unavailable while the others keep working.
- File names carry the version from the first release on: `<label>-<layer>.v<N>.<ext>`, so two versions of a layer fit in one release. The tile layers get `layer_schema_version` 1, defined in `data-format.md`; the SQLite layers already had it. File names in ADRs 0007, 0009 and 0011 predate the suffix.
- Every `url` in the manifest is pinned to a release tag. Only `manifest.json` itself is read through `releases/latest/download/`.
- The producer is strict and clients are tolerant. The JSON Schemas in `config/schemas/` (draft 2020-12) allow no unknown field on any object except region `name`, which allows further language keys; clients ignore fields they do not know.
- `jsonschema` validates both files. It is the pipeline's only new dependency (`jsonschema>=4.23` in `pyproject.toml`) and reaches nothing in the Swift package. From `uv.lock`: jsonschema 4.26.0 (MIT), with attrs 26.1.0 (MIT), jsonschema-specifications 2025.9.1 (MIT), referencing 0.37.0 (MIT), rpds-py 2026.9.1 (MIT) and, on Python older than 3.13, typing-extensions 4.16.0 (PSF-2.0).
- JSON Schema's `pattern` is an ECMA-262 regex, but `jsonschema` runs it with Python's `re`, and the two differ in ways the schemas hit. The schemas and `maqs/schemas.py` work around those differences, so the files are judged as the JSON Schema spec says; [`data-format.md`](data-format.md#validation-rules) has the mechanics. A new pattern that needs other ECMA behaviour has to be checked against both engines.
- `maqs manifest` assembles the manifest from the build reports, not the workflow, so the file is validated where it is written and the assembly is unit-tested. `--previous` carries the older versions over.
- The `release` and `url` patterns also accept `data-ci`, so that CI can assemble and validate a real manifest from the `test` build without a release to publish it to. A `data-ci` manifest is never published; how it is built is in [`data-format.md`](data-format.md#manifestjson-manifest_version-1).
- `maqs check-config` is the gate for `regions.yaml`, `sources.json` and, with `--manifest`, a manifest. The smoke job runs it, and the unit tests validate the real `sources.json`.
- `config/sources.json` has one source per layer, both VersaTiles (ADR 0004).

**Verified live on 2026-10-16.**

| Fact | Verified value | Source |
|---|---|---|
| Basemap TileJSON | `https://tiles.versatiles.org/tiles/osm/tiles.json`: TileJSON 3.0.0, zoom 0–14, `tile_schema` `shortbread@1.0`, `tile_format` `application/vnd.mapbox-vector-tile`, tiles at `/tiles/osm/{z}/{x}/{y}`; attribution names © OpenStreetMap contributors and CC BY 4.0 ESA WorldCover 2021; `planetiler:osm:osmosisreplicationtime` 2026-06-07T23:59:58Z | the TileJSON |
| Terrain TileJSON | `https://tiles.versatiles.org/tiles/elevation/tiles.json`: TileJSON 3.0.0, zoom 0–12, `tile_schema` `dem/terrarium`, `tile_format` `image/webp`, tiles at `/tiles/elevation/{z}/{x}/{y}`; attribution © Mapterhorn. The TileJSON gives no tile size; tile 0/0/0 decodes as a 512 × 512 WebP | the TileJSON; one tile |
| Caching | On 2026-10-16 one request for tile `osm/0/0/0` returned `Cache-Control: public, max-age=21600, no-transform` and a weak `ETag`, and a repeat with `If-None-Match` got 304 with no body. The VersaTiles guide (ADR 0001) states there is none. The two TileJSON responses also carried a weak `ETag`, but no conditional request was sent for them; elevation tiles were not checked | response headers |

**Rejected.**
- Unavailable, never broken: no overlap window, so a client that finds only a newer version reports the layer unavailable. Simpler, but an old app silently loses a layer the day its schema changes.
- Additive forever: never change a schema incompatibly. That forbids fixing a schema mistake even now, before Phase 4 has written any client.
- Assembling the manifest in the workflow with `jq`: nothing validates the file where it is written, and nothing tests it.

**CONTRADICTS BRIEF (minor):** the brief's Phase 1 output table names the files without a version (`<region>-trails.sqlite`). Every output now carries `.v<N>.`, so the table should be amended.

**Consequences.**
- For one month after a bump, that layer's files are in the release twice, once per version. Each file stays under the 1.9 GiB asset limit as before.
- Phase 3 has to download the latest manifest before assembling a new one and pass it as `--previous`. `maqs manifest` carries an entry only when its URL names the previous manifest's own release, or every lower entry on a same-month re-run, so the window ends after one release and the workflow counts nothing. Carried entries keep the earlier tag's URL. The workflow never deletes or replaces an asset on an earlier release, so carried entries stay online. On the month's own release a re-run replaces same-named assets with `--clobber` (delete, then upload); after a successful run every file the new manifest names is present (ADR 0013). Re-uploading carried files under the new tag is not an option, because the URL tag is how the window ends.
- The previous manifest is validated against the schema before anything is carried, and a `data-YYYY-MM` release refuses one that is `data-ci` or from a later month.
- `shortbread_version` is the Shortbread version of the newest basemap entries. While a basemap bump is carried over, the older entries can follow another Shortbread version, so clients choose basemap files by `layer_schema_version` and map it to a Shortbread version through `data-format.md`.
- Phase 4 has to implement the client side of the rule exactly as `data-format.md` states it.
- ADR 0008 lets an app run without online sources through an empty `sources.json` or an explicit opt-out. An empty file fails the schema, since each layer needs at least one source. Whether an app-side setting replaces the empty-file opt-out is open for the owner (status line).
- A `dist/` built before the versioned names is rebuilt, not reused: `maqs manifest` refuses its reports.
- The curvature size question (ADR 0011) is unaffected.

**Amendment (2026-12-03): what `MaqsCore` does with an unreadable layer, and the ECMA dot.** Two statements above do not hold as written.
- The first decision bullet says that "a layer it cannot read is unavailable while the others keep working". That holds for the catalog: a layer offered only in versions the package cannot read is listed as unreadable, and the pack's other layers stay in the catalog. It does not hold for installs. `MaqsCore` refuses to install or update a pack, before any request, while any layer the app configured is unreadable (`DownloadError.layerUnreadable` from `Installer.plan`, pinned by `InstallerTests.unreadable`). So once a carry-over window closes, an older app keeps the files it has installed and installs or updates none of that pack's layers. Step 3 of the compatibility rule in `docs/data-format.md` now says so. Making the refusal per layer, so that the readable layers still install, is a behaviour change left to the owner.
- The bullet on ECMA-262 patterns says that the schemas and `maqs/schemas.py` work around the differences with Python's `re`. They do for `\d` (the schemas spell `[0-9]`) and for a final `$`, but not for `.`. In ECMA-262 it matches no line terminator (LF, CR, U+2028, U+2029); in Python's `re` it matches everything but LF, and `schemas.py` leaves it as it is. So the `tiles` pattern of `sources.schema.json` accepts a template with a CR or a U+2028 before its `{y}`, which an ECMA-262 validator rejects; checked through `maqs.schemas.validate` on 2026-12-03, where an LF there is rejected. ADR 0024 proposes two ways to close the gap.

---

## 0013 — Release workflow

**Date:** 2026-10-16 · **Status:** accepted (owner decision 2026-10-16); amended 2026-12-02: Dependabot version updates, locked uv syncs in the gate workflows and exact pins for the gate tools (*Amendment*, below); amended 2026-12-03: verified tool installs (*Amendment*, below); amended 2026-12-10: CI aligned with the owner's other repositories: change-detection jobs instead of path filters, every action pinned by SHA, a gitleaks scan, rulesets, weekly grouped Dependabot updates (*Amendment*, below); amended 2026-12-23: a download job per extract instead of one shared cache (*Amendment*, below); amended 2026-12-24: a second run in a month uploads only what changed, `release` checks its disk, and one job downloads all of a run's extracts (three *Amendments*, below)

**Context.** Phase 3 of the brief asks for `build-maps.yml`: a monthly cron and a manual dispatch with optional `region` and `layers` inputs, one job that downloads the Geofabrik extract and shares it, a matrix job per region, and a final job that assembles `manifest.json`, creates the `data-YYYY-MM` release with `gh`, uploads every asset and marks the release latest. Re-running a month must replace its assets. The release is the production endpoint: every installed app reads `releases/latest/download/manifest.json`, so a month that failed halfway must never become latest. ADR 0012 adds two requirements. The new manifest is assembled with the latest published one as `--previous`, and the files that carried entries name stay online.

**Decision.** `docs/architecture.md` describes the workflow step by step. In short:

- Three jobs on `ubuntu-24.04`: `prepare` (15 min), a `build` matrix with one leg per target (45 min each) and `release` (60 min). The cron is `0 3 1 * *`, 03:00 UTC on the 1st. A run is full when both inputs are empty and it runs on `main`. Every cron run is full, because scheduled runs use the default branch. The workflow has `contents: read`, and only `release` gets `contents: write`. Runs share one concurrency group with `cancel-in-progress: false`, so a publishing run always finishes.
- Only `main` publishes. On any other ref `prepare` sets `full=false` and logs `not on main: build only`. It does that after planning the targets, so a branch dispatch with empty inputs builds every leg of a full run and stops there. The `release` job's `if` also requires `github.ref == 'refs/heads/main'`, so the gate does not rest on `prepare` alone.
- `prepare` runs `maqs check-config` and plans the run from `maqs regions --json`: the targets, the tag `data-$(date -u +%Y-%m)` and the layers. A full run targets every non-fixture region plus `base`. The `layers` input must be comma-separated lowercase names (`^[a-z-]+(,[a-z-]+)*$`), because it is written to `GITHUB_OUTPUT`, where a newline would add an output. The job then restores `.cache/geofabrik` under `geofabrik-nord-est-<md5>`, the key `pipeline.yml` already uses, so both workflows share one cached extract. On a miss `maqs fetch --extract europe/italy/nord-est` downloads the file and checks its MD5, and the cache is saved when the job ends. On a hit the command does nothing.
- Each region's `build` leg restores the extract with `fail-on-cache-miss`, so no leg downloads it again; the `base` leg reads no OSM data and skips it. Every leg runs `maqs build --region <target> [--layers …]` and uploads `dist/<target>` as the artifact `dist-<target>`, kept 7 days. `fail-fast` is off.
- `release` runs only on a full run whose legs all passed. It runs `maqs manifest`, `maqs check-config --manifest` and `maqs release-check` before any upload. `release-check` requires every file the manifest names under this tag to be in `dist/` with the manifest's bytes and SHA-256. There is one exception, with `--previous`: a file the previous manifest names under this tag with the same SHA-256 passes without being in `dist/`, and it is not uploaded again. That is the case after a schema bump in a month that already has a release, because `maqs manifest` carries the old version from the month's first run, and that file is already on the release. Asset names must be unique in the release. `release-check` prints `<label>/<file> <bytes>` for each file to upload, and the upload step reads those paths. A full run has built every region and base pack the tag needs, so `--regions` is not passed.
- Publishing order: `gh release create <tag> --target "$GITHUB_SHA" --latest=false` when the release does not exist yet; `gh release upload --clobber` for the assets, since 2026-12-24 the new ones first, then the changed ones, and none whose content is already there; `manifest.json` after them, also with `--clobber`; then `gh release edit <tag> --latest`. A new release stays off latest until its manifest is up.
- `maqs previous-manifest` picks the previous manifest from the release list (`gh api repos/<repo>/releases --paginate`, its pages joined with `jq -s 'add'`). The candidates are the published `data-YYYY-MM` releases, newest tag first, and the previous one is the newest candidate with a `manifest.json` asset. A newer candidate without one was left by a run that failed before its last upload. If it is this run's own tag, this run repairs it, with a warning. If it is older than another such candidate, it is an orphan that clients never saw, and it gets a warning too. If it is the newest candidate and another month, the step fails: carrying over from an older manifest would end ADR 0012's window early without an error. Only the owner resolves that, by re-running the workflow while that month lasts or by deleting the release with `gh release delete <tag> --cleanup-tag`. The workflow never deletes a release. A `gh` error also fails the step. The release list does not say which release is latest, so a non-data release that is newest by `created_at` gets a warning.
- Carried URLs are never rewritten. The workflow never deletes or replaces an asset on an earlier release. On the month's own release `--clobber` deletes and re-uploads same-named files (since 2026-12-24 only those whose content changed), and after a successful run every file the new manifest names is present.
- A dispatch with `region` or `layers` set is a subset run. It builds and uploads the artifacts for inspection and skips `release`.
- Disk space is checked, not freed: each `build` leg fails under 6 GB free on its own runner before it builds. The largest leg, `triveneto`, writes about 0.9 GB (ADRs 0009 and 0011) next to the 0.6 GB extract. A full run's artifacts come to an estimated 2 GB: the tile sizes in ADR 0009, the data layers in ADR 0011 and the 13 MB base pack. `release` downloads all of them and uploads them, which is why it has 60 minutes; its runner is not checked (since 2026-12-24 it is, *Amendment* below).
- Third-party actions are pinned to a full commit SHA with the version in a comment, in both workflows (`astral-sh/setup-uv@37802adc94f370d6bfd71619e3f0bf239e1f3b78 # v7.6.0`). GitHub's own `actions/*` stay at major tags. In `build-maps.yml`, `GH_TOKEN` is set only on the steps that call `gh`, every checkout has `persist-credentials: false`, and inputs and matrix values reach the shell through `env`. `persist-credentials: false` keeps the token out of the git config, but the `release` job's `contents: write` token still reaches `actions/checkout` (`token`) and `setup-uv` (`github-token`) as the default value of an input; for setup-uv the SHA pin is the mitigation. `pipeline/tests/test_workflows.py` checks the pins in both workflows, the token scope, the checkouts, that no `run:` body contains an expression, the main-branch gate, the release timeout, the `gh release create` flags and the order of the release steps. `pipeline.yml` also runs when `build-maps.yml` changes, so those checks run on every edit.

**Verified on 2026-10-16.**

| Fact | Verified value | Source |
|---|---|---|
| `gh release upload --clobber` | "Delete and re-upload existing assets of the same name". If the upload fails, the original is already gone | gh manual |
| `gh release edit --latest` | exists | gh manual |
| `gh release download` | without a tag it reads the latest release, and then `--pattern` is required | gh manual |
| `gh release create` | a missing tag is created "from the latest state of the default branch" unless `--target` is given | gh manual |
| Latest release | "the most recent non-prerelease, non-draft release, sorted by the created_at attribute", where `created_at` "is the date of the commit used for the release" | GitHub REST docs |
| Runner disk | `ubuntu-24.04` had 86 GB free in `prepare`; ADR 0001 recorded about 20 GB | run 38901194493 |
| `gh release create --latest` | "Mark this release as "Latest" (default [automatic based on date and version]). --latest=false to explicitly NOT set as latest" | gh manual |
| `gh release delete --cleanup-tag` | "Delete the specified tag in addition to its release" | gh manual |
| `gh api --paginate` | "Each page is a separate JSON array or object"; `--slurp` would wrap them, the workflow joins them with `jq -s 'add'` | gh 2.97.0 manual |
| `make_latest` | "Specifies whether this release should be set as the latest release for the repository"; it defaults to true for a newly published release. The list of releases has no field that says which one is latest | GitHub REST docs |
| Token inputs | `actions/checkout` input `token` and `setup-uv` input `github-token` both default to `${{ github.token }}` | `action.yml` of checkout (`main`) and of setup-uv at the pinned SHA |
| Scheduled runs | "Scheduled workflows run on the latest commit on the default branch." "In a public repository, scheduled workflows are automatically disabled when no repository activity has occurred in 60 days." "Notifications for scheduled workflows are sent to the user who last modified the cron syntax in the workflow file." | docs.github.com, events that trigger workflows |

**Rejected.**
- One sequential job: no isolation between regions and no parallelism.
- Publishing subset runs. `maqs manifest` refuses a `data-YYYY-MM` manifest that lacks a non-fixture region or a base pack, and a release missing regions must never become latest.
- A third-party "free disk space" action: one more pinned dependency, to reclaim space the runner already has.
- Ignoring errors when fetching the previous manifest (`gh release download … || true`). A network or permission error would look like a first release, `maqs manifest` would run without `--previous`, and ADR 0012's one-release window would end early with no error.
- Taking the previous manifest from the release `gh release list` marks latest, in shell. Nothing tested it, and a latest release without `manifest.json` made the run a first release, which ended the window the same way.
- Deleting a half-published release from the workflow. It would repair the state without the owner, but a workflow that can delete releases can also delete the wrong one on the production endpoint.

**CONTRADICTS BRIEF (minor):** Phase 3 lists `swift.yml`, but there is no `Package.swift` to build yet, so it moves to Phase 4. Phase 3 also asks to free disk space up front; the workflow checks it instead, as above.

**CONTRADICTS BRIEF (minor):** the brief says "Adding a region anywhere in the world means adding one entry, nothing else". That holds for a region cut from the `europe/italy/nord-est` extract. A region from another Geofabrik extract also needs `build-maps.yml` edited: the MD5 URL, the cache key, the `maqs fetch` call and the extract check in `prepare` all name `europe/italy/nord-est`, and `prepare` fails while `regions.yaml` lists any other extract.

**Consequences.**
- A same-month re-run reuses the tag and skips `gh release create`. It deletes and re-uploads same-named assets (since 2026-12-24 only those whose content changed), `manifest.json` last, and marks the release latest. When that release already was latest, the previous manifest is the month's own, so ADR 0012's same-month rule applies. After a schema bump the old version's files from the month's first run stay on the release: `release-check --previous` accepts them and they are not uploaded again. Older releases are not touched.
- A failed build leg skips `release`, and a failed `maqs manifest`, `check-config` or `release-check` stops it before any upload. The month's release, if there is one, stays as it was.
- On the first run of a month the new release is not latest until the last step. If an upload fails, the previous month stays latest, and its manifest names its own files and the carried entries of older releases.
- Accepted failure mode, on a same-month re-run, since 2026-12-24 only for files whose content changed: `--clobber` deletes each asset before it uploads the new one, so an upload that fails midway leaves the old `manifest.json` naming some files that are gone (a 404) and some that are already the new build (a SHA-256 mismatch). If the manifest upload itself fails, the old manifest is gone too, and the latest release has none. A re-run in the same month repairs the release: `maqs previous-manifest` warns and carries over from the newest earlier month that has a manifest. Once the month is over, the next month's run stops at that step until the owner removes the release.
- Phase 4 may assume that `manifest.json` is uploaded after every file it names. A missing asset, a SHA-256 mismatch and a missing manifest all mean the same to a client: keep the installed data, never install the file, and re-fetch the manifest later.
- The tag points at the commit the run built from. Two months tagged on the same commit tie on `created_at`, which is why the workflow sets latest explicitly.
- Package versions (`vX.Y.Z`, Phase 4) must be git tags only, or releases created with `--latest=false`. GitHub makes a newly published release latest by default, and a package release has no `manifest.json`, so every client would get a 404 from `releases/latest/download/manifest.json` until the next data release. `maqs previous-manifest` warns when a non-data release is newest by `created_at`.
- GitHub disables a scheduled workflow in a public repository after 60 days without repository activity, so a quiet stretch stops the monthly releases until someone runs `gh workflow enable build-maps.yml`. A failed scheduled run notifies the user who last changed the cron line.
- The schedule is live since the workflow reached `main` (commit 0aba40d), so the first scheduled run is 2026-11-01 03:00 UTC. The first release is published by hand before that: a dispatch on `main` with both inputs empty, after a subset run has proven the build legs, and only on the owner's go. With no release yet there is no previous manifest, and that path (an empty release list, `maqs previous-manifest` prints `none`) runs live for the first time then. Afterwards `releases/latest/download/manifest.json` must return the file, and `maqs check-config --manifest` must accept it.

**Measurements.** A subset dispatch on 2026-10-16, `gh workflow run build-maps.yml -f region=test` (run 38901194493): `prepare` took 12 s, with targets `["test"]`, release `data-2026-10`, full `false`, 86 GB free and a Geofabrik cache hit on the key shared with `pipeline.yml`. `build (test)` took 74 s, `release` was skipped, and the artifact `dist-test` was 3,394,402 bytes. `pipeline.yml` stayed green on the same commit.

**First release.** `gh workflow run build-maps.yml` on `main` at c20f73f published `data-2026-10` on 2026-10-16 (run 38913426920, 6 min 53 s). `prepare` planned the targets triveneto, veneto, friuli-venezia-giulia, trentino-alto-adige and base, with `full` true and a Geofabrik cache hit. `maqs previous-manifest` found no published release with a `manifest.json`, so the run took the first-release path, and `release-check` accepted 29 assets (2,074,020,577 bytes) with none carried.

| Job | Duration |
|---|---|
| `prepare` | 19 s |
| `build (base)` | 43 s |
| `build (friuli-venezia-giulia)` | 3 min 04 s |
| `build (trentino-alto-adige)` | 2 min 48 s |
| `build (veneto)` | 3 min 23 s |
| `build (triveneto)` | 5 min 12 s |
| `release` | 78 s |

The legs ran in parallel. The REST API then returned release `data-2026-10` as not draft, not prerelease, target commit c20f73f, marked latest, with 30 assets (the 29 files and `manifest.json`) and 2,074,036,371 bytes. `https://github.com/lucavallin/maqs/releases/latest/download/manifest.json` answered 302, 302, 200, its `created_at` was 2026-10-16T14:15:17Z, and `maqs check-config --manifest` accepted it.

**Same-month re-run.** The same dispatch ran again (run 38914494150, 12 min 00 s). `prepare` took 19 s; the legs took base 41 s, veneto 4 min 06 s, triveneto 6 min 06 s, friuli-venezia-giulia 7 min 01 s and trentino-alto-adige 9 min 18 s, slower than the first run (runner variance); `release` took 2 min 17 s for the artifact download, the hashing and the 2 GB `--clobber` upload. `maqs previous-manifest` chose the month's own release, `data-2026-10`, and the log said "release data-2026-10 exists; assets will be replaced". `release-check` again saw 29 assets and none carried. Afterwards the release still had 30 assets and was still latest, and the manifest's `created_at` had moved to 2026-10-16T14:27:56Z. Both runs hit the Geofabrik cache, so the one download per run held.

**Amendment (2026-12-02): dependency updates and the lock CI installs.** Three changes around the pins above; the release jobs behave as before.

- `.github/dependabot.yml` turns on Dependabot's version updates for the three ecosystems the repository pins: `swift` at `/` (`Package.swift` and the root `Package.resolved`, today MapLibre Native), `uv` at `/pipeline` (`pyproject.toml` and `uv.lock`) and `github-actions` at `/` (every workflow's `uses:`). The SHA pins stay. Dependabot raises no alert for an action pinned to a SHA, so its update pull requests are the only signal that one has fallen behind, and each one moves the SHA and its version comment together. On 2026-11-27 `setup-uv` was pinned at v7.6.0 while v8.0.0 to v10.4.0 had been released, and `build-maps.yml` used `download-artifact@v7` while v8.0.2 was out. Every schedule is monthly, because a pull request that touches `swift.yml` or `Package.resolved` runs the slow, queued macOS jobs. Dependabot only opens pull requests, one dependency each (no groups). Nothing merges them automatically: each passes CI and review like any other change. A Swift update changes only the root `Package.resolved`, so the same pull request deletes the demo's and resolves it again, or `swift.yml`'s pin guard fails. Before merging a new `setup-uv` major, read its release notes for `enable-cache` and `github-token`, which receives the job's token by default. Dependabot security updates are a repository setting; they were on when checked on 2026-11-27.
- CI installs the lock as committed. `uv sync --frozen` installed `pipeline/uv.lock` without checking it against `pyproject.toml`, and the plain `uv run` after it locked again on the runner. A `pyproject.toml` change without `uv lock` therefore passed CI with versions the repository did not hold. `pipeline.yml` and `claude-config.yml` now set `UV_LOCKED: 1` for the whole workflow and run a plain `uv sync`; uv refuses `--frozen` while `UV_LOCKED` is set. The guards job of `swift.yml` runs `cd pipeline && uv sync --locked`, with the flag in the step body, so replaying its run bodies from the repository root checks the lock as well and never rewrites it. `pipeline/tests/test_workflows.py` checks both forms. `build-maps.yml` still runs `uv sync --frozen` in its three jobs; switching it is left to a separate, reviewed change to the release workflow. A stale lock fails `pipeline.yml` first, which runs on every change under `pipeline/`.
- The gate tools are pinned exactly. The `dev` group pins `pytest==9.1.1` and `ruff==0.17.0`, the versions the lock already held, so `uv lock --upgrade` cannot move them. Each is raised in its own commit, which also fixes whatever the new version reports; ruff promotes rules to stable in minor releases. The old `pytest>=8.0` also contradicted `minversion = "9.0"`.

Not done yet: pinning uv itself with `[tool.uv] required-version`, read by every `setup-uv` step through `version-file: pipeline/pyproject.toml`. Without it `setup-uv` installs the newest uv on every run. The pin and all six `setup-uv` steps, three of them in `build-maps.yml`, have to change together, or the release workflow would install a uv that the pin refuses.

Checked with uv 0.11.3 on 2026-12-02, on a copy of `pipeline/` whose `pyproject.toml` no longer matched its lock: `uv sync --frozen` exits 0, `uv sync --locked` and `UV_LOCKED=1 uv sync` exit 1, and `UV_LOCKED=1 uv sync --frozen` exits 2. Read on 2026-11-27: GitHub's list of Dependabot ecosystems (`swift` and `uv` supported), its guide to keeping actions up to date (`github-actions` with directory `/`), its changelog of 2022-10-31 (the version comment of a SHA pin is updated with the SHA), its Actions security guide (no Dependabot alerts for actions pinned to a SHA), and uv's sync and environment docs (`--locked`, `--frozen`, `UV_LOCKED`).

**Amendment (2026-12-03): verified tool installs.** On Ubuntu, `pipeline/bootstrap.sh` checks each download against a pinned SHA-256 before it installs it (`fetch_verified`: the versatiles `.deb` and the go-pmtiles tarball, one pin per architecture) and each source clone against a pinned commit (`clone_at`: libosmium, osmium-tool and tippecanoe). Those binaries build the published data, and the tools cache keeps them across runs, so a replaced asset or a moved tag would otherwise go straight into a release. The pins were read from GitHub on 2026-12-02: the asset digests from the releases, the commits from the tags. versatiles stays on the `.deb` with GitHub's digest; its tarball comes with a `.sha256` from the same release, but whether the two install the same thing was not compared. The tools-cache key in `pipeline.yml` also hashes `bootstrap.sh`, so a pull request that changes a pin misses the cache and runs the verified install in its smoke job. `pipeline/tests/test_tool_pins.py` keeps the versions equal in `bootstrap.sh`, `tools.PINS` and the `TOOLS_KEY` of both workflows, and `test_bootstrap.py` runs the two helpers against a matching digest, a wrong digest and a moved tag. Not done, because both change the release workflow and need a reviewed change: the tools-cache key in `build-maps.yml` does not hash `bootstrap.sh`, so its legs no longer reuse the entry `pipeline.yml` writes on `main` and may install the tools again; and `TOOLS_KEY` does not name libosmium, so a libosmium bump alone leaves the key of `build-maps.yml` unchanged.

**Amendment (2026-12-03, later): the release workflow follows.** The owner approved the three release-workflow changes the two amendments above left open. `build-maps.yml` now sets `UV_LOCKED: 1` for the whole workflow and runs a plain `uv sync` in its three jobs, so the release is built from the committed lock as the other workflows are. Every `setup-uv` step, in all four workflows, passes `version-file: pipeline/pyproject.toml`, and that file pins `[tool.uv] required-version = "==0.11.3"`, the uv the lock was made with; uv refuses to run under any other version, locally too. The tools-cache key of `build-maps.yml` hashes `bootstrap.sh` like `pipeline.yml`'s, so the two workflows share one entry again, and a change to the script, including its libosmium pin, which `TOOLS_KEY` does not name, reinstalls the tools through the verified install. `pipeline/tests/test_workflows.py` checks all three for every workflow (the `build-maps.yml` exception to the lock test is gone). uv 0.13.12 was current on 2026-12-03; raising the pin is one line plus `uv self update`, in a commit of its own. This also completes the first step of ADR 0024's change 4.

**Amendment (2026-12-10): the pin is raised to uv 0.13.7.** Dependabot's `uv` updates failed on every package with `tool_version_not_supported` (detected `==0.11.3`, supported `0.13.7`): its updater runs only the uv it carries, and the exact pin refuses every other. `required-version` is `==0.13.7` and the build backend's range `uv_build>=0.13.7,<0.14`; `uv.lock` did not change (`uv lock --check` passes). When Dependabot's uv moves on, the pin follows in a commit of its own.

**Amendment (2026-12-10): CI aligned with the owner's other repositories.** The release jobs behave as before.

- Dependabot checks weekly instead of monthly, with at most five open pull requests per ecosystem, and groups each ecosystem's minor and patch updates into one pull request (`swift-minor-patch`, `uv-minor-patch`, `actions-minor-patch`); a major update still comes alone. This replaces the 2026-12-02 amendment's monthly, one-dependency-per-pull-request schedule. Grouping keeps the cost that made it monthly in check: a week starts the macOS jobs at most once per ecosystem whose pull request touches `swift.yml` or `Package.resolved`. pytest and ruff stay out of the `uv` group (`exclude-patterns`): they decide whether CI passes, so each arrives in its own pull request, which also fixes what the new version reports, as that amendment requires. Dependabot accepts a group with `exclude-patterns` and no `patterns` (GitHub's options reference and its grouping examples, read 2026-12-10).
- Every action, GitHub's own `actions/*` included, is pinned to a full commit SHA with its version in a comment (`actions/checkout` v7.0.1, `actions/cache` and `actions/cache/restore` v6.1.0, `actions/upload-artifact` v7.0.2, `actions/download-artifact` v8.0.2, each SHA read from its tag on 2026-12-10). This replaces the decision above that `actions/*` stay at major tags: the repository setting that requires SHA pins refuses a tag for any action, and a moved tag would otherwise change what a release job runs. `test_every_action_is_pinned` checks every `uses:`.
- `pipeline.yml`, `swift.yml` and `claude-config.yml` lose their `paths` filters. A workflow a filter skips leaves its checks Pending, which blocks a pull request once a ruleset requires them; a job skipped by its `if` reports Success. Each workflow now starts on every push to `main` and every pull request, and its first job runs `scripts/ci-changes.sh` on the pull request's base or the push's previous tip; the other jobs run only when a changed file is on that workflow's old list. The lists are unchanged, except that `pipeline.yml`'s also names the script and `.github/rulesets/`, which its tests now read. Without a base it can read (a dispatch, a branch's first push, a force-pushed tip, a failed diff) the script answers true for every workflow. A push to `main` gets a concurrency group of its own, because its `changes` job diffs that push alone: a later docs-only push that cancelled its run would skip the jobs it needed. Pull request runs still share a group and cancel each other.
- `pipeline.yml` gains `Secret scan (gitleaks)`, which runs on every push and pull request: gitleaks 8.30.1, downloaded by version and checked against the release's SHA-256, scans the whole history (`gitleaks git --redact`). It found nothing on 2026-12-10, so there is no `.gitleaksignore`. GitHub's own secret scanning and push protection stay on.
- `.github/rulesets/` holds the two rulesets, applied to the repository with `gh api`: `main` requires a pull request (squash or rebase, linear history, conversations resolved, no approving review) and the checks of every job in the three workflows above, by the jobs' names, which are unique; `Release tags` keeps `v*` tags to the maintainer. Both let the admin role bypass them, so the owner's direct pushes to `main` still work. `test_main_ruleset_requires_every_gated_job_by_its_name` keeps the required checks equal to the job names. Every job has a `timeout-minutes`, and `CODEOWNERS`, the issue templates and the pull request template are in `.github/`.

**Amendment (2026-12-23): a download job per extract instead of one shared cache.** Since 2026-12-24 one job downloads all of them and the legs share one artifact (last *Amendment* below); artifacts instead of the cache is what stays of this one. `prepare` downloaded every extract into one Actions cache and every region's leg restored all of it, about 3 GB. With the eighteen regions now planned the extracts come to about 6 GB. A set is saved under a new key whenever Geofabrik's files have changed, so two sets would pass the 10 GB a repository's caches may take, and GitHub evicts the least recently used first, the tools and `pipeline.yml`'s extract among them. A higher limit is billed. Every leg would also give 6 GB of disk to files it mostly doesn't read.

- `prepare` gives each target the extracts it reads, its own and its places' neighbours, and lists them once each for the run. A matrix job, `extract`, downloads one with `maqs fetch`, three jobs at a time, and uploads the `.osm.pbf` and its `.md5` as the artifact `osm-<extract>` (`/` replaced by `-`), kept one day.
- A leg downloads only its own artifacts into `.cache/geofabrik`. It fails when one is missing: `download-artifact` accepts a pattern that matches too few, and `maqs build` would then ask Geofabrik again, on every leg. The 9 GB disk check now runs after the extracts are in place, so it measures what is left for the build.
- `base` reads no extract. A run that needs none skips `extract`, because an empty matrix is an error, and `build` runs after a skipped `extract` but not after a failed one.
- The shared cache is gone, and with it the fallback to the newest cached extracts, the sentence it added to the release notes and `prepare`'s `actions: read`. A second run while Geofabrik's files are unchanged downloads them again, where the cache spared it. A failed download is still retried for five minutes with doubling waits; after that its job fails and nothing is published.

**Recovery** (replaced on 2026-12-24, last *Amendment* below).
- **Geofabrik refused a download:** *Re-run failed jobs* (`gh run rerun <id> --failed`). It downloads only the missing extracts, reuses the ones already uploaded, and runs the legs and the release after them.
- **A region's extracts have different dates** (the leg says it "needs extracts of one date"): they were downloaded while Geofabrik was halfway through its daily update, or failed jobs were rerun after its next one, so the missing extract came out newer than the ones kept. *Re-run failed jobs* reuses the same files and fails the same way, so start a fresh run, which downloads all of them again.
- **More than a day later:** the one-day retention is also how long failed jobs can be rerun while a region's leg is among them, although GitHub offers the button for 30 days. A leg whose extracts have expired stops at its check; start a fresh run. A failed `release` alone needs only the `dist-*` artifacts, kept 7 days.

**Rejected:** a cache per extract (the same 10 GB), a longer retention (an extract more than a day old is better replaced by the current one), and a download in each leg (Geofabrik would serve nord-est once per region).

Read on 2026-12-23: GitHub's caching reference (10 GB by default, more is billed, least recently used evicted first), its page on re-running jobs (dependent jobs run again, 30 days) and the source of the pinned `download-artifact` (a pattern that matches nothing is no error). The workflow has not run on GitHub in this form yet.

**Amendment (2026-12-24): a second run in a month uploads only what changed.** A re-run deleted and uploaded every file again in region order while the old manifest stayed live. With four regions the whole release job took 2 min 17 s. With eighteen the upload is many gigabytes, and until the manifest at the end, anyone installing a region already replaced got a 404 or a wrong SHA-256.

- Right before the upload the job lists the release's assets, and `maqs release-uploads` compares them with the new manifest. A file whose asset is `uploaded` with the same size and SHA-256 stays. GitHub computes that `digest` itself. The previous manifest would be the wrong source: a run that failed halfway may have replaced files it describes. With no digest, another state or another size, the file is uploaded.
- New files go first, because no published manifest names them yet, then the changed ones, then `manifest.json`, then the release is marked latest. A new month's release has no assets, so all its files are new and go up in one call, as before.
- When the list can't be read, the job stops before it uploads anything, and the release stays as it was.

The accepted failure mode stays, for fewer files and a shorter time. Tile files VersaTiles hasn't changed are copied from the last release (ADR 0036), so a second run leaves them alone. The data layers change with Geofabrik's daily extracts; they are 16 to 22 % of a region (ADR 0037's table, the three regions built in full). A run that failed halfway leaves the files it did upload; a rerun of the failed `release` job, which has the same files, skips those and continues with the rest.

**Rejected:** uploading under temporary names and renaming at the end (a rename per file still leaves a gap between the first rename and the manifest, and the workflow would have to delete assets itself), and a new tag for every run (every client and rule here expects one `data-YYYY-MM` per month).

Read on 2026-12-24: the REST answer for `data-2026-12`, whose 34 assets all have a `digest`, `size` and the state `uploaded`; and `gh release upload --help` ("existing assets are deleted before new assets are uploaded"). The first run on GitHub, 51468429290, replaced 33 files and added 112.

**Amendment (2026-12-24): the `release` job checks its disk.** It downloads the files of every region, 13.6 GB with eighteen of them (run 51468429290), and GitHub guarantees 14 GB. Past runners had 85 to 89 GB free, which is plenty, but nothing guarantees it, and a full disk would only show halfway through the download. The job now prints the free space and stops under 25 GB before it downloads. (27 GB since `croatia`, ADR 0048.)

- **Why 25:** the files are on the disk once. `download-artifact` unpacks while it reads and writes no zip, *Lay out dist/* moves the folders within one disk, and `gh` uploads the files from where they are. So the need is the upper estimate, and the rest is room for growth. The figure goes up when regions are added.
- **Rejected:** the exact size, from the run's artifact list. That endpoint asks for `actions: read`, which the job doesn't have.

**Amendment (2026-12-24): one job downloads all of a run's extracts.** Geofabrik refuses some of GitHub's runners: the connection is refused, reset or times out, on every try, while other runners get their file in seconds. In run 51461055603, the first with thirteen extracts, 4 of 13 `extract` jobs were refused on all five tries over five minutes. *Re-run failed jobs* gave those four new runners, and at least 2 of them were refused again. With a job per extract a run needs thirteen runners that Geofabrik answers. With one job it needs one, and Geofabrik sees one address instead of thirteen.

- **`extract`** is a single job. It runs `maqs fetch` for one extract after another and uploads them together as the artifact `osm-extracts`, kept one day, without compression. `maqs regions --json` still decides which, so a subset run downloads only what its targets need, and a run that needs none skips the job.
- **One retry, after 20 seconds,** for a network blip. More tries didn't help a refused runner. The first extract that fails twice ends the job, so a refused runner asks for nothing more. Before it ends, `curl -4` prints what the server answers over IPv4, because `maqs fetch` names only the last address it tried, which was an IPv6 one on runners that have no IPv6.
- **9 GB of free disk and 45 minutes.** The thirteen extracts are about 6 GB, and the upload writes no copy, so 9 GB is half as much again. Nine of that run's jobs brought 3.9 GB in 6 min 46 s together, set-up and upload included, so 6 GB was expected in about 10 minutes; the first run (51468429290) took 15 min 33 s for 6.2 GB. 45 minutes is enough at 2.5 MB/s. (Five hours since 2027-01-01, the amendment below.)
- **A leg** downloads the artifact, moves its own extracts to `.cache/geofabrik` and deletes the others before the 9 GB disk check. It stops when one of its own is missing, because `maqs build` would ask Geofabrik for it, on every leg. Each leg now reads all of the run's extracts from GitHub's storage, up to 6 GB, for the ones it needs. That costs Geofabrik nothing.
- **One date.** Downloaded within minutes of each other, the extracts almost always come from the same daily update, which Geofabrik publishes at about 23:30 UTC (seen once, in the `Last-Modified` headers of 2026-12-23). A run started shortly before that can still get two dates, and the regions that merge extracts still refuse the mix.

**When Geofabrik refuses the job,** the run fails and nothing is published. The workflow does not try from another address by itself, and must not. Geofabrik blocks address ranges for abuse and says that "innocent third parties can be affected". GitHub's runners share their addresses with many others, so a refusal need not be about this project, but moving on to the next address is what someone does who evades a block. What to do is the maintainer's decision:

- wait, and run the failed job again by hand (`gh run rerun <id> --failed`). It downloads all of the run's extracts again, on a new runner;
- when it goes on, write to info@geofabrik.de with the runner's address, which is what Geofabrik's Frederik Ramm offered someone refused because of a shared address. The job doesn't print that address.

**Recovery otherwise.**
- **A leg says its region "needs extracts of one date":** *Re-run failed jobs* gives the leg the same files, so start a fresh run, not shortly before 23:30 UTC.
- **More than a day later** the artifact is gone, and a leg that is run again fails at its download: start a fresh run. A failed `release` alone needs only the `dist-*` artifacts, kept 7 days.

**Rejected:**
- **A matrix, a job per extract:** every extract needs a lucky runner of its own.
- **Running refused jobs again automatically,** on new runners until one gets through: it rotates addresses around a block, and nothing found on Geofabrik's pages allows that.
- **A second provider:** a new data source needs an ADR of its own.
- **Sharing through the Actions cache:** the 10 GB limit of the 2026-12-23 amendment.

Read on 2026-12-24: the run's jobs and logs; Geofabrik's post "Download responsibly!" of 2025-09-10 (<https://blog.geofabrik.de/index.php/2025/09/10/download-responsibly/>), which has the sentence quoted above and asks everyone who automates downloads to watch what the script does; and Frederik Ramm's answers in the OSM help forum of July and October 2018 (<https://help.openstreetmap.org/questions/64487/what-is-geofabrik-download-request-rate-limit/>). He gives 40 files per address, refilled at one an hour, as the limit then, not promised for later. A run asks for 26, the thirteen extracts and their MD5 files, and for two more with each retry. His offer of a mail is the only route for a refused address found; Geofabrik's imprint names the same mail address as its general contact. Not run on GitHub yet, so the time a leg needs for the 6 GB is not known.

**Amendment (2027-01-01): the downloads have five hours.** Both runs of 2027-01-01 were cut off at 45 minutes while Geofabrik was still sending, and nothing was published. Run 53065455532, started at 00:55 UTC, had 7 of the 13 extracts, and run 53079389601, the scheduled one at 03:00 UTC, had 2. Geofabrik refused neither; it was slow. `austria` (819 MB) came at 0.45 MB/s and `croatia` (203 MB) at 0.65 MB/s, where run 51468429290 took 15 min 33 s for everything.

- **Why five:** at 0.45 MB/s the 6.2 GB take 3 h 50 min. Five hours is enough at 0.35 MB/s and stays under the six after which GitHub stops a job. A normal run ends as early as before, and minutes on Ubuntu runners are free for a public repository.
- **The daily update:** a slow run started less than five hours before about 23:30 UTC can cross it and get extracts of two dates. The scheduled run, at 03:00 UTC, has its extracts by shortly after 08:00 at the latest.
- **Rejected:** more runners, or the extracts in parallel. Both ask Geofabrik for more at once when it is slow already.

---

## 0014 — `MaqsCore`: one entry point, manifest-driven discovery, verified installs

**Date:** 2026-10-16 · **Status:** accepted (owner decisions 2026-10-16); the open question of decision 5 on how `MaqsTerrain` receives the online provider values is closed by 0015 (its own `OnlineTerrainSource`), and for `MaqsUI` by 0017 (it depends on `MaqsCore`); file protection amended by 0016, which also amends the consequence that an open file stays readable (true for the PMTiles archives, not for the SQLite files `MaqsData` reads); warnings as errors moved from `Package.swift` to the CI commands by 0018; the `PackID` shape in `pack.json`, left to decide before `v0.1.0`, and a format version for `pack.json` and the `.meta.json` files decided by 0029; amended 2026-12-03: build vs adopt for the document cache, file hashing and the atomic install, and records checked on read (*Amendment*, below); which running task a download joins, which resume data it uses, and what `remove` does to a transfer restored after a relaunch, amended by 0043; amended 2026-12-26: a pack says how much of it is installed, an installed region keeps its names and box, and everything can be removed at once (*Amendments*, below)

**Context.** Phase 4 of the brief is the Swift package. It is built in four sub-projects, in this order: the package skeleton with `MaqsCore`, then `MaqsTerrain`, then `MaqsData`, then `MaqsUI` with the demo app. This ADR covers the first: `Package.swift`, `swift.yml`, the test fixtures and `MaqsCore`. Besides downloads and storage, the package discovers regions. It reads what the latest data release offers from `releases/latest/download/manifest.json`, never through the GitHub REST API, and tells the app. Two documents cross a trust boundary on the way in: the manifest decides which files land on the user's disk, and `sources.json` decides which hosts the app talks to.

**Decisions.**
1. Discovery is data and observable state only. `MaqsCore` publishes a `Catalog` of regions and base packs, each with its names, bbox, per-layer bytes and schema versions and an install status, and apps draw their own list. There is no region picker view, now or in `MaqsUI`.
2. Base packs work both ways. An app can register a base pack it bundles itself (ADR 0007) with `registerBundledBasePack(id:basemap:)`, and `MaqsCore` can download a base pack the manifest lists, on the same code path as a region. A registration lasts one launch and is not persisted, because the app bundle's path changes across app updates. A bundled pack is always `installed`, never `updateAvailable`. `install` of it downloads nothing, `remove` only unregisters it, and its `InstalledFile` has no SHA-256 and no data date.
3. The online opt-out of ADR 0008 is the configuration flag `onlineTiles`. When it is false, `onlineSources` is nil and `refreshOnlineSources` makes no request, so `MaqsUI` and `MaqsTerrain` never get a tile URL. Fetching the manifest and `sources.json` stays allowed, because those requests carry no position; an app that wants no network at all never calls a refresh. This closes the question ADR 0012 left open: an empty `sources.json` is not the opt-out, and the schema keeps requiring one source per layer.
4. The `test` region's outputs are committed under `Tests/MaqsTestSupport/Fixtures/`: its seven data files and the `data-ci` manifest, 3,584 KB today. `swift.yml` fails above 8,192 KB. This is the one place binary data may live in git, and it replaces decision 5 of ADR 0009, under which the Swift workflow would have downloaded the pipeline's artifact. `swift test` runs from a clean checkout with no Python, and `scripts/update-fixtures.sh` regenerates the fixtures and the bundled `sources.json`. Build reports are left out because they hold absolute local paths. So is the 13 MB base pack: the base-pack tests serve the test basemap under the base pack's name. Invalid manifests are derived in code from the fixture manifest, not committed as files.
5. One public `actor Maqs` sits over internal parts: the manifest and sources clients, the pack store, the download session and the installer. `MaqsTerrain` and `MaqsData` import nothing from `MaqsCore`; they take the file URLs of an installed pack. Whether `MaqsUI` depends on `MaqsCore`, and how `MaqsTerrain` and `MaqsUI` receive the online provider values (`TileSource` is a `MaqsCore` type today), is open and decided in their sub-projects.

**Package.** `swift-tools-version: 6.2`, Swift 6 language mode, iOS 18 and macOS 15. There is one library product, `MaqsCore`. `MaqsTestSupport` is a test-only library target at `Tests/MaqsTestSupport`, with its sources in `Sources/` and the fixtures as a copied resource, because SwiftPM resources must sit under the target's own path. `MaqsCoreTests` is the test target. Every target treats warnings as errors through `SwiftSetting.treatAllWarnings(as: .error)`. Nothing uses `unsafeFlags`, which would stop the package from being used as a dependency. `MaqsCore` imports Foundation, CryptoKit, Observation, Synchronization and os, nothing else.

**Refinements of the API.** `Maqs.init` is synchronous, runs on the main actor because it creates `MaqsState`, and throws `MaqsError.storage`, or `MaqsError.invalidConfiguration` when `userAgent` is empty or only whitespace. The configuration stays readable as the public `configuration` property. `RefreshPolicy` is a top-level type. `PackState` has a `queued` case for an install waiting its turn, next to `notInstalled`, `downloading`, `verifying`, `installed` and `failed`. `StorageError` adds `fileNotFound` and `invalidPackID`, and `DownloadError` adds `noCatalog` for an install before any catalog is loaded. `refreshOnlineSources` returns `OnlineSources?`, `nil` when online tiles are off; `diskUsage()` does not throw; `cancelInstall` is synchronous. `TileSource.tiles` is the URL template as a `String`, and `tilejson` is a `URL` that is never `nil`. Internally the installer cancels a download by its content key, `DownloadSession.cancel(key:)`, not by its URL. `pack.json` stores the `PackID` in the shape Swift synthesizes for the enum, `{"region":{"_0":"veneto"}}`, and the golden test pins it; an explicit coding is decided before `v0.1.0`.

**Trust boundaries.** The client asks more of the manifest than that it decodes ([`Manifest.swift`](../Sources/MaqsCore/Manifest/Manifest.swift)):
- `manifest_version` must be 1. Another number is `unsupportedVersion` and a body that is not JSON is `invalid`; either way the cached manifest stays.
- Every entry URL is HTTPS on the manifest URL's own host, compared without case, with no user, password or port. A manifest that points anywhere else is rejected whole.
- Ids and file names become paths on disk, so their shape is checked. Region and base pack ids are lowercase kebab-case of at most 64 characters, unique among regions and among base packs. File names are kebab-case with a `.v<N>.` version and an extension, at most 128 characters, unique across the manifest, and never end in `.resume`. `bytes` lies between 1 and the 1.9 GiB asset limit, `sha256` is 64 lowercase hex digits, `data_date` is a real calendar date, a bbox is four finite numbers in range with its minimum below its maximum, and attribution URLs are HTTPS.
- Error messages name a field path, never document content or a URL.
- Unknown fields, unknown layer keys and entries with an unknown `role` are ignored, as the compatibility rule says. The schema versions the package reads are one table, `ReadableVersions.table`, today `[1]` for every layer ([`ReadableVersions.swift`](../Sources/MaqsCore/Manifest/ReadableVersions.swift)). It is the client half of ADR 0012's rule.

For `sources.json` ([`SourcesDocument.swift`](../Sources/MaqsCore/Network/SourcesDocument.swift)), `sources_version` must be 1, every URL is HTTPS with a host and no credentials, the tile template holds `{z}`, `{x}` and `{y}`, and each layer has at least one source in a form the package decodes: Shortbread 1.0 MVT for the basemap, terrarium WebP or PNG at 256 or 512 px for terrain. A rejected file leaves the last good copy in use, the cached copy first and then the one bundled in the package (`Sources/MaqsCore/Resources/sources.json`, a byte copy of `config/sources.json` that `swift.yml` checks with `cmp`).

**Refresh.** `.ifStale` uses the cached manifest while it is less than `catalogMaxAge` old, 24 hours by default. A cache stamped in the future, after the clock moved back, counts as stale. `.always` sends `If-None-Match` with the cached ETag, and a 304 renews the fetch date. The package never fetches on a timer and never retries inside a call. A 429 is `rateLimited`, another status is `network(statusCode:)`, a transport error is `network(statusCode: nil)`, and the app decides when to try again. A cancelled refresh throws `CancellationError` and leaves `lastRefreshError` alone. After a successful refresh, while no install is queued or running, downloads whose SHA-256 the new manifest no longer lists are deleted.

**Storage.** The root is `Application Support/Maqs/`, excluded from backup:

```
manifest.json  manifest.meta.json             # cached manifest; its ETag and fetch date
sources.json   sources.meta.json
packs/region-<id>/pack.json                   # or base-<id>; readers trust only the files it names
packs/region-<id>/<layer>/<sha256>/<file>     # installed files, addressed by content
downloads/<sha256>-<file>                     # partial and completed downloads
downloads/<sha256>-<file>.resume              # resume data
```

An update never overwrites a file the live `pack.json` names. New files go to new `<sha256>` directories, and `pack.json` is written last, atomically, as JSON with sorted keys, ISO 8601 dates and layers keyed by name (a golden test pins the format). A crash leaves either the old record and its files or the new record and its files. The launch sweep runs in `Maqs.init` only. It deletes a pack directory that has no `pack.json`, which is an interrupted first install or removal. It keeps one whose `pack.json` exists but cannot be read, because iOS data protection can hide a file before the first unlock. Otherwise it deletes the files the record does not name. After an install only that pack is swept. Pack ids are checked with the manifest's rule at every public entry point, so an invalid id never becomes a path. There is no `fsync`: `rename(2)` covers a process crash, but not a power loss or a kernel panic on APFS, and that is accepted.

**Downloads and install.** Installs run one pack at a time, in call order. A second `install` of a pack that is queued or running joins it, and an install plans again when its turn comes, because a refresh may have replaced the manifest meanwhile. Each pack downloads at most two files at once. `DownloadSession` is delegate-driven, so it works with a background session. Downloads are keyed by content (`<sha256>-<file>`): the destination, the resume data and the task description all derive from the key, a second request for a running key joins it (also a task the system reconnected after a relaunch), and a completed leftover is reused after a size and hash check. Resume data is kept on cancel and on failure and used once, only for the same URL. A fresh task must answer 200, a resumed one 200 or 206, and an error body never lands on disk. Every file is checked for its size, then its SHA-256 in 1 MiB reads, before any file moves; a mismatch deletes the download and installs nothing. Progress reaches `MaqsState` at most once per 256 KiB and per 100 ms, always with the final value, and never goes backwards. `cancelInstall` restores the pack's previous state and the install throws `cancelled`. `remove` cancels a running install, waits for it, then deletes the pack and its leftover downloads. A 429 fails the install, and the package does not retry it.

On iOS the app forwards `application(_:handleEventsForBackgroundURLSession:completionHandler:)` to `Maqs.handleEventsForBackgroundURLSession(identifier:completionHandler:)`. The package calls the handler once, on the main thread, when it has both the handler and the session's "events finished" callback, in whichever order they arrive. A process creates one `Maqs`, never two with the same background identifier, because the system allows one background session per identifier. Unsandboxed macOS processes share `~/Library/Application Support/Maqs` unless they set `storageDirectory`.

**Verified on 2026-10-16 and 2026-10-17.**

| Fact | Verified value | Source |
|---|---|---|
| Tools version and warnings | `swift-tools-version: 6.2` and `.treatAllWarnings(as: .error)` work with Xcode 27 and Swift 6.4; an unused variable fails the build | local build |
| Resources outside `Sources/` | a target with `path: "Tests/MaqsTestSupport"`, `sources: ["Sources"]` and `resources: [.copy("Fixtures")]` builds, and `Bundle.module` finds the files | local build |
| `releases/latest/download/manifest.json` | 302, 302, then 200 from `release-assets.githubusercontent.com` with a strong `ETag`; a repeat with `If-None-Match` answers 304 | `curl -sIL` |
| `macos-latest` runner | macOS 26 arm64, Xcode 26.6 by default, simulators include `iPhone 17` | actions/runner-images README and its macos-26-arm64 readme |
| Xcode scheme | `Maqs` while the package has one library product, `Maqs-Package` once it has several. `swift.yml` reads `xcodebuild -list -json`, uses `Maqs-Package` when it is listed and `Maqs` otherwise, and fails the step when the listing fails or the chosen scheme is not listed | `xcodebuild -list`, Xcode 27 |
| `swift test --filter` | the suite name alone selects a suite (`ManifestTests`, or `ManifestTests/decodesFixture` for one test); `MaqsCoreTests/ManifestTests` matches nothing | local run |
| Swift Testing count | a parametrized test counts once in "Test run with N tests" | local run |
| Exit tests | `#expect(processExitsWith:)` is unavailable on the iOS Simulator, so the one exit test is `#if os(macOS)` | local simulator build |
| iOS Simulator leg | `iPhone 18 Pro` with Xcode 27: 162 tests pass; `swift test` on macOS runs 163, the extra one being the exit test | local `xcodebuild test`, 2026-10-17 |
| Resume data | `downloadTask(withResumeData:)` raises an Objective-C exception that Swift cannot catch on bytes it cannot parse (not a property list, or a value of the wrong type), so `DownloadSession` checks the blob and deletes it before use | local tests |
| Background `URLSession` | delegate-based tasks only; move the file before `didFinishDownloadingTo` returns; resume data is in the error's `NSURLSessionDownloadTaskResumeData`; call the stored completion handler from `urlSessionDidFinishEvents` on the main thread | Apple, "Downloading files in the background", via Context7 |

**Rejected.**
- Separate public components wired by the app: more public types to keep stable, and every app rebuilding the install invariants.
- Building the fixtures in CI, or downloading the pipeline's artifact as ADR 0009 planned: a Python toolchain or a download before every `swift test`, and no test run from a clean checkout.
- Persisting the bundled base pack registration: a stale path after an app update.
- Retrying inside the package: the app decides when to try again, and a 429 must never become a tight loop.
- An empty `sources.json` as the opt-out: it fails the schema, and it would be a file on `main` shared by every app, where the opt-out is one app's choice.

**CONTRADICTS BRIEF (minor):** the brief says "Build outputs never get committed to git; they go to Releases only" and "Never commit generated data". The `test` region's outputs under `Tests/MaqsTestSupport/Fixtures/` are committed (decision 4), capped at 8 MB and never released, so that `swift test` runs from a clean checkout. Release data still goes only to Releases.

**CONTRADICTS CLAUDE.md (minor):** CLAUDE.md said that generated data never goes in git and that the bundled `sources.json` is "synced by the build". The fixtures are the one exception to the first. The bundled copy is made by `scripts/update-fixtures.sh` and checked by CI, because SwiftPM cannot copy a file from outside a target at build time. CLAUDE.md now says both.

**Consequences.**
- Apps call `refreshCatalog()` when they want fresh data, read `MaqsState` and show the catalog statuses themselves.
- `MaqsTerrain` (sub-project 2) and `MaqsData` (sub-project 3) open `InstalledFile.url`s and never import `MaqsCore`. `MaqsData` must open SQLite files read-only and immutable, so no `-wal` or `-shm` file appears for the sweep to delete.
- An update deletes the files it replaces at once. An app reads `installedPack(_:)` again after `install` returns, because a URL it has not opened yet may be gone; an open file stays readable until it is closed.
- The package is not tagged until sub-project 4, and `v0.1.0` will be a git tag or a release created with `--latest=false` (ADR 0013).
- `swift.yml` runs only on package changes, so data-only and docs-only pushes spend no macOS minutes. The runner facts above come from the image documentation; the workflow's first run on GitHub checks them.
- Not verified: whether `URLSession` sends `If-None-Match` again after GitHub's redirect (at worst every `.always` refresh downloads the whole manifest, about 16 KB); whether GitHub's asset host answers a resumed download with 206; and whether resume data survives the signed redirect URL. If it does not, the blob is discarded and the download starts over, never with wrong data.
- After a relaunch, a pack whose background download finished while the app was not running is installed only when the app calls `install` again, because the package does not remember which packs the user asked for. That call joins a transfer that is still running, or reuses the finished file after a size and hash check, so the file is not downloaded again.
- Decided before `v0.1.0` (sub-project 4): persisting install intents, or exposing pending transfers, so that the app need not remember them; an explicit `Codable` shape for `PackID` in `pack.json`; a public `MaqsState` initializer for SwiftUI previews; a `PackState` that keeps the installed pack visible while it updates or after a failed update; and that `remove` of a bundled pack leaves in place a downloaded record with the same id. That `remove` left a background transfer restored after a relaunch running was on this list too; it stops one since 0043.
- Deferred to later sub-projects: power-loss durability (no `fsync`); a `downloading` state for a background transfer the system reconnects after a relaunch, which today shows only when `install` is called again; and caching in `onlineSources`, which reads the `sources.json` file on every call, so `MaqsUI` should read it once rather than per tile.

**Amendment (2026-12-03): build vs adopt for the document cache, file hashing and the atomic install; records checked on read.** `MaqsCore` keeps its own code for all three (ADR 0022, rows 21, 30 and 31). Apple's documentation was read on 2026-12-02.
- The cache of `manifest.json` and `sources.json` stays `CachedDocument`: the document, its ETag and its fetch date under Application Support, replaced only by a document that passed its checks. `URLCache` stores whatever 2xx arrives, and the system may evict it at any time. The HTTP session, though, is a copy of `URLSessionConfiguration.default`, whose `urlCache` is "the shared URL cache object", so the app's `URLCache.shared` keeps the documents as well. A probe on 2026-12-02 (a local server answering with an ETag and `Cache-Control: max-age=300`; macOS 27, Swift 6.4.2) showed the effect: a second `.useProtocolCachePolicy` request with `If-None-Match` set by hand, as `HTTPClient` sends it, got a 200 from the cache without reaching the server, and with `urlCache = nil` the server answered 304. So `RefreshPolicy.always` can be answered from the app's cache while the server's `max-age` runs. Proposed, not done: `urlCache = nil` on the HTTP session's copy of the configuration ("To disable caching, set this property to `nil`").
- Files are hashed with CryptoKit in streaming 1 MiB reads (`FileHash`), and since December 2026 each read drains its own autorelease pool, so memory stays near one chunk however large the file. Rejected: hashing a memory-mapped `Data`, because a file truncated while mapped raises SIGBUS instead of a typed error.
- Installs stay a `rename(2)` and `.atomic` writes. Rejected: `FileManager.replaceItemAt(_:withItemAt:backupItemName:options:)`, whose documentation promises no data loss but not atomicity; on failure the original can be left at a temporary location.
- Since December 2026 `PackStore.record(for:)` checks `pack.json` every time it reads it. The record must decode, name its own pack, and name only file names and SHA-256 digests that the manifest's rules accept, because they become path components and the file may come back from a device restore; otherwise it is `corruptRecord`. A layer with a missing file, or a file whose size differs from the record, is left out of the installed pack (`presentLayers(of:)`), and a pack with no layer left is not installed. This changes the read side only; the format is unchanged, and ADR 0029 proposes a versioned one.

**Amendment (2026-12-26): a pack says how much of it is installed.** `PackSummary.installedBytes` is the size of the pack's files on disk, `nil` when nothing is installed. A pack whose update runs or has failed is `downloading` or `failed` in `MaqsState.packs`, which then holds nothing of the installed pack, so an app that lists sizes had to ask `installedPack(_:)` and keep a copy. The catalog already knows the installed packs and is published again with every install and removal, and a failed install changes no installed file, so the number is right without more state. This answers the size half of the `PackState` question above; the state itself stays as it is. Rejected: the installed pack inside `downloading` and `failed`, which breaks every `switch` that binds them.

**Amendment (2026-12-26): an installed region keeps its names and box.** A region's names and box came only from the manifest, so a region that a later release dropped was installed with nothing to show but its id. An install now writes them to `pack.json`, and `InstalledPack.names` and `InstalledPack.bbox` publish them, `nil` for a base pack. They are the values of the release that was installed: an update writes the new ones, and while the catalog lists the region its `PackSummary` is the newer source. A pack installed before this has neither until its next install. Rejected: filling them in at a catalog refresh, which would write `pack.json` outside an install and need a guard against one that runs, for packs nobody has yet; and keeping dropped regions in the catalog, which says what a release offers.

**Amendment (2026-12-26): everything can be removed at once.** An app that lets its user erase all data called `remove(_:)` for each pack it knew. That left what only the folders know: partial downloads of an older release, whose names carry the region's id, before the next catalog refresh; a transfer of such a file restored after a relaunch; and a pack whose record is unreadable or newer. A download that could not be deleted was only logged, and between two removals the next queued install could start. `removeAll()` cancels every install and refuses new ones while it runs, stops every restored transfer, empties `packs/` and `downloads/`, and throws when something is left. `URLSession.allTasks` leaves out a task that has just ended while its delegate calls are still to come, so from then on the session keeps nothing of a task nobody waits for; that is safe because every task of this process has a waiting caller. Rejected: deleting the whole storage root, which takes the cached manifest, so a phone without signal could not show the list of regions; a `remove(_:)` that reads the folder names, which still removes one pack after another; and keeping the bundled packs registered, which `remove(_:)` does not do either.

---

## 0015 — `MaqsTerrain`: elevation, profiles and line of sight

**Date:** 2026-10-26 · **Status:** accepted (owner decisions 2026-10-24 to 2026-10-26); the question it leaves open for `MaqsUI` is closed by 0017; the PMTiles reader moved to the internal target `MaqsPMTiles` by 0017, with this product's public API unchanged; amended 2026-10-30: `.hidden` also carries the horizon (*Amendment*, below); amended 2026-11-26: a horizon panorama (*Amendment*, below); amended 2026-12-02: the tile cache empties under memory pressure, and a call's memory per position (*Amendment*, below); amended 2026-12-03: build vs adopt for the reader, gzip, geodesy, tile math, the limiter, the tile cache and image decoding, and the package paragraph (*Amendment*, below); amended 2026-12-09: clearing the tile caches (*Amendment*, below); amended 2026-12-26: a clear covers the calls that are running, and the cache directory is the app's to choose (*Amendments*, below)

**Context.** `MaqsTerrain` is the second of the four sub-projects of Phase 4 (ADR 0014). It answers how high the ground is at any coordinate, from the terrain archives of installed regions or from VersaTiles' online tiles outside them. It uses neither MapLibre nor `MaqsCore`, so an app that needs only elevation links this product alone. Line of sight sets the requirements: from where the user stands, which of the peaks around them can they see? `MaqsData` will supply the candidate peaks along a bearing, and `MaqsTerrain` decides which of them are visible. It is the only use that needs sight lines across many tiles. Spot elevations, routes and grids (ADR 0008) use the same sampler. ADR 0014 left open how the product receives the online provider values, because `TileSource` is a `MaqsCore` type.

**Decisions.**
1. The visibility query is part of `MaqsTerrain`. Left to the apps, each would rewrite the occlusion test and its edge cases (missing ground, the summit's real height, the target's own slope), and they would disagree.
2. The range is a parameter, `maxDistance`, 100 km by default. A peak beyond it is `outOfRange`; a peak the terrain hides is `hidden`.
3. Visibility is computed once, when the user stops and looks. There is no live sweep. A live mode, a horizon precomputed per position and queried by bearing, can come later as a new method without changing this API.
4. The answer leans toward visible, because leaving out a peak the user can plainly see is worse than naming one that is just hidden. Ground hides a target only when it rises above the sight line by more than `margin`, 10 m by default, about the terrain's vertical error.
5. The sight line aims at the true summit. z12 terrain (about 13.3 m per pixel at 46° N) flattens summits, so when the app passes a target's real height (`SightTarget.elevation`, the OSM `ele` that `MaqsData` will provide), the line aims at that height, and otherwise at the sampled ground.
6. The target's own slope is ignored: the last `targetClearance` metres before the target, 150 by default, are not tested.
7. The observer's eye is 1.7 m above the ground by default (`ObserverHeight.aboveGround`), or at an absolute height (`.absolute`).
8. When ground is missing along the line and no known ground hides the target, the answer is `unknown`, never `visible`. The app decides whether to show such peaks.
9. No dependency on `MaqsData` or `MaqsCore`. The inputs are coordinates, optional heights and file URLs.
10. Distant ground comes from coarser tiles: z12 out to 10 km, z11 to 30 km, z10 to 40 km and z9 beyond (`ZoomBands.standard`), for local and online data alike. A full look then needs about 69 tiles instead of 743 (*Verified*, below). Distant ridges come out slightly lower, which errs toward visible. The bands are a parameter.
11. The privacy cost of an online look is accepted and documented (*Privacy*, below). Apps with a strict privacy stance use the online opt-out. The request pattern does not try to hide the observer.
12. There is no `ascentDescent` helper. The brief does not ask for one, and it can be added later without breaking anything.

**Online source.** `MaqsTerrain` defines its own value type, `OnlineTerrainSource`, with the tile template, format, tile size and zoom range, and never sees a `MaqsCore` type. The app maps a `TileSource` to it in a few lines, which the README shows. This closes ADR 0014's open question for terrain; the question for `MaqsUI` stays open. The initializer throws `TerrainError.invalidConfiguration` unless the template is HTTPS with a host, has no credentials and has the placeholders `{z}`, `{x}` and `{y}` and no other, none of them in the host or the port, so every tile URL goes to the host the template names; the format must be `webp` or `png`, the tile size 256 or 512, and `0 <= minZoom <= maxZoom <= 22`. When the app turns online tiles off, `Maqs.onlineSources` is nil, so an app that follows the README builds no online source and `MaqsTerrain` sends no request (ADRs 0008 and 0014).

**Sampling.** Every elevation follows the pipeline's rule, which [`data-format.md`](data-format.md#elevation-sampling) states once for both. The tests compare the two implementations at 625 points of the `test` region, to 1e-6 m. The zoom depends on the call:
- `elevation(at:)` and `elevations(at:)` read the finest zoom a source has at the point: z13 where a `terrain-hd` archive covers it, z12 elsewhere.
- `grid` reads the coarsest zoom whose pixel, at the area's centre latitude, is at most half the cell spacing, so a large area decodes a few tiles instead of hundreds.
- `profile` and `visibility` read the zoom of the band the distance from the start or the observer falls in, capped at the finest zoom a source has. Samples lie one 512 px pixel apart at that zoom, measured at the start latitude, unless a profile sets `step`.

The sources are tried in order: local archives first, the one with the highest maximum zoom first, then the online source. A tile missing from an archive falls through to the next source. A first pass skips sources whose minimum zoom is above the zoom the call needs, so a `terrain-hd` archive that starts at z13 is not read for a z12 band. When no source covers the point, the skipped sources are tried at their minimum zoom, so data that exists is used. Where a local archive covers a point at the zoom a call needs, the call makes no online request for it, even when the online source has finer zooms, because inside an installed region the budget is zero network calls.

`Terrain.init` and `setArchives(_:)` open the archives and validate the header, the root directory and the metadata. The tile type must be 2 (PNG) or 4 (WebP), `tile_schema` must be `dem/terrarium` when the metadata has one, and `tile_size` must be 256 or 512 when the metadata has one, the sizes `OnlineTerrainSource` accepts; without it 512 is assumed. Any other archive is `TerrainError.notTerrain`. A size of 0 would divide by zero where a call sizes its batches of tiles, and a huge one would overflow where a tile's pixels are counted. The reader opens MVT (1) and MapLibre Vector Tile (6) archives too, and its tests read the basemap fixture, but they are not elevation sources. A call running when `setArchives` swaps the archives finishes the batch of tiles that was loading with the archives it was located in, and does not cache that batch. Its later batches are located again with the new archives and cache normally: a visibility look locates each batch's sight lines when it builds the batch, and the other calls locate their remaining points again after the swap.

**Visibility.** For each target, in input order:
1. The great-circle distance from the observer. Beyond `maxDistance` the target is `.outOfRange`.
2. The eye height: the ground at the observer plus the `aboveGround` value, or the `absolute` value. Without ground at the observer, every target in range is `.unknown(at: .observer)`.
3. The target's height: `SightTarget.elevation`, else the ground at the target. Without either it is `.unknown(at: .target)`.
4. The ground along the great circle from one step out to `distance − targetClearance`. A sample at distance `d` has the apparent height `ground − d² / (2R) × (1 − k)`; `EarthModel` defaults to `R` = 6,371,008.8 m and `k` = 0.13, and `.none` turns both corrections off.
5. The sight line runs from the eye to the target's apparent height. If any known sample rises above it by more than `margin`, the target is `.hidden`, at the sample with the largest clearance, which the result carries.
6. Otherwise, if any sample had no data, the target is `.unknown(at: .path)` with the reason of the first gap.
7. Otherwise it is `.visible`, with its distance, bearing and an elevation angle corrected for curvature and refraction, so an app can place a label on screen.

**Amendment (2026-10-30): the horizon of a hidden target.** `.hidden` also carries `horizonAt` and `horizonDistance`: the tested sample with the highest elevation angle from the eye, over the same samples, apparent heights and distances as the hiding test (step 4). It is the skyline in front of the target, the ground a viewer sees where the target would be, and it is not always the sample with the largest clearance. Measured on Mapterhorn's terrain from Treviso (45.6669, 12.2430) to the Grossglockner (47.0742, 12.6948, 160 km): the largest clearance is at 61.5 km in the Col Nudo group, while the highest angle is at 42.4 km on the Pizzoc massif (1.81° against 1.63°), which is what stands in front of the summit. An app that names what hides a target needs the second. The two values are new associated values of an existing case, which breaks positional patterns over `.hidden`; the package has no tagged version yet, so the break is taken now rather than adding a parallel case. `VisibilityTests.hiddenReportsTheHighestAngleSampleAsTheHorizon` pins it.

**Amendment (2026-11-26): a horizon panorama.** `panorama(from:bearings:bands:options:)` answers, for every bearing of a fan (`PanoramaBearings`: a centre, a half-width and a step, in degrees), the highest ground in each of a list of distance bands, as an elevation angle from the eye and its distance (`Panorama.columns`, each with one `BandRidge?` per band). It is the "horizon precomputed per position and queried by bearing" that decision 3 left for later, one band at a time: an app that draws the ridges a viewer sees one behind another needs each band's top line, not only the skyline. Each bearing is sampled as a profile is (the zoom bands, one tile pixel apart or `options.step`, curvature and refraction from `options.earth`) from one step out to the last edge, and a sample belongs to the band whose lower edge it has reached. Bearings are read in chunks whose tiles fit the cache and that hold at most 50,000 located samples (a few MB, about 16 bearings of a 200 km fan), or one bearing's tiles and samples when that bearing alone needs more, so neighbouring bearings share their tile loads and the actor serves other calls between chunks; a caller cancelled while a chunk's tiles load gets `CancellationError`; the 128-tile online cap and the cooperative cancellation apply as elsewhere, and more than 2,000,000 samples is `invalidInput`. Without ground at the observer (`aboveGround`), every ridge is `nil`, the panorama's equivalent of `.unknown(at: .observer)`. The highest band of a column equals the highest elevation angle along `profile` on the same bearing with the same step (`PanoramaTests.theSkylineAgreesWithTheProfile`). The query is additive; an online panorama requests the same kind of tiles as a look over the same fan, so *Privacy* holds unchanged.
- Rejected: one `profile` per bearing from the app. Each call loads its tiles on its own, about 200 calls for a phone camera's frame, and every app would redo the band maxima.

A known ridge outweighs a gap elsewhere, so a target known to be hidden is never `unknown`. A target less than a metre away is visible, and one whose coordinate is not a valid position is `.unknown(at: .target)`. The drop at 10 km is 7.848 m with `k` = 0 and 6.828 m with `k` = 0.13; at 100 km it is 784.8 m and 682.8 m. The tests use these values. Targets are processed in bearing order, in batches of at most 64 whose tiles fit `memoryCacheBytes`, so neighbouring sight lines share tiles and a full look decodes each tile about once.

**Results and errors.** Every sample is an `ElevationSample`: `.elevation(metres)` or `.missing(MissingReason)`. The reasons are `noData` (no source covers the point, or the online source answered 404), `rateLimited` (the online cool-down), `networkFailure` (another status, a transport error, or a body that is not a tile of the source's size) and `requestCap` (the call reached its online cap). A failure of the network is never reported as `noData`, so an app can tell "nothing here" from "try again in a minute", and a route or a grid keeps its local values while some online tiles fail. Local corruption throws, because it is a broken install the app should surface: `PMTilesError` (`notPMTiles`, `unsupportedVersion`, `unsupportedCompression`, `truncated`, `corruptDirectory`, `corruptCompressedData` for bad gzip or metadata that is not a JSON object, `sectionTooLarge`, `nestedLeafDirectory`, `unreadableFile`) or `TerrainError` (`invalidConfiguration`, `notTerrain`, `undecodableTile`, `invalidArea`, and `invalidInput` for input outside the bounds). The bounds keep one call from asking for unbounded work: a `TerrainArea` spans at most 2° on each side, a grid has 1 to 1,024 cells on each side, a profile step is at least 1 m and a profile at most 100,000 points, a look takes at most 5,000 targets and 100,000 samples per sight line, and the observer and the options must be finite: an `EarthModel` has a radius above 0, `.infinity` for a flat Earth, and a finite refraction, checked by `profile` and `visibility` before they read a tile. A cancelled call throws `CancellationError`. Each `errorDescription` says what to do.

**Caches.** Decoded tiles are kept as Float32 elevations, 1 MiB per 512 px tile, in an LRU bounded by `memoryCacheBytes`, 64 MiB by default; `setArchives` empties it. Every call loads its tiles in batches of as many as fit `memoryCacheBytes`, at least one, and samples each batch before it loads the next, so it holds the cache and one batch, about twice `memoryCacheBytes`, however many tiles it needs. A visibility look or a panorama never splits one sight line or bearing between batches, so when one line alone needs more tiles than a batch holds, its batch is that line's tiles and the call holds the cache and those. `elevations(at:)`, `grid` and `profile` group their points by tile, in the order the input first needs them, so the neighbouring points of a route share a batch; a visibility look builds its batches from sight lines. All the batches of a call draw on its one online cap of 128. Online tile bytes go to a `URLCache` of `diskCacheBytes`, 64 MiB by default, in the app's Caches directory (`Maqs/terrain-tiles`). URLSession stores a response on disk only when it is at most about 5 % of the disk capacity, so `diskCacheBytes` must stay well above 20 times the largest tile; tiles weigh about 120–215 KB. Each archive keeps its decoded leaf directories in a 16-entry LRU, bounded by count, not bytes. A leaf is at most 16 MiB inflated and a directory may hold one entry per 4 of its bytes, each decoded to 32 bytes, so a hostile leaf keeps about 128 MiB, and its decode briefly needs about 96 MiB more of id, run-length and length arrays beside the 16 MiB inflated buffer: about 2 GiB for 16 leaves per archive. The root directory, kept for the archive's life, has the same bound as one leaf.

**Amendment (2026-12-02): memory pressure and the memory a call keeps per position.** `Terrain` empties its tile cache when the system reports memory pressure: a `DispatchSource.makeMemoryPressureSource` for `.warning` and `.critical`, on a utility queue, whose handler holds the terrain weakly and empties the cache on the actor. The decoded tiles are the largest memory the package can re-create, up to `memoryCacheBytes` between calls, and a `Terrain` lives as long as the app, so they go first; later calls read their tiles again, from the archives or through the online source's disk cache. A call that is running keeps the batch it holds. The source is cancelled when the terrain goes away; a plain class owns it, because an actor's deinit cannot touch a property whose type is not `Sendable`, and not every SDK the package builds with marks the dispatch source types `Sendable`. The archives' leaf-directory caches do not shrink under pressure. Separately, `elevations(at:)`, `grid` and `profile` kept a 64-byte record per position, appended without reserving, beside their input and results, so a 1,024 by 1,024 grid with 1 MiB of tiles cached peaked at 219–222 MB. They now keep each position's pixel in two arrays sized once and its index in its tile's list: about 64 bytes per position in all, 80 per grid cell with its centre, which `elevations(at:)` and `grid` document. The same grid peaks at 94–97 MB, and a 512 by 512 grid at 29–31 MB instead of 63–64 MB (peak physical footprint, three runs each, on the macOS host: Apple M1 Pro, macOS 27.0.1, Swift 6.4.2, `-O`; not a device measurement). The tile order, "each distinct tile is loaded once" and the one online cap are unchanged: sampling the positions in slices would lower the peak further, but a tile would load again for every slice that needs it. For the device traces, a `terrain batch` signpost interval (os_signpost, subsystem `com.lucavallin.maqs`, category `terrain`) spans each batch of tiles a call loads, with the tile count and how many came from the providers, and no coordinates. Not verified: the purge under a real memory warning on a device, and the peak memory on older iPhones; the demo app's Allocations trace before a package release covers both.

**Online tiles.** VersaTiles is a free demo server whose rate limit answers 429 with no `Retry-After` (ADR 0001), so the etiquette is in the code:
- Each `Terrain` has one `URLSession`, made from a copy of the configuration it is given, with its own `URLCache` and `.useProtocolCachePolicy`. The server's six-hour `Cache-Control` decides, and a repeated look within it sends no request. No request carries a header that disables caching.
- The `User-Agent` is the app's string followed by `Maqs/<version>`, and `Terrain.init` throws when an online source is set and the app's string is blank. `MaqsTerrain` keeps its own copy of the version (`TerrainVersion.string`) because it never imports `MaqsCore`, and the `guards` job of `swift.yml` fails when it differs from `MaqsVersion.string`.
- Requests go out only for tiles no local archive has, at most four at once, and one per tile however many callers wait for it. When every caller waiting for a tile has been cancelled before its request is sent, the request is skipped; a request already sent completes and its result is dropped.
- A 429 stops every request to the online source for 60 s, and each further 429 doubles the pause, up to 900 s. A 429 that arrives during a pause answers a request sent before the pause began, so it is ignored: a burst of four 429s makes one pause of 60 s, not 480 s. For the same reason a success during a pause neither ends it nor resets the doubling. The first success after a pause sets the next one back to 60 s. During a pause online tiles are `.rateLimited`, and nothing retries inside a call.
- A call fetches at most 128 tiles online, and ground beyond that is `.requestCap`, so an app that passes thousands of targets or a large grid cannot flood the provider. A full look needs about 69.
- A 404 is `.noData` for that call. The package does not remember it, and URLSession caches only 2xx responses, so the next call asks again.
- The log (`os.Logger`, category `terrain`) has one `debug` line per request with its status and byte count, and one for each skipped request. `debug` stays in memory, so the up to 128 tiles of a call persist nothing. Changes of state are persisted: the start and end of each pause (`notice`), and the first transport error since an answer arrived or since the source started (`error`), not repeated until an answer arrives again, so a call made offline persists one line, not 128. Tile coordinates are logged `privacy: .private`; no full URL and no tile content is logged. There is no cache-hit field, which would need a `URLSessionTaskMetrics` delegate, so a 200 that came from the local `URLCache` looks the same as one the server sent. An archive that fails to open, at `Terrain.init` or `setArchives`, is logged (`error`) with its file name and the error case, without the URL, and the error is still thrown to the app. Tests check these persisted lines through an internal sink given to `Terrain` and its online provider, not by reading the log store. As for `MaqsCore`, there is no metrics API: the signals are the log and the reasons in the results.

The cool-down lengths and the cap of 128 are guesses at a safe pace. VersaTiles does not publish its limit, and neither number has been tried against the server.

Cost: a full 360° look out to 100 km with nothing installed takes about 69 requests, roughly 11 MB at the fixture's tile sizes, and the cache makes that once per six hours for one area. Inside an installed region a look requests only the ground beyond the pack's border.

**Privacy.** A tile request carries tile coordinates, not the position, but the tiles of one look form a ring centred on the observer. A rough estimate, not a measurement, puts the observer within a cell of about 0.2 km² (about 500 m across) given the full set of one look, and within about 1 km given its z12 tiles alone. An app weighing the privacy cost should use this figure rather than the size of one tile. Apps with a strict privacy stance set `onlineTiles` to false in `MaqsCore`: `Maqs.onlineSources` is then nil, the app builds no `OnlineTerrainSource`, and the package sends nothing.

**PMTiles reader.** Internal, minimal and defensive, it mirrors `pipeline/src/maqs/pmtiles_header.py` and `pmtiles_reader.py`. It holds one descriptor (`O_RDONLY | O_CLOEXEC`) for the archive's lifetime and reads with `pread`, so a pack that `MaqsCore` removes meanwhile stays readable, and a file truncated underneath it is `PMTilesError.truncated`. Every offset and length is checked against the file and its sections before a read, a directory's entry count against its bytes before any allocation (at least four bytes per entry), and varints are at most ten bytes long. The caps are 16 MiB per directory, 64 MiB per tile and 8 MiB of metadata, after inflation too. They count inflated bytes, not decoded entries: a directory decodes to up to 8 times its inflated size (*Caches*, above). It follows one level of leaf directories and rejects a nested leaf. An unsupported tile or internal compression fails when the archive opens. For gzip, Compression's `COMPRESSION_ZLIB` is raw DEFLATE (RFC 1951) and `compression_stream_process` does not report where the stream ended. So the reader parses the RFC 1952 header itself, with its optional `FEXTRA`, `FNAME`, `FCOMMENT` and `FHCRC` fields, and takes as the trailer the first position after the header whose 8 bytes equal the output's CRC-32 and length. It ignores bytes after the member, as zlib does for the pipeline.

**Package.** `MaqsTerrain` is a second library product with no dependency. It imports Foundation, CoreLocation (for `CLLocationCoordinate2D`), CoreGraphics, ImageIO, Compression, Synchronization and os. The test target `MaqsTerrainTests` depends on `MaqsTerrain` and `MaqsTestSupport`. `MaqsTestSupport` no longer declares a dependency on `MaqsCore`, which none of its sources used, so the terrain tests do not build `MaqsCore`; it gains `StubGate`, which holds a stub response until the test releases it. With two library products the Xcode scheme is `Maqs-Package`, which `swift.yml` already picks. `Tests/MaqsTestSupport/Fixtures/test/terrain-golden.json` holds Hilbert tile ids, the SHA-256 of each fixture tile and the elevations on a 25 × 25 grid over the fixture, all from the pipeline's reader and sampler (`maqs.terrain_golden`). `scripts/update-terrain-golden.sh` writes it, and `scripts/update-fixtures.sh` runs that script, so the fixtures and the golden values are regenerated together.

**Verified on 2026-10-25 and 2026-10-26.**

| Fact | Verified value | Source |
|---|---|---|
| Fixture tiles | the `test` region's terrain tiles are lossless WebP (a `VP8L` chunk in every tile), so decoded values are exact; about 105 KB per tile on average, 118–215 KB for the z10–z12 tiles over the Nevegal mountains | the fixture archive |
| ImageIO and Pillow | on macOS 27 with Swift 6.4 the decoded `CGImage` has 8 bits per component, 32 bits per pixel, alpha `noneSkipLast` and the sRGB colour space; its provider bytes and an RGBA8 redraw both match Pillow at five sampled pixels of tile 12/2187/1455. On the iOS Simulator the full-look measurement below decodes the fixture tile; the comparison with the pipeline's values runs there in the `ios-simulator` leg of `swift.yml` | local probe |
| Compression | `COMPRESSION_ZLIB` is raw DEFLATE (RFC 1951) | the SDK's `compression.h` |
| `CLLocationCoordinate2D` | `Sendable` in the macOS and iOS Simulator SDKs, so the public types that hold one are `Sendable` under strict concurrency | local builds |
| Documentation | Context7 indexes neither Compression nor ImageIO; the SDK header and the probe above are the sources | Context7 |
| URLCache | a response is cached only with a status in the 200–299 range and, with a disk cache, only when it is "no larger than about 5% of the disk cache size" | Apple, `urlSession(_:dataTask:willCacheResponse:completionHandler:)`, via Context7 |
| Tile counts | a full 360° look out to 100 km from Nevegal, with rays every 1° and samples every 10 m, touches 743 tiles at z12 only; 93 with bands 12/11/10 at 10/30 km; 69 with the shipped bands (12 at z12, 23 at z11, 15 at z10, 19 at z9); 50 if the inner bands also tighten to 5 and 15 km | a count over the bands |
| `swift test` | prints one `Test run with N tests` line per test target, `MaqsTerrainTests` and then `MaqsCoreTests` | local run |
| Time limits | Swift Testing's `.timeLimit` cancels only the test's own task, so a polling loop (`Task.yield`) without `Task.checkCancellation()` hangs the whole run instead of failing | local run |
| Release builds | `swift test -c release` fails, because the test targets use `@testable import`, which needs testability | local run |

**Measurements (debug builds).** A full look is 200 targets at 10–100 km in every direction, with each tile decoded from the fixture's z12 WebP tile (`FullLookMeasurement`, which prints the numbers and asserts nothing about time). The time covers the `visibility` call alone; the peak is `cachedBytes`, read once per decode and once after the call. The table's times were taken while a loop read `cachedBytes` without pause on the same actor. With one read per decode instead (2026-12-02), the macOS look took 1.24–1.39 s warm (Apple M1 Pro, macOS 27.0.1, Swift 6.4.2), with the same decodes and peak.

| Where | Time | Decodes | Peak tile cache |
|---|---|---|---|
| macOS, local Mac, the test run alone | 1.30–1.33 s warm; 4.29 s on one cold first run | 55 | 57,671,680 bytes (55 MiB, sampled) |
| iOS Simulator, iPhone 18 Pro, the test run alone | 2.59 s on the first run, 2.38 s warm | 55 | the same |

The target of about 2 s for a full look on local data is met on macOS and missed on the simulator in a debug build. Decoding already runs in parallel. Release builds cannot run the `@testable` tests, so the device and release-build numbers wait for the demo app (sub-project 4). The time is not a CI assertion, because runner timings vary.

**Correction to ADR 0008.** Decision 5 of ADR 0008 puts z12 at "~27 m per pixel at 46° N". With 512 px tiles it is about 13.3 m, and a z12 tile is about 6.8 km wide there; ADR 0009 noted the same. ADR 0008's status line now points here.

**Rejected.**
- A raw sampler only, with the visibility test left to the apps: a smaller package, but every app would rewrite the same occlusion test and its edge cases, and they would disagree.
- Precomputing visibility in the pipeline: it depends on the observer's position, which is personal data and never leaves the device.
- z12 along the whole sight line: 743 tiles for a full look instead of 69.
- Memory-mapping the archives: a mapped file that is truncated underneath faults on access, where a positioned read returns fewer bytes and the reader reports `truncated`.
- Hiding the observer in the request pattern, for example with extra tiles around the ring: it adds requests to a free server on every look, and the opt-out already serves the apps that need more.
- Retrying online requests inside a call: a 429 must never turn into a tight loop, and the app decides when to look again.

**Consequences.**
- `MaqsData` (sub-project 3) supplies the candidate peaks along a bearing with their `ele`, and the app passes them to `visibility(of:from:options:)` as `SightTarget`s.
- After an install, an update or a removal, the app reads `installedPack(_:)` again and passes the terrain file URLs to `setArchives(_:)`. An archive that is already open stays readable after `MaqsCore` deletes its file, until `setArchives` or the end of the `Terrain` closes it.
- A version bump changes both `MaqsVersion.string` and `TerrainVersion.string`; CI fails when they differ.
- A live sweep, a public PMTiles reader and an `ascentDescent` helper can each be added later without changing this API.
- Not verified: whether the cool-down and the cap suit VersaTiles' real limit; the device and release-build timings; and the peak memory on older iPhones with the 64 MiB default, which is a parameter. The demo app (sub-project 4) measures the last two.
- Still open from ADR 0014: whether `MaqsUI` depends on `MaqsCore`, and how it receives the online provider values.

**Amendment (2026-12-03): build vs adopt for the reader, gzip, geodesy, tile math, the limiter, the tile cache and image decoding; the package paragraph.** The comparisons were made on 2026-12-02 against Apple's documentation and SDK headers and against the packages' sources (ADR 0022, rows 1, 3, 10, 16, 25, 32 and 33).
- PMTiles reader: no Apple API reads PMTiles; MapLibre reads them internally, exposes no tile read and is iOS only. Rejected packages: pmtiles-swift (MIT OR Apache-2.0; 0.1.0 and 0.2.0, both of 2026-10-06) returns tiles "still compressed as stored" and would be a second Swift dependency, in two products; sfomuseum/swift-pmtiles does not parse PMTiles; ImmersiveMap's reader has `package` access, and its `PMTiles` product exposes only a writer; protomaps' `pmtiles.hpp` throws C++ exceptions, which Swift cannot catch, and checks no offset against the file. The reader stays.
- Gzip: switching `Gzip.swift` to the system zlib (`internal import zlib`, windowBits 15 + 16) is proposed. It would take about 110 hand-written lines out of a parser of untrusted bytes, find the exact end of the stream, and accept exactly what the pipeline's `zlib.decompressobj(wbits=31)` accepts. That is stricter than today: a 200,000-case fuzz found 2,261 members that today's code accepts and zlib refuses and none the other way, and today's code still checks each of them against its CRC. Against it: the SDK's libz (1.2.12) cannot be pinned, the call needs C pointer interop, and CI's Xcode 26.6 was not tried. It contradicts the brief's "gzip via Compression" for the PMTiles reader, so the owner decides. Meanwhile the reader takes the last 8 bytes of a member as its trailer when they match, before it scans (since December 2026; the output is byte-identical on 237 real tiles); a CRC over the raw bytes is the remaining fallback if zlib is declined.
- Geodesy: `CLLocation.distance(from:)` differs from the sphere the format documents (radius 6,371,008.8 m) by up to 2.9e-3 of the distance; Turf uses a radius of 6,373,000 m; gis-tools matches the sphere but would be a second dependency, in two products. `MaqsData` and `MaqsTerrain` keep their own copies (`Geometry/Geodesy.swift`, `Geodesy/Geodesy.swift`), because the products share no code; a third copy would justify an internal target, by ADR. The two copies do not name each other yet.
- Web Mercator tile math (`WebMercator`, and `TileRouter.tileBox` in `MaqsUI`): gis-tools clamps the latitude and maps 180° to the last column, where the sampling rule of [`data-format.md`](data-format.md#elevation-sampling) gives no elevation from 85.05° on and wraps the longitude into [−180°, 180°). Ours stays.
- `AsyncLimiter`: `httpMaximumConnectionsPerHost` does not limit requests over HTTP/2 ("HTTP/2 and later run multiple requests over a single connection and thus ignore this property") and cannot skip a queued request after a 429; `OperationQueue` is not async; a task group bounds one call, while the limit applies to the provider across calls. groue/Semaphore (MIT, 0.1.0, last commit 2024-07-28) fails the maintenance bar of ADR 0022, and swift-async-algorithms has no limiter. Ours stays.
- `TileCache`: `NSCache`'s `totalCostLimit` "is not a strict limit", its eviction order "is not guaranteed", and Swift 6 refuses it as `Sendable` ("conformance of 'NSCache<KeyType, ObjectType>' to 'Sendable' is unavailable", `swiftc -typecheck` in Swift 6 mode with Swift 6.4.2 and the macOS 27.2 SDK, 2026-12-03). nicklockwood/LRUCache 1.3.0 (MIT) had no commit in the 90 days before 2026-12-02, puts a lock under an actor and would be this product's first dependency. The cache stays, and it empties under memory pressure (the 2026-12-02 amendment above).
- Image decoding stays ImageIO, restricted to PNG and WebP by signature and `CGImageSourceGetType` since December 2026 (ADR 0025). `kCGImageSourceAllowableTypes` would do the same from iOS and macOS 27, so it waits for that deployment floor; `CGImageSourceSetAllowableTypes` is process-wide and can be set once, which a package must not do for its app.
- The *Package* paragraph above no longer holds in two points: since ADR 0017 `MaqsTerrain` depends on the internal target `MaqsPMTiles`, and Compression and Synchronization moved there with the reader. `Sources/MaqsTerrain` imports Foundation, CoreLocation, CoreGraphics, ImageIO, os and `MaqsPMTiles`.

**Amendment (2026-12-09): clearing the tile caches.** An app that lets the user erase what it stored has to erase the tiles `MaqsTerrain` keeps for it: the online tiles in the HTTP cache under `Caches/Maqs/terrain-tiles` place the observer as their requests did (*Privacy*, above), and the decoded tiles sit in memory. `Terrain.clearTileCaches()` erases both. It is additive.
- **How.** The disk cache is emptied with `URLSession.reset(completionHandler:)`, which Apple documents as emptying "all cookies, caches and credential stores", removing "disk files" and calling the handler when the reset completes. It runs on the terrain's online session. A terrain made without an online source opens a session on the configured cache directory for it and invalidates it after, so the tiles an earlier launch fetched online go too; where the directory does not exist, nothing is created. The memory LRU is emptied after the disk, because a call running meanwhile may have added tiles. The archives are not touched: removing a region is the job of whatever installed it.
- **No cookies or credentials on the online session.** `reset` also empties the session's cookie and credential stores, and a configuration made from `.default` uses the app's shared ones. Probed on macOS 27.0.1 with Swift 6.4.2 on 2026-12-09: after `reset` of a `.default` session, a cookie and a credential put in the shared stores were gone; with both stores set to nil they stayed. The online session now sets `httpCookieStorage` and `urlCredentialStorage` to nil. Tile requests need neither: on 2026-12-09 a z0 tile of `tiles.versatiles.org/tiles/elevation` came back with no `Set-Cookie` and no authentication challenge. A provider that set a cookie would no longer get it back, and one that asked for credentials would be a vendor change (*Online source*, above).
- **What a return means, as probed** (macOS, 2026-12-09, bodies of 1 KB to 300 KB in a 64 MiB cache): the cache answers no request and no file of the cache directory holds a stored request's URL. The bodies, which URLSession keeps as files in `fsCachedData`, have been moved into `fsCachedData_remove`, which it deletes on its own thread a moment later. Under the parallel `swift test` run the bodies were still there when the call returned and gone soon after; in a process that exited right after the call they were already gone. On the iOS 27 Simulator the deletion did not run while every thread of Swift's cooperative pool was busy: with one spinning task per core a body stayed in `fsCachedData_remove` for the 8 s they ran and was gone a millisecond after they stopped, where with the pool idle it was gone when the call returned. The tests therefore check the URL when the call returns and wait for the bodies, asleep between looks. Waits that spun on the pool timed out on CI's three-core runner (`swift.yml`'s iOS Simulator job on the iOS 26 Simulator, 2026-12-09), very likely because they kept the deletion from running, as they did on the iOS 27 Simulator with all but one pool thread held, where sleeping waits passed. URLSession wrote nothing to disk for a cache of 1 MiB, whatever the body size, so the tests use 64 MiB.
- **The call does not throw.** Neither step reports a failure: `reset` has no error, and the LRU is plain memory. A typed error would have no case to carry.
- **A call running during the clear** still answers. The clear bumps the generation `setArchives` bumps, so tiles loaded by a load that started before the clear ended do not go back into the memory LRU (`ClearTileCachesTests.aCallRunningDuringTheClearAnswersButPutsNothingBackInMemory`, with the request held by a `StubGate` across the reset). A tile it is fetching online still goes to the disk cache when it arrives, so an app clears while no call runs.
- **Not guaranteed.** The cache's database files stay, empty; what SQLite keeps of deleted rows in free pages is CFNetwork's, and in the probes no file still held a cleared URL. Not verified on a device: the probes and the tests ran on macOS and on the iOS Simulator.
- **Rejected:**
  - `URLCache.removeAllCachedResponses()`: it returns before anything is removed (a stored response was still returned right after it), so the call could not tell when the cache was empty.
  - Deleting the cache directory with `FileManager`: synchronous, but it would pull the database out from under the live `URLCache`, whose open connection would go on serving and writing the deleted file for the rest of the process.
- **Tests:** `ClearTileCachesTests`: a cache holding a stored tile is empty afterwards, with an online source and without one; clearing twice is fine and both caches fill again; a call running during the clear answers and leaves the memory empty; nothing is created where no cache exists; the app's shared cookies and credentials stay. There is no failure test, as there is no failure.

**Amendment (2026-12-26): a clear covers the calls that are running.** A clear of 2026-12-09 left a gap that its documentation passed on to the app: up to four requests could be out, URLSession stored what they brought after the clear, and those tiles show where the user had looked.
- **Decision.** Each call gets a `CachePass` when it begins, and a clear ends the passes given so far. Under one that has ended nothing is kept: the terrain asks before it puts a tile in memory, and URLSession asks the request's delegate before it stores an answer (`urlSession(_:dataTask:willCacheResponse:completionHandler:)`). The pass belongs to the call and not to the request, so what a running call asks for after the clear is not kept either. The call answers as before. Calls that begin while a clear runs get a pass that has ended.
- **The moment in between.** URLSession stores an answer some time after it asked. Probed on macOS 27 with Swift 6.4.4 on 2026-12-26: with the reset made as soon as it had asked, 195 of 200 answers of a local HTTP server and 372 of 400 of a `URLProtocol` were in the cache afterwards; with the reset made once the request had ended, none of either. So a clear first waits for the requests whose answer was let in. Their bytes have all come, so it does not wait for the network.
- **Joined requests.** A call that wants a tile another call is fetching already joins that request, and the first call's pass decides. After a clear, a new call can therefore have a tile in memory that is not on disk.
- **The price.** A call that goes on after a clear reads a tile again when a later batch of the same call needs it.
- **Rejected:** waiting for the requests that are out, which takes up to 60 s each on a bad network; cancelling them, which fails tiles of a call that still wants them; a new session for the calls after a clear, over a cache directory the old session still writes to.
- **Tests:** `ClearTileCachesTests`: a call whose first request is held across the clear, and whose second goes out after it, answers and leaves nothing on disk or in memory, while a later call's tile is stored; a clear waits for an answer that was let in, and lets in none after it has begun. The order of URLSession's own steps is what the probe saw, not something Apple documents. Not verified on a device.

**Amendment (2026-12-26): the cache directory is public.** `TerrainConfiguration.cacheDirectory` was a test seam, so every `Terrain` an app's own tests made shared one cache directory. An app can set it now, and the default is the directory as before. It is no longer optional: nil meant the session configuration's own cache, which for an app is the one it shares with all its requests, and `clearTileCaches()` would have emptied that. An app that chooses another directory keeps it in Caches, out of the backups, and deletes an old one itself.

---

## 0016 — `MaqsData`: trails, places and roads from the installed files

**Date:** 2026-10-27 · **Status:** accepted (owner decisions 2026-10-26); amends ADR 0014 on file protection; amended 2026-12-03: build vs adopt for the SQLite wrapper and FTS5 quoting (*Amendment*, below); amended 2026-12-26: the box about a circle is public (*Amendment*, below); decision 8 superseded by ADR 0041; the lookahead also gives bends that cross way ends (0046)

**Context.** `MaqsData` is the third of the four sub-projects of Phase 4 (ADR 0014). It reads the three SQLite layers of installed regions, on the device and with no network. Three uses set the requirements: the corners coming up while a ride is recorded, the places that lie along a sight line (their `ele` feeds `MaqsTerrain`'s visibility query, ADR 0015), and finding a hiking trail by its number or name. Map-matching stays with the app (ADR 0008). The design is in `docs/superpowers/specs/2026-10-26-maqs-data-design.md`.

**Decisions.**
1. One reader per layer: three actors, `Trails`, `Places` and `Roads`, each over the files of its own layer, so an app opens only what it uses. `Curvature.analyze` is the corner formula of `data-format.md` as a pure Swift function over a list of coordinates, so an app measures a recorded track exactly as the pipeline measured the roads (ADR 0008, decision 2).
2. `MaqsData` takes file URLs, imports nothing from `MaqsCore` or `MaqsTerrain`, and opens no network connection. Where nothing is installed every query returns an empty result and `cornersAhead` throws `unknownSegment`. It cannot search trails outside installed regions, because no online source of trail data exists.
3. Every throwing method uses typed `throws(QueryError)`. A coordinate with no fix, NaN or infinity is `invalidInput` before any SQL runs.
4. **Trail search, number first.** The text is trimmed and its whitespace collapsed. Results come in three groups, each trail once, in the first group it qualifies for: (1) `ref`, `ref_rei` or `name` equals the text, ignoring case; (2) for a text of digits, `ref` or `ref_rei` contains the number as a whole run of digits (`926` finds `926A`, `E926` and `926/1`, never `1926`); (3) FTS5 over `trails_fts`, every word quoted and bound, the last one a prefix, words ANDed. Within a group the trail whose bounding box is nearest the point the app passes comes first. A word with no tokens among others (`alta —`) is ignored; a lone one, or text FTS5 rejects, gives no results and never throws. Difficulty is a filter, and trails with no grade are left out when it is set. Secondaries are left out of search and area queries. Lists return summaries; `trail(_:)` decodes the path, one array per leg, and every trail carries its `geometry_status`, so a path is never shown as whole when it is not.
5. **Places along a line are a cone.** A place counts when its distance is at most `maxDistance` (100 km by default, at most 500 km) and its bearing is within `halfAngle` (5° by default, up to 180°, which is the whole circle) either side, both inclusive, on the sphere the pipeline and `MaqsTerrain` use (6,371,008.8 m). A place under 1 m from the origin has no direction and is left out. Results are nearest first, each with its distance, bearing and offset from the cone's bearing. With a `limit`, the highest `rank_score` are kept and then sorted nearest first. The app builds `SightTarget(coordinate: place.coordinate, elevation: place.elevation)` from each result.
6. **Tapping the map leads to the record.** `trail(region:featureID:)` and `place(region:featureID:)` take the SQLite row id that overlay features carry. Row ids are valid within one build only, so they appear only beside the region. The stable keys are `TrailID` (`source`, `sourceID`), `PlaceID` and the OSM way id.
7. **Several files of one layer are read together** (Triveneto and Veneto overlap). A record found in more than one is returned once, the first file in the order given winning. Two files with the same region are `duplicateRegion`.
8. **Matching stays with the app** (superseded by ADR 0041: `RoadMatcher`). `Roads.segments(near:within:limit:)` returns the segments near a position with the distance, the position along the segment and the drawing-direction heading at the nearest point. Once the app has matched, `cornersAhead(from:distance:)` takes the segment, the direction of travel and the position along it.
9. **Opening.** Each file is opened as the URI `file:<percent-encoded path>?immutable=1` with `SQLITE_OPEN_READONLY | SQLITE_OPEN_URI`. A file is accepted only when its `metadata` table has one row, its `layer` matches the reader, its `schema_version` is 1 and the tables and columns the reader needs exist; columns are selected by name and unknown ones are ignored (the compatibility rule). `init` and `setFiles` open every file or none. No query suspends, so `setFiles` cannot interleave with one. Nothing writes, and no `-wal`, `-shm` or `-journal` file appears.
10. **Errors.** `QueryError` has `cannotOpen`, `wrongLayer`, `unsupportedSchemaVersion`, `incompatibleFile`, `duplicateRegion`, `corruptData`, `unreadable`, `invalidInput` and `unknownSegment`. Messages name a file by its last path component only. `SQLITE_IOERR_SHORT_READ` (a truncated file) is `corruptData`; other `SQLITE_IOERR` codes, `SQLITE_PERM` and `SQLITE_CANTOPEN` are `unreadable`; anything else is `corruptData` with the result code, never the SQL. Logging is `os.Logger`, category `data`: a file opened at info, a rejection at error, never a query, and every position `privacy: .private`.
11. **The gap report is dropped.** The first design offered to say from which distance along a line no places data was installed. The SQLite files do not record their region's outline and the regions are clipped to admin polygons (since ADR 0020 a region's places cover its box, and the box is still not recorded in the file), so `MaqsData` cannot tell a stretch with no places from a stretch outside every region. A bounding box would claim coverage over land the file does not hold, the pretending that decision 8 of ADR 0015 forbids (unknown, never visible). The app knows the installed regions through `MaqsCore`'s catalog. A report can be added later without breaking the API.

**The lookahead.** `cornersAhead` walks the road from the matched segment for `distance` metres (up to 10,000, 1,000 by default) and reports the corners whose apex lies ahead, including one the rider is already in. For travel against the drawing direction every distance flips, `left` and `right` swap and ordinals run backwards. At the next **junction point** (the segment's end, or the nearest `junctions` row ahead) it lists the branches: every segment through the node in any open file, with the direction that leads away from it. Branches against an effective one-way, and branches whose first stretch is already on the path, are left out, so the walk never turns back and a loop cannot repeat.
- No branch: the walk stops with `noContinuation(at:)` at that distance. One: it continues. Several: the **fork rule**. The candidates are narrowed by `ref`, then `name`, then `highway`, each step only when it leaves at least one. The `ref` and `name` compared against are the last non-empty ones on the path, so an unnamed link or a roundabout between two stretches of one road leads back onto it; a branch without the tag never matches. `ref` is compared as a whole string, whitespace collapsed, case ignored, and `name` and `highway` use the same normalisation. Among what remains the smallest absolute turn wins, measured over 20 m either side of the node (or the whole stretch when it is shorter; the incoming bearing is the road's last 20 m). Turns within 1e-6° tie; ties go to the lower way id, then `forward`.
- The fork is recorded with its chosen branch, its alternatives and its `reason` (`sameRef`, `sameName`, `sameHighway`, `smallestTurn`), and the corners past it are `afterFork`. The app asks again on every position update, so a wrong guess is corrected once the rider is through the junction. The accepted cost: a tight corner just past a fork, on the branch the guess did not take, is announced only after the junction.
- Branches are deduplicated by (way id, direction, entry along to 1 m), so the same road in two files gives no fork. The key rounds the entry to the metre, so when two installed files from different releases place a node on either side of a metre boundary (100.45 against 100.65), the way can still appear among its own alternatives as a fake fork. The dedupe does not cover that case. The no-revisit rule works on stretches, not segment ids, so a roundabout drawn as one ring is walked round across its closing node and a road that leaves a way and rejoins it is followed. The first leg covers the stretch around the rider between its neighbouring junction points, so the walk never turns back onto the rider's own stretch.
- A row at a way's end offers no zero-length branch; the walk gathers the roads at that end node instead. The starting segment is used in the direction the app gives, even against its one-way: the app's matcher has the evidence, and refusing would silence the alert. That exemption lasts while the walk stays on the starting segment, straight on past junctions and across a ring's closing node.
- `along` is clamped to the segment. A rider exactly at a segment's end continues onto the next segment, with distances counted from 0 there.

**Adjacency through the R\*Tree.** `segments.start_node` and `end_node` have no index, and a scan of Triveneto's 221,044 segments per position update is too slow. Segments that end at a node are found through `segments_rtree` around the node's coordinate, then filtered by node id. The box around a way's own end node is ±1e-5°, which covers the polyline's rounding and the float32 rounding. A node met mid-way is placed by its junction row on the stored line, and the 5 m vertex merge may have dropped the node's own vertex, so the box around that point is widened by 10 m (`rowSlack`); with ±1e-5° alone, 551 of 36,400 Veneto stems at junction rows were missed. The R\*Tree stores float32 rounded outward, so boxes still contain the geometry. The start segment is found the same way, by an R\*Tree probe on the passed geometry's bounding box with a scan as the fallback. Measured on the real Veneto file (macOS debug, 150 runs of a 1 km lookahead from 5 positions):

| Start segment found by | Median | p90 |
|---|---|---|
| a scan by way id | 2.21 ms | 4.92 ms |
| an R\*Tree probe on the segment's box | 0.12 ms | 0.26 ms |

**The `junctions` table and the `junction` column.** OSM does not split a way at a junction, and the pipeline keeps ways whole, so a side road usually ends in the middle of another way, where no `start_node` or `end_node` matches. One in seven of Veneto's way ends meets another way mid-way (34,775 of 257,180, measured on the Veneto extract on 2026-10-26). The curvature layer therefore gains two additions, with `layer_schema_version` staying 1 (the compatibility rule of `data-format.md`):
- `segments.junction`, the way's `junction` tag as tagged;
- a `junctions(segment_id, node, along_m)` table with one row for every located node inside a segment, not its first or last, that another kept segment also has, at its end or inside it. Ends are not listed, because a row per way end would grow a file that is already large.

Measured on Veneto (local build, source data 2026-10-14): 36,379 junction rows for 128,590 segments and 227,742 corners; a file of 61,165,568 bytes against 58,830,848 for `veneto-curvature.v1.sqlite` of `data-2026-10` (+3.97 %, part of it perhaps the newer data date); the curvature step takes 16.2 s. The `test` region has 21 rows, and the fixtures total 4,136 KB. The first monthly release built after this change carries both additions; `data-2026-10` files have neither. For such a file every query works and the lookahead follows end nodes only: it passes side roads that meet mid-way without a fork and stops with `noContinuation` where its road ends inside another way. The lookahead's DocC comment says so. The curvature file stays over its 30 MB target (ADR 0011); any later fix for the size must keep what `Roads` reads, or bump the version with a reader for both.

**Inferred one-way.** `RoadSegment.oneway` is what the walk obeys. It is the `oneway` column, or, when that is 0, `forward` for `junction=roundabout` and for `highway=motorway`. OSM implies both: [`junction=roundabout`](https://wiki.openstreetmap.org/wiki/Tag:junction=roundabout) says `oneway=yes` "is implied" and ways "must be drawn in the direction of traffic flow", and [`Key:oneway`](https://wiki.openstreetmap.org/wiki/Key:oneway) says it is implied for motorways. `junction=circular` implies nothing, and the OSM page is silent on `motorway_link`, so both follow their own tag. The `oneway` column stays explicit-only. A file without the `junction` column infers only for motorways. On the Veneto extract on 2026-10-26, 8,998 of its 9,019 `junction=roundabout` ways had no `oneway` tag. Rejected: guessing links from geometry in Swift, which works on today's files but joins roads that cross on a bridge or in a tunnel.

**File protection (amends ADR 0014).** An app can set a stricter default data-protection class than the one Apple gives third-party files, and a file under Complete cannot be read while the phone is locked, which would silence the corner alert during a ride with the screen locked. `PackStore.moveIntoPlace` therefore sets Protected Until First User Authentication on the verified file before the rename, so no reader ever sees it in another class, and a failure is `StorageError.writeFailed` with nothing installed. `pack.json` gets the same class, so the catalog reads in the background too. The class is weaker than Complete on purpose: the files hold public OSM data and nothing personal. No package version was tagged, so no installed pack predates the change. A file `MaqsData` cannot read is `unreadable`, never `corruptData`, and its description mentions data protection as a possible cause, after the file that was replaced or removed.
- Probed on 2026-10-27: on macOS a new file's default class is already Protected Until First User Authentication, `.complete` set on a file sticks, and a new file inherits its directory's class. On the iOS Simulator the class set on a file did not read back as set, so the two protection tests run on macOS only. Behaviour on a real device is unverified.

**Replacing a file that is open.** Apple's libsqlite3 guards against a database file that is unlinked or renamed over while open: it logs "BUG IN CLIENT OF libsqlite3.dylib ... vnode unlinked while in use", and later reads that miss its page cache fail with `SQLITE_IOERR_VNODE` (6922). `immutable=1`, `mode=ro` and mmap do not avoid it, and the same message is reported for deleted open documents on iOS (<https://developer.apple.com/forums/thread/670085>). `MaqsCore`'s install renames over the old file and pack removal deletes it, so both trigger it. `MaqsData` reports the failure as `unreadable`. After `MaqsCore` installs, updates or removes a pack, the app passes the current files to `setFiles(_:)`.

**Verified on 2026-10-26 and 2026-10-27.**

| Fact | Verified value | Source |
|---|---|---|
| System SQLite | macOS `sqlite3` 3.54.0 opens the fixtures through `file:<path>?immutable=1` read-only, serves FTS5 and R\*Tree, and leaves no `-wal` or `-shm` | local probe |
| FTS5 quoting | each word as a double-quoted string, and `"200"*` as a prefix match; it finds the six test trails numbered 2003 to 2009 | local probe |
| Number only in `name` | three of the ten test trails (2003, 2004, 2005) have no `ref`, so number search reads `name` too | the fixture |
| R\*Tree | float32, rounded outward: a stored `min_lon` of 12.2029055 reads back 12.2029037 | the fixture |
| Data protection | Protected Until First User Authentication is "the default class for all third-party app data not otherwise assigned to a Data Protection class" | Apple Platform Security, Data Protection classes |
| `FileManager.setAttributes` | `.protectionKey: .completeUntilFirstUserAuthentication` succeeds and reads back on macOS, and type-checks for iOS 18 and macOS 15 | local probe |
| Roundabouts and motorways | see *Inferred one-way* | OSM wiki |
| iOS Simulator leg | iPhone 17e locally (CI uses iPhone 17): no errors | local `xcodebuild test` |

**Measurements (macOS debug build).** Neither time is a CI assertion, because runner timings vary.

| Query | Result | Target |
|---|---|---|
| lookahead of 1 km, 200 synthetic segments | about 0.10 ms median | 5 ms |
| lookahead of 1 km, real Veneto file | 0.12 ms median, 0.26 ms p90 | 5 ms |
| full-circle cone, 100 km, 30,000 synthetic places | about 93 ms | 100 ms |

The full circle needed sorting on number keys and skipping the repeat check across files when one file is open to get under 100 ms. It measured 124 ms on a busy iOS Simulator, which is not asserted.

**Rejected.**
- One `MaqsData` actor over every layer: an app that needs only roads would hand it trails and places too.
- A thin SQL wrapper, with each app writing its own queries: every app would reimplement polyline decoding, the fork rule, the cone geometry and the search order, and they would disagree.
- Precomputing the answers in the pipeline: they depend on the user's position, which never leaves the device.
- A private read-only SQLite VFS to avoid the vnode guard: about 150 lines of unsafe interop. It can come later with an ADR.
- Changing `MaqsCore`'s install layout so that no open file is ever replaced: a larger change to a security-critical path for a problem `setFiles(_:)` solves.
- A gap report (decision 11) and a "turning share" aggregate: ADR 0008 lists the latter, but no document defines it.

**Consequences.**
- Apps create one reader per layer from `InstalledFile.url`s and call `setFiles(_:)` after every install, update or removal. Until the first release with the `junctions` table, installed curvature files give a lookahead that stops at many ordinary junctions.
- The lookahead reports what the file holds. The formula gives a way's end vertices no radius, so a bend through a way split can come out as two milder corners or none; fixing it changes the formula and needs an ADR and a schema version.
- Residential and unpaved roads are not in the curvature layer (`config/regions.yaml`), so a junction with one looks like a dead end and a turn onto one is invisible.
- `oneway=no` on a roundabout reads as one-way, because the column stores 0 for both `no` and no tag. Telling them apart needs another column.
- A multi-value `ref` (`SS51;SP1`) is compared as a whole string, so a fork between `SS51` and `SS51;SP1` falls through to `name`.
- A phone compass is often several degrees off, so 5° either side may miss a place the user is looking at; the half-angle is a parameter.
- A map tap during an update (an overlay tile from one build, the SQLite file from another) is for `MaqsUI` to prevent by installing both from one manifest. Otherwise `trail(region:featureID:)` can return nil or the wrong row.
- Not verified: file protection on a real device; the timings on a device and in a release build, which wait for the demo app (sub-project 4).
- Found while designing, not fixed here: the trails and places overlay fixtures carry absolute local paths in their PMTiles metadata (tippecanoe's `name`, `description` and `generator_options`). Release overlays probably carry the CI runner's paths (not checked).

**Amendment (2026-11-27): places by name.** `Places.search(_:kinds:limit:)` finds places through `places_fts`, which every places file already carries. Each word of the text must be a word of the name, the last only its beginning, in any of its columns (`name` and the four languages), so `drei zin` finds a place whose German name is Drei Zinnen. Case and accents are ignored by the index's own tokenizer (`unicode61 remove_diacritics 2`). That tokenizer keeps `ß`, which has no decomposition, so a word with `ss` or `ß` is searched in both spellings: `grossglockner` finds Großglockner, and Triveneto's places hold 281 names with `ß`. The words are quoted the way trail search quotes them, the last one a prefix, and FTS5 rejecting an expression is no match, while a damaged index still throws; the two searches share that rule (`FullText`), so trail search gains the two spellings too. Results come highest `rank_score` first, ties by the lower id, each place once across files, from the first file; `kinds` filters, and `limit` is 1...500 (50 by default). There are no tiers and no distance order, unlike trail search: a place has no number to match exactly, and the caller knows where its user is and can order by distance itself. No schema or data change. Measured with the `sqlite3` CLI on Triveneto's places file from `data-2026-11` (43,610 places) on a Mac: about 9 ms for a single letter that matches 10,702 places, under 1 ms for a whole name.

**Amendment (2026-12-03): build vs adopt for the SQLite wrapper and FTS5 quoting.** `MaqsData` keeps both (ADR 0022, rows 28 and 29; GRDB's sources and documentation read on 2026-12-02).
- The wrapper (`Store/SQLite.swift`: open, prepare, bind, step) stays ours. GRDB 7.12.1 is healthy (MIT, the system SQLite, no remote packages, Swift 6 language mode), but it would be a second third-party Swift package, linked into `MaqsData` and so into every app that uses it, against the one-dependency budget and the independence of the products, to replace about 180 lines. What GRDB is for (records, migrations, its query interface, observation, pools) a read-only reader of fixed files does not need, and it would open the `immutable=1` URI only through Apple's `SQLITE_USE_URI` build option (seen on macOS 27 and the iOS 27 simulator, unverified on iOS 18). Leaving it later would mean rewriting every query of `Trails`, `Places` and `Roads`.
- FTS5 quoting stays `FullText`. GRDB's `FTS5Pattern` uses other tokenizer and prefix rules, has no ß/ss rule (the 2026-11-27 amendment above) and creates throwaway in-memory databases, and it needs GRDB.

**Amendment (2026-12-26): the box about a circle is public.** `QueryArea(around:reaching:)` was internal, and an app that wanted the places or trails around a position had to work out the box itself, poles and ±180° included. It is public now and checks its input, as the other initialiser does; the readers, whose input is checked already, use the same code under another name. The radius has no upper limit, so from a quarter of the way around the Earth on, where the circle always holds a pole, the box has every longitude. The readers' own radii end at 500 km.

---

## 0017 — `MaqsUI`: the map, the tile gateway and the demo app

**Date:** 2026-10-29 · **Status:** accepted (owner decisions 2026-10-28, look decisions 2026-10-29); closes the question ADR 0014 left open for `MaqsUI`; puts ADR 0007's base pack in use; amended 2026-11-25: long press, ranked markers, lines in several stretches and markers for VoiceOver (*Amendment*, below); amended 2026-12-02: the compiler enforces the MapLibre boundary (*Amendment*, below); amended 2026-12-03: MapLibre 7.x, its privacy manifest and the network delegate (*Amendment*, below); amended 2026-12-03: MapLibre 7.1.0 (*Amendment*, below); amended 2026-12-09: clearing MapLibre's tile cache (*Amendment*, below); amended 2026-12-24: the hillshade seams and the gateway's `ETag` (*Amendment*, below); amended 2026-12-26: clearing MapLibre's tile cache covers the tiles on their way (*Amendment*, below)

**Context.** `MaqsUI` is the last of the four sub-projects of Phase 4 (ADR 0014): a SwiftUI map over MapLibre Native that shows the basemap online or from installed regions, draws what an app hands it and credits the sources it shows. Three uses set the requirements: a ride, where the map follows the rider and the recorded track grows behind them; a hike, where a trail picked from the trails layer is drawn in the accent deep in valleys with no signal; and a sight line, a great-circle line along a bearing with the places along it as markers and the stretches out of sight drawn differently. The logic behind each (recording, the sight-line maths, search) stays in the app. The brief asks for the switching strategy between downloaded files and online tiles as an ADR. MapLibre's SwiftPM binary is iOS only (ADR 0003). The design is in `docs/superpowers/specs/2026-10-28-maqs-ui-design.md`, and [`docs/architecture.md`](architecture.md#map) describes the result.

**Decisions.**
1. **A complete wrapper.** Apps describe lines, markers and overlays as values and never import MapLibre; no public `MaqsUI` type is a MapLibre type. A MapLibre upgrade touches one module, and the API grows when an app needs more. `MaqsMap` (`@MainActor @Observable`) is the one object per screen, `MaqsMapView` shows it and `MapAttributionView` shows its credits. `MaqsUI` holds no app logic.
2. **A tile gateway switches between local and online tiles.** The style has one `basemap` and one `terrain` source whose tile URLs are the online provider's. `TileGateway`, a `URLProtocol` first in MapLibre's own session, answers each of their tile requests: from an installed region when one covers the tile, else from the network through its own session, else from a base pack. One set of layers means no seam at a region's edge, no doubled labels, no online request for a tile a pack covers even with signal, and app styles that need no change. The gateway is also what makes the rate-limit pause possible: MapLibre alone retries a 429 without `Retry-After` every 5 s per tile, and only code that sees the responses can wait longer.
3. **Switching.** Inside an installed region the map always draws from the downloaded files, even with signal. Outside it streams when there is signal; with none it shows what MapLibre cached from earlier viewing, so a place never seen stays blank. Hillshade follows the same rules.
4. **Base packs sit below online tiles,** as ADR 0007 planned. They answer only when the online answer cannot come.
5. **Only the layers the app configured** (ADR 0008, decision 3). `MaqsMap.init` throws `basemapNotConfigured` without `.basemap`, hillshade needs `.terrain`, and the overlays need `.trails` and `.places`. Inside an installed region the region answers for every configured layer, so a layer it lacks (a `partiallyInstalled` region) is empty there rather than fetched online.
6. **`MaqsUI` depends on `MaqsCore`** for the online sources (`Maqs.onlineSources`), the installed packs, the catalog and the User-Agent (`MaqsConfiguration.fullUserAgent`, now `package` access). Every map needs them, so the dependency forces no other product on an app. `MaqsUI` does not depend on `MaqsData` or `MaqsTerrain`: a tap returns a region and a feature id, and the app asks `MaqsData` for the record.
7. **The PMTiles reader moved into `MaqsPMTiles`,** an internal target with no product, so `MaqsUI` reads archives without linking `MaqsTerrain`. Its types are `package`. It throws `PMTilesReadError`, which `MaqsTerrain` maps case for case to its public `PMTilesError`, so `MaqsTerrain`'s public API did not change.
8. **The style contract.** An app style needs a vector source named `basemap` (Shortbread 1.0) and, for hillshade, a raster-dem source named `terrain`. `MaqsUI` fills in their tiles, zoom range, tile size, encoding and attribution, and points `glyphs` and `sprite` at the bundled copies whatever the style says, so every style works offline. The `maqs-` prefix is the package's: a style that uses it for a source or a layer is `invalidStyle`, because a duplicate id raises an Objective-C exception Swift cannot catch. Points of interest are layers marked with `maqs:poi-key` metadata, hidden unless the app lists them.
9. **The look** follows the package's design rules for maps: a muted light and dark base map; the one active line in the accent on a casing; other lines grey on a casing; hidden lines thin, grey and dashed; round markers with a white ring and the app's content inside; the red-white-red trail-number plate along the trails as the one mark that is not round; a selected marker larger, with an accent halo; the user's location blue, never the accent; points of interest off unless the app turns a kind on; no satellite. The default styles start from VersaTiles' `muted-terrain` and `muted-dark-terrain` (CC0), recoloured by a script. Text uses the bundled Noto Sans (OFL), regular and bold, because MapLibre draws text from SDF glyph files and cannot use SF Pro. Markers are style layers with images drawn at run time, not UIKit views, so they stay fast with hundreds of places and collide with labels. Hillshade is subtle and on by default. After the demo walk the owner ruled on 2026-10-29 that places are small round markers and settlements a name only, that grey trails start at zoom 11 while the selected trail shows at every zoom, and that the dark hillshade is softer. Following the owner's answer on town labels, every overlay layer sits below the base style's labels. The values are in [`docs/architecture.md`](architecture.md#design-rules).
10. **Apps draw the chrome:** controls, cards, banners and sheets, in SwiftUI. `MaqsUI` hides MapLibre's compass, logo, attribution button and scale bar, from VoiceOver too, and gives the app the camera actions behind its own buttons.
11. **Credits follow the drawn layers.** `credits` is the union of the credits of every layer being drawn: the basemap always, terrain while hillshade draws, trails and places while their overlays show. A layer drawn from the online source carries that source's `sources.json` attribution, and a layer an installed pack provides carries the manifest's entries for it. A drawn layer with no credit at all is logged at error level, once each time it loses its credit, and the credits that are known are still published.
12. **The download offer is the app's.** `MaqsMap` reports `connectivity` and `uninstalledRegion`, the smallest catalog region under the map's centre that is not installed and not being installed. The app decides when and how to ask. The install is `MaqsCore`'s, and the map draws the new files when it ends, in the same view.
13. **The demo installs `friuli-venezia-giulia`.** The brief's demo step "download the test region" cannot run, because the `test` region is a fixture and its `data-ci` manifest is never published. Friuli-Venezia Giulia is the smallest released region. `swift.yml`'s simulator job builds the demo and runs no test of it: the map tests run in the package's test bundle.

**The gateway as built.**
- **Where it sits.** `MaqsMap.init` puts `TileGateway` first in `protocolClasses` of `MLNNetworkConfiguration.sharedManager.sessionConfiguration` and sets MapLibre's User-Agent there, changing MapLibre's own object in place, once per process. MapLibre fixes its session when the first `MLNMapView` is created, so the first `MaqsMap` has to exist before any map view of the process. A view created earlier, even by other code, leaves every tile of the process outside the gateway.
- **Which requests.** It claims a URL that parses as a tile of the current `basemap` or `terrain` template, or of a template set it had earlier in the process. Every other URL passes through untouched, and a malformed one (a query, extra path segments, a sign, coordinates outside the tile pyramid) never reaches an archive.
- **Order.** First an installed region: when its archives of that layer cover the tile (by their bounds, or by the catalog box when the region lacks the layer), it answers 200 with the tile's inflated bytes, or 204 when it has no such tile. Nothing inside a region goes online. Among several regions the archive with the highest maximum zoom wins, then the newest data date, then the pack id. Otherwise the network answers, through the gateway's own `URLSession`: no `URLCache` (MapLibre's ambient cache is the only cache), a 15 s timeout, MapLibre's conditional headers passed on, nothing that disables caching. When the network cannot answer (offline according to `NWPathMonitor`, a 429, a connection failure or a timeout, a running pause, `onlineTiles` false, no online source), a base pack that covers the tile answers. (Since 2026-12-24 the ring of tiles round an installed region is tried before the base packs: the amendment of ADR 0009 on the border.) With none, the request fails as not connected, and MapLibre retries it with backoff while it shows what it cached. With no online source the style names tile URLs on the reserved host `maqs.invalid` (RFC 2606), which the gateway claims and never sends.
- **No expiry on its own answers.** The gateway's local 200s, its 204s and the base-pack answers carry no `Cache-Control` and no `Expires`. Online answers keep the provider's headers except `Content-Encoding` and `Content-Length`, which URLSession keeps after it has decoded the body. The spike had chosen `Cache-Control: max-age=0` for local answers; the map tests then showed what MapLibre does with it. In MapLibre at `ios-v6.31.0`, `OnlineFileRequest::completed` passes a response's expiry through `interpolateExpiration` (`platform/default/src/mln/storage/online_file_source.cpp`): an expiry that is not in the future and differs from the previous one becomes now plus the gap since the previous answer, at least `CLOCK_SKEW_RETRY_TIMEOUT`, which is 30 s (`include/mln/util/constants.hpp`). A tile answered a second time with `max-age=0` therefore got an expiry at least 30 s ahead, and the ambient cache kept it: a terrain row read 56 s in the future after one test. On the next load `OnlineFileRequest::activate` waits for that expiry, so MapLibre drew the cached row and asked the gateway only about 30 s later. After a pack update or removal it would draw the old tiles for as long as the gap between its two previous loads. With no expiry the interpolation is skipped, the update interval is `Duration::max` (`util/http_timeout.cpp`, `expirationTimeout`), `activate()` asks at once on the next load, and `must_revalidate` stays false, so the cached row is still drawn offline (`darwin/core/http_file_source.mm`, `main_resource_loader.cpp`). Read in the source and checked by the map tests on 2026-10-28.
- **Templates from `Maqs`-wide inputs.** The gateway's templates are the first online source of each layer (or the reserved host with online tiles off), with the terrain template whenever `.terrain` is configured, whatever one map's hillshade switch says; only the style drops hillshade. The gateway also keeps every template set it had earlier in the process and still claims their tiles. Such a tile is served by its tile id from an installed pack or a base pack, and online only through the current template, under the pause and the offline check. So no tile URL that any style of the process named reaches the network unclaimed, and the budget of no request inside an installed region holds for every map of the process and across a change of sources.
- **The pause.** A 429 stops every online tile request for 60 s, each further 429 doubles the pause up to 900 s, and the first success after a pause sets it back to 60 s. A 429 or a success that arrives during a pause answers a request sent before it began, so it changes nothing. This is `MaqsTerrain`'s cool-down (ADR 0015): `RateLimitPause` is a copy of `CoolDown`, because the two modules share no code; a third user should extract it. During a pause tiles go to the base-pack step, so MapLibre keeps showing what it cached and backs off. The two pauses are separate, and a 429 seen by one does not pause the other.
- **The User-Agent on every request.** The gateway sets `User-Agent` on each request it sends to `fullUserAgent`, replacing what the request carried, so the provider etiquette lives in one place. MapLibre's own User-Agent is set to the same string.
- **Same-host redirects only.** The gateway's session follows a redirect only when scheme, host and port stay the same; any other redirect goes back to MapLibre as the 3xx. The hosts stay the ones `sources.json` names.
- **Logging.** [`docs/architecture.md`](architecture.md#map) lists what the `ui` logger writes, the gateway's lines among them. No URL is logged.

**The spike (2026-10-28, Xcode 27.0, iPhone 18 Pro simulator, MapLibre 6.31.0).** The plan's first task tested the gateway before anything was built on it, with the layered-sources design as the fallback.
- A `URLProtocol` put first in MapLibre's `protocolClasses` before the first `MLNMapView` saw every tile request, on a background thread. Appended instead, it was never asked: `_NSURLHTTPProtocol` took the request and failed with -1003. Registered after any `MLNMapView` existed, even one in no window that never asked for a tile, it was never asked either. Reading `MLNOfflineStorage.shared` first did no harm.
- A map view in no window does nothing: no style callback, no request, no render. Its display link starts only once it has a superview and a window (`MLNMapView.mm`). A hostless test bundle can create a key `UIWindow`, and a map in it loads, renders, asks the gateway and answers `visibleFeatures`, so the map tests run in the package's test bundle.
- Gzip tile bytes, with or without `Content-Encoding: gzip`, failed to parse ("unknown pbf field type exception", no features), yet `mapViewDidFinishRenderingMap` still said fully rendered. Inflated bytes drew 18 features. URLSession does not decode a custom protocol's `Content-Encoding`, and MapLibre's MVT parser does not inflate (`vector_mvt_tile_data.cpp`). The gateway serves inflated bytes.
- A style loads synchronously inside `MLNMapView(frame:styleJSON:)` and inside the `styleJSON` setter, so a delegate set after the initialiser never hears the first load. The view is created with an empty style, then the delegate is set, then the real style.
- `mapViewDidFinishRenderingMap` fires once per map, not after a style swap; `mapViewDidBecomeIdle` does.
- A light/dark swap that keeps the source ids and tiles asks for no tile again. A tile stays loaded without being asked for again (`tile_loader_impl.hpp` drops its request after the first response).
- The ambient cache keeps one row per answered tile whatever the headers, compressed; a 204 keeps a row with no data, and rows marked `must-revalidate` are not drawn offline. MapLibre 6.31 for iOS has no way to keep an answer out of the cache: `Resource::StoragePolicy::Volatile` is not reachable from the iOS API.

**Verified facts (2026-10-28 unless noted).** MapLibre facts come from its source and shipped headers at `ios-v6.31.0` and from Swift 6 probes against the binary, made while designing, and from the map tests; VersaTiles facts from its release pages.

| Fact | Verified value | Source |
|---|---|---|
| The iOS-only dependency | `condition: .when(platforms: [.iOS])` on the MapLibre product, with every MapLibre file inside `#if canImport(MapLibre)` and one unguarded file per target, keeps `swift build` and `swift test` green on macOS. Without the condition macOS fails: "While building for macOS, no library for this platform was found". `swift package resolve` fetches the 10.3 MB binary on macOS too | local builds |
| Swift 6 and the delegate | a `@MainActor` class conforming to `MLNMapViewDelegate` is an error ("crosses into main actor-isolated code"); `@preconcurrency import` does not fix it, `NSObject, @preconcurrency MLNMapViewDelegate` does. Using `MLNMapView` off the main actor is a warning; passing an `MLNStyle` across actors is not diagnosed | probes against the binary |
| A view without a style | `MLNMapView(frame:)` loads MapLibre's demo style from `demotiles.maplibre.org`, a host not in `sources.json` | source |
| Style loads | a load clears every source, layer and image added at run time. A duplicate source or layer id raises an Objective-C exception Swift cannot catch. `setStyleJSON` sets `style` to nil even when the JSON fails to parse, while the renderer keeps drawing the last style (`style_impl.cpp`) | source; map tests |
| Sources | a source's `bounds` stops requests outside it, by whole tiles; nothing excludes an area from a source, and `within` filters points and whole lines only | source |
| Ambient cache | one SQLite file shared by every map view and kept across launches, 50 MiB unless `setMaximumAmbientCacheSize` sets another size before the first map loads. Only `max-age` and `must-revalidate` are read, and `Expires` overrides `max-age`. `invalidateAmbientCache` marks every tile so that it must be revalidated, and a tile that must be revalidated is not drawn offline | source; spike |
| Retries | a 429 without `Retry-After` is retried every 5 s per tile, with no growth; connection errors back off from 1 s; a 404 tile is empty and not retried; reachability retries connection failures when the network returns; no public API forces offline mode | source |
| Glyphs | requested per whole font stack; a symbol layer without `text-font` asks for `Open Sans Regular,Arial Unicode MS Regular`; CJK comes from a system font by default | source |
| Location | with `showsUserLocation` and the default `shouldRequestAuthorizationToUseLocationServices`, the map asks for when-in-use permission itself and raises an exception, a crash, when `NSLocationWhenInUseUsageDescription` is missing. With the property false the map never asks, except for temporary full accuracy (`requestTemporaryFullAccuracyAuthorizationWithPurposeKey`) when the app's Info.plist declares `NSLocationTemporaryUsageDescriptionDictionary` with `MLNAccuracyAuthorizationDescription`. An app-fed `MLNLocationManager` works; the puck takes the view's `tintColor` | source (`MLNMapView.mm`); map tests |
| Camera | `setVisibleCoordinateBounds(_:edgePadding:animated:)` is deprecated, the `completionHandler:` variant is not; `maximumPitch` defaults to 60°; a NaN coordinate raises `NSInvalidArgumentException` ("latitude must not be NaN") and an off-earth box a C++ `std::domain_error`, neither of which Swift can catch; the view never gives the renderer a size below 64 × 64, so a box fitted before the first layout is fitted to 64 pt | source (`MLNMapView.mm`); map tests |
| Attribution | no public API returns the credits of the visible sources; each `MLNTileSource` has `attributionInfos` | headers |
| PMTiles headers | cached by URL for the life of the process; `MaqsCore` installs each build under its own SHA-256 directory, so a new build is a new URL | source |
| `versatiles-fonts` v3.0.0 (2026-09-14) | `noto_sans.tar.gz`: SDF glyph directories `noto_sans_regular` and `noto_sans_bold`, 256 ranges each. The fonts are OFL (the archive has no licence file); the repository is MIT | release page |
| `versatiles-style` v7.0.1 (2026-10-15) | `styles.tar.gz` holds `muted`, `muted-dark` and their `-terrain` variants, CC0; `sprites.tar.gz` holds the sprite `base`, CC0, with POI icons but no peak or parking icon | release page; the archives |
| Pinned archives | `noto_sans.tar.gz` 31,304,823 bytes, `styles.tar.gz` 936,403 bytes, `sprites.tar.gz` 855,500 bytes, with the SHA-256s pinned in `scripts/update-map-assets.sh` | GitHub release digests |
| VersaTiles `osm` tileset | Shortbread 1.0 with exactly its 26 layers. Peaks are not in Shortbread; they come from the places overlay, so online there are none. `place_labels` carries `name` and `name_de`, `name_en`, `name_it` and eight others, no Friulian or Slovenian | live pages |

**Measurements.**
- `Sources/MaqsUI/MapAssets/` holds 1,752,621 bytes (2026-10-29): glyphs 954,767 (two stacks, ranges 0–1023 and 8192–8447), sprite 359,920, the two styles 431,389 and `LICENSES.md` 6,545.
- The demo walk on 2026-10-29, on the simulator: one install of `friuli-venezia-giulia` from `data-2026-10`, six files, 230,320,216 bytes. The gateway counted 8 online tile requests for the whole walk, all at the first launch before the install; inside the region it answered every tile locally.
- The headline map test (the `test` region installed, every network request failing, no request reaching the stub) took 1.1 to 3.0 s once the Metal shaders were compiled, 5.3 s cold, on 2026-10-28.

**Rejected.**
- Style assembly plus the raw `MLNMapView`: every app would learn MapLibre, its Objective-C exceptions and its threading, and the vendor boundary would end at the app. Rejected by the owner.
- MapLibre's separate `swiftui-dsl` package: a second dependency, which CLAUDE.md forbids.
- Nothing in the package: every app would repeat the offline switching, the User-Agent, the rate-limit etiquette and the attribution, and they would disagree.
- Layered sources, one `pmtiles://` source per installed pack plus the online source, with every style layer copied per source. Nothing excludes an area from a source, so inside a region the online tiles are still requested and drawn underneath, translucent layers draw twice with a seam at the box, and three installed regions turn the default style's 257 layers into about 1,300. It was the fallback had the spike failed.
- Swapping the style as the camera crosses a region's edge: MapLibre drops a removed source's tiles at once, so the map would flash at every crossing.
- `Cache-Control: max-age=0` on the gateway's own answers, the spike's choice: MapLibre turns an expiry in the past into one in the future (above). `must-revalidate` stops the cached rows from drawing offline, and a long `max-age` would show a removed or replaced pack's tiles until they expire.
- A test target in the demo app for the map tests: the package's test bundle can host a map in a key window.

**Consequences.**
- An app creates the first `MaqsMap` before any map view of the process. One `Maqs` and one gateway serve every map of the process, and `ambientCacheBytes` applies only to the first `MaqsMap`.
- While a map exists the main actor wakes every 5 s to read the gateway, so `onlineTilesPaused` can trail the pause by up to 5 s. A refreshed `sources.json` takes effect at the next pack change or in a new `MaqsMap`.
- After an install or a removal, tiles MapLibre holds stay on screen until it asks for them again, and an archive the gateway has open stays readable after `MaqsCore` deletes its file.
- The gateway keeps the last routing table, and the archives it opened from it, after the last `MaqsMap` is gone. A region removed while no map exists keeps its disk space until a new map reads the packs or the app quits.
- The ambient cache also stores the gateway's local answers, each about the size of its compressed tile, and they take room from online tiles. They are the same data, so nothing shows wrong.
- Online, hillshade adds the view's terrain tiles, about four to six 512 px tiles beside the basemap's. Inside installed regions the map sends no tile request, and after a 429 it sends none for at least 60 s.
- An app that links `MaqsUI` gets the MapLibre framework and about 1.75 MB of bundled assets.
- At low zoom a region's archive, with its border ring, covers far more than the region (at zoom 7 Friuli-Venezia Giulia's tiles reach into Trentino and Austria), and the gateway answers all of it locally. Inside a region means inside its archive's tile bounds at that zoom. (2026-12-23: this describes files whose header bounds were too wide. With the box in the header the gateway answers the tiles that touch the region's box, and those of the ring only when online can't; ADR 0009, amendment.)
- Overlapping regions draw their overlays twice and give one tap hit per region. The base map's labels win label placement over the overlays, so a peak or a plate next to a town label can give way, and a tap on a base map label finds no overlay place.
- Text in a script outside the bundled glyph ranges, other than CJK, draws without those letters.
- `Maqs.handleEventsForBackgroundURLSession(identifier:completionHandler:)` took an `@escaping @Sendable` handler, and UIKit's is not `Sendable`, so a Swift 6 app had to forward it through a `nonisolated(unsafe)` capture. Changed before the first package tag (*Amendment (2026-12-24): before the first version*, below).
- CI's Xcode 26.6 built the MapLibre-specific Swift and passed all five simulator targets on 2026-10-30, the private accessibility switch of the view tests included. It opened the demo project (`objectVersion` 77), and the demo build failed on the manifest's warning flag; without the flag (ADR 0018) the demo built on the same day.
- Not verified:
  - a real device: the airplane-mode walk, the offline banner (the simulator shares the Mac's network, so the demo approximated it with `-onlineTiles NO`) and the location prompt on a device;
  - the pause lengths against VersaTiles' real limit, which it does not publish;
  - the device and release-build timings ADRs 0015 and 0016 left to the demo app, which ran on the simulator only.

**Amendment (2026-11-25): long press, ranked markers, lines in several stretches, markers for VoiceOver.** A sight-line app needs four things the first version lacked. All four are additive: no existing call changes meaning.
- **`MaqsMap.onLongPress`:** a half-second hold, reported once when it begins, with the same `MapTap` a tap gets. It waits for MapLibre's one-tap-then-hold zoom to fail, as the tap does. It is exclusive with the other gestures, so a hold that moves first is a pan. This makes "a line through any point" possible without a public point-to-coordinate conversion.
- **`MapMarker.rank`:** ranked markers are drawn in their own layer, `maqs-markers-ranked`, without overlap, highest rank first. When an app hands the map every peak in view, the less notable give way where they crowd, as the places overlay's markers do. Unranked markers keep the always-drawn layer, so an existing app sees no change; the selected marker is always drawn.
- **`MapLine(id:segments:)`:** several runs drawn as one `MultiLineString` feature. The single active line can then be every stretch of a sight line that is in view, and a tap on any run hits the line. `coordinates` became every point, run after run.
- **Markers reachable by VoiceOver:** MapLibre exposes its annotations to accessibility but not the symbols of a style layer, so the markers an app draws were invisible to VoiceOver, and to UI tests. The map view now lists one button per drawn marker, labelled with its label and identified by its id, and activating it taps the marker. The buttons come from `visibleFeatures`, so a ranked marker that gave way has none. A test pins that MapLibre adds no button of its own for the same marker. `MapMarker.accessibilityLabel` lets an app say more than the visible label ("Peak, hidden"), or leave a purely decorative marker out with an empty string; the selected marker carries VoiceOver's selected trait. When the app sets no `onTap` (2026-11-26), the markers are labels, not controls: each reads as static text and activating it is not handled, so VoiceOver never offers a button that does nothing (`MarkerAccessibilityTests.withoutATapHandlerMarkersAreText`).
- **Rejected:**
  - a public point-to-coordinate conversion, so apps build their own gestures: it would put MapLibre's coordinate space in the public API;
  - several active line ids: one active line made of runs keeps "the one line in the accent" true.
- **Not verified:** the long press with real touches (the tests call the handler and check the recognizer's settings), and VoiceOver on a device.

**Amendment (2026-12-02): the compiler enforces the MapLibre boundary.** `MaqsUI` imports MapLibre with `internal import` (SE-0409), as it imports `MaqsPMTiles`, CryptoKit, Network and Synchronization, so a public declaration that names one of their types no longer compiles ("uses an internal type"). That covers what the line-based checks of the `guards` job of `swift.yml` can miss, such as a public signature split over several lines. A module takes the most permissive import of a dependency across its files, and the compiler refuses a plain import beside the internal ones ("ambiguous implicit access level"): only an explicit `public import` could make the dependency public again. The line-based checks stay as a backstop. Built with Xcode 27.2 (Swift 6.4.2) for macOS and the iOS simulator; CI's Xcode 26.6 has not built it yet.

**Amendment (2026-12-03): MapLibre 7.x, its privacy manifest and the network delegate.**
- **MapLibre 7.x, reviewed on 2026-12-02** from MapLibre's iOS changelog and its sources at `ios-v6.31.0` and `ios-v7.1.0`. 6.31.0 (2026-09-11) is the last 6.x release; 7.0.0 (2026-10-28) and 7.1.0 (2026-11-25) are stable, so the pinned line gets no more fixes. What 7.x changes here: the minimum iOS rises to 15.5, below the package's 18; the changelog removes no API `MaqsUI` uses (15 `MLN` symbols and `NSPredicate(mglJSONObject:)`), and Swift keeps `import MapLibre`; the headers still carry no concurrency annotations, so the `@preconcurrency` conformance stays; the ambient cache keeps `user_version` 6 and the same migrations, so devices need no migration; `interpolateExpiration` and the 429 path are unchanged, so the gateway's answers without expiry and its pause still hold, except that 7.1.0 retries at once when a `Retry-After` time has already passed (what MapLibre does with VersaTiles' `Retry-After: 1`, ADR 0001's amendment, was not checked at either version); raster-dem tiles load at the rounded zoom, which changes which terrain tiles hillshade asks for, so the gateway's counter tests must run again; and the release zip grows from 10,312,052 to 166,524,092 bytes, which every CI job without a package cache downloads at each resolve. Not verified: 7.1.0's privacy manifest in the shipped slices, its signature, the size it adds to an app, and whether it links with CI's Xcode 26.6. The choice is the owner's, before v0.1.0 and the device walk, so that the walk checks the version that ships: an update ADR that moves the range to `"7.1.0"..<"8.0.0"`, amends the brief (which pins below 7.0.0) and runs the simulator leg on Xcode 26.6, the demo build and a fresh resolve of both `Package.resolved` files; or a dated "stay on 6.31.0 until …".
- **The 6.31.0 binary, verified on 2026-12-03** in the resolved package:

  | Fact | Verified value | Source |
  |---|---|---|
  | Privacy manifest | one `PrivacyInfo.xcprivacy` in each slice (`ios-arm64`, `ios-arm64_x86_64-simulator`); both pass `plutil -lint` and say the same: `NSPrivacyTracking` false, no tracking domains, no collected data types, and the accessed API types FileTimestamp (`C617.1`), SystemBootTime (`35F9.1`) and UserDefaults (`CA92.1`) | `.build/artifacts/maplibre-gl-native-distribution/MapLibre/MapLibre.xcframework/*/MapLibre.framework/PrivacyInfo.xcprivacy` |
  | Signature | no `_CodeSignature` in the XCFramework or in either framework: neither the XCFramework nor its slices are signed | `find .build/artifacts/maplibre-gl-native-distribution -name _CodeSignature` finds nothing |
  | Checksum and revision | the distribution's `Package.swift` names `ios-v6.31.0/MapLibre.dynamic.xcframework.zip` with checksum `de3aaa435dd86768b06d90245e630d068dd7eef1491afae7217d1654c52c462a`, which SwiftPM checks on download; the root `Package.resolved` and the demo's pin revision `13e41ab3d77ff5113e7e5d4ee87803b1f81f5683` | `.build/checkouts/maplibre-gl-native-distribution/Package.swift`; both `Package.resolved` files |

- **The gateway, not MapLibre's network delegate** (ADR 0022, row 22). `MLNNetworkConfigurationDelegate` can change a request (`willSendRequest:`) but not answer one, and its `delegate` property and `sessionForNetworkConfiguration:` are marked `:nodoc:` in the shipped `MLNNetworkConfiguration.h` ("experimental, likely to be removed or changed"); `MLNOfflineStorageDelegate` only rewrites a URL. None of them can serve a tile from an installed archive without a network request, so the `URLProtocol` gateway stays. 7.0.0's plugin API adds custom style layer types only.
- **Lines and markers stay GeoJSON** (ADR 0022, rows 47 and 49). `LineFeatures` and `MarkerFeatures` build GeoJSON in plain Swift, tested on macOS, and `MLNShape(data:)` parses it. Native `MLN…Feature` objects would skip the JSON text, but the code and its tests would become iOS and simulator only, and MapLibre still converts every coordinate on the main actor. The Swift half took 11.7 ms for a 10,000-point track (on an M1 Pro Mac, not a device); the MapLibre half was not measured. Since December 2026 the map view skips a marker update whose keys and selection equal those it last applied, and forgets them at each style load (`MaqsMapView+Coordinator.swift`). Native features come only after a device measurement of a 10,000-point track shows `MLNShape(data:)` dominating. MapLibre itself stays (ADR 0023): no Apple renderer draws Shortbread vector tiles or reads PMTiles, and MapKit is excluded.

**Amendment (2026-12-03): MapLibre 7.1.0.** ADR 0034 accepted ADR 0022's row 48, so `Package.swift` allows `"7.1.0"..<"8.0.0"` and both `Package.resolved` files pin 7.1.0, the newest stable release, at revision `51a47dd173ffa4218826e1631b560bb1143f528a`. This amends the brief's pin below 7.0.0, as ADR 0034 records; the brief itself is not rewritten. The update needed no change to `MaqsUI`'s code or public API; one comment in `GatewayState.swift` now cites both versions.
- **What 7.x changes here**, read on 2026-12-03 in MapLibre's iOS changelog at `ios-v7.1.0` and in a diff of its sources between `ios-v6.31.0` and `ios-v7.1.0`:
  - The SwiftPM package, its product `MapLibre` and the dynamic binary target keep their names. 7.0.0 raises the minimum iOS to 15.5, below the package's 18, and replaces the `Mapbox.h` umbrella header with `MapLibre.h`, which Swift does not see. None of the `MLN` symbols `MaqsUI` uses, nor `NSPredicate(mglJSONObject:)`, was removed or renamed. `MLNMapView` gains read-only properties, `isGestureInProgress` among them, that clash with nothing in `OrnamentlessMapView`.
  - Unchanged: `MLNNetworkConfiguration` and `darwin/core/http_file_source.mm`, so the gateway's place in MapLibre's session and the User-Agent; the map view's initialisers, so a style still loads synchronously and `MLNMapView(frame:)` still loads the demo style; the exception without `NSLocationWhenInUseUsageDescription` and the temporary full-accuracy request; `interpolateExpiration`, and `errorRetryTimeout` for every reason but the rate limit, so the gateway's answers without expiry and its handling of a 3xx; the 5 s retry after a 429 without `Retry-After`; the ambient cache's schema and migrations; PMTiles with gzip or no compression only.
  - Changed: raster-dem tiles load at the rounded zoom, so hillshade asks for other terrain tiles than at 6.31.0; a raster-dem source with an invalid `encoding` is refused (the style sets `terrarium`); a background, raster, hillshade, color-relief or custom layer is hidden at a zoom equal to its `maxzoom`, as layers drawn from vector tiles mostly already were (#4766), and the default styles set `maxzoom` only on symbol layers and `MaqsUI` sets none on hillshade; on Metal every layer is drawn at one depth, so hillshade above a fill shows; adding or removing a source or an image reaches the renderer at once; a location update may move the camera with a constant-zoom fly. The map suites pass at 7.1.0, but none of them checks the draw order or the fly itself; the follow-mode tests reach the fly only through the camera.
  - The rate limit: MapLibre reads `Retry-After` in whole seconds and retries when that time comes (`http_header.cpp`, `http_timeout.cpp`). By its changelog (#4923), 7.1.0 retries at once when that time has already passed, which 6.31.0 never did; in the 6.31.0 source the timer then gets a negative interval, and what the darwin timer does with it was not checked. VersaTiles' `Retry-After: 1` would mean a retry within about a second, but MapLibre never sees a 429 for a tile the gateway claims: the gateway pauses and answers from a base pack or as not connected. This answers, from the source, what the amendment above left unchecked about that header; no run checked it.
  - New and not used: `MLNSource.isVolatile` (7.1.0) keeps a source's tiles out of the ambient cache. The `basemap` and `terrain` sources carry local and online tiles alike, and the cached online tiles are what the map draws offline outside a region, so a volatile source would lose them.
  - The traps of `.claude/rules/maplibre.md` that these notes touch hold at 7.1.0; the 429 trap now says what MapLibre does with `Retry-After`.
- **The 7.1.0 binary, verified on 2026-12-03** in the resolved package:

  | Fact | Verified value | Source |
  |---|---|---|
  | Privacy manifest | one `PrivacyInfo.xcprivacy` in each slice (`ios-arm64`, `ios-arm64_x86_64-simulator`); both pass `plutil -lint` and say what 6.31.0's said: `NSPrivacyTracking` false, no tracking domains, no collected data types, and the accessed API types FileTimestamp (`C617.1`), SystemBootTime (`35F9.1`) and UserDefaults (`CA92.1`) | `plutil -convert json -o -` of both files |
  | Signature | no `_CodeSignature` in the XCFramework or in either framework: still unsigned | `find .build/artifacts/maplibre-gl-native-distribution -name _CodeSignature` finds nothing |
  | Checksum and revision | the distribution's `Package.swift` names `ios-v7.1.0/MapLibre.dynamic.xcframework.zip` with checksum `a1b648c78f3a226fbf3c615da67a1abcafa793f7f66cf9835c51808499647e6b`, which SwiftPM checks on download and which equals GitHub's digest of the release asset; both `Package.resolved` files pin revision `51a47dd173ffa4218826e1631b560bb1143f528a` | `.build/checkouts/maplibre-gl-native-distribution/Package.swift`; `gh release view ios-v7.1.0`; both `Package.resolved` files |
  | Build | both slices built with Xcode 26.6 (`DTXcode` 2660, build 17F113) against the iOS 26.5 SDK, `MinimumOSVersion` 15.5 | each framework's `Info.plist` |
  | Size | the zip is 166,524,092 bytes (6.31.0: 10,312,052), because it now carries both slices' dSYMs; the device binary is 7,962,768 bytes (7,823,648), the simulator binary 16,446,136 (16,141,080) | the GitHub release assets; the unpacked frameworks |

- **Checked on 2026-12-03** with Xcode 27.2 (Swift 6.4.2): `swift build` and `swift test` with warnings as errors on macOS, five test targets and 892 tests; the simulator leg on an iPhone 18 Pro Max simulator with iOS 27.0, five targets and 979 tests, the map suites included; the demo's 14 unit tests; the demo launched with `-onlineTiles NO` (no pack installed: an empty map and the download offer) and with online tiles (the base map, land cover, hillshade, labels and the credit, from VersaTiles). The simulator's test log shows a Metal compiler warning, an unused variable in MapLibre's own symbol shader compiled at run time; that line is in `include/mln/shaders/mtl/symbol.hpp` at both tags.
- **Consequences.** A CI job without a package cache downloads the 166.5 MB zip at each resolve instead of 10.3 MB. `swift.yml` caches no package build, so its `macos` job downloads it once and its `ios-simulator` job at least once, and again for the demo unless SwiftPM's shared cache serves the second resolve.
- **Not verified:** a build with CI's Xcode 26.6 (only Xcode 27.2 is installed here; the binary was built with 26.6, and `swift.yml` builds with it on the next push); the size MapLibre adds to an app, which needs an exported archive; the device walk ADR 0034 asks for before v0.1.0; whether the rounded-zoom terrain tiles change the hillshade seams (they do not cause them, see the amendment of 2026-12-24); whether an app that links only `MaqsTerrain` or `MaqsData` downloads the zip too when Xcode resolves the package.

**Amendment (2026-12-09): clearing MapLibre's tile cache.** An app that lets the user erase what it stored has to erase what MapLibre cached, which shows the areas the maps showed. `MaqsMap.clearTileCache() async throws(MapError)` does it.
- **How.** It calls `MLNOfflineStorage.clearAmbientCache(completionHandler:)`, declared in `MLNOfflineStorage.h` of the pinned 7.1.0 ("Clears the ambient cache by deleting resources. This method does not affect resources shared with offline regions."), whose handler runs on the main queue. In MapLibre's source at `ios-v7.1.0` (`platform/default/src/mln/storage/offline_database.cpp`, `clearAmbientCache`, read on 2026-12-09) it deletes every row of `tiles` and `resources` that no offline region uses, which in this package is every row, and, with `autopack` on as it is by default, runs `PRAGMA incremental_vacuum` on a database with `auto_vacuum` incremental, so the freed pages leave the file. `invalidateAmbientCache` stays banned: it keeps the tiles and only marks them for revalidation.
- **A failure** is `MapError.tileCacheNotCleared`, a new case ("The map's tile cache could not be cleared, so the map tiles seen earlier may still be on this device. Try again."), logged with MapLibre's error domain and code public and its message private, since it can name the database's path. The new case breaks an app's exhaustive `switch` over `MapError`; no package version is tagged yet.
- **A method of a map, not a static call.** `MLNOfflineStorage`'s initialiser builds MapLibre's network file source, and the darwin `HTTPFileSource` makes its `NSURLSession` from `MLNNetworkConfiguration`'s configuration when it is built (`platform/darwin/src/MLNOfflineStorage.mm`, `init`, and `platform/darwin/core/http_file_source.mm`, `Impl`, both at `ios-v7.1.0`). Using the storage before the first `MaqsMap` would fix MapLibre's session without the tile gateway, as a map view made too early does (above). A `MaqsMap` exists only after `MapNetwork.prepare`, so the call lives on the map, though it clears the cache every map of the process shares.
- **In the background.** `MLNOfflineStorage.shared` pauses MapLibre's database thread when the app enters the background and resumes it in the foreground, and a paused thread queues its messages until then (`MLNOfflineStorage.mm`, `pauseFileSource:`; `include/mln/util/thread.hpp`, `pause()`, at `ios-v7.1.0`). A call made in the background therefore returns once the app is back in the foreground. It takes no cancellation: the deletion would run anyway, and a caller that stopped waiting could not tell whether it had. Not tested.
- **What stays.** The tiles a map holds in memory stay on screen; with no network, outside installed regions, a map then draws only what it loads again. Tiles a map loads afterwards are cached as before. Installed packs are `MaqsCore`'s to remove.
- **MapLibre's count (2026-12-24).** MapLibre counts the bytes of its cache in memory and `clearAmbientCache` does not lower the count, so after a full cache was cleared it found no room for any tile until the app started again (`evict` and `updateAmbientCacheSize` in the same file). The snapshot tests, which clear the cache before each test, reached that point when they were repeated. `MapNetwork.clearAmbientCache` therefore sets the size to 0 first, which deletes and counts, and sets it back last. One such call deletes only a part of a large cache, about √(2n) of its n batches of fifty entries, because MapLibre subtracts what it has freed once more for every batch. So it makes 100 of them, enough for 250,000 entries; one that finds nothing left costs next to nothing. The size calls have no completion, which the header asks for and MapLibre's code does without: the completion is a `dispatch_sync` to the main queue from the database thread, and on entering the background MapLibre blocks the main thread until the database thread pauses, so the two could wait for each other for good. The database thread runs its messages in order, so `clearAmbientCache`, whose completion is asynchronous, comes back once everything is deleted. The pause comes in between two of the calls, and the rest runs once the app is back. A map's requests to the cache wait behind them, for as long as a large cache takes to delete, and a tile that arrives meanwhile is drawn but not cached. Nothing documents that nil is allowed, so `Package.swift` takes MapLibre 7.1.x only, no longer up to 8.0.0, and says what to check before that is widened.
- **Tests:** `MapTileCacheTests`, on the simulator in `SharedGatewaySuite`: a resource put into MapLibre's real cache with `preload(_:for:modificationDate:expirationDate:eTag:mustRevalidate:completionHandler:)` has its row in MapLibre's database (`resources`, read with SQLite) and none after the call; a second call succeeds and the cache fills again; 40 MB in 500 resources are all kept a second time after a clear; an error the seam reports, as MapLibre would, comes back as `tileCacheNotCleared`. `BundledAssetsTests` pins the message. Not verified on a device.

**Amendment (2026-12-26): clearing MapLibre's tile cache covers the tiles on their way.** `clearTileCache()` gave the cache its size back as soon as the deletion was done. A tile that came during the deletion was not kept, but one that came just after it was, and it shows where the map had looked before the user erased that.
- **What MapLibre allows.** Every answer without an error goes to the database when it comes (`main_resource_loader.cpp`, `requestFromNetwork`, at `ios-v7.1.0`). There is no public way to recall it, no header that prevents it, and a source is `volatile` only from its style on. What stops it is the size: `OfflineDatabase::putInternal` stores nothing it cannot make room for, and the map draws the tile all the same.
- **Decision.** The size stays 0 after the deletion until the gateway has had no load for a second. The gateway sees every tile request of the package's own sources, for maps and still pictures, so it counts them (`GatewayState.loads`). The second is for what it cannot see: the steps from thread to thread between its answer and the database, and the next request MapLibre sends from its queue, since it has at most 20 out at a time. The call returns when the deletion is done and does not wait: the cache is empty then, and stays so. When the gateway has had no load at all, the size comes back at once.
- **The price.** Tiles loaded during that time are not kept either, so a map that loads tiles without a quiet second in between keeps none until it pauses.
- **What it does not cover.** A tile that failed and that MapLibre asks for again on its own more than a second later is a new request. So is one the map comes back to. The requests of a source that an app's own style adds pass the gateway by.
- **Rejected:** failing the loads that were running, because MapLibre asks for each tile again a second later and stores that one; waiting for them in the call, which takes up to the request's timeout, 15 s without a byte; a second deletion later, which leaves the tiles on disk in between.
- **What is tested, and what is only read in the source.** `MapTileCacheTests.tilesOnTheirWayWhenTheCacheIsClearedAreDrawnAndNotKept` holds 20 requests at the server with more in MapLibre's queue, clears the cache, lets them through, and finds them drawn, no row in MapLibre's `tiles` table after the quiet second, and later tiles in it. That the steps after the gateway's answer always take less than a second is read in MapLibre's source and not proven, and what happens when the app is suspended in between is not tested.

**Amendment (2026-12-24): the hillshade seams and the gateway's `ETag`.** The straight seams at tile borders, first seen in the demo, are two faults, both in MapLibre. Neither the tiles (their elevations agree across borders) nor the gateway's 204 for a missing neighbour causes them.
- **A pale line about two elevation pixels wide, only in installed regions: fixed here.** MapLibre draws the copy of a tile it cached and asks for it again. A 200 makes it parse the tile a second time, and at 7.1.0 a terrain tile parsed twice loses the border it had copied from its neighbours and does not copy it again (maplibre-native #4279, open; `RasterDEMTile::onParsed` and `RenderRasterDEMSource::onTileChanged`). A 304 leaves the tile alone (`TileLoader::loadedData`). The gateway's answers had no validator, so from a tile's second load on they caused this every time.
- **A thin step in the shading, without a line, online and local: stays.** MapLibre's shading texture ends at the tile's edge and cannot blend across it (maplibre-native #4281, open). It is most visible past zoom 12, where the terrain tiles are magnified. The fix is on MapLibre's `feature/terrain-3d` branch and in no release.
- **Decision: every answer the gateway makes itself has an `ETag`.** For a tile, of a region, its ring or a base pack, it is `"maqs-"` and the first 16 bytes of the SHA-256 of its bytes; for a 204 it is `"maqs-none"`. A request whose `If-None-Match` is exactly the tile's tag gets 304 with no body. Everything else gets the tile: the provider's tag, a weak tag, a list, `*`. MapLibre sends back the one tag it was given, so nothing is lost, and no 304 can be wrong. A 204 is never confirmed; it is sent again.
- **Why the empty answers too.** MapLibre files an answer without an `ETag` under the tag of the copy it replaces (`OnlineFileRequest::completed`, `online_file_source.cpp`: `if (!response.etag) response.etag = resource.priorEtag`). On the simulator, a base pack's tiles that replaced the provider's offline had the provider's `ETag` in MapLibre's `tiles` table. So before this change the provider, asked again online, answered 304, and the base pack's or the ring's tile stayed on the map until the provider's changed. With tags on a region's tiles only, a base pack's tile shown between a region's removal and its return would have stayed the same way, and by the same rule an empty answer would have.
- **The provider never sees these tags.** They mean nothing to it, and they say something about what is installed. A request that carries one goes out without `If-None-Match`, and as a precaution without `If-Modified-Since`, which MapLibre sends only when it has no tag. It costs one full answer for a tile whose cached copy is not the provider's, which the provider could not have confirmed anyway. When the provider's answer then has no `ETag`, the gateway adds `"maqs-provided"`, or MapLibre would keep the old one. A still picture's tile gets it whenever the provider sent neither an `ETag` nor a `Last-Modified`: MapLibre would ask about its copy as if it had none, and offline the tile would be missing. The provider cannot confirm that tag either, so from a provider without tags such a tile comes in full each time it is asked for, until the cache drops it. VersaTiles sends tags.
- **Still pictures** go through the same answers. They never had the line, since `must-revalidate` makes MapLibre ask before it draws (ADR 0039), but they could keep a base pack's tile under the provider's tag in the same way. A copy the gateway made never stands in for a tile that cannot be had, as the provider's tile does (one tagged `"maqs-provided"` too): it may be an empty tile, or one of a region that has gone. A picture gets every empty answer, the provider's included, with `"maqs-none"`: a 304 to an empty copy leaves MapLibre nothing to draw, and the picture waited until its time was up (ADR 0039).
- **What a cache from before keeps.** A base pack's or a ring's tile already cached under the provider's tag stays until the provider's tile changes, MapLibre drops it to make room or `clearTileCache()` runs. So does an empty tile a picture cached under that tag. Once it has expired, a picture that needs it still fails at its timeout: online because the provider confirms it, and offline because the gateway does, which takes the provider's tag for that of a tile. And the pale line shows once more, on the first load after a tile's content or its source changes: MapLibre draws the old copy and then has to parse the new tile.
- **Seen on the way, not changed:** when the copy MapLibre kept has labels and the new tile has none, or is empty, and it comes before the glyphs of the copy's labels, MapLibre never draws the new tile and the map never becomes idle. `GeometryTileWorker::symbolDependenciesChanged` takes up a waiting tile again only when it has a layout of its own that waits. The old tile stays until the map loads its tiles again. This is MapLibre's, was so before this change, and is probably why a still picture never finished (ADR 0039).
- **Cost.** One SHA-256 per local tile. Measured in a release build on a Mac (Apple M1 Pro), the tag of a 10 KB tile takes 27 µs, of 100 KB 55 µs, of 215 KB 0.11 ms and of 1 MB 0.42 ms (medians), of which 24 µs write the hex digits; not measured on a phone. It runs on MapLibre's loading thread, not on the main actor. A 304 saves the second parse of every cached local tile, base map and land cover included.
- **Rejected:** a tag from the pack's id, version and the tile's coordinates, which needs no hash but must name every way a pack can change; skipping `ETag` on the ring and the base packs, which keeps the fault above.
- **Tests:** `TileGatewayTests` for each answer, and `MapTileReloadTests` through a real map and MapLibre's own cache: a region's tiles loaded again are all answered 304, a base pack's and a ring's tile give way once online is back, and a region installed again is drawn again.
- **Not verified:** the line itself in the package's tests. The investigation compared the simulator's screenshots of a small app, built from the gateway's sources, with a computed shading: with a 304 the second launch equals the first. A test that reads pixels is not cheap here, because the test bundle has no host app and a map in it draws into no readable image, and a still picture does not show the fault. A real device has not shown either.

**Amendment (2026-12-24): before the first version.** A review of the public API before the first package tag settled what was open and changed what follows.
- **How the API may change.** Before 1.0 a minor version may change the API. From 1.0 on a minor version may still add a case to a public enum; everything else that breaks an app needs a major one. The errors, `MapHit`, `Layer` and the enums like them will grow, so their DocC asks for a `default` in a `switch`. Rejected: structs with static members instead of enums, as `PointOfInterest` is, because an error with values attached and a `switch` that reads well are worth more here than a compiler that never complains.
- **UIKit's background handler is taken as it is.** `Maqs.handleEventsForBackgroundURLSession(identifier:completionHandler:)` is `@MainActor` and takes a plain `@escaping () -> Void`. Inside, a `@MainActor` closure holds it: such a closure is `Sendable` and may still hold what is not (SE-0434), so it can wait in the download session and is called on the main thread, and nothing in the package or the app is marked unsafe.
- **A map keeps its camera between views.** SwiftUI makes a new view when a map comes back on screen, and the new MapLibre map's first report, of the whole world, overwrote `MaqsMap.camera`. The view now takes up the last camera at its first layout with a size, before it reports one, and only then starts to follow. When the last view went with a move still running, that is where the move was going, not where the camera last settled: MapLibre never reports the end of such a move, so a map that left during its first flight came back at the whole world. A map that followed goes on without a second flight, which would zoom one below 10.5 in to 14: MapLibre leaves the flight out when its tracking mode is set without an animation. A view that has been replaced but is still alive no longer has the map, so it cannot overwrite the new one's camera or mode. Rejected: keeping the `MLNMapView` in the `MaqsMap` and showing it again, which keeps a renderer in memory for every map an app holds.
- **A provided location waits for a view.** `provide(_:)` dropped it when no view showed the map, so an app had to wait for its next fix to see the user. The map keeps the last one and hands it to the view at its first layout, not at its making, because a view without a size cannot fly there. Changing `userLocation` forgets it.
- **A map that has flown to the location keeps its zoom while it follows.** MapLibre flies in every new tracking mode, and from below zoom 10.5 it zooms in to 14 (`setUserTrackingMode:animated:` and `didUpdateLocationSignificantlyAnimated:`, read at `ios-v7.1.0`). A pinch that turns the map makes heading or course the position's mode, so for a user who had zoomed out the map went to 14 by itself: with the next fix a point or more away, which at zoom 9 is about 100 metres. `follow(_:)` after that did not help, because turning to the heading takes over the flight still to come. Now the map sets the position's mode again without an animation when a gesture has changed it, by way of no mode at all, which it does not report. `follow(_:)` leaves the flight out in the same way when the map already follows, so turning to the course below 10.5, and `resetNorth()`, keep the zoom too. A first `follow(_:)`, and one after the user has let go, fly as before. Without the flight MapLibre glides to the location within a second. Each step of a turn under the fingers stops a glide, and the next fix takes the map there. A test plays the turn through MapLibre's own handler (`handleRotateGesture:`), with a fix during it and after it; not tried with fingers on a phone.
- **New `contentInsets` jump under Reduce Motion.** They glided. On a map that is at the location already and has not flown, new insets set off MapLibre's flight; without an animation MapLibre makes it a jump, which counts as the flight all the same, or the next glide would be taken for it.
- **`MapHit.track(_:)`.** A tap on a track was reported as `.line` with the track's id, so an app with a line and a track of one id could not tell them apart. `.line` is now for lines only.

## 0018 — Warnings as errors from the CI commands, not from `Package.swift`

**Date:** 2026-10-30 · **Status:** accepted (owner decision 2026-10-30); amends the package decision of 0014

**Context.** ADR 0014 made every target treat warnings as errors through `.treatAllWarnings(as: .error)` in `Package.swift`, which was checked with Xcode 27 only. The first CI build of the demo app, on 2026-10-30 with Xcode 26.6 (Swift 6.3.3), failed in the package's own targets: the compile steps of `MaqsCore`, `MaqsData` and `MaqsPMTiles` stopped, `MaqsCore` with "Conflicting options '-warnings-as-errors' and '-suppress-warnings'". Xcode 26.6 suppresses warnings in a package that an app depends on, the demo's local package included, and keeps the manifest's flag beside it. SE-0480, which added the setting, names the two options as mutually exclusive. A clean local demo build with Xcode 27 passes `-warnings-as-errors` alone to the same target. Anyone on Xcode 26.6 who builds the demo, or an app pointed at a local checkout of maqs, gets the error. For a package resolved from its URL, SE-0480 says SwiftPM strips the manifest's warning settings; whether Xcode 26.6 does so was not tested.

**Decision.** `Package.swift` sets no warning flag. CI makes warnings errors from the command line: `swift build -Xswiftc -warnings-as-errors` and `swift test -Xswiftc -warnings-as-errors` in the `macos` job, and `SWIFT_TREAT_WARNINGS_AS_ERRORS=YES` on the simulator leg's `xcodebuild test`. The demo app's target keeps `SWIFT_TREAT_WARNINGS_AS_ERRORS = YES` in its project file.

**Verified on 2026-10-30.**

| Fact | Verified value | Source |
|---|---|---|
| Xcode 26.6 and the manifest flag | the demo build fails in `MaqsCore`, `MaqsData` and `MaqsPMTiles`; `MaqsCore` reports the conflicting options | `swift.yml` run on `macos-latest` |
| The setting for dependencies | `-suppress-warnings` "is mutually exclusive with other warning control flags"; for remote targets SwiftPM strips the manifest's warning flags and adds `-suppress-warnings`; local dependencies are not named | SE-0480 (swift-evolution `proposals/0480-swiftpm-warning-control.md`) |
| Xcode 26.6 without the manifest flag | the demo builds, and the package's targets still pass on macOS and the simulator with the command-line flags | `swift.yml` run on `macos-latest` |
| Xcode 27 and the manifest flag | a clean demo build passes `-warnings-as-errors` and no `-suppress-warnings` to `MaqsCore` | local build |
| The command-line flags | an unused variable in `MaqsCore` or in `MaqsCoreTests` fails `swift build -Xswiftc -warnings-as-errors` (with `--build-tests` for the test) and `xcodebuild … SWIFT_TREAT_WARNINGS_AS_ERRORS=YES build-for-testing`; without a flag `swift build` only warns | local build |

**Consequences.** A plain `swift build`, a plain `swift test` and a build in Xcode now only warn; the commands in CLAUDE.md and CONTRIBUTING.md pass the flag, as CI does. The package builds with the same flags for an app on Xcode 26.6 or 27, whether the app takes it from its URL or from a local checkout. The demo build in CI is the check that a dependency build keeps working.

**Rejected.** `SWIFT_SUPPRESS_WARNINGS=NO` on the demo's CI build only: not tested on 26.6, and the demo would still fail for someone opening it in Xcode 26.6. Xcode 27 for the demo step: hides the incompatibility instead of removing it. `unsafeFlags(["-warnings-as-errors"])`: a package with unsafe flags cannot be a versioned dependency (ADR 0014).

## 0019 — Towns and cities in the places layer

**Date:** 2026-11-25 · **Status:** accepted (owner decision, 2026-11-25); amends the brief's locked place tag set (*Locked decisions*, 5); amended 2027-01-01: isolated dwellings are left out (*Amendment*, below)

**Context.** The brief keeps named villages, hamlets and isolated dwellings, and no towns or cities. A sight-line app lists the towns along a bearing and names where the viewer stands after the settlement around them, and a city like Treviso or Belluno has no row today. The basemap already labels towns and cities, but its labels carry no id a query can return, so `Places` cannot find them.

**Decision.**
1. **Tags:** `place=city` and `place=town` nodes with a `name` tag become kinds `city` and `town`. They are in the `osmium tags-filter` list, and `place_kind` checks them with the other settlements. Unnamed ones are skipped, like every settlement.
2. **Package:** `MaqsData.PlaceKind` gains `.city` and `.town`.
3. **Map:** the places overlay draws towns and cities as a name only, as it draws villages (`StyleAssembler.settlementKinds`). The base map's own place labels still win label placement, so a town the basemap labels shows once.
4. **Versioning:** a new `kind` value keeps the places layer's version. It adds rows, not columns. A client that does not know the kind reads it as `.other("town")` and can still filter on it. `docs/data-format.md`'s compatibility rule says so.

**Consequences.**
- **Every region's places file grows by its towns and cities:** a few hundred rows for Triveneto. A city with a `wikidata` tag ranks like a notable peak (`rank_score` 1000 + `ele`). The `expect.places` ranges are re-measured with the next real build.
- **Older clients:** an older `MaqsUI` draws towns as markers with the generic pictogram, and an older `MaqsData` returns them as `.other`. No package version is tagged yet, so no released client is affected.
- **The demo** shows towns and cities with the settlement symbol.

**Rejected.**
- **`place=suburb` and `place=quarter`:** they name parts of a city, not the place a viewer would say they stand in, and there are many more of them.
- **Leaving towns to the apps:** an app cannot query the basemap's labels, and a gazetteer of its own would duplicate the places layer.

**Amendment (2027-01-01): isolated dwellings are left out.** OpenStreetMap defines `place=isolated_dwelling` as one or two households. A named row of that kind, with its exact position and a text search over it, says where somebody lives, and no feature of the package needs it. A hamlet is a settlement of several households and stays.

- **What goes:** the kind `isolated_dwelling`. `place=farm`, the other tag for a single home, was never in the layer and stays out. A node that carries one of these tags and is also a hut, a shelter, a pass or a peak is kept as that.
- **How many:** 149,368 of the 750,629 rows in the nineteen regions of `data-2027-01`, 20 %. Regions overlap, so these are 86,207 different places. It is half of the rows in Emilia-Romagna and Tuscany, 14 % in Triveneto and 4 % in Croatia.

  | `kind` | Rows in `data-2027-01` | From now on |
  |---|---|---|
  | `hamlet` | 223,216 | kept |
  | `peak`, `volcano`, `saddle` | 205,926, 104, 29,180 | kept |
  | `isolated_dwelling` | 149,368 | left out |
  | `village`, `town`, `city` | 84,069, 3,618, 208 | kept |
  | `shelter`, `alpine_hut`, `wilderness_hut` | 33,318, 2,323, 1,087 | kept |
  | `pass` | 18,212 | kept |

- **No exception for a dwelling with a `wikidata` tag** (8,011 of the rows) or a tag such as `tourism=guest_house` (5 of 21,446 in the north-east Italy extract of 2026-11-24). Either can still be somebody's home, and a rule of one tag is easy to check.
- **`expect.places`** is measured again for every region, 0.6 to 2 times the new count. The old minimum would have refused Emilia-Romagna and Tuscany.
- **The version stays 1:** rows go, no column changes. `PlaceKind.isolatedDwelling` and the map's treatment of it stay, because installed files still have such rows. A published release isn't edited, so a region loses them with its next build.
- **Not covered:** the basemap is VersaTiles' build of OpenStreetMap, cut as it is, and its own label layer can name such places too.

## 0020 — A region's places cover its box

**Date:** 2026-11-25 · **Status:** accepted (owner decision, 2026-11-25); amends the budget "one Geofabrik download per run" and the single-extract release workflow (ADR 0013), and 0016's decision 11 (its reasoning holds); amended 2026-12-23: each leg gets only its own extracts (*Amendment*, below); the regions of 0037 choose their neighbours more narrowly than decision 4

**Context.** A region's terrain is cut by its box plus a tile ring, and its places are cut by its admin polygons. A line of sight from inside a region crosses the border long before it leaves the terrain. From Treviso, Triveneto's terrain reaches the Großglockner, 160 km away in Austria, but no place there has a name. Monte Adamello in Lombardy and the Julian Alps in Slovenia are the same. The Geofabrik extract every region is cut from, `europe/italy/nord-est`, does not even hold those places: its edge runs near 46.7° N north of the Piave.

**Decision.**
1. **Configuration:** a region may set `places: { extent: bbox, neighbours: [<extract>, …] }`. Its places are then every place in its box, read from its own extract and each neighbour. The default, `extent: clip`, keeps today's cut. Neighbours need `extent: bbox`, and `extent: bbox` needs `osm.geofabrik`.
2. **The cut** (`maqs.osm.extract.places_pbf`):
   - each extract is tag-filtered, then cut with `osmium extract --bbox` to the region's box;
   - `osmium merge` joins the cuts. A node two extracts share (Geofabrik's polygons overlap at borders) comes out once when both extracts hold the same version, and once per version when they were cut at different times (osmium's own warning); the places step keeps each node's newest version;
   - every step is cached in the region's directory, never beside the shared extract, so a CI cache of the extracts never carries a file filtered with old expressions.
3. **Scope:** trails and curvature keep the admin clip. A trail relation already stays whole across the border (ADR 0006); road curvature outside the region is not this change.
4. **The neighbours** of each region are the extracts whose Geofabrik `.poly` meets its box, checked against the polygons on 2026-11-25:
   - `triveneto`: Austria, Slovenia, Switzerland, `italy/nord-ovest`, Croatia;
   - `veneto`: Austria, `italy/nord-ovest`;
   - `friuli-venezia-giulia`: Austria, Slovenia;
   - `trentino-alto-adige`: Austria, Switzerland, `italy/nord-ovest`.

   Where a polygon's buffer meets a box only over the sea (Croatia for Veneto and Friuli), it is left out.
5. **The release workflow** downloads every extract `regions.yaml` names, `maqs regions --json`'s `geofabrik_extracts`, once per run. It caches them together under a key made from Geofabrik's published MD5s, so a file is fetched again only when Geofabrik replaces it. `pipeline.yml`'s smoke job keeps its own cache of the nord-est extract.

**Consequences.**
- **Downloads:** a monthly run now downloads about 2.4 GB more from Geofabrik: Austria about 779 MB, Switzerland 526 MB, `italy/nord-ovest` 569 MB, Slovenia 300 MB, plus Croatia (sizes from 2026-11-25). That happens once a month, cached, and only when Geofabrik's files change. Every region leg restores all of them.
- **Larger places files:** each region's places file grows by the places in its box beyond its polygons. A region's box now names places of its neighbours too: Veneto's box holds most of Trentino. Overlapping regions already deduplicate by `PlaceID` in `MaqsData`, and the overlay draws overlaps once per region (ADR 0017). The `expect.places` ranges are re-measured with this change's first real build.
- **No new layer version:** the format is unchanged; rows change, not columns.
- **Measured** by a places-only run of `build-maps.yml` on 2026-11-26 (run 45720277070, nothing published), with the town and city kinds of ADR 0019:

  | Region | Places before | Places now | `expect.places` |
  |---|---|---|---|
  | `triveneto` | 29,198 | 43,610 | 26,000–87,000 |
  | `veneto` | about 13,400 | 24,556 | 14,700–49,000 |
  | `friuli-venezia-giulia` | — | 11,056 | 6,600–22,000 |
  | `trentino-alto-adige` | — | 20,309 | 12,000–40,600 |

  - **Contents:** Triveneto's file now holds the Großglockner (3,798 m), Triglav, Treviso as a `city` and Belluno as a `town` (224 towns and 15 cities in all).
  - **Sizes:** 6,807,552 bytes for the SQLite file, 11,148,125 for the overlay.
  - **Ranges:** each is the measured count × 0.6–2, ADR 0011's rule. The old ranges failed Veneto and Trentino-Alto Adige.

**Rejected.**
- **A buffered admin polygon:** it needs geometry code, which ADR 0010 rejected, and a buffer has no natural width. The box is where the terrain is.
- **Geofabrik's `europe/alps` extract (2.2 GB):** one download, but no Istria and no plains beyond the border.
- **Austria only:** the reference line's hidden peak, and nothing toward Slovenia, Switzerland or Lombardy.

**Amendment (2026-12-23): each leg gets only its own extracts.** This replaces decision 5 and the "Every region leg restores all of them" above. A run downloads the extracts its targets need, in one job since 2026-12-24 (ADR 0013), and a region's leg keeps its own extract and its places' neighbours, nothing else. They are no longer cached between runs. The reasons and the recovery from a failed download are in ADR 0013's amendment of the same day.

## 0021 — Land cover as its own layer

**Date:** 2026-11-26 · **Status:** accepted (owner decision, 2026-11-26); amends ADR 0004's basemap source and the brief's basemap line (*Locked decisions*), and ADR 0001's pinned `shortbread_version`

**Context.** VersaTiles retired `osm-landcover.versatiles` in November 2026; the URL answers 404, so no region can be built. Checked on 2026-11-26:
- `download.versatiles.org/osm-vector/osm-vector.versatiles` (66.6 GB) is OSM alone, Shortbread **1.1** (`tile_schema` `shortbread@1.1`), z0–14, brotli. The online `tiles.versatiles.org/tiles/osm` serves the same, attributed to OpenStreetMap only.
- `download.versatiles.org/landcover-vector/landcover-vector.versatiles` (4.4 GB) and online `tiles.versatiles.org/tiles/landcover-vector` hold the land cover: one MVT layer, `landcover`, with one attribute, `kind`, z0–10, `tile_schema` `versatiles/landcover@1.0`. Each ESA WorldCover 2021 class becomes a Shortbread `kind` (tree cover `forest`, cropland `farmland`, built-up `residential`, bare `bare_rock`, moss and lichen `heath`, shrubland `scrub`, grassland `grassland`, herbaceous wetland `marsh`, mangroves `swamp`, snow and ice `glacier`, water `water`), OSM's land use is burned in, and the sea is a hole for Shortbread's `ocean`. Attribution: © OpenStreetMap contributors and ESA WorldCover 2021 (CC BY 4.0); from its version 4 the tileset is ODbL as well.
- VersaTiles' guidance (the `landcover-vectors` README, *Using it with OSM*): two vector sources; draw the background, then a copy of each OSM land and water fill reading `landcover`, opaque to z12 and fading to 25 % by z14, then OSM's ocean and everything else.
- `elevation.versatiles` now redirects (301) to `elevation-raster/elevation-raster.versatiles`.
- Shortbread's versioning policy: "A style written for version X.Y of the schema should work on any tilesets with the same MAJOR version and an equal or greater MINOR version"; a minor version only adds layers, fields and kinds.
- `versatiles` 5.0.0 does not know the `versatiles/landcover@1.0` schema and writes such an archive with an empty TileJSON; 5.6.0 added it. 5.16.0 is the newest release (2026-11-25) and Homebrew's.

**Decision.**
1. **A `landcover` layer**, `layer_schema_version` 1: `<region>-landcover.v1.pmtiles`, cut from `landcover-vector.versatiles` by the region's box and border, gzip, z0–10. It is a standard layer: every region the pipeline builds has it, and `--layers` defaults to `basemap,landcover,terrain,trails,places,curvature`. Base packs stay basemap only.
2. **The basemap** is cut from `osm-vector.versatiles` and keeps version 1: Shortbread 1.1 is forward-compatible with 1.0 styles, so `shortbread_version` becomes `"1.1"` (the manifest schema accepts `"1.0"` and `"1.1"`, so earlier manifests still validate) and the `sources.json` basemap schema stays `shortbread-1.0`, the style contract it promises. The basemap loses the land cover it had inside it; the land cover layer brings it back.
3. **The manifest** lists `landcover` as an optional region layer in its schema, so releases from before it still validate as a `--previous`.
4. **`sources.json`** gains an optional `landcover` list (schema `versatiles-landcover-1.0`, format `mvt`). A client decodes a file without it as having no land cover source, so the bundled and cached copies from before keep working. Credits move with the data: the online basemap source is credited to OSM alone, land cover to OSM and "ESA WorldCover 2021 (CC BY 4.0)", the string the TileJSON now gives. The manifest keeps the ESA credit on the basemap too: basemaps cut from `osm-landcover` hold WorldCover and can still be installed or bundled, and an installed basemap is credited from the manifest. On a newer basemap that over-credits, which is harmless.
5. **`MaqsCore`:** `Layer.landcover`; `OnlineSources.landcover`, empty when the file has none.
6. **`MaqsUI`:** a third tile template and gateway layer. The style has a `landcover` vector source and VersaTiles' fills, added by `map_style.py` (a copy of each `land-*` fill and of `water-area`, between `slot-below-fills` and `water-ocean`, taking the fill's colour). With `.landcover` configured, the source points at the online land cover, or at the reserved host when there is none; without it, the source and its fills are removed. Inside an installed region with no land cover file (a pack from before this change) its tiles are empty, never fetched: the no-network rule holds. A template on the reserved host never becomes an online URL. Credits order: basemap, land cover, terrain, trails, places.
7. **Tools:** `versatiles` is pinned to 5.16.0.

**Consequences.**
- **Size:** Triveneto's land cover measured 8,210,726 bytes (328 tiles, z0–10, border 1) on 2026-11-26; the `test` region's is 331,355 bytes. The `test` basemap went from 1,617,480 to 1,544,912 bytes without its land cover.
- **Terrain from `elevation-raster`:** the old URL redirects there, so this is upstream's change, not a choice. The same Mapterhorn data, still terrarium WebP 512 px z0–12, re-encoded: at the `test` region's 625 golden points the elevations moved by at most 0.25 m (mean 0.09 m), and the `test` file grew from 1,496,730 to 2,498,557 bytes (×1.67). The real regions shrank, measured in `data-2026-11` against `data-2026-10`: Triveneto 291.2 → 240.1 MB, Veneto 163.7 → 137.3, Friuli Venezia Giulia 87.7 → 76.8, Trentino-Alto Adige 172.8 → 147.2. The `test` region is a few low-zoom tiles and says nothing about size.
- **Apps** add `.landcover` to their configured layers to draw it. An app that does not keeps a correct map with OSM's own fills only, which are sparse below z10.
- **Packs installed before this change** have no land cover file, but their basemap still holds WorldCover's colour at low zoom. Inside such a region the land cover source answers empty, never online. Against a release with land cover, the catalog offers the pack as an update (its basemap and terrain files changed too); against an older manifest it stays installed.
- **Old clients** keep working: they read `basemap.v1` (now without land cover at low zoom), ignore the `landcover` key in `sources.json` and the manifest, and decode `shortbread_version` as a string.
- **Fixtures** are regenerated: the `test` region gains `test-landcover.v1.pmtiles`, and the basemap and terrain are cut from the new containers.

**Rejected.**
- **Merging land cover into the basemap file:** one file per region again, but VersaTiles ships two containers and draws them as two sources; merging vector tiles is a tool and a format of our own to maintain.
- **A basemap version bump:** Shortbread 1.1 needs none by its own policy, and a bump would carry `basemap.v1` files for a release with nothing to gain.
- **No land cover:** the map below z10 would be flat background with OSM's few fills, and VersaTiles' own styles draw it.

---

## 0022 — Build vs adopt review, December 2026

**Date:** 2026-12-03 · **Status:** accepted (the 51 keep verdicts); rows 1, 36, 42, 46, 48, 56 and 58 ruled in ADR 0034 (2026-12-03); rows 38 and 49 are contested and keep the status quo

**Context.** The package uses Apple's frameworks and one third-party package, MapLibre (ADRs 0003, 0017), and the pipeline a few Python packages and four CLIs (ADRs 0001, 0010, 0012, 0013). Most of the hand-written general-purpose code had never been compared with an Apple API or a package, and several dependencies had no recorded licence, upkeep or exit cost. Between 2026-11-27 and 2026-12-02 each such subject was weighed in both directions: Apple's frameworks and the Swift and Python standard libraries first, then the packages that do the same job, against the local code. Each verdict then met an argument for the opposite verdict. Package facts (licence, latest release, upkeep, dependencies) were read from PyPI, GitHub, the Swift Package Index and Apple's developer documentation on 2026-12-02 unless a row or an amendment says otherwise; probes ran on macOS 27 with Swift 6.4.2. A package meets the maintenance bar when it had a commit or a release in the 90 days before it was read. A verdict whose opposite argument found a decisive flaw, or on which two reviews disagreed, is contested and keeps the status quo.

**Decision.** One row per subject: 51 keep ours, 7 switch, adopt, remove or update, 2 contested. "State" is the state on 2026-12-03: "done" names the file that shows it, "recorded" the ADR that holds the comparison, and "open" what is left and why. A dash means nothing is left to do.

| # | Subject | Verdict | Reason | Would change it | State |
|---|---|---|---|---|---|
| 1 | Gzip member parsing, trailer scan, CRC-32 (`MaqsPMTiles/Gzip.swift`) | switch to the system zlib (proposed) | about 110 hand-written lines leave a parser of untrusted bytes; zlib finds the exact end of the stream and accepts what the pipeline's `zlib` accepts | — | open: contradicts the brief's "gzip via Compression", so the owner decides; CI's Xcode 26.6 not tried (ADR 0015 amendment) |
| 2 | Gzip trailer fast path | keep ours | output byte-identical on 237 real tiles, and Compression stays | row 1 adopted, which replaces it | done: `Gzip.swift` tries the last 8 bytes before it scans; a CRC over the raw bytes is not done |
| 3 | Swift PMTiles v3 reader (`MaqsPMTiles`) | keep ours | no Apple API; pmtiles-swift returns tiles still compressed; ImmersiveMap's reader has `package` access; `pmtiles.hpp` throws C++ exceptions | a maintained Swift reader with caps, typed errors and inflated tiles | recorded: ADR 0015 amendment |
| 4 | Varints and Hilbert tile ids | keep ours | no Apple LEB128 or Hilbert API; a few dozen bounded lines | such an Apple API | — |
| 5 | Python `pmtiles_header.py`, `pmtiles_reader.py` | keep ours | PyPI `pmtiles` has no caps or bounds checks, so the release gate would be weaker | the package gaining caps and bounds checks | recorded: ADR 0010 amendment |
| 6 | Test `PMTilesWriter`, `GzipMember` | keep ours | builds hostile archives on demand; third-party test dependencies are barred | that rule changing | — |
| 7 | Polyline6 decoder (Swift) | keep ours | the packages accept truncated input; ours has typed errors and range checks | a package with typed errors and range checks | recorded: ADR 0010 amendment |
| 8 | Polyline6 test encoder (Swift) | keep ours | the packages round half away from zero; the pipeline rounds half to even | a package rounding half to even | recorded: ADR 0010 amendment |
| 9 | Polyline codec (Python) | keep ours | `polyline` 2.0.5 would move about 5 % of vertices by 1e-6° and force new fixtures and golden files, to save 44 lines | `polyline` rounding half to even | recorded: ADR 0010 amendment; open: no test pins the rounding of a tie |
| 10 | Geodesy, two Swift copies (`MaqsData`, `MaqsTerrain`) | keep ours | `CLLocation.distance` differs from the documented sphere by up to 2.9e-3; the packages use other radii or add a dependency to two products | a third copy (then an internal target, by ADR) | recorded: ADR 0015 amendment; open: the two copies do not name each other |
| 11 | Nearest point, point along a line (`MaqsData`) | keep ours | within 0.56 % of the pipeline's `along_m` on one vertex pair; the packages differ more | a package closer to `along_m` | — |
| 12 | Destination and intermediate point (`MaqsTerrain`) | keep ours | no CoreLocation API; MapKit is excluded | such a CoreLocation API | — |
| 13 | Coordinate validity | keep the explicit `isFinite` check | Apple documents only the ranges for `CLLocationCoordinate2DIsValid`; NaN reaching MapLibre is a crash Swift cannot catch | Apple documenting NaN | done: one check in `MaqsUI`, `isOnEarth` (`GeoJSONInput.swift`) |
| 14 | Python haversine, length, resampling, vertex merge | keep ours | `haversine` fails the maintenance bar; pyproj and geographiclib solve an ellipsoid the format does not use | the format moving to an ellipsoid | recorded: ADR 0010 amendment |
| 15 | Three-point circle (Swift and Python) | keep ours | tied by `data-golden.json`; no package uses the pipeline's local plane | the golden tie going | recorded: ADR 0010 amendment |
| 16 | Web Mercator tile math (Swift), `TileRouter.tileBox` | keep ours | gis-tools clamps the latitude and maps 180° to the last column, against the sampling rule of `data-format.md` | a package that follows that rule | recorded: ADR 0015 amendment |
| 17 | Web Mercator tile math (Python, two copies) | keep ours; `terrain_hd.py` to reuse `lonlat_to_pixel` | `mercantile` fails the maintenance bar; `morecantile` pulls in four packages | ADR 0024's change 6, which removes `terrain_hd.py`'s copy | open: `terrain_hd.py` keeps its own copy |
| 18 | Bounding boxes | keep ours | a public type shared by the products would break their independence | an ADR that shares a type across products | — |
| 19 | `DownloadSession` | keep ours | async URLSession runs no background session; Background Assets needs an app extension; Alamofire supports no background session; Tiercel is iOS only and Swift 5 | async URLSession gaining background sessions | done: `countOfBytesClientExpectsToReceive` set on every task; open: resume data read through `URLError.downloadTaskResumeData` |
| 20 | Background-session hand-off | keep ours; a `@MainActor` UIKit entry; SwiftUI's `BackgroundTask.urlSession` after the device walk | removes `nonisolated(unsafe)` from apps; the SwiftUI path is unverified on a real relaunch | the device walk | open: a public API change, the owner's (ADR 0017) |
| 21 | Manifest and `sources.json` cache against `URLCache.shared` | keep `CachedDocument`; set `urlCache = nil` | a probe showed a `.always` refresh answered from the shared cache | — | recorded: ADR 0014 amendment; open: `urlCache = nil` |
| 22 | Tile gateway (`URLProtocol`) | keep ours | MapLibre's network delegate is `:nodoc:` and cannot answer a request; the 7.x plugin API covers style layers only | a public MapLibre hook that answers requests | recorded: ADR 0017 amendment |
| 23 | `RateLimitPause`, `CoolDown` | keep ours; add a `Retry-After` floor | swift-async-algorithms has no backoff; a retry per call is the tight loop ADRs 0014 and 0015 reject | a provider `Retry-After` above 60 s | open: the floor is a code change (ADR 0001 amendment) |
| 24 | Online terrain disk cache | keep Apple's `URLCache` | a third-party disk cache would rebuild `URLCache` | — | open: a way to clear it is a public API change |
| 25 | `AsyncLimiter` | keep ours | `httpMaximumConnectionsPerHost` limits connections, not requests over HTTP/2, and cannot skip queued requests after a 429; groue/Semaphore fails the maintenance bar | an Apple request limiter | recorded: ADR 0015 amendment |
| 26 | `Connectivity.updates()` over `NWPathMonitor` | keep ours | how long the monitor's own iteration lives is undocumented, and its iterator is not `Sendable` | Apple documenting both | — |
| 27 | Test `StubServer`, `StubGate` | keep ours | OHHTTPStubs and Mocker fail the maintenance bar and register globally; Replay has no delays, transport errors or gate | the test-dependency rule changing | — |
| 28 | SQLite wrapper and binding | keep ours | GRDB is healthy but breaks the dependency budget and product independence, for about 180 lines | the budget allowing GRDB in `MaqsData` | recorded: ADR 0016 amendment |
| 29 | FTS5 query quoting | keep ours | GRDB's `FTS5Pattern` has other tokenizer and prefix rules and no ß/ss rule, and creates throwaway databases | GRDB adopted, and matching | recorded: ADR 0016 amendment |
| 30 | SHA-256 file verification | keep CryptoKit, streaming | a mapped `Data` turns a truncated file into a SIGBUS | — | recorded: ADR 0014 amendment; done: one autorelease pool per 1 MiB read (`FileHash.swift`) |
| 31 | Atomic install, `pack.json`, sweep | keep `rename(2)` and `.atomic` writes | `replaceItemAt` promises no data loss but not atomicity | an Apple atomic-replace API | recorded: ADR 0014 amendment |
| 32 | Decoded terrain tile LRU (`TileCache`) | keep ours; add the memory-pressure source | `NSCache`'s limit is not strict, its order is not guaranteed, and it is not `Sendable`; LRUCache fails the maintenance bar | `NSCache` gaining a strict byte limit, LRU order and `Sendable` | done: ADR 0015's 2026-12-02 amendment |
| 33 | Terrarium image decoding | keep ImageIO; signature plus `CGImageSourceGetType`; `kCGImageSourceAllowableTypes` once the floor is 27 | the allow-list key exists only from iOS and macOS 27; `CGImageSourceSetAllowableTypes` is process-wide | the deployment floor reaching 27 | done: `TerrariumDecoder.swift` (ADR 0025) |
| 34 | Pipeline SQLite output | keep the standard library's `sqlite3` | sqlite-utils brings 7 runtime requirements | — | — |
| 35 | Pipeline terrarium decoding and tile LRU | keep Pillow and `OrderedDict`; `formats=("WEBP", "PNG")` | no standard-library WebP decoder; `lru_cache` on a method holds `self` | a standard-library WebP decoder | done: `terrain_sampler.py` (ADR 0025) |
| 36 | Pipeline file hashing | switch to `hashlib.file_digest` (proposed) | the same digests and speed (probed); one helper for two loops | — | open: ADR 0024, change 1 |
| 37 | `tools.py` subprocess helper | keep ours | plumbum and sh check no pins and would save about 25 lines | a library that checks pins | done: tool output read as UTF-8 with replacement (`tools.py`) |
| 38 | `schemas.py` ECMA pattern handling | contested: status quo | `.` already differs (a CR or U+2028 passes); regress is one more compiled dependency; low severity | the owner choosing option A or B | open: ADR 0024, change 2; ADR 0012 amendment |
| 39 | `map_style.py` | keep ours | `@versatiles/style` brings Node and npm for a script run a few times a year | style generation needing more | — |
| 40 | click CLI | keep click | an `argparse` rewrite costs more than dropping a package with no dependencies saves; typer is heavier | — | open: three `python -m` generators still use `argparse` |
| 41 | PyYAML, the `regions.yaml` format | keep; 6.0.4 with the move to Python 3.15 | `tomllib` would still need PyYAML for the tests; strictyaml fails the maintenance bar | — | open: 6.0.3 stays locked until that move |
| 42 | `regions.yaml` validation | adopt the existing jsonschema with a `regions.schema.json` (proposed) | one validation mechanism; misspelled keys refused | — | open: ADR 0024, change 3 |
| 43 | `manifest.py` assembly, atomic JSON writes | keep ours | atomicwrites is archived; two copies do not justify a helper | a third copy | open: `write_report` (`report.py`) leaves its `.tmp` when the write fails and does not pass `allow_nan=False`, which `write_manifest` has passed since 2026-10-16; `write_manifest` also leaves its `.tmp` |
| 44 | `cache.py` download cache | keep ours (urllib), hardened | pooch re-hashes every file and needs a sidecar request | — | done: https only, the final URL checked (`cache.py`, ADR 0025) |
| 45 | `report.py`, `validate.py`, `release.py` | keep ours | pydantic would be a second validation mechanism | — | — |
| 46 | Build backend hatchling | remove; uv's `uv_build` once uv is pinned (proposed) | ends the unhashed backend fetch in the release job | — | open: ADR 0024, change 4; the uv pin first |
| 47 | MapLibre Native | keep | no Apple renderer draws Shortbread vector tiles or reads PMTiles; MapKit is excluded | such an Apple renderer | recorded: ADR 0023 |
| 48 | MapLibre 6.31.0 to 7.1.x | update before v0.1.0, or record "stay on 6.31.0 until …" | 6.x has stopped; no Swift API change; both MapLibre traps of ADR 0017 hold at 7.1.0 | the owner's choice | open: ADR 0017 amendment |
| 49 | Lines and markers as GeoJSON | contested: status quo plus the marker guard | native features skip the JSON text but move the tests to the simulator; the MapLibre half is unmeasured | a device measurement where `MLNShape(data:)` dominates | done: the marker guard (`MaqsMapView+Coordinator.swift`); open: the switch (ADR 0017 amendment) |
| 50 | pyosmium | keep; 4.3.2 with the move to Python 3.15 | no standard-library PBF reader | — | open: 4.3.1 stays locked until that move |
| 51 | jsonschema | keep; jsonschema-rs as the alternative | jsonschema-rs is 0.x and would change the error objects; fastjsonschema lacks draft 2020-12 | jsonschema-rs 1.0 | recorded: ADR 0023 |
| 52 | pytest | keep; pin `==`; `minversion = "9.0"` | — | — | done: `pipeline/pyproject.toml` (ADR 0013's 2026-12-02 amendment) |
| 53 | ruff | keep; pin `==` | ruff promotes rules in minor releases | — | done: as row 52 |
| 54 | versatiles CLI | keep; check the Ubuntu install by digest | the `.deb` has only GitHub's digest | the tarball compared | done: `bootstrap.sh` checks the `.deb` against a pinned SHA-256 (ADR 0013 amendment) |
| 55 | osmium-tool | keep; GPL-3.0 in a separate process | pyosmium has no `smart` or `complete_ways` extract | pyosmium gaining them | recorded: ADR 0023 |
| 56 | Clip polygon `.poly` writer | adopt osmium's own OSM-file `--polygon` input (proposed) | about 45 lines and one osmium run less | — | open: the four real clips not compared; ADR 0024, change 5 |
| 57 | tippecanoe | keep 2.79.0; dated review | 2.80–2.82 are untagged, and maqs feeds it only its own GeoJSON | a tagged release after 2.79.0 | recorded: ADR 0023 |
| 58 | pmtiles CLI (go-pmtiles) | remove; build `terrain-hd` with versatiles (proposed) | one pinned tool fewer per CI leg, as ADR 0004 intended | a failed live equivalence run (then it stays) | open: needs a live run; ADR 0024, change 6 |
| 59 | Dependency records | keep everything; write the inventory | — | — | recorded: ADR 0023 |
| 60 | Demo sight-line maths | keep the demo's own in-sight test, not `Terrain.visibility` | `visibility` is quadratic (about 750 times the samples) and agrees only with `targetClearance: 0` | a public in-sight helper in `MaqsTerrain` | done: the pure part in `SightLine.swift`, which imports no UI framework |

The plans for the rows that are not "keep ours" are in other records:
- Row 1, gzip through the system zlib: ADR 0015's 2026-12-03 amendment.
- Rows 36, 38, 42, 46, 56 and 58, the pipeline's infrastructure: ADR 0024, which names the owner's decision in each.
- Rows 48, MapLibre 7.x, and 49, lines and markers: ADR 0017's 2026-12-03 amendment.

**Consequences.**
- This review adds and removes no dependency. The comparisons are recorded in the 2026-12-03 amendments to ADRs 0010, 0014, 0015, 0016 and 0017 and in ADRs 0023 and 0024.
- Open, because no part of the review could check them:
  - CI's Xcode 26.6 (Swift 6.3.3) for the Swift code the review proposed: the zlib reader, the `@MainActor` hand-off, the memory-pressure source and the ImageIO check (the last two landed in December 2026, tested locally with Xcode 27.2);
  - MapLibre 7.1.0: linking with Xcode 26.6, its privacy manifest in each slice, and the size it adds to an app;
  - the cost of `MLNShape(data:)` on a device, for today's GeoJSON path and for native features;
  - SwiftUI's `BackgroundTask.urlSession` on a real relaunch;
  - versatiles reading Mapterhorn's archives (row 58) and the cuts of the four real regions (row 56), which both need the network;
  - GitHub's `Cache-Control` on `raw.githubusercontent.com` and on the release redirect;
  - whether all of VersaTiles' elevation tiles are lossless WebP (`VP8L`); the `test` region's are (ADR 0015).

**2026-12-03:** row 48's update is done: MapLibre Native 7.1.0, `"7.1.0"..<"8.0.0"`, with its privacy manifest in each slice checked and the simulator suites passing (ADR 0017's amendment *MapLibre 7.1.0*). Still open from ADR 0034's ruling: the device walk; also open, a build with CI's Xcode 26.6 and the size MapLibre adds to an app.

---

## 0023 — Dependency inventory

**Date:** 2026-12-03 · **Status:** accepted

**Context.** ADRs 0001, 0010, 0012, 0013 and 0017 brought in the dependencies one at a time. No ADR lists them all, several have no recorded licence, upkeep or exit cost, and ADR 0010 quoted a Pillow version the lock no longer holds. ADR 0022 weighed each against Apple's frameworks, the standard libraries and local code. This is the inventory: one entry per direct dependency, with what it does here, the alternatives, its licence and upkeep, what it brings with it, how much of it is used and what leaving it would cost. Versions are as of 2026-12-03; the exact ones live in `Package.resolved`, `pipeline/uv.lock` and `PINS` in `pipeline/src/maqs/tools.py`. Releases and upkeep were read from PyPI, GitHub and the vendors' release pages on 2026-12-02.

**Decision.** Keep every dependency below, except the two whose removal ADR 0024 proposes, hatchling and go-pmtiles.

*The Swift package.*
- **MapLibre Native**, `maplibre-gl-native-distribution` (`Package.swift`, `"6.31.0"..<"7.0.0"`; 6.31.0 resolved, revision `13e41ab3d77ff5113e7e5d4ee87803b1f81f5683`). It draws the map in `MaqsUI`, on iOS only (ADRs 0001, 0003, 0017). Alternatives: MapKit's `MKTileOverlay` draws bitmap tiles only, so it cannot style Shortbread vector tiles or read PMTiles, and the owner ruled MapKit out on 2026-10-07; rendering tiles ourselves is out of scope. BSD-2-Clause. Upkeep: active, last push 2026-12-01; 6.31.0 (2026-09-11) is the last 6.x release and 7.1.0 the newest (ADR 0017's 2026-12-03 amendment). Platforms: iOS device and simulator slices, no macOS (ADR 0003). Swift 6: the headers carry no concurrency annotations, so `MaqsUI` adopts the map view's delegate with `@preconcurrency` and makes every call on the main actor (ADR 0017). Used: 15 distinct `MLN` symbols and `NSPredicate(mglJSONObject:)`; six files import it, all under `Sources/MaqsUI/Map/`, each with `internal import`, so no public declaration can name a MapLibre type. Transitive packages: none. Binary: the 6.31.0 zip is 10,312,052 bytes; the size it adds to an app is unverified, because that needs an app size report from an exported archive. Privacy manifest and signature: ADR 0017's 2026-12-03 amendment. Exit cost: the map view layer of `MaqsUI` rewritten for another renderer; the public API stays, since no public type is a MapLibre type.

*The pipeline's runtime packages* (`pipeline/pyproject.toml`, locked in `pipeline/uv.lock`).
- **click** 8.5.0 (BSD-3-Clause; 8.5.1, of 2026-11-06, is the newest). The `maqs` command (`cli.py`): one group of eight commands, path checks and the documented exit codes, driven in the tests by `CliRunner`. No dependencies of its own; Pallets, active. Alternative: `argparse`, with the path checks, the exit codes and the test runner written by hand, to drop a package that brings nothing else. Exit cost: that rewrite, moderate. Three `python -m` generators use `argparse` (ADR 0022, row 40).
- **PyYAML** 6.0.3 (MIT; 6.0.4, of 2026-11-20, is the newest, and only it has Python 3.15 wheels). Reads `config/regions.yaml` with `yaml.safe_load` in `config.py`, its one runtime call; the workflow tests parse YAML too. The standard library reads no YAML, and moving `regions.yaml` to TOML (`tomllib`) would change a documented format and leave PyYAML in the tests. Exit cost: small to moderate.
- **pyosmium** (`osmium`) 4.3.1 (BSD-2-Clause, on libosmium under BSL-1.0; 4.3.2, of 2026-10-18, is the newest, and only it has Python 3.15 wheels). Reads the OSM data of the trails, places and curvature steps; the tests write their fixtures with it. It brings `requests` and its four dependencies, which only its replication tools use. The standard library reads no PBF, and doing it by hand is a large subsystem. Exit cost: large.
- **Pillow** 13.0.0 (MIT-CMU; released 2026-10-16, the newest on 2026-12-02). Decodes terrain tiles in `osm/terrain_sampler.py`, as WebP or PNG only (ADR 0025). No dependencies; the standard library has no image decoder. Exit cost: moderate.
- **jsonschema** 4.26.0 (MIT; the newest, of 2026-01-07). Validates the manifest and `sources.json` against `config/schemas/` (`schemas.py`, ADR 0012). It brings five packages under MIT or PSF licences, among them the compiled `rpds-py`. Alternatives: fastjsonschema implements drafts 04, 06 and 07, not 2020-12; jsonschema-rs 0.64.0 (MIT, 2026-12-01) supports 2020-12 but is pre-1.0, compiled, and replaces the regex engine whose differences `schemas.py` works around. Revisit at jsonschema-rs 1.0. Exit cost: moderate.

*The pipeline's development tools* (the `dev` group).
- **pytest** `==9.1.1` (MIT; 9.2.0, of 2026-10-27, is the newest) and **ruff** `==0.17.0` (MIT; 0.17.6, of 2026-11-19, is the newest), pinned exactly by ADR 0013's 2026-12-02 amendment. Ruff was raised to `==0.17.8` on 2026-12-26 (Dependabot's pull request #11), which reported nothing new on the pipeline. Pytest was raised to `==9.2.0` the same day (#10), after two tests stopped comparing lists of points with one `pytest.approx`, which 9.2.0 refuses. `unittest` lacks the fixtures, the parametrisation and the `--run-network` option the suite uses; ruff is one tool where the alternative is black, flake8 and isort, and it promotes rules in minor releases. Exit cost: large for pytest, small for ruff.
- **hatchling**, the build backend (`[build-system]`, no version). uv does not lock build requirements, so every `uv sync` that installs `maqs` resolves hatchling (1.33.0, MIT, on 2026-12-02) and its five dependencies without hashes, in the release job too. ADR 0024 proposes uv's bundled `uv_build` instead.

*The pipeline's CLIs* (`PINS`, and `pipeline/bootstrap.sh`, which checks each Ubuntu download and clone: ADR 0013's 2026-12-03 amendment).
- **versatiles** 5.16.0 (MIT). Cuts the basemap, land cover, terrain and base packs from remote containers (`steps/tiles.py`); the tool of the one provider (ADR 0004). Very active: November 2026 brought 11 releases and 5.17.0 came out on 2026-12-02, so the pin moves often, and Homebrew on macOS installs each new release, so `check-tools` fails locally until the pin follows. Exit cost: large, a change of provider.
- **osmium-tool** 1.19.1 (GPL-3.0, on libosmium under BSL-1.0). Filters, cuts and merges the Geofabrik extracts (`osm/extract.py`). It runs as a separate process and is never linked into or shipped with anything maqs publishes, so its licence reaches neither the data nor the package. pyosmium has no polygon or bbox extract with osmium's `smart` and `complete_ways` strategies. Exit cost: large.
- **tippecanoe** 2.79.0 (BSD-2-Clause). Builds the trails and places overlays (`overlay.py`). 2.79.0 (2025-07-24) is its last tag: the changelog on `main` reaches 2.82.0, but 2.80.0, 2.81.0 and 2.82.0 have no tag. Their fixes include memory-safety fixes in its JSON reader, which matter little here, since it reads only the pipeline's own GeoJSON. versatiles cannot tile GeoJSON. Review again when a tag after 2.79.0 appears. Exit cost: large.
- **go-pmtiles** 1.31.2 (BSD-3-Clause, the newest). Used only for the opt-in `terrain-hd` layer (`steps/terrain_hd.py`), which no publishing run builds. ADR 0024 proposes removing it.

**Consequences.** The exact versions stay in the lockfiles and pins. A major version bump of a dependency listed here adds a dated line to this ADR in the same commit, and a new dependency gets its own ADR. ADR 0010's Pillow line is corrected by its 2026-12-03 amendment.

**2026-12-03:** hatchling is removed; the build backend is uv's own `uv_build` (ADR 0024 change 4).

**2026-12-03:** MapLibre Native moves to 7.1.0 (`"7.1.0"..<"8.0.0"`, revision `51a47dd173ffa4218826e1631b560bb1143f528a`), as ADR 0034 ruled. Its zip is 166,524,092 bytes because it now carries the debug symbols; the device binary is 7,962,768 bytes. Details in ADR 0017's amendment *MapLibre 7.1.0*.

**2026-12-24:** the range is 7.1.x (`.upToNextMinor(from: "7.1.0")`), because `MapNetwork` calls MapLibre's cache size method without the completion its header asks for (ADR 0017, *MapLibre's count*). A newer minor version needs that checked first.

---

## 0024 — Pipeline infrastructure: what stays ours, and six proposed changes

**Date:** 2026-12-03 · **Status:** accepted (what stays ours); changes 1–6 ruled in ADR 0034 (2026-12-03)

**Context.** ADR 0022 weighed the pipeline's own infrastructure (its rows 36–46, 56 and 58) against the Python standard library, the packages the pipeline already uses and other packages. This ADR records the verdicts that keep our code and the plans of the six that would change it. Package facts were read from PyPI, GitHub and the projects' documentation on 2026-12-02; probes ran on that day or, where stated, on 2026-12-03.

**Decisions: what stays ours.**
- `tools.py`, the one subprocess helper: plumbum 2.0.2 and sh 2.4.0 (both MIT) check no version pin and would save about 25 lines.
- `map_style.py`: VersaTiles' `@versatiles/style` would bring Node and npm into the repository for a script run a few times a year.
- The click CLI (ADR 0023).
- `manifest.py` and its atomic JSON writes: atomicwrites (MIT, last release 2022-07-08) is archived, and two writers do not justify a shared helper.
- `cache.py`: pooch 1.9.0 (BSD-3-Clause) hashes a cached file again on every use and needs a sidecar request per extract, where `cache.py` trusts a finished download it checked once against Geofabrik's MD5.
- `report.py`, `validate.py` and `release.py`: pydantic 2.14.4 would be a second validation mechanism beside the JSON Schemas, which are the published source of truth.

**Decisions: proposed changes.**
1. **File hashing (ADR 0022, row 36).** `validate.sha256` and `cache.md5_of` each read a file in chunks by hand. `hashlib.file_digest` gives the same digests at the same speed (probed on an empty file, a 5 MB file and a 256 MiB file). Plan: tests first, that both functions equal `hashlib` over the bytes of an empty and a multi-chunk file; one helper, `file_hexdigest(path, digest=hashlib.sha256)`, in `cache.py`; both functions kept as one-line callers, MD5 through `lambda: hashlib.md5(usedforsecurity=False)`. `validate.sha256` computes the checksums the manifest publishes, so the change touches the release gate and waits for the owner. Rollback: revert.
2. **Patterns and the ECMA dot (row 38, contested).** In ECMA-262, which JSON Schema's `pattern` follows, `.` matches no line terminator (LF, CR, U+2028, U+2029); in Python's `re` it matches everything but LF, and `schemas.py` rewrites only a final `$`. So the `tiles` pattern of `config/schemas/sources.schema.json` accepts a template with a CR or a U+2028 before its `{y}`, which an ECMA-262 validator rejects (checked through `maqs.schemas.validate` on 2026-12-03). The severity is low: the file is edited by the maintainer and reviewed, and no harm was shown. Two options, both the owner's:
   - **A.** Adopt regress 2026.9.1 (MIT, no dependencies, wheels for Python 3.12 and 3.15; Python bindings of the Rust `regress` engine for ECMA regular expressions; check-jsonschema already uses it beside jsonschema) and match with `regress.Regex(pattern).find(instance)` inside `_ecma_pattern`, after tests for a CR and a U+2028 that fail today. It is a new compiled dependency, so it needs its own ADR and `uv lock --upgrade-package regress`, and the real `sources.json` and the fixture manifest must still validate.
   - **B.** No package: a test over `config/schemas/` that refuses a bare `.`, and a `tiles` pattern that excludes the four line terminators. That changes the schema of a production file, best together with ADR 0031.
3. **A schema for `regions.yaml` (row 42).** Since December 2026 `config.py` refuses a malformed `osm`, `clip` or name by hand, but it still accepts a misspelled key without a word: with `bbox_bordr` in a region and `hd_max_zom` at the top level, `load_config` accepts the file and ignores both keys (probe, 2026-12-03). Proposed: `config/schemas/regions.schema.json` (draft 2020-12, `additionalProperties: false`), checked with the existing jsonschema right after `yaml.safe_load`. The schema owns shape, enums and ranges; Python keeps the defaults, the reserved ids and the rules that span fields. Plan: tests first, keeping every existing rejection and adding one per new rejection, among them an unknown key at each level; about 15 message assertions change, in their own commit with the reason; `load_config` turns a schema error into a `ConfigError` that names the region; `config.py`, `schemas.py`, `osm/extract.py` and `cli.py` change. A new schema under `config/schemas/` is a reviewed change. Rollback: revert; no data changes.
4. **uv's own build backend (row 46).** `pyproject.toml` builds `maqs` with hatchling, which uv does not lock, so every `uv sync` resolves hatchling and its five dependencies without hashes, in the release job, which holds `contents: write`, too. uv carries a copy of its `uv_build` backend and uses it when the version fits, and "Hashes are not required for the uv_build backend bundled in uv" (uv's settings reference). A probe with uv 0.11.3 and an empty cache built the wheel offline and the editable install, and `uv.lock` stayed byte-identical. Plan: first pin uv with `[tool.uv] required-version`, read by every `setup-uv` step (ADR 0013's 2026-12-02 amendment lists that pin as not done); then `requires = ["uv_build>=X.Y.Z,<X.(Y+1)"]` on the pinned uv's minor version, `build-backend = "uv_build"`, the `[tool.hatch…]` table removed, and a test that the range matches `required-version`; then check `uv sync --offline`, `uv run maqs --version` (0.1.0) and `uv lock --check`. It edits every workflow that installs uv, `build-maps.yml` included, so it is a reviewed change. Rejected: hatchling with hashed build constraints, six hashed pins that no tool writes. Rollback: three lines.
5. **The clip polygon (row 56).** `clip_poly` (`osm/extract.py`) runs `osmium getid -r -t` for the admin relations, exports them as GeoJSON and writes a `.poly` file by hand (`_rings`, `write_poly`). `osmium extract --polygon` also reads "An OSM file containing one or more multipolygon or boundary relation together with all the nodes and ways needed", and merges several polygons (osmium-extract manual; the file needs the `.osm.pbf` suffix to be read as one), so the `getid` output can go to `--polygon` as it is: about 45 lines and one osmium run per region less. A failed `getid` exits 1 but still writes a partial file, so it writes to a temporary name and renames it; otherwise a later run would take a shrunken polygon for a cache hit. Plan: an osmium-backed test first, two adjacent boundary relations, one with a hole, and which probe nodes the cut keeps, passing before and after; tests that a fully broken clip fails (osmium exits 2, "No areas found") and that a failed `getid` leaves no clip file. The owner compares the cuts of the four real regions on both versions (node and way ids, or row counts), because the clip decides what the published trails, places and curvature hold; that needs the Geofabrik extracts. Rollback: revert; a stale `clip.poly` in a local cache is ignored.
6. **No go-pmtiles (row 58).** The pmtiles CLI builds only the opt-in `terrain-hd` layer (`steps/terrain_hd.py`). The pinned versatiles reads `.pmtiles` over HTTPS and merges containers with a bbox and a zoom range, `versatiles merge -o <out>.pmtiles --bbox=… --min-zoom=13 --max-zoom=N <archive URLs>`, and `versatiles probe` inspects them. Removing go-pmtiles takes one pinned tool out of `tools.py`, `bootstrap.sh`, `pipeline.yml` and `build-maps.yml`, as ADR 0004 meant. Condition: one live run on ADR 0009's scratch bbox (11.24,46.0,11.26,46.02, `hd_max_zoom` 13) that gives what ADR 0009 recorded for `pmtiles`: WebP, no tile compression, zoom 13 only, 4 tiles, clustered. If it does not, the tool stays. Every test of `test_steps_terrain_hd.py` is rewritten for versatiles, none dropped, and `terrain_hd.py`'s own tile math (ADR 0022, row 17) goes with the change. The owner may instead drop `terrain-hd` altogether, a product decision (ADR 0009, `data-format.md`, and `MaqsTerrain` reads such files).

**Consequences.** Nothing changes until the owner approves a change, and each lands on its own, with its tests first. Changes 2 (option B) and 3 change what CI accepts in `config/`, change 5 can change which OSM objects a published region holds, and changes 4 and 6 edit the release workflow, so each goes through review. Changes 1 and 4 change no output.

**2026-12-03:** change 1 is implemented: `validate.sha256` and `cache.md5_of` call `file_hexdigest` in `cache.py`, on `hashlib.file_digest`.

**Implemented (2026-12-03): change 2, option B,** together with ADR 0031. No pattern under `config/schemas/` has a bare `.` (`test_no_schema_pattern_has_a_bare_dot` in `pipeline/tests/test_schemas.py`), and the `tiles` pattern spells `[^\n\r\u2028\u2029]` where it had `.`, so a CR, LF, U+2028 or U+2029 before `{y}` fails in Python as in ECMA-262. No dependency was added.

**2026-12-03:** change 3 is implemented: `load_config` checks `config/schemas/regions.schema.json` once the file is a mapping of `schema_version` 1; the id rule stays in `config.py` (ADR 0030).

**2026-12-03:** change 4 is implemented (1184fd4): `pyproject.toml` builds `maqs` with `uv_build>=0.11.3,<0.12`, the backend the pinned uv carries, and hatchling is gone; `test_the_build_backend_is_the_one_the_pinned_uv_carries` keeps the range and the uv pin together. The owner applied the `pyproject.toml` edit, as the edit guard asks for a build requirement.

**2026-12-03:** change 5 is not made: the cuts differ, so the `.poly` writer stays, as ADR 0034 ruled. The cached nord-est extract (replication timestamp 2026-11-24T21:21:23Z) was cut by each of the four admin clips both ways, with `-s complete_ways` from the extract and `-s smart -S types=route` from its hiking file, and the outputs compared with `osmium diff`. The cuts of `veneto` and `friuli-venezia-giulia` are identical. With the OSM-file polygon, `triveneto` and `trentino-alto-adige` lose the same objects and gain none: 7,770 nodes, 820 ways and 10 relations from the region cut (among them node 64776856, the village of Samone, way 178066909 and the hiking relations 6449237 and 7385403), and 130 nodes, 7 ways and 3 relations from the hiking cut. `getid -r` follows relation 45757's two `subarea` members down to municipal boundaries, and three of those ways are closed (27986495, 27987273 and 27988360, near Calliano, Samone and Peio). osmium reads each closed way as a polygon of its own; its manual leaves overlapping polygons undefined, and here each one cut a hole. With those three ways removed from the file, the Trentino cut is identical. A `getid` output reduced to the relations' own members was not compared.

**2026-12-03:** change 6 is not made, because the archive versatiles writes would not open in `MaqsTerrain`; go-pmtiles stays, as ADR 0034 ruled. The live run used versatiles 5.16.0 on ADR 0009's scratch bbox, `versatiles merge -o … --bbox=11.24,46.0,11.26,46.02 --min-zoom=13 --max-zoom=13` over the archives `6-33-22` and `6-34-22`. It exited 0 after 7.7 s (pmtiles took 7.2 s) and matched every property ADR 0009 listed: WebP, tile compression none, zoom 13–13, 4 tiles, clustered, attribution "© Mapterhorn". The tiles are 412,390 bytes of lossless WebP (`VP8L`); the file is 428,965 bytes against 412,663, because versatiles starts the metadata at byte 16,384. The metadata is where the two differ. Mapterhorn writes only `attribution` into its archives (`pipelines/utils.py` in its repository), and `pmtiles extract` copies that. versatiles writes its own TileJSON, which declares `"tile_schema": "rgba"`, and `LocalTileProvider` refuses an archive whose `tile_schema` is neither absent nor `dem/terrarium`. The pipeline's validation does not read the schema, so such a file would ship and then fail to open. Run locally on the live output, an input written as `[,vpl](from_container filename="…" | meta_update schema="dem/terrarium")` gives `dem/terrarium` with byte-identical tiles; that command has not run against Mapterhorn, and a switch needs that run first. Two more probes ran locally, not against Mapterhorn: a bbox with no tiles gives an archive with none and exit 0, and an HTTP 404 fails the merge at once, after one request, with nothing written.

**2026-12-03:** the pipeline's validation now reads a terrain archive's metadata as `LocalTileProvider` does. A `terrain` or `terrain-hd` output whose `tile_schema` is a string other than `dem/terrarium`, or whose `tile_size` entry is not 256 or 512, fails its step with a message that says what to write, so such a file fails the build instead of shipping (`validate.py`, cases in `test_validate.py`).

---

## 0025 — What the package accepts from the network

**Date:** 2026-12-03 · **Status:** accepted

**Context.** Three parts of the package read from the network: `MaqsCore` fetches `manifest.json` and `sources.json`, `MaqsTerrain` fetches terrain tiles, and `MaqsUI`'s tile gateway fetches map tiles. The pipeline downloads the Geofabrik extracts. Until December 2026 the manifest and terrain sessions followed a redirect to any host, the tile sessions read bodies of any size, and the terrain decoder handed any bytes to ImageIO. The rules below now hold, and shipped clients keep enforcing them, so a change of provider or host has to fit them. `docs/architecture.md` and `SECURITY.md` describe the same paths.

**Decisions.**
1. **Manifest and `sources.json`:** a redirect is followed only to an https URL with a host and no user name or password (`Sources/MaqsCore/Network/HTTPSOnlyRedirects.swift`). The host may change, because GitHub answers `releases/latest/download/manifest.json` with a redirect to its asset host. A refused redirect comes back as its 3xx, which the clients report as a network error with that status.
2. **Tiles:** the terrain session and the gateway's session follow a redirect only to the scheme, host and port of the request it answers (`Sources/MaqsTerrain/Providers/SameOriginRedirects.swift`, and its twin in `Sources/MaqsUI/Gateway/GatewayState.swift`, the gateway's rule since ADR 0017). A refused terrain redirect is `.missing(.networkFailure)`; the gateway hands the 3xx to MapLibre.
3. **Body caps.** Bytes are counted as they arrive, which also holds for a body URLSession inflates from gzip, and a declared length over the cap is refused before any byte is read. Terrain: 4 MiB per tile and 60 s per request from first to last byte (`OnlineTileProvider`), because a 512 px tile's raw pixels are 1 MiB and its lossless WebP a few hundred KB. A longer body is `.missing(.networkFailure)` and never decoded; a fully read 2xx is still stored in and served from the session's `URLCache`. Gateway: 16 MiB per tile (`GatewayConfiguration.maxTileBytes`), lower than the PMTiles reader's 64 MiB because MapLibre keeps many tile requests in flight and each body is held by the gateway and again by MapLibre, yet still hundreds of times the average basemap tile (about 13 KB gzipped in the Veneto archive, ADR 0009) and over seventy times the largest fixture terrain tile (215 KB, ADR 0015). A longer body fails with `URLError(.dataLengthExceedsMaximum)`, counts as a failure, and is not a connection failure, so no base pack answers it. No provider's largest tile has been measured.
4. **Terrain tiles decode only from PNG or WebP bytes.** The signature picks the type first, ImageIO gets it as a hint, and `CGImageSourceGetType` must agree before anything decodes (`Sources/MaqsTerrain/Tiles/TerrariumDecoder.swift`). No other ImageIO decoder parses tile bytes, and a lossy format such as JPEG or HEIC cannot decode to wrong heights. The pipeline opens tiles with `formats=("WEBP", "PNG")` and checks the size in the header before it decodes (`pipeline/src/maqs/osm/terrain_sampler.py`). A lossy WebP still decodes on both sides; refusing it is left to the owner.
5. **The pipeline downloads over https only** and checks the scheme of the final URL after redirects (`download` in `pipeline/src/maqs/cache.py`): urllib follows a redirect to http or ftp, and once TLS is gone the MD5 sidecar from the same host proves nothing.

**Rejected.**
- `CGImageSourceSetAllowableTypes`: it is process-wide and can be set once, so a package would set it for its whole app.
- `kCGImageSourceAllowableTypes`: available from iOS and macOS 27 only, and absent from CI's Xcode 26.6.
- The PMTiles reader's 64 MiB tile cap for network bodies: it bounds files already verified against the manifest, while a body from the network is untrusted.
- A custom urllib opener: one built with `build_opener` would bypass the tests' guard on `urlopen`.

**Consequences.**
- A provider whose tiles are larger than the caps, in another image format, or served through a redirect to another host does not work in shipped apps; a change of provider in `sources.json` has to fit these rules.
- The manifest and `sources.json` may move to another https host through a redirect; any other redirect fails as a network error, and the cached copy stays in use.
- `Retry-After` is still not read (ADR 0001's 2026-12-03 amendment).
- Not verified: the changes were tested locally with Xcode 27.2 (Swift 6.4.2); no run on CI's Xcode 26.6 is recorded, and none has run on a device.

---

## 0026 — What `MaqsData` accepts in a layer file

**Date:** 2026-12-03 · **Status:** accepted

**Context.** `MaqsData` opens SQLite files that arrived over the network. `MaqsCore` checks their SHA-256 against the manifest before it installs them, but the reader still treats them as untrusted, as the PMTiles reader treats its archives, because SQLite trusts a file's schema and values. Since December 2026 the open checks of ADR 0016 (decision 9) include three more.

**Decisions.**
1. **A file that defines a view is `corruptData`** ("the file defines a view"), checked before any layer table is read (`LayerFile.open` in `Sources/MaqsData/Store/LayerFile.swift`). A view named like a table the reader needs, or like an FTS5 shadow table, passes the column checks and then runs its own query, an endless one included, inside the first query. The check is `SELECT 1 FROM sqlite_schema WHERE type LIKE 'view'`. SQLite loads a schema row as a view whenever its stored type, read as text up to the first NUL, is `view` in any ASCII case, and `LIKE` reads it the same way. Probed with Apple's SQLite 3.54, the CLI and the system library, in December 2026: `VIEW`, `View`, a blob and `view` followed by a NUL all load and query as views, and `OpeningTests` writes each of them.
2. **No value longer than 16 MiB is read or bound** (`SQLITE_LIMIT_LENGTH`, `Connection.maximumValueBytes` in `Sources/MaqsData/Store/SQLite.swift`); Apple's SQLite allows 2 GB. A longer stored value fails with `SQLITE_TOOBIG`, which is `corruptData`, while the row's other columns and the file's other rows still read. A longer argument is `invalidInput` before SQLite sees it. ADR 0041 lowers the limit to 4,096 bytes for every query that doesn't read an outline or the whole row of a trail or road.
3. **`places_fts` is a required table of the places layer**, so a file without it fails at open as `incompatibleFile` instead of failing every search as damaged.

**Rejected.**
- `pragma_table_list`, which reports the parsed type: it connects every virtual table before it answers, FTS5 reads its `_config` table when it connects, and with an endless view hidden as `places_fts_config` the check hung.
- `type = 'view'`, `COLLATE NOCASE` and `lower()`: each misses the blob or the NUL spelling.

**Consequences.**
- The pipeline writes no view, and the longest value in the `test` region is a trail path of 70,465 bytes, over 200 times below the cap. The longest value in a real region has not been measured.
- `pipeline/src/maqs/validate.py` checks the required tables, not views or value lengths, so only a bug in the pipeline could publish a file every client refuses. A release-gate check for both is open.

---

## 0027 — No privacy manifest in the package's targets

**Date:** 2026-12-03 · **Status:** accepted

**Context.** Apple keeps a list of APIs that code may call only with a reason declared in a privacy manifest (`PrivacyInfo.xcprivacy`) of the target that makes the call: the `stat` family, `getattrlist` and `statfs`, file dates, disk space, the system uptime, `mach_absolute_time`, `UserDefaults` and the active input modes among them. App Store Connect refuses an app that links an undeclared use. Until December 2026 `MaqsPMTiles` read an archive's size with `fstat`, which is on the list, and no target shipped a manifest.

**Decision.** No Maqs target ships a privacy manifest, and the package's code calls no API on the list. `MaqsPMTiles` reads the archive size with `lseek` (`Sources/MaqsPMTiles/PMTilesArchive.swift`); every read is a `pread`, so the moved offset is never used. The `guards` job of `swift.yml` refuses the listed calls anywhere under `Sources` (the step "No required-reason API in the package's sources"), and `test_swift_guards_refuse_required_reason_apis` in `pipeline/tests/test_workflows.py` pins its pattern. If a listed call is ever needed, that target gets its own manifest as a resource and the check is narrowed to the other targets. MapLibre ships its own manifest (ADR 0017's 2026-12-03 amendment).

**Rejected.** `fstat` with a declared reason: the package would ship a manifest only to read a file size.

**Consequences.** An app declares nothing for the package's own code. The guard matches the names in its pattern, so a new file or time API in `Sources` is checked against Apple's list in review as well.

---

## 0028 — File protection for cached documents, resume data and downloads

**Date:** 2026-12-03 · **Status:** accepted 2026-12-03 (ADR 0034); implemented 2026-12-03; amended 2026-12-26: a download that cannot be written is a storage error (*Amendment*, below)

**Context.** ADR 0016 gives Protected Until First User Authentication to `pack.json` and to installed files (`PackStore.write`, `PackStore.moveIntoPlace`), because an app may raise its default data-protection class to Complete, and a file under Complete cannot be read while the phone is locked. The other files `MaqsCore` writes get no class of their own: the cached `manifest.json` and `sources.json` and their `.meta.json` files (`CachedDocument.write` and `touch`, `.atomic` only), the resume data (`DownloadSession`, `.atomic` only), and a finished download, which is moved into `downloads/` with no class. `PackStore.init` creates its folders with no class. The installer reads a finished download or a leftover with `try? FileHash.sha256` (`Installer.verify`, `Installer.reuseLeftover`), so a read error looks like a wrong checksum and the file is deleted. Under an app whose default class is Complete, a background relaunch while the phone is locked then fails three ways: `Maqs.init` cannot read the cached manifest, so the `install` an app repeats after a relaunch throws `noCatalog`; resume data cannot be written, so a transfer starts again from zero; and a finished download cannot be read, counts as a mismatch, and is deleted and downloaded again, up to 1.9 GiB.

**Decision (proposed).**
- Pass `.completeFileProtectionUntilFirstUserAuthentication` on the four writes: the two in `CachedDocument.write`, the one in `CachedDocument.touch` and the resume data.
- Set `.protectionKey` on a download right after the move, as a best effort, because setting it while the phone is locked may itself fail.
- In `verify` and `reuseLeftover`, tell "cannot read" from "wrong bytes": a file that cannot be read is kept for the next attempt instead of deleted, and a failed install reports an existing error case, because a new case would change the public `DownloadError` or `StorageError`.
- Give the folders the class too, and log a failure, never throw it: CI's macOS runner refuses a class on a directory, which is why the protection tests in `StorageTests` run only where `volumeKeepsProtectionClasses` holds.

**Migration.** No format changes. Existing files take the class at their next write, or `PackStore.init` applies it again at each launch, idempotently, with `try?` and a log line.

**Tests.** macOS only, gated like `StorageTests.installedFileProtection` and `recordProtection`: each write leaves its file Protected Until First User Authentication in a folder set to Complete, and a leftover that cannot be read is kept.

**Rollback.** Revert. Files keep the class they were given, which every reader can read after the first unlock.

**Not verified.** The class of URLSession's temporary download file on a device.

**Amendment (2026-12-26): a download that cannot be written is a storage error.** A disk that filled up during a download failed the install with `DownloadError.network(statusCode: nil)`, whose text sends the user to check the connection. It is `StorageError.writeFailed` now, with the file's name and a text that says to free disk space. No case is new. An app that matched `network` for every failed download no longer sees these there; one that switches over the storage errors already has the case.
- The system tells the two apart. A download whose folder was on a full volume ended with POSIX `ENOSPC`, not wrapped in a `URLError`, and moving a finished file to a full volume failed with Cocoa's `fileWriteOutOfSpace` over the same `ENOSPC` (a local server and a 12 MB disk image, macOS 27). `DownloadSession` takes `ENOSPC`, `EDQUOT`, `fileWriteOutOfSpace` and the `URLError` codes for a download's file that cannot be created, opened, written, closed, moved or removed, also as an underlying error.
- A finished file that cannot be moved into `downloads/` is the same error, whatever the reason: the network had done its part.
- A finished file that cannot be read stays `network(statusCode: nil)`: it is kept, and trying again is the right advice.
- Not verified: the error of a background session on a phone whose storage is full. One that names no file error would still read as the network's.

---

## 0029 — Versioned on-disk records

**Date:** 2026-12-03 · **Status:** accepted 2026-12-03 (ADR 0034); implemented 2026-12-03, before the first package tag, v0.1.0, with `format_version` on the two files, `pack.json` and each `.meta.json`, and `RecordFile` read under its `pack.json`'s version; `names` and `bbox` added to `pack.json` in version 1 on 2026-12-26 (*Amendment*, below)

**Context.** `pack.json` (`PackRecord`, `RecordFile`) and the `.meta.json` files of the cached documents (`CachedDocument.Meta`) use the `Codable` conformance Swift synthesizes, with no version field, and so does `PackID` inside `pack.json`. `pack.json` therefore stores a pack id as `{"region":{"_0":"veneto"}}`, which `StorageTests.goldenRecord` pins and which ADR 0014 left to decide before v0.1.0. The `.meta.json` files store `fetchedAt` as seconds since 2001, the default of a plain `JSONEncoder`, while `pack.json` uses ISO 8601 dates (`PackStore.makeEncoder`), the repository's convention for timestamps. A change to the shape of `pack.json` makes every installed one unreadable (`corruptRecord`). The launch sweep keeps such a pack's files, but `makePlan` treats an unreadable record as nothing installed, so the next install or update of that pack downloads every file again while the old ones stay on disk. An unreadable `.meta.json` loses the cached document, and an offline launch then has no catalog.

**Decision (proposed), before v0.1.0.**
- `format_version` and explicit `CodingKeys` on `PackRecord`, `RecordFile` and `CachedDocument.Meta`.
- `PackID` coded as `{"kind":"region","id":"veneto"}`.
- `fetchedAt` written as ISO 8601.

**Migration.** Today's shape, which has no `format_version`, decodes as version 0, and `fetchedAt` decodes from a number or a string; new fields are read with `decodeIfPresent`, and one golden fixture per shipped shape stays in the tests. An unknown version is a typed error that both the sweep and `makePlan` handle by keeping the files, not by installing again. The number branch of `fetchedAt` goes after a deprecation window. Before the first tag no shipped client has written these files, so the change is cheap now; after it, every shape ever shipped stays readable.

**Rollback.** Before a tag, revert. After a tag, no release drops the reader of an older shape.

**Amendment (2026-12-26): `names` and `bbox` in `pack.json`, still version 1.** Both are optional (ADR 0014, *Amendment 2026-12-26*). The version stays 1 because a reader of version 1 ignores keys it does not know, so an older build reads the new file, while a higher number would make it refuse the pack; what it loses is the two values, when it installs the pack again. A golden pins the file with both, beside the one without. They are the only fields that do not make a record unreadable when they are wrong: they are for display and name no file, so a bad one reads as missing.

---

## 0030 — Region and base-pack ids of at most 64 characters, in the producer and the schema

**Date:** 2026-12-03 · **Status:** accepted 2026-12-03 (ADR 0034); implemented 2026-12-03

**Context.** `PackID.isValidID` (`Sources/MaqsCore/Public/PackID.swift`) refuses an id longer than 64 characters, and `Manifest.decode` checks every region and base-pack id with it, so one long id makes every client reject the whole manifest and keep its cached one, and an app installed after that release finds no catalog at all. The producer checks only the pattern: `ID_RE` in `pipeline/src/maqs/config.py` and `$defs/id` in `config/schemas/manifest.schema.json`. The longest id today is `friuli-venezia-giulia`, 21 characters.

**Decision (proposed).** `MAX_ID_LENGTH = 64` in `config.py` beside `ID_RE`, with a comment naming `PackID.isValidID` as its twin, so `maqs check-config` refuses a longer region or base-pack id; `"maxLength": 64` on `$defs/id`; and "at most 64 characters" in the **Region.** and **Base pack.** paragraphs of the manifest format in `docs/data-format.md`. The pattern allows ASCII only, so Python's `len` counts what Swift counts. Tests at 64 characters (accepted) and 65 (refused), for a region and a base pack, in `config.py` and in the schema.

**Migration.** None: every published id has at most 21 characters, so every published manifest still validates.

**Rollback.** Revert.

---

## 0031 — The `sources.json` schema as strict as the client

**Date:** 2026-12-03 · **Status:** accepted 2026-12-03 (ADR 0034); implemented 2026-12-03

**Context.** `config/sources.json` on `main` is read by every shipped app. CI checks it against `config/schemas/sources.schema.json`, whose only URL checks are `^https://.*\{z\}.*\{x\}.*\{y\}` for `tiles` and `^https://` for `tilejson`. The client (`SourcesDocument`) is stricter: after putting `0` in place of `{z}`, `{x}` and `{y}`, it requires an https URL with a host and no user name or password. Checked on 2026-12-03 with `maqs.schemas.validate` and a copy of the client's check: a template with credentials (`https://u:p@…`), with an empty host (`https:///{z}/…`) or with `{s}` in the host passes the schema and fails the client, and `{z}` in the host passes both. A `sources.json` that CI accepts can therefore be refused by every shipped app, which keeps its last good copy (`SourcesClient`), so an urgent change of provider would not reach them.

**Decision (proposed).** In `sources.schema.json`, require a lowercase host (`[a-z0-9.-]+`) right after `https://`, with no `{`, `@`, `:` or whitespace in the authority, on `tiles` and `tilejson`; keep the order `{z}`, `{x}`, `{y}`; spell digits `[0-9]`. Add `test_schemas.py` cases for credentials, an empty host, and `{z}` and `{s}` in the host, on both fields. In `SourcesDocument`, also refuse a `{` in the authority of the raw template, before the placeholders are replaced, with a `SourcesClientTests` case. A ban on `?` or `#` needs its own reason and would change both sides together. Option B of ADR 0024's change 2, for the ECMA dot, fits in the same change.

**Migration.** The current `config/sources.json` must still validate; that is checked first. It is a production endpoint, so the change goes through review. Shipped clients are unaffected: they already refuse what the schema would add.

**Rollback.** Revert.

**2026-12-03:** a `tiles` template may hold no `?` or `#` anywhere, in the schema (the host is now followed by `/`, and the pattern refuses both characters before and after the placeholders) and in `SourcesDocument` (`must have no ? or #`, checked on the bytes), with cases in `test_schemas.py` and `SourcesClientTests`. The reason is the map's tile gateway: `TileTemplates` matches a request by scheme, host, port and path and takes one with a query or fragment for no tile, so with such a provider the gateway would claim none of its tiles and MapLibre would fetch them online inside installed regions. The owner chose to refuse such templates rather than teach the gateway to route them. `tilejson` keeps `?` and `#`: no client fetches that document, so it supplies no template. The live `config/sources.json` has neither character and still validates; no package version is tagged, so no shipped client accepts what the schema now refuses.

**2026-12-03:** a `tiles` template must also be one the tile gateway can route: `{z}`, `{x}` and `{y}` once each, in that order, with no other `{` or `}`; ASCII, with a path of only the characters RFC 3986 keeps as written (letters, digits, `-._~!$&'()*+,;=:@` and `/`) and `%` with two hex digits besides the placeholders, so no line terminator, space or other character; and no digit or placeholder right after a placeholder. The schema's `tiles` pattern lists those characters, and `SourcesDocument` checks the same on the bytes (`must have no line break`, `must have {z}, {x} and {y} once each, in that order, and no other { or }`, `must be ASCII, with only letters, digits, -._~!$&'()*+,;=:@/ and %XX in its path besides {z}, {x} and {y}`, `must have no digit or placeholder right after {z}, {x} or {y}`), with cases in `test_schemas.py` and `SourcesClientTests`, and a `TileTemplatesTests` case showing the gateway routes a template of every allowed character. The reason is again the tile gateway: `TileTemplates` takes a URL whose placeholders repeat for no tile, reads a placeholder's digits greedily, and matches the rest of a template literally against the tile URL's path, while MapLibre 7.1.0 makes each request URL with `[NSURL URLWithString:]` (`platform/darwin/core/http_file_source.mm`), which, like Foundation's `URL`, writes every other character percent-encoded (`%0A`, `%7B`, `%20`, `%C3%A9`; a `%` without two hex digits as `%25`) and keeps these as written, case included (probed 2026-12-03). With such a template the gateway would claim none of its tiles and MapLibre would fetch them online inside installed regions. The client now also checks the order the schema always asked for, which refuses some templates the gateway could route, such as `{x}-{y}/{z}`. The live `config/sources.json` still validates and is unchanged, as is its bundled copy.

---

## 0032 — Indexes for the stable-key lookups (rejected)

**Date:** 2026-12-03 · **Status:** rejected 2026-12-03 (ADR 0034)

**Context.** Three lookups by stable key filter on columns that have no index (`SCHEMAS` in `pipeline/src/maqs/sqlite_out.py`): `Roads.segment(_:)` on `segments.osm_way_id` (through `SegmentRows.lookUp`), `Places.place(_:)` on `places(osm_type, osm_id)` and `Trails.trail(_:)` on `trails(source, source_id)`. Each scans its table: `EXPLAIN QUERY PLAN` shows `SCAN s`, `SCAN p` and `SCAN t`. ADR 0016 measured the way-id scan on Veneto at 2.21 ms median and 4.92 ms p90 (macOS, debug build, so not a budget). The lookups are off the hot paths: map taps and the demo use the row-id lookups `trail(region:featureID:)` and `place(region:featureID:)` on the INTEGER PRIMARY KEY, and `cornersAhead` finds its start segment through the R\*Tree.

**Decision (proposed).** Three statements in `SCHEMAS`:

```sql
CREATE INDEX segments_way ON segments(osm_way_id);
CREATE INDEX places_osm ON places(osm_type, osm_id);
CREATE INDEX trails_source ON trails(source, source_id);
```

and the same lines in the schema blocks of `docs/data-format.md`, with a "Since which release" paragraph in the form of the one for `junctions`.

**Compatibility.** Additive, so `layer_schema_version` stays 1, by the precedent of `junctions` (ADR 0016). No schema file changes; the SQLite layers have none. Old clients read the new files unchanged: `LayerFile.open` checks for a view, the one metadata row and the tables and columns it reads, and ignores everything else; the files open read-only with `immutable=1`, and SQLite's planner uses an index with no change to the query. Old files keep working and keep scanning. `validate.py` checks the required tables only, so the release gate needs no change.

**Size.** Measured on copies of the `test` fixtures on 2026-12-03 (SQLite 3.54.0, the index created and then `VACUUM`): one 4 KiB page per index, curvature 188,416 → 192,512 bytes (+2.2 %), places 40,960 → 45,056 (+10.0 %), trails 126,976 → 131,072 (+3.2 %), and each plan becomes `SEARCH … USING INDEX`. Estimated for Triveneto, from synthetic tables with its row counts and keys of the same shapes (221,044 segments and 8,686 trails, ADR 0011; 43,610 places, ADR 0020): about 2.9 MB, 0.8 MB and 0.25 MB. The curvature file is already over ADR 0008's 30 MB target for bundling (ADR 0011), and this adds to it. A real region was not built.

**Tests.** A `test_sqlite_out.py` case that each index exists; the fixtures regenerated with `scripts/update-fixtures.sh` (about 12 KB more); a `MaqsDataTests` case that each lookup's query plan searches an index on the fixtures.

**Migration.** None on devices: an installed pack gets the indexes with its next update and scans until then.

**Rollback.** Drop the three statements; files with and without the indexes are valid version 1 files.

**Meanwhile.** The DocC of the three lookups could say that they scan their table and point to the row-id lookups. That is a change to the Swift sources, not made yet.

---

## 0033 — The demo installs its requested packs again after a relaunch

**Date:** 2026-12-03 · **Status:** accepted 2026-12-03 (ADR 0034); implemented 2026-12-03

**Context.** The package does not remember which packs the user asked for, so after a relaunch an app calls `install(_:)` again for every pack it requested that is not installed yet (the DocC of `Maqs` and of `install(_:)` in `Sources/MaqsCore/Maqs.swift`, ADR 0014, the README). The demo does not: `DemoModel.start()` reloads the files and refreshes the online sources and the catalog, but never calls `install`, and its `AppDelegate` only hands the background session's events to `Maqs`. `Maqs.init` builds `state.packs` from installed records only, so after a relaunch a background download that is still running, or that finished while the app was not running, shows "Not downloaded" in `RegionsSheet`, and the release walk never exercises the path the package documents. No bytes are lost: the next tap joins the transfer, or reuses the finished file after its size and hash check (`InstallerTests.corruptLeftover`, `validLeftover`).

**Decision (proposed).**
1. One `UserDefaults.standard` key, `requestedPacks`, holding an array of strings `region:<id>` and `base:<id>`. Strings, not the `Codable` shape `PackID` synthesizes, which ADR 0029 proposes to change. The demo installs regions only today (`RegionsSheet`, `MapScreen`).
2. `DemoModel.install(_:)` adds the id before its task starts.
3. The id is dropped when that `install` returns or throws, including on `DownloadError.cancelled` and on the errors `Maqs` throws before it registers an install (`noCatalog`, `notInCatalog`, `layerUnreadable`), and in `remove(_:)`. An entry that does not parse is dropped.
4. At the end of `start()`, after `refreshCatalog(policy: .ifStale)`, `install(_:)` runs for each stored id.

**Caveat.** While no install is queued, `refreshCatalog` deletes the downloads whose SHA-256 the new manifest no longer lists (`pruneDownloads(keeping:)`). When the refresh at launch brings a newer release whose file for a layer has another SHA-256, the finished download of the old file is deleted before the install runs again, and that layer downloads again, in its new version; a file the new manifest lists with the same SHA-256 is kept and reused after its size and hash check. Installing before the refresh would plan against the cached manifest, install the older file and then offer an update, so the order stays as written.

**README.** A walk step, added with the code and not before: "Relaunch. Start downloading `friuli-venezia-giulia`, stop the app from Xcode and launch it again: the row shows the download's progress again, or Installed."

**Privacy.** The key holds the region ids the user chose, no position.

**Tests.** The demo has one target, the app itself, so the walk step is the check; `InstallerTests` covers the package side.

**Migration.** None: a missing key is an empty list, and a build without the change ignores the key.

**Rollback.** Revert. A stale key is harmless, and `removeObject(forKey:)` removes it.

**2026-12-03:** decision 3 holds for the newest install of a pack only. If the user cancelled a download and tapped Download again before the cancelled install's task ended, that task dropped the id while the new install ran, so a relaunch at that moment lost it. `DemoModel` now numbers each install of a pack (`RequestedPacks.Installs`), and an install that ends drops the id only when no newer install of the pack started; `RequestedPacksTests` covers the numbering.

---

## 0034 — Rulings on the records proposed in December 2026

**Date:** 2026-12-03 · **Status:** accepted

**Context.** The December 2026 review left six records proposed (0028–0033) and seven build-vs-adopt switches open (ADR 0022 rows 1, 36, 42, 46, 48, 56 and 58, which ADR 0024 details for the pipeline), each waiting for the owner. The owner delegated the rulings; they are recorded here with the reason for each, so a later change can see what would reverse one.

**Decision.**

| Record | Ruling | Why |
|---|---|---|
| 0028 File protection for cached documents, resume data and downloads | accepted | Under an app whose default class is Complete, a background relaunch on a locked phone fails three ways today; the fix changes no format. Security-critical path: tests first. |
| 0029 Versioned on-disk records | accepted, before v0.1.0 | No shipped client has written these files yet, so it is cheap now and expensive after the first tag. |
| 0030 Ids of at most 64 characters | accepted | The producer and the schema refuse what the client already refuses; every published id has at most 21 characters. |
| 0031 `sources.json` schema as strict as the client | accepted, with ADR 0024's change 2 option B in the same change | The current file must still validate, which is checked first; shipped clients already refuse what the schema would. |
| 0032 Indexes for the stable-key lookups | rejected | The three lookups are off the hot paths (map taps use the integer primary key), the way-id scan measured 2.21 ms median on Veneto, and the indexes would add about 4 MB to Triveneto and a change to the published layers. Reopen when a hot path calls one of them. |
| 0033 The demo installs its requested packs again after a relaunch | accepted | The demo is the reference consumer, and the package documents this as the app's job; the release walk then exercises it. Since 25c4cd3 the demo has a unit-test target, so the parsing of the stored ids gets a test as well as the walk step. |

| ADR 0022 row | Ruling | Why |
|---|---|---|
| 1 System zlib for gzip | rejected | The brief chose gzip through Compression; `Gzip.swift` is bounded, tested against every reader rejection, and its trailer check halved the inflate time (G4-07). Reopen if a defect is found in the parser. |
| 36 `hashlib.file_digest` (ADR 0024 change 1) | accepted | Standard library, the same digests and speed (probed), one helper for two loops. |
| 42 A schema for `regions.yaml` (change 3) | accepted | Uses the jsonschema the pipeline already has, and a misspelled key stops being ignored silently. |
| 46 uv's `uv_build` backend (change 4) | accepted | uv is now pinned (ae0bd94), which was its precondition; it ends the unhashed backend fetch in the release job. |
| 48 MapLibre 7.x | accepted, before v0.1.0 | 6.x has stopped, and the first tag should not start on it. Its own change, following CONTRIBUTING's *Updating MapLibre*, with the simulator suites and the device walk; it amends the brief's `< 7.0.0`. |
| 56 osmium's own `--polygon` input (change 5) | accepted, on evidence | Only if one live run of the four real clips gives the same objects as the `.poly` writer; otherwise the writer stays. |
| 58 No go-pmtiles (change 6) | accepted, on evidence | Only if one live run on ADR 0009's scratch bbox gives what ADR 0009 recorded; otherwise the tool stays. |

Rows 38 and 49 stay contested with the status quo, as ADR 0022 records.

**Consequences.** Each accepted ruling lands as its own reviewed change with its tests first; until then the record's status says "not implemented yet". 0029 and the MapLibre update come before the first package tag. 0031 changes the schema of a production file and 0030 the published manifest schema, so both go through review; the rulings 56 and 58 need one live run each, at the providers' pace, not more.


---

## 0035 — On-device routing: Valhalla, one graph for all regions

**Date:** 2026-12-23 · **Status:** accepted, on condition that the speed and memory limits below hold on an iPhone; no runner has built the graph yet

**Context.** Routes between stops, curvy ones included, should be computed on the phone with no network ([design](superpowers/specs/2026-12-23-regions-roads-and-routing-design.md), section 5). Two things could have ruled that out: the engine on a phone, and building data for eighteen regions so that a route can cross from one into the next. Both were tried with throwaway builds.

**Decision.**
- **The engine is Valhalla** (MIT), through the `valhalla-mobile` package. It is the only one found that has a maintained iOS build and takes a curve preference with each request (`use_curvature`, new in 3.9.2).
- **One graph is built for all regions together**, and each region ships the graph tiles its box touches. Tile ids agree only within one build, so regions from separate builds don't connect.
- **The router checks which regions are installed before it asks the engine.** The engine doesn't: see the measurements.

**Measured on the engine** (Valhalla 3.9.2 in `valhalla-mobile` 0.6.6, Trentino-South Tyrol data, seven trips with two sets of options):

| | Limit | Result |
|---|---|---|
| Added app size | under 20 MB | 10.1 MB, 2.8 MB compressed |
| Curvy distance against the Mac | within 1 % | equal on the simulator, not run on a phone |
| Median time of a trip | under 0.3 s | **not measured on a phone** |
| Extra memory | under 200 MB | **not measured on a phone**; on the simulator 135 MB from a tile folder, 25 MB from one tar file |

**Measured on the graph** (twelve extracts of one day, 6.0 GB, filtered to 1.7 GB of road data, on a Mac):

- The finished graph is 6.2 GB, 2.5 GB with each tile gzipped. Regions run from 77 MB (Friuli-Venezia Giulia) to 716 MB (Bavaria) gzipped.
- Built in stages, with files deleted as soon as no later stage reads them, it took 16 minutes and 24.5 GB of disk at its peak. A plain build passed 27.6 GB and was stopped before it finished.
- That misses the 11 GB limit set beforehand. The limit assumed the 14 GB GitHub guarantees; the `Disk space` step of three `build-maps` runs in November and December 2026 printed 85 to 89 GB free. The graph job therefore checks for 40 GB before it starts and fails with a clear message below that.
- Memory on a 16 GB runner is open. Resident size reached 36 GB, but that counts memory-mapped files, which the system can write back; the footprint without them peaked at 4.7 GB.
- Bolzano to Innsbruck with only `trentino-alto-adige` and `austria-west` installed gave the same line, distance and time as the full graph, fastest and curvy.
- With only `austria-west` installed, the same trip gave another route (122.5 km instead of 119.7 km) and **no error**, because the coarse tiles reach far past a region's box.

**Consequences.**
- Routing data is large next to the other layers, so it stays a layer an app asks for.
- The phone reads the tiles from one file per region or caps the engine's cache, whose default is 1 GB.
- `use_curvature` goes in as raw JSON; the package's typed request has no field for it.
- The package can't cancel a running request, so the public API must drop a late result or not promise cancellation.
- If the runner turns out too small, the fallback is three graphs: Italy, Slovenia and Austria; Switzerland and France; Germany. No route would then cross from one group into another.
- If a phone misses a limit, the other layers ship without routing.

**Rejected:** GraphHopper and BRouter (Java, no maintained way onto iOS), OSRM (the style is fixed when the data is built), Wayfarer (no curve preference, five weeks old, one author), and an own router over the curvature layer, which has no turn restrictions and no residential or unpaved roads.

## 0036 — A tile file whose source did not change is copied from the last release

**Date:** 2026-12-23 · **Status:** accepted; not yet run on GitHub

**Context.** Every monthly run cuts each region's basemap, land cover and terrain, and the base packs, out of VersaTiles' planet archives with range requests. Those archives change a few times a year, so most months the run asks a free provider for the bytes it already gave, and the regions are about to grow from four to eighteen. All three archives answer a HEAD request with a strong ETag (checked 2026-12-23, land cover included), so a run can tell that nothing changed without reading them.

**Decision.**
- **A build key** stands for everything a tile file is made from: the layer and its `layer_schema_version`, the archive's URL and ETag, the `versatiles` arguments without the output path, and the version of `versatiles`. It is a SHA-256, published as the optional `build_key` of the file's manifest entry ([`data-format.md`](data-format.md#reused-files)). The step makes the key and the command from one argument list, so the two can't drift apart, and reads the ETag before it cuts. When an archive is replaced during a cut, the file therefore carries the old version's key, which never matches again.
- **`maqs build --previous <manifest.json>`** downloads the previous release's file when that manifest lists the same file name with the same key. The download must have the manifest's size and SHA-256 and pass the validation a new file passes. The report says `reused`, and `data_date` stays the day the file was cut.
- **Any doubt means a build.** No ETag, a network error, a missing or unreadable manifest, a file that is gone, damaged or refused by validation: each is a warning, and the step builds as before. `--force` never reuses. A manifest without keys, which is every one published so far, builds everything.
- **`prepare` reads the manifest from `releases/latest/download/manifest.json`**, the URL every client reads. That takes no token and no permission. It hands the file to the legs as an artifact, so all of them see the same release. `release` still picks its previous manifest with `maqs previous-manifest`, because the compatibility window depends on that choice and must stop on a broken state. Reuse doesn't depend on which release it reads: the key and the hash decide.

**Copied, not linked.** The new manifest could have named the old release's URL and saved the upload. But the tag in a URL is what ends the one-release window (ADR 0012): `carry_over` keeps an older version of a layer only when its URL names the previous release, and it would drop a linked file a month too early. A release would also depend on files of any age, so no old one could ever be deleted. A copy keeps each release complete.

**Consequences.**
- Clients compare SHA-256, and a copy has the same one, so a reused file is not an update for anyone. `MaqsCore` ignores the new field, as the compatibility rule asks, and `manifest_version` stays 1.
- The first run with this change builds everything and publishes the first keys; the second is the first that can reuse. After that, a month in which VersaTiles changed nothing cuts no tile file. The cost is one HEAD request per tile file and run, about 55 with eighteen regions.
- A new `versatiles` pin, another box or border, or a schema bump changes the key, and those files are cut again once. So does any change to how the key is made. Something that changes the file without showing in the arguments must be added to the key's settings.
- **`gh workflow run build-maps.yml -f reuse=false`** cuts everything: `prepare` then leaves the previous manifest out, so no leg has a release to copy from. Use it when a published file is bad although it passes validation; otherwise the bad file is copied every month until its key changes. The run still publishes when it is a full run on `main`. The legs don't get `--force`, because that would also fetch the extracts again and merge them again in every job. Scheduled runs always reuse.
- The key trusts the ETag. A cache in front of the archive that answered a new ETag but served old bytes would give a stale file the current key, and every later run would copy it; `reuse=false` is the remedy there too.
- **Rollback:** revert the code, but keep `build_key` in `config/schemas/manifest.schema.json` until no manifest the workflow reads has it. The schema refuses unknown fields, so without it `maqs manifest --previous` would refuse the last release and stop the run.

**Rejected:** linking to the old file (above); comparing `Last-Modified` or the archive's length (the ETag identifies the content, and the servers sent no `Last-Modified`); the Actions cache (10 GB for the repository, evicted after 7 unused days, and the release already holds the files); keys for trails, places and curvature (Geofabrik's extracts change daily) and for terrain-hd (opt-in, cut from several archives).

## 0037 — Fourteen more regions: the Alps, southern Germany, northern Italy, Slovenia and south-eastern France

**Date:** 2026-12-23 · **Status:** accepted; three regions built locally, none published yet

**Context.** Four regions in north-eastern Italy are published. The design of 2026-12-23 ([regions, a fuller map, roads and routing](superpowers/specs/2026-12-23-regions-roads-and-routing-design.md), section 1) adds the rest of the Alps and the country around them. A region's id is permanent once released, so ids, boxes and outlines were settled before the first build.

**Decision.**
- **Ids** follow Geofabrik's spelling (`bayern`, `rhone-alpes`), except the Italian regions, which use their own names as the first four do. Austria is split into `austria-west` (Vorarlberg, Tyrol, Salzburg) and `austria-east` (the other six states).
- **A box** is the bounds of the region's relations, rounded outward to four decimals.
- **All fourteen take the places of the whole box** (ADR 0020), but only from extracts another region needs anyway. ADR 0020 lists every extract that meets a box; doing that here would download Baden-Württemberg's French or Bavaria's Czech neighbour for a corner of one map.
- **`emilia-romagna` is cut from `italy/nord-est` and `italy/centro`.** Geofabrik's `nord-est` leaves out six of the region's border ways: five around Montecopiolo and Sassofeltrio and a small ring in the province of Lucca. Without them the outline doesn't close, and the build stops.
- **`rhone-alpes` lists eight relations, not nine.** Rhône (7378) already contains the Lyon metropolis (4850450). A trial build listed both, and the overlap was cut out: around Lyon 2 roads were left of 5,504, and the build passed every check. The clip step now refuses relations that overlap.
- **The 30 MB target for the curvature file is withdrawn** (ADR 0008, decision 4). It was there so that an app could bundle the file. Regions are downloaded, and the smallest file measured below is twice that size.

All fourteen outlines were checked against the extracts of 2026-12-22: each relation has the expected name, each region's bounds round to its box, and no two relations of a region overlap.

**Measured** on a Mac with the extracts already downloaded. Sizes are in MB (10⁶ bytes); trails and places include their map overlays:

| Region | Time | Basemap | Land cover | Terrain | Trails | Places | Curvature | Total |
|---|---|---|---|---|---|---|---|---|
| `switzerland` | 3 min 38 s | 617.5 | 10.9 | 351.6 | 59.6 | 22.6 | 110.9 | 1,173.2 |
| `austria-east` | 4 min 0 s | 704.9 | 12.0 | 371.3 | 50.2 | 22.4 | 133.6 | 1,294.3 |
| `rhone-alpes` | 2 min 47 s | 525.8 | 9.4 | 302.0 | 32.8 | 21.9 | 178.5 | 1,070.3 |
| `emilia-romagna`, data layers only | 1 min 8 s | | | | 14.6 | 15.1 | 66.0 | 95.7 |

The largest file is 705 MB, against the limit of 1.9 GiB. `bayern` has the largest box, a third larger in square degrees than `austria-east`, the second largest. Scaled by that, its basemap comes to about 0.95 GB, so no region should need a split; the first full run will show it. `rhone-alpes` took its time with both relations listed, and its sizes are from the rebuild without the overlap.

**Places missing from the corners.** Part of some boxes lies in extracts no region reads. There the map is complete, because it comes from VersaTiles, but the region's own places are not: peaks, passes, huts and villages can't be searched and don't appear along a sight line. The share of each box, sea included:

| Region | Not covered |
|---|---|
| `rheinland-pfalz` | 45 % |
| `bayern` | 17 % |
| `austria-east` | 17 % |
| `rhone-alpes` | 15 % |
| `switzerland` | 13 % |
| `baden-wuerttemberg` | 8 % |
| `provence-alpes-cote-d-azur` | 7 % |
| `slovenia` | 1.5 % |
| `emilia-romagna`, `liguria`, `toscana` | under 1 % |
| `austria-west`, `lombardia`, `piemonte-valle-d-aosta` | none |

In `austria-east`, half a point of that is a strip of Croatia around Čakovec. Croatia is one of the thirteen extracts, but the strip isn't worth one more file for that job.

**Consequences.**
- A full run builds eighteen regions and the base pack, and downloads thirteen extracts instead of six. The twelve used here are 6.0 GB; Croatia is the thirteenth.
- The new regions have no `expect` ranges until the first published build gives real counts. Until then a wrong count fails nothing.
- `emilia-romagna` merges two large extracts. It added 1.5 GB of files on disk beside them.
- An edit in OpenStreetMap can open an outline at any time. The clip step then stops and names the relation, whether the region has one or several.

**Rejected.**
- **All of Austria as one region:** scaled the same way, its basemap alone comes to about 1.2 GB in one download.
- **Every neighbouring extract, as in ADR 0020:** Czechia, Slovakia, Hungary and a row of German and French extracts, for places at the edge of a box.
- **Thinning the curvature layer to meet 30 MB:** it would drop roads or corners for a reason that no longer exists.

## 0038 — A growing track is drawn in chunks of 1,024 points

**Date:** 2026-12-24 · **Status:** accepted; measured on the simulator, not yet on a phone

**Context.** An app that records shows a line that gets a point every second or so, for hours. `MaqsMap.lines` builds the data of every line again for any change, on the main actor, so each new point costs more than the one before it. The design of 2026-12-23 ([a fuller map](superpowers/specs/2026-12-23-regions-roads-and-routing-design.md), section 2) asks for a cost that is flat up to 30,000 points and under 2 ms on a recent iPhone.

**Decision.**
- **`MapTrack` is an object the app appends to**, not a value it replaces. The track tells the maps that show it which part changed, so nothing compares points. It holds the maps weakly.
- **Its points are cut into chunks of 1,024, each a GeoJSON source with layers of its own.** MapLibre replaces a source's data whole and has no call to add to it, so the size of the last source is what a new point costs. A chunk that takes over in the middle of a run repeats the last point of the one before it.
- **A chunk holds several runs.** A signal that comes and goes makes a run each time, and a source per run would mean hundreds of sources.
- **The GeoJSON of a chunk is written as text** and not through `JSONSerialization`, which would box each of its numbers.
- **1,024 points** is a balance: a new point costs most when the last chunk is nearly full, and smaller chunks mean more sources and layers, 30 sources and up to 90 layers at 30,000 points now. Other sizes were not timed.

**Measurements.** All on an iPhone 17 Pro **simulator** with iOS 27 on an Apple silicon Mac, one point per append: the time inside `append`, on the main thread. That is writing the GeoJSON and MapLibre taking it in; the drawing that follows is not in it.

| Points in the track | Debug build, median / 90th percentile / slowest of 100 | Release build, median / slowest |
|---|---|---|
| 100 | 0.8 / 1.7 / 5.3 ms | 0.5 / 1.5 ms |
| 920, the chunk nearly full | 2.3 / 3.2 / 7.8 ms | 1.4 / 2.6 ms |
| 30,000 | 0.8 / 0.9 / 1.1 ms | 0.4 / 0.6 ms |
| 30,580, the chunk nearly full | 1.5 / 1.8 / 3.7 ms | 0.6 / 0.9 ms |

The debug column comes from the test `TrackAppendMeasurement`, the release column from the demo's `track append` signposts with a point every 0.1 s, starting 60 to 70 points after the number in the row; the two rows with the chunk nearly full stop where the next chunk takes over. The medians at 100 and 30,000 points are under 2 ms, and a track of 30,000 points costs no more per point than one of 100. A nearly full chunk costs more, but the two rows for one disagree: the first chunk of a short track took 1.4 ms in Release and 2.3 ms in debug, over the 2 ms, and an equally full one at 30,580 points 0.6 and 1.5 ms. That difference is unexplained, so how full the last chunk is does not account for the time on its own.

The phone's numbers are **not measured**. The `track append` signpost interval is there for them, and the phone run must include a nearly full chunk, in a short track and in a long one.

**Consequences.**
- A style load, the light and dark switch included, draws every chunk again in one go: 27 ms for 30,000 points in the debug build on the simulator.
- Where two chunks meet, both draw a round cap on the same point. The line and its casing are opaque, so nothing shows. The glow on the dark style and the casing's edge on the light one, drawn at 25 %, are translucent and overlap there, so both would be denser; the casing covers most of either, and none could be seen in a screenshot.
- An app that restores a track passes its points in one call. One call per point would draw the last chunk each time.

**Rejected.**
- **One source for the whole track:** the cost this decision removes.
- **A source for the finished part and one for the last points:** each time the last points move over, the finished part is set whole, which is a stall that grows with the track.
- **Building the data off the main actor:** it would hide the cost but not the growth, and an append could then overtake another.

## 0039 — Still pictures through MapLibre's snapshotter and the tile gateway

**Date:** 2026-12-24 · **Status:** accepted; checked on the simulator, not yet on a phone

**Context.** An app wants the map as an image: a route in a list row, a widget, a picture to share. The design of 2026-12-23 ([a fuller map](superpowers/specs/2026-12-23-regions-roads-and-routing-design.md)) asks for one that looks like the map, works offline inside an installed region and says when it is not complete. MapLibre has a snapshotter, `MLNMapSnapshotter`, but the tile gateway sits in front of map views, and nothing said that it also sits in front of the snapshotter.

**What MapLibre does** (read in the source at `ios-v7.1.0` and tried on the simulator):
- The snapshotter uses the process's one network session, so its tile requests reach the gateway. A picture inside the installed test region came from the archives, with nothing sent.
- One request that fails makes the whole picture fail: `Map::Impl::onResourceError` hands the first error to the still's callback. A tile offline outside every region did this, and so did a label in Cyrillic, whose glyph range the bundle lacks. A map view draws on in both cases.
- It takes a tile from its cache at once, also an expired one, and asks for the newer one beside it, unless the cached answer said `must-revalidate` (`TileLoader`). Tried on the simulator with a kept tile whose newer answer was empty, the picture then never finished. A kept empty tile did no harm: the new one was drawn.
- It draws while it still reads the style, layer by layer, and sets the style's glyph address last (`Style::Impl::parse`). When a tile with a label is there before that, MapLibre asks for the letters at an empty address, which fails, and with it the picture. That happened now and then on GitHub's slow runners; a style with thousands of layers does it every time.
- It reads every source's `attribution` as HTML with `NSAttributedString`, also when it is told not to show it. That starts WebKit on the main thread.
- The first pictures of a process can take long on a slow machine. On one of GitHub's runners the first two took about 12 and 17 seconds, with every request answered within half a second. After 12 seconds the main thread was free in both, so the credits' HTML explains at most the last 5 seconds of the second. The first 12 of each are not explained; a guess is that MapLibre compiles its shaders for the first frames. The log line of each picture, drawn or failed, gives its stages, among them when MapLibre had drawn the map (`rendered`), so the next slow one can tell.
- It takes the style as a URL only, whole points of at least 64 a side, and no room round a box.

**Decision.**
- **`MapSnapshotter` uses MapLibre's snapshotter,** with a `MaqsMap` of its own that no view shows. The packs, the gateway's set-up, the style and the credits are then the map's by construction, and so are the lines' and markers' data and images: there is no second description of a look.
- **The gateway gives a picture no errors.** A picture's style ends its tile URLs in `#maqs-snapshot`. A fragment reaches the gateway and is never sent to a server. For such a request a failure or an error status becomes an empty tile.
- **`isComplete` counts the tiles that could not be had.** Missing is: a failed request or an error status, a 429 and a running pause included; no network, or online tiles off, outside the installed regions; a tile in an installed region that has no archive for its layer, or none that can be read; a tile a base pack covers and lacks; and a tile that did not come in time and is not on the phone either. In the region and the base pack a map shows a hole there too. Not missing is: a tile from an archive, a region's border, a base pack or the network; a tile of the provider's that MapLibre kept from an earlier picture and the network could not renew, which a map draws as well; a tile the region's archive of the layer has nothing for; and one the provider answers with 204 or 404. MapLibre keeps that empty answer until the provider's expiry has passed (VersaTiles sends `max-age=21600` with a 204, six hours), and a picture without the network is complete until then; after that the place is missing, because an expired empty copy does not stand in. Missing letters do not count.
- **Every answer to a picture says `must-revalidate`,** beside the provider's own expiry. Without it a picture of a place drawn before fails at its timeout when a tile MapLibre kept has nothing in its place now: an expired tile of the provider, or a tile of an installed pack that has since been removed, since a pack's tiles have no expiry. With it MapLibre asks first and draws the answer. But a 304 about a copy that is empty gives it nothing to draw, and the picture hangs the same way. An empty answer to a picture therefore never carries the provider's tag, but the gateway's `"maqs-none"`, which nothing confirms (ADR 0017, amended 2026-12-24).
- **Glyphs go through the gateway,** on the reserved host, which answers 204 for a file the bundle lacks. The letters are left out, as on a map.
- **One picture at a time in the process,** in the order asked. Each takes about what a map view takes, and the count of missing tiles is for one.
- **The timeout covers the whole call, the wait for a turn included.** An app that asks for a picture wants to know how long it can take, and a timeout that starts later would leave a call behind a long queue without an end. An app that asks for many at once gives them more time. After four fifths of the time the gateway stops waiting for the network and asks it nothing more. The tiles that are left come from the phone, a region's border or a base pack, as they do for a map whose request failed, so a slow network gives a picture with holes at worst rather than none.
- **Cancelling throws `snapshotFailed`.** The call throws `MapError` only, and `CancellationError` is none; `Task.isCancelled` tells the two apart.
- **The style comes in two steps.** The file the snapshotter is given has the glyph and sprite addresses and no source or layer. MapLibre keeps the glyph address of the style before, so when the style callback then sets the whole style (`MLNStyle.styleJSON`), the address is right from the first tile. The whole style, with the coordinates of the app's areas, lines and markers, never reaches the disk. The sources written into the style lose their `attribution`: the credits are the package's own. A custom style's source given by `url`, or a PMTiles file's metadata, can still bring one, which MapLibre then reads.
- **The style file is short-lived.** Its folder is removed when the call ends in any way. For what a killed process left, it is also removed before each picture and when a snapshotter is created while no picture is being drawn.
- **The picture is composed by the package:** cut to the exact pixels asked, and the credits written along the bottom at 9 points. MapLibre's own attribution would write the style's text, not the credits an installed pack provides. Credits that would take more than a third of the height, or whose words are wider than the picture, are not written: cut off or over the whole map they serve nobody. `MapSnapshot.drawsCredits` is then false, and the app shows `credits` beside the picture. Smaller type was rejected, because 9 points is already small.

**Consequences.**
- A picture does not use the tiles a map of the same place has just cached, because the mark makes them other URLs. The first picture of a place online asks for its dozen or so tiles; a later one uses those until the provider's expiry.
- Offline outside the installed regions a picture has a hole in its basemap where a map would show a coarser tile, of a base pack or of an installed region nearby. MapLibre looks for a coarser vector tile only when the finer one failed, and a failure ends a picture. Hillshade still falls back to its coarser tiles.
- A custom style with a source of its own that fails still makes the picture fail: the gateway does not see that source.
- A box is fitted no closer than zoom 17, and a single point gets 15: a recording of a few metres would otherwise fill the picture at zoom 22, with nothing to tell the place by.
- A picture at the largest size, 4,096 pixels a side, takes up to three times 64 MB while it is made, besides the graphics memory. A widget's extension has not that much, so the app draws the picture for it.
- A `MapLine` has one colour, so a track coloured by speed is several lines end to end, on a map and on a picture alike.
- iOS gives an app in the background no graphics time, so pictures are for the foreground.

**Rejected.**
- **An offscreen `MLNMapView` as the way to a picture:** it needs a window and a run of frames until the map is idle, and nothing says when the last tile that will come has come.
- **Letting a picture fail when a tile is missing:** an app would have nothing to show where it has the line and most of the map.
- **MapLibre's cache for a map's and a picture's tiles together:** the empty tiles given to a picture would land in the map's cache, and a map would draw them.
- **A query instead of the fragment:** it would reach the provider if the gateway ever let one through.

## 0040 — Administrative areas as a data layer

**Date:** 2026-12-24 · **Status:** accepted; all eighteen regions built locally, none published yet

**Context.** The regions carry trails, places and roads, but nothing that says which municipality, province or region a point is in, or what an area's outline is. OpenStreetMap has both, as `boundary=administrative` relations, in the extracts the data layers already read. Two things stand between those relations and a usable outline: some borders run out to sea, and a full outline has far more points than a phone should draw.

**Decision.**
- **A seventh standard layer, `boundaries`,** one SQLite file per region (`<region>-boundaries.v1.sqlite`): each area's names, level, parent, full outline and simplified outline. The format is in [`docs/data-format.md`](data-format.md).
- **Three levels, by `admin_level`:** 4 is a `region`, 6 a `district`, 8 a `municipality`. A region can map others with `areas` in `config/regions.yaml`; none of the eighteen needs to.
- **Areas are read from the region's extract, not from its cut,** so an area on the region's border has all its border ways. An area is in the file when at least 99 % of its land is inside the clip. The clip follows the same OSM borders, so in all eighteen regions an area was either inside or outside, never in between; the last percent is room for rounding.
- **Outlines end at the shore.** The area's polygon is cut along `natural=coastline`, and the pieces on the coastline's left are kept: OSM draws a coastline with land on the left. No list of harbours or islands is needed. Sea that no coastline in the area touches stays in the outline, because nothing in the area tells it from land.
- **Lagoons are land.** OSM's coastline runs along the outer shore of Venice's barrier islands, so the lagoon stays in the outline. Taking it out would need the lagoon's own water polygons, a different rule for one place.
- **Simplified outlines share their borders.** `coverage_simplify` works on all areas of a level at once, in metres, with a tolerance of 50 m. That is the side of the square a dropped triangle may cover, not the furthest a line moves: narrow piers and spits can go, 604 m of one in Trieste. Simplifying one area at a time would leave gaps and overlaps between neighbours.
- **An area that can't be used is reported, not fatal.** Missing border ways, an outline that doesn't close, a missing name, a coastline that ends inside an area and one that looks reversed are anomalies in the build report. One bad edit in OpenStreetMap must not stop a month.
- **A reversed coastline is noticed by contradiction.** An area reports `coast_direction` when one stretch of its shore has the land on the other side from the rest, or when a closed coastline has the sea inside. The check has a limit: where one reversed way is an area's whole shore, nothing in that area contradicts it, and its outline is the sea instead of the land. Only a larger area with more of the shore, such as its district, reports it. As a trial, 70 coastline ways of Liguria, Tuscany and Friuli-Venezia Giulia were turned round one at a time: each time at least one area reported `coast_direction` or `no_land`. On the real data the check is silent in all twelve regions.
- **The file says which stretch of road lies in which area** (`road_pieces`) **and how much road each area has** (`area_roads`), from the curvature layer's segments. A reader that knows which stretches of a way it has can compare them with an area's total by adding up intervals, without geometry. The lengths are the curvature layer's own, measured with the same function on the same stored line. Each piece also carries its way's class, because `area_roads` counts by class and a reader of this file has no other place to find it; it makes the file a tenth to a fifth larger.
- **Every stretch belongs to one area, the smallest.** An area's total is its subtree's, so districts that overlap and municipalities without a district never make a road count twice. In the overlap of two areas the smaller one has the road, and the other one's total is that much lower: one of the two Neuchâtel districts reads 6.7 % less than what its outline holds.
- **A way keeps its area within 5 m of the border.** Many roads are the border themselves, drawn on it or a little beside it, and the 5 m vertex merge moves a line off it. Cutting exactly would split such a road into many pieces that mean nothing. Which of the two neighbours gets it depends on where the way comes from; a start of less than 1 m does not count.
- **No curvature file from the same extract, no boundaries file.** Trails goes on without the terrain because an unknown ascent is null. An empty road table has no such value: it would read as an area without roads.
- **On the device, `Areas` in `MaqsData` reads the file,** an actor beside `Trails`, `Places` and `Roads` with their rules for opening files. What is particular to it:
  - *A position on a border is in one area, not two or none.* The point test is even-odd over all rings and half-open: a border's points belong to the area to the east, or to the north of an east–west border. It works in whole millionths of a degree, the outlines' own six decimals, so it has no rounding error, and both neighbours compute the same answer for an edge they share. The usual formula in floating point doesn't: in a trial, 136 of 200,000 positions exactly on a slanted border were in both areas or in none.
  - *A search lists exact names first,* case and accents ignored, then larger levels before smaller ones. Without that, the municipalities called just Wald came 32nd and 33rd with Bavaria installed, after the districts and the earlier names that hold a word beginning with it, and outside the first 20 results.
  - *Smallest first is by the tree:* municipality, district, region. Where two areas of one level overlap, the lower relation id comes first, so the order doesn't depend on the order of the files.
  - *An area in two files is the first file's,* also where the copies differ. A later file's copy is left out even when only that one holds the position; otherwise an area could be found at a place its own outline doesn't cover.
  - *A level the package doesn't know, an outline that can't be decoded and a ring that isn't closed are damaged data.* A point test on such an outline would give a wrong answer without an error.

**New dependency: Shapely** (locked at 2.2.0; `>=2.1` for `coverage_simplify`). It does the polygon work: cutting along the coastline, containment, area, and simplifying a coverage. pyosmium only assembles areas, `osmium` has no command for any of this, and robust polygon clipping is not something to write ourselves when a maintained library does it. Shapely is BSD-3-Clause, and its wheel includes GEOS (LGPL-2.1), which the pipeline uses and does not ship. It brings NumPy (BSD-3-Clause), which the layer also uses directly and `pyproject.toml` therefore names. Together they are about 7 MB to download and 30 MB installed. Nothing of either reaches an app.

**Measured** on a Mac, from the extracts of 2026-12-22, already downloaded. The time is the whole step, with the merge of several extracts where a region has them:

| Region | Regions | Districts | Municipalities | Size | Time |
|---|---|---|---|---|---|
| `test` | 1 | 1 | 3 | 0.3 MB | 7 s |
| `veneto` | 1 | 7 | 559 | 3.8 MB | 11 s |
| `friuli-venezia-giulia` | 1 | 4 | 215 | 2.2 MB | 11 s |
| `liguria` | 1 | 4 | 234 | 2.0 MB | 13 s |
| `emilia-romagna` | 1 | 9 | 330 | 1.8 MB | 38 s |
| `toscana` | 1 | 10 | 273 | 3.5 MB | 11 s |
| `slovenia` | 0 | 0 | 212 | 1.5 MB | 5 s |
| `switzerland` | 26 | 137 | 2,130 | 11.7 MB | 27 s |
| `austria-east` | 6 | 74 | 1,587 | 11.4 MB | 20 s |
| `bayern` | 1 | 96 | 2,192 | 18.4 MB | 29 s |
| `rhone-alpes` | 0 | 9 | 2,738 | 11.3 MB | 14 s |
| `provence-alpes-cote-d-azur` | 1 | 6 | 946 | 5.3 MB | 21 s |

These sizes and times are without the roads. With them, measured in four regions:

| Region | Ways | Pieces | Size | Extra time |
|---|---|---|---|---|
| `test` | 141 | 144 | 0.3 MB | under 1 s |
| `emilia-romagna` | 115,206 | 118,741 | 7.9 MB | 5 s |
| `switzerland` | 215,460 | 224,036 | 23.5 MB | 20 s |
| `rhone-alpes` | 272,042 | 284,670 | 23.2 MB | 20 s |

The sizes of `rhone-alpes` and of the regions below are from before the pieces had their class; `emilia-romagna` was 6.6 MB and `switzerland` 21.1 MB then.

In these four the step takes up to 2.6 GB of memory. The other regions were then built with roads too, curvature and boundaries together, from the extract and with the cutting: 32 to 122 s each. `bayern`, the largest (122 s, 32 MB), and `provence-alpes-cote-d-azur` peaked at 6.1 GB, the others at 3.8 to 4.1 GB. GitHub's runners have 16 GB.

`expect.areas` in `config/regions.yaml` is 0.6 to 2 times the counts of these builds. So is `expect.road_pieces` in the three regions of the table. A layer there has 1.03 to 1.05 pieces for each segment, so elsewhere it is the range of `curvature_segments` times 1.04.

As a check, the roads inside each outline were measured from the two finished files with separate code: the 26 cantons agree within 0.06 % each and 0.001 % together. A municipality is small enough for the roads on its border to matter, so there the total was compared with the road length 6 m inside and 6 m outside its outline: all 5,198 municipalities of the three regions lie between the two.

Simplifying leaves between an eighth and just over a third of the municipalities' points. In every built region with a coast, no outline reaches into the sea: of the points taken one metre off the shore, the few that fall inside an outline are on the other side of a tip narrower than that.

`Areas.areas(containing:)` on `switzerland` (2,293 areas) takes 3.4 ms in the median of 1,000 random positions in a release build on a Mac, under 7 ms for nine in ten. The slowest position, asked 20 times, takes 11 ms. In a debug build the median is 7 ms and the slowest position takes 26 ms. Nearly all of it is decoding outlines: a position lies in the bounding boxes of several cantons and districts beside its own. The border rule was tried on the same file: 128,467 middles of border segments two municipalities share, and 128,018 corners inside the country, each lie in exactly one municipality.

**What the extracts hold, by country.**
- **Italy:** all three levels. The Aosta Valley has no provinces, so its municipalities have the region as their parent.
- **Switzerland and Liechtenstein:** 26 cantons. Not every canton has districts, so 184 municipalities have the canton as their parent. Level 6 also holds bodies that aren't districts in the strict sense, such as St. Gallen's electoral districts, Neuchâtel's regions and the Ursern corporation, and no tag tells them apart. Liechtenstein is a country (`admin_level` 2), which the layer doesn't hold, so its two districts have no parent; its 11 municipalities are in those two.
- **Austria:** all three levels.
- **Germany:** a city that is a district of its own has no municipality, so municipalities cover 95 to 97 % of the land.
- **Slovenia:** municipalities only.
- **France:** departments and communes. The region Auvergne-Rhône-Alpes reaches beyond the `rhone-alpes` extract, so its outline is incomplete and there is no `region` row; the departments have no parent. Lyon's metropolis is one of the nine districts.

**Consequences.**
- A full run builds one more layer for each region, under a minute each on a Mac and no new download.
- The manifest now requires `boundaries` of every region in a release, like the other standard layers. A manifest without it still passes the schema, so earlier releases stay readable as `--previous`.
- NumPy and Shapely are installed wherever the pipeline runs.
- The step fails when a region's areas or road pieces are outside its `expect` ranges. The ranges come from local builds and should be checked against the first published one. A region without them fails only when all its roads miss every area.

**Rejected.**
- **An area kept when it only touches the region:** the file would hold neighbours the region has no other data for.
- **OSM's sea polygons from osmdata.openstreetmap.de:** a new source to download, for what the coastline in the extract already says.
- **`water` or `place=sea` polygons to cut the lagoon:** it would treat one place differently from every lake.
- **`osmium export` and a hand-written clipper:** the export has no coverage simplification and no clipping, so the hard part would still be ours.
- **Road pieces cut exactly at the border:** a road drawn along one would change area at every bend.
- **A road on a border counted for both sides:** the parent's total would count it twice, or stop being the sum of its parts.
- **The outlines as a tile overlay:** the outlines are few and answer questions beside being drawn. One file does both.

## 0041 — Which road a position is on, and which roads a track covered

**Date:** 2026-12-24 · **Status:** accepted; amends ADR 0016 (decision 8, matching stays with the app)

**Context.** `cornersAhead(from:)` needs to know which road the user is on and which way they travel, and until now every app had to find that out itself from `segments(near:)`. The nearest road is a poor answer: a position is off by 5 to 15 m, roads run beside each other, and at every junction several are equally near. The curvature layer adds a difficulty of its own. It holds the roads from motorway down to `unclassified`, with no residential streets, service roads or unpaved roads, so being near a road in the file says little about being on it. A matcher that always names a road is wrong whenever a trip goes through a village.

**Decision.**
- **`RoadMatcher` in `MaqsData`,** an actor that takes one `PositionFix` after another and answers with a road, `unsure` or `offKnownRoads`. What an app makes of the answer, such as which roads count as travelled, stays with the app.
- **A hidden Markov model, one step per fix.** The states are the places near the fix the user can be at, each a road, a direction and a distance along it, plus one state for being on no known road. The forward pass keeps how likely each is given all fixes so far. This is the usual way to match positions to roads; the off-road state is what this layer needs beside it.
- **Places** are looked for within `min(100, max(30, 2 × accuracy))` m, the nearest 8, each in the directions its one-way allows. A road the user was just on is looked for up to 4 standard deviations away, because at an accuracy of 15 m one fix in twenty or so falls outside the first radius. A road that comes close twice, as the legs of a switchback do, is two places.
- **Being off the known roads** costs a constant for the position and another for the course, so it wins when the roads nearby fit worse than that. A road costs a little more as the accuracy gets worse than 10 m, up to the position's constant at about 33 m, so a fix that vague can't settle on a road by itself.
- **A fix with an accuracy worse than 50 m changes nothing.** The search radius ends at 100 m, which is twice that: of a vaguer fix, the real road is often not among the places at all, and finding none would pass for being off the roads. The state stays as it was, and the last answer is repeated for up to 30 s after the last usable fix; then, and before the first one, the answer is `unsure`. The limit is one rule in `MatchModel`, for this pass and for a recorded track.
- **From one fix to the next** the way along the roads is compared with the straight line. The search goes through the junctions, never against a one-way and never turning round; turning round on a road has a cost of its own. Leaving the known roads and coming back is always possible and has a cost too. It also bridges what the file can't connect: a gap in the data, two roads that only meet in another region's file, and files without the `junctions` table (`data-2026-10`), whose roads are linked at their ends only.
- **A user who stands still** (a speed below 1 m/s, within 4 standard deviations of the last fix that counted) adds nothing: the state stays as it was. Without this rule two minutes at a light took the user off the road, because the fixes jump about and each jump costs a little. A receiver that gives no speed doesn't get the rule.
- **An answer must be clear.** The best place has to beat every other place and the off-road state by a margin of 1.5, about 9 to 2; otherwise the answer is `unsure`. Places within 20 m of road of each other, one ahead of the other, count together, so passing from one way of a road to the next is not a doubt. At a fork the roads compete until they part.
- **A fresh start** after 30 s without a fix or a jump faster than 100 m/s. A fix without a real coordinate or accuracy is treated like one that is too vague. One without a real date changes nothing either and is answered `unsure`, because it can't show whether the 30 s are over.
- **Dates can be wrong.** A fix up to 30 s before the last one used is late and ignored. One from further back means that the clock was set back or that the last date was wrong, so the matcher starts afresh; waiting for a later date would freeze it, for an hour or for good.
- **The weights are constants in `MatchModel`,** in one place for this pass and for a recorded track. They are not public: an app has no way to choose better ones.
- **The matcher runs on its reader's executor** (`unownedExecutor`), so a step reads the files without suspending and two overlapping calls can't continue from the same state. `Roads` keeps the roads and junctions it has read, up to 16 million units of the budget below, about as many bytes, and then drops them all, those that led nowhere included; `setFiles(_:)` drops them too. A trip goes on across it, because the state holds way ids and no row ids.
- **Every call has a budget.** A layer file is untrusted (ADR 0026), and a crafted one could put a million roads round one position or at one junction. What a call of a reader, or one step of a match, reads, keeps and follows is counted (`ReadBudget`), in units of about a byte of memory or a nanosecond of work, whichever is more. A query that filters rows gives none to count, so SQLite's progress handler counts its instructions, and the pages it goes through: to read a column behind a long text SQLite passes every page of that text in one instruction. Pages count and not time, so a good file doesn't fail on a slow or hot phone; the limit of time below is only for what no count sees. Over the limit the handler calls `sqlite3_interrupt` as well as returning 1: an R*Tree reads its nodes with statements of its own, the result ends only the one that runs, and the R*Tree goes on. The interrupt lasts until no statement of the connection runs any more, and a reader resets all of its own before a call returns, so the next call doesn't see it. Past 200 million units the call fails with `corruptData`: an answer from part of the data could be a wrong one.
  - *SQLite never sorts.* It would copy every column of all the rows into its sorter before the reader sees one. A query whose rows need an order asks for ids and numbers; the reader sorts those and then reads the rows it wants by id. The order of the results is the same. A file whose `id` isn't the integer key of its main table would be searched whole for each row, so it is refused when it is opened.
  - *Long texts.* SQLite can also load a text itself, for a condition or for a join that names one row again and again, and it doesn't count those pages. So values of up to 16 MiB are read only in an outline and in the whole row of a trail or road. A first query finds that row under the short limit, by its key, and a second one asks for it by `id` alone. Every other query fails with `corruptData` on a value over 4,096 bytes, which is four times the longest tag OpenStreetMap allows; the longest in the four regions built locally has 234. Before these two rules a places file of a few megabytes could keep a search busy for hours by our estimate (1.6 ms and almost no units for each row that names a text of 15 MB).
  - *A limit of time behind it.* The length limit doesn't hold for the keys of an index: SQLite loads a key whole to compare it, and that shows in no count. A crafted `road_pieces` index with keys of 15 MB took 7 ms a way in `coveredRoads(by:)`. So a call also ends after 20 s of processor time of its thread, with the same error. The clock is looked at when a query starts and in the progress handler. Waiting doesn't count, nor does what other threads do. A call changes threads only between the pieces of a recorded track, and each piece is timed on its own and added.
    The longest real call, a search over a gap of 25 km across Lyon, took 0.36 s in a release build on a Mac, so the limit is 55 times that. `coveredRoads(by:)` gets 250 µs more for each way and file, where a real one takes 4. Two crafted cases, tried with a limit of 10 s, ended at 10.1 and 10.8 s. This is the one part of the limit that depends on the device, accepted because a real call would have to run more than 50 times slower than on a Mac to meet it. A call that does meet it holds its reader for those 20 s, or the longer time that comes with the ways.
  - *What the limit is worth.* On crafted files of up to 400,000 roads (at one junction, passing through it, near the position, or with boxes over it; long names; long lines; a chain of roads of no length) a step of the matcher, a lookahead and `segments(near:)` used 114 MB of memory at the most, for names of 50 kB, and took up to 1.8 s in a release build on a busy Mac. A step that fails keeps nothing, but the system can hold the memory of long texts for a while: over twelve steps in a row on the same files the process reached 164 MB. On a phone none of it is measured.
  - *An R\*Tree without an end* (40 nodes, 50 kB, every entry of one pointing to the next) ended each of the searches for roads, places, trails and areas after about 4 s on the same Mac, before pages counted, and the one for roads after 3.4 s since: SQLite takes longer for an instruction there than the unit assumes. Without the interrupt the search still ran after 75 s. A page can cost more than its units say, too: a condition on texts of 4,096 bytes reached the limit after 2.2 s with pages of 4,096 bytes, and after 12 to 16 s with pages of 512.
  - *What real data takes.* On the made-up trips below and on fast, coarse positions round Lyon, Vienna, Zürich, Bologna and other cities a step of `RoadMatcher` took less than 5 million. The search over a gap of 24 km across Lyon took 50 million, a quarter of the limit, across Vienna 47 and across Zürich 27. `segments(near:)` and the lookahead stay near or under 1 million. The pages, counted since those measurements, add a tenth to two fifths to such calls, so the longest gap stays under half the limit.
  - *What has a budget for each file.* The searches and lists of `Trails`, `Places` and `Areas` grow with the number of regions installed, so each file has its own. The largest, a cone of 500 km all round, took 27 million units and 0.06 s in the largest of four regions, and the 5,000 highest places of a whole region 21 million. Looking up a road by its id reads the whole table and has its own budget per file too, because a user can have been on a few roads that an update took away. `coveredRoads(by:)` gets 5,000 units more for each way and file.
  - *What isn't covered.* A recorded track as a whole: each of its steps has a budget, and a crafted file can still make a long track slow, or its answer long. It can be cancelled between the pieces. Several installed files, or several roads looked up by their id in one call, each have a budget and its 20 s. And the clock is read when a query starts and every 1,000 instructions of SQLite, each of which runs to its end: an index search that compares long keys loads each of them whole, into memory too, and a join can fit about 125 of them between two looks at the clock. A crafted file can so go past the 20 s, and take memory, in proportion to its size. In a file of 90 MB with keys of 15 MB the looks came about 1.9 s apart. No reader runs a query that goes through a whole table in one instruction, such as `count(*)`.
  - Of the roads whose box holds the position, only those the position is really near are kept.
- **Roads are known by their way id,** so a way that two regions' files share is one road, read from the first file.

**A recorded track.** `Roads.match(_:)` takes all fixes at once and returns the stretches of road, in the order travelled, as a way id with metres from and to. `Areas.coveredRoads(by:)` says how much of each area's road such stretches cover.

- **The same model over the whole track.** `TrackMatcher` uses the places, the costs and the search above, but keeps for every state the likeliest way to it (Viterbi) and follows the best one back from the end. So a later fix settles an earlier doubt, and no margin is asked for. The roads between two places are the ones the search went along.
- **Three lengths** add up to about the track's: on known roads, on none, and unknown. What the track doesn't show is never counted as road. On the roads the length is the road's own. Elsewhere it is measured in straight lines between fixes, but only from one that counts to the next that is further away than 2.5 times the accuracies of the two together, and to the last one. From fix to fix the errors would add up. The price is that bends closer together than that are cut off (see below).
- **Gaps.** After a fresh start the road between counts when it is the plain connection: at most 20 % longer than the straight line, travelled at less than 70 m/s, both ends on known roads. A tunnel is like that, and so is a straight road. The search over a gap goes 25 km at most, a little more than the longest road tunnel, and follows only roads that can still lead to the other end in time. A gap with more roads in between than the budget allows is unknown; the rest of the track doesn't depend on it.
- **A short way at a junction must be needed.** The likeliest way leads over a short way beside the one travelled when the error of a few fixes points there. So each stretch of less than 100 m between two other roads is looked at again: from two fixes before it to two after it, what does the likeliest way without that road cost? When that is less than 3 more, or finding out takes more than the budget, the stretch counts as unknown. It stays when there is no other way past it, and when 30 fixes or more lie on it, not counting those that repeat the last one below 1 m/s, which are never used. The weights and the live matcher don't change.
- **Which fixes count.** As above, but with the whole track at hand a single wrong date, also one in the future, is recognised by the fixes after it and left out.
- **In pieces.** The work is done in pieces of about 10 ms. Between them the reader answers others, a cancelled task ends with `QueryError.cancelled`, and when `setFiles(_:)` replaced the files the match starts again, so one answer never mixes two releases. The roads it keeps are its own and bounded like the matcher's.
- **Covered lengths are interval sums** against `road_pieces` (ADR 0040), without geometry: stretches of one way are joined first, so road travelled twice counts once, then cut at the pieces. A stretch beyond the end of a way that is shorter now counts for nothing, and every sum is capped at the area's total, because the same numbers added in another order can differ in the last digit. A class of road with pieces and without a total is `corruptData`. A way in no open file is reported, not guessed.
- **The date of the answer** is that of the oldest file with a road near a fix or on the way over a gap, not of a region that happens to be installed too. The dates are read first, so a file without one fails before the work.
- **What counts as covered or visited stays with the app.** There is no threshold here.

**The weights.** Costs are negative logarithms of likelihoods.

| What | Weight |
|---|---|
| Distance from the road | normal, standard deviation `max(5, accuracy)` m |
| Course against the road's heading, above 3 m/s | normal, 20°, at most 6 |
| Vagueness of the fix | ln(accuracy / 10), from 0 to 1.2 |
| On no known road | 1.2, and 1.0 more when the course counts |
| Way along the roads against the straight line | difference / (3.2 × deviation) |
| Turning round on a road | 3 |
| Leaving the known roads, coming back | 8, 9 |
| Margin of a clear answer | 1.5 |

**How it was tuned and measured.** On made-up trips over the real roads of the locally built `switzerland` and `emilia-romagna` files, from the extracts of 2026-12-22. No recorded trip of anyone was used. A trip follows the roads for 20 km at speeds that suit them, with stops, and turns off onto residential streets two or three times, for 440 m in the median. It gives one fix a second with a random error of 5 or 10 m on each axis, a stated accuracy of the same size, and a course that lags in bends.

The weights come from a search over 48 trips (seed `tune-1`), with a prototype outside the package. The numbers below come from `RoadMatcher` itself, on 200 other trips (seed `eval-1`, 100 in each file, 3,739 km on the file's roads and 268 km on streets it leaves out), which were not looked at before the weights were final:

| Share of the distance | Target | Error 5 m | Error 10 m | For comparison, 15 m | 10 m, drifting |
|---|---|---|---|---|---|
| on a road, a road named that isn't travelled within 30 m | under 0.5 % | 0.18 % | 0.41 % | 0.53 % | 0.61 % |
| on a road, `unsure` or `offKnownRoads` | under 5 % | 1.8 % | 3.4 % | 9.9 % | 5.4 % |
| on a street, a road named | under 5 % | 1.6 % | 2.3 % | 2.2 % | 3.4 % |

- A road counts as right when the trip follows it within 30 m of the position, because at a junction the error decides which of two is nearer. On the strict reading, by the way at the exact position, another road is named for 1.5 % of the distance at 5 m and 2.6 % at 10 m, and the target of 0.5 % is missed. The direction is wrong for 0.01 % (5 m) and 0.02 % (10 m).
- *Drifting* means that the error changes slowly, over about 20 s, instead of anew each second. Real receivers behave more like that, so the column is the fairer warning: two of its numbers miss the targets set for the others.
- The same trips moved 20 m to the right, as on a street that runs beside a road all the way: a road is named for 0.7 % of the distance at 5 m and 4.3 % at 10 m, and the answer is `unsure` for 0.3 % and 5.7 %.
- An update takes 0.03 to 0.06 ms on average in a release build on a Mac at 5 to 15 m, 0.5 ms or less for 99 in 100, and 14 ms at the longest. At 30 and 50 m, the vaguest that still counts, more roads are near and the search goes further: 0.11 ms on average, 1.5 ms for 99 in 100, 27 ms at the longest. On a phone it is not measured, and neither is a real trip.

**How the recorded track was measured.** On made-up trips of the same kind, the weights unchanged. The numbers are for 200 trips of a third seed, `eval-2`, looked at after the rule for short ways was set. They were scored a second time after two safeguards were added to it: a short way with 30 fixes or more on it always counts, and one whose comparison goes over the budget counts as unknown. The numbers stayed the same. They compare the metres of each way that a trip really travelled, 3,117 km when road travelled twice counts once, with the metres the answer covers:

| Share of the road travelled | Target | Error 5 m | Error 10 m | For comparison, 15 m | 10 m, drifting |
|---|---|---|---|---|---|
| covered, and not travelled within 30 m along the same way | under 0.3 % | 0.02 % | 0.15 % | 0.36 % | 0.25 % |
| the same without the rule for short ways | | 0.05 % | 0.35 % | 0.70 % | 0.35 % |
| covered and not travelled, every metre, streets included | | 0.05 % | 0.28 % | 0.56 % | 0.37 % |
| travelled and not covered | under 3 % | 0.26 % | 0.52 % | 2.34 % | 1.92 % |
| the same without the rule for short ways | | 0.25 % | 0.47 % | 2.25 % | 1.86 % |

- Without the rule the first target was missed at 10 m, on these trips and on those of `eval-1` (0.47 %). Nearly nine tenths of it were whole short ways between two junctions. With the rule three quarters still are, but there is less than half of it. The price at 10 m is 0.05 % more travelled road that isn't covered, and 19 km of 4,000 that count as unknown. Of those, 8.5 km were not travelled, and most of the rest is a piece of road that another stretch covers anyway.
- The rule was set on 160 trips of seed `tune-more`, where it takes the first number from 0.36 % to 0.17 % at 10 m and the last from 0.50 % to 0.58 %. A lower bar than 3 leaves more in that wasn't travelled (0.25 % at 1.5), a higher one loses more that was (0.70 % at 6). Between 60 and 150 m the length hardly matters. The bound of 30 fixes was added after `eval-2` had been looked at, for users in a queue; it changes a few stretches there and none of the numbers above.
- On the streets the layer leaves out, a road is named for 0.06 % of the distance at 5 m and 0.22 % at 10 m. With the trips moved 20 m to the right, it is 0.6 % of the whole distance and 2.1 %.
- With two minutes of fixes missing from every trip, 3.8 % (5 m) and 4.2 % (10 m) of the road is not covered, and no more is wrong than before. Of the 200 gaps 64 were bridged at 5 m, 123 of 308 km; the others don't meet the rule and stay unknown.
- Off the known roads the length is 3 % too long at an error of 5 m, 6 % at 10 m, 10 % at 10 m drifting and 36 % at 15 m, where road that isn't covered counts too (200 trips of seed `eval-2`, 292 km on streets). From fix to fix, without leaving any out, it was 1.6 times the truth at 5 m, 3 times at 10 m and 1.4 times drifting (seed `eval-1`). The factor of 2.5 comes from 160 trips of seed `tune-more`. The matched length doesn't have this fault.
- On tight bends that length is too short instead, because bends below the threshold are cut off. In two simple simulations, with an accuracy that is meant per direction (east and north each), legs of 80 m that lie 20 m apart gave 0.6 to 0.9 of the truth at 10 m, legs of 40 m that lie 15 m apart 0.6 to 0.85, and laps of a circle with a radius of 25 m 0.2 to 0.9 at 15 m.
- Eight hours at one fix a second (28,800 fixes) take 1.1 to 1.5 s in a release build on a busy Mac, half of it for the short ways, with 32 MB in use at most; the targets were 20 s and 200 MB. A live matcher on the same reader waited 25 ms at the longest. A search over a gap of 24 km across Zürich or Bologna takes less than 0.1 s on average, in pieces. Adding up the eight-hour track's 1,997 stretches by area takes 57 ms the first time and 7 ms after that, 61,417 stretches of 800 tracks 86 ms. On a phone none of this is measured, and neither is a real track.

**Consequences.**
- An app gets the corners ahead from its positions with two calls and no geometry of its own.
- On a street the layer leaves out, close beside a road and in the same direction, a fix can't tell the two apart when its error is as large as the gap. The numbers above show how often.
- Around a junction with a street the layer leaves out, the road is still named for a few fixes after the user turned off it, and it is named again a few fixes after they are back.
- A road that was travelled can have a small hole at a junction.
- A recorded track names a road where the live matcher is still unsure, so the two can differ about the same trip.
- Covered lengths can be worked out again from stored stretches after every data update, without the track.
- `segments(near:)` stays, for apps that match in another way or only want the roads around a point.

**Rejected.**
- **The nearest road, or the nearest that fits the course:** it changes road at every junction and can't say that the user is on none.
- **A map-matching library** (Valhalla's Meili and others): each brings its own road graph in its own format, beside the file that already has the roads, and is a dependency far larger than the few hundred lines here.
- **Adding residential streets to the curvature layer,** so that every road is known: the file is over its size target already (ADR 0011), and nobody asks for the corners of a residential street.
- **Running `RoadMatcher` over the track and joining its answers:** it leaves a hole at every doubt and says nothing about the road between two fixes.
- **Bridging every gap with the shortest way:** it would count road that nobody is known to have travelled.
- **A distance limit instead of an off-road state:** a street 20 m beside a road passes every limit that a normal position error passes.

## 0042 — What an app draws itself on the map

**Date:** 2026-12-25 · **Status:** accepted; checked on the simulator, not yet on a phone; amended 2026-12-26: VoiceOver's list follows every frame (*Amendment*, below)

**Context.** Until now an app chose what a marker shows, and the package drew the rest: the circle, the ring, the shadow and the halo. An app with markers of its own design could not have them. It could not say which of two overlapping markers is on top either: MapLibre drew the one farther down the screen last, so the order changed when the map turned.

**Decision.**
- **An app gives a finished image, not a view or a drawing closure.** `MarkerContent.artwork` takes a `MarkerArtwork`: an image, another one while selected, and an anchor. The package draws nothing around it. An image can be hashed, compared and shared between markers, it is `Sendable`, and it draws the same on a map and in a still picture.
- **It is drawn at its own size in points, up to 256 a side.** A larger one is scaled down and keeps its shape. A photo given by mistake would otherwise become a texture of 48 MB or more, and one of 256 points is at most 2.4 MB at 3x. An image of no size is not drawn, and its marker is left out. Neither is an error, because both come from an app's data at run time, where the rest of the map is still worth having.
- **The image's variant is the one for the map's scheme,** the loaded style's, not for the app's current traits: an app can show a dark map in a light app, and a still picture has a scheme of its own. The location's image can be there before the first style has loaded, and until then goes by the style the map is to load. `AppImage` holds the size limit and the variant for everything an app draws itself.
- **It stands on its coordinate by its centre or its bottom edge, of the image's alignment rect.** `alignmentRectInsets` is UIKit's way to say that part of an image is shadow or glow, so there is no option of ours for it, and a pin with a shadow under it stands on its tip. The image stays whole in the style. The marker's data carries an offset (`icon-offset`, beside `icon-anchor`), so an image is shared also between markers that stand differently. A tap touches the alignment rect only: MapLibre goes by the whole image, so the map checks its answer.
- **Unranked markers are drawn in the order of the array, the last on top.** That is `symbol-sort-key` with the marker's index, however the map is turned, and it holds for the package's own markers too. By the border of two tiles the key alone is not enough: MapLibre sorts across the tiles it prepares for one frame, and draws a tile that comes later over those it has (`RenderSymbolLayer::update` and `DrawableLessByPriority`, read at `ios-v7.1.0`). Any change of a layer makes it prepare the layer's tiles together again, without laying them out. So the map switches the anchor of a translation the markers don't have, which changes nothing else. It does that only when a tile of the markers may have come, new or back from MapLibre's cache: after new markers, and once the view covers a tile it did not cover a moment before (`MarkerOrder` works out which ones, 512 points wide at a whole zoom, for every frame of a move). And only when unranked markers lie in two or more of the tiles covered. It waits until the map is idle, when every tile is there. A map that follows the location may never be, so there the end of a move will do too, half a second after the tile was asked for. Nor may a map whose moving marker moves (below), so there a step of that marker will do, half a second after the last tile was asked for: one repair for all the tiles of a camera move, not one for each step. Moves inside the same tiles have nothing put right. A still picture is prepared in one frame and needs none of this. Ranked markers keep their rank as the key, since it decides which of them are drawn at all, and the selected marker stays above all others.
- **An artwork's label is only read by VoiceOver.** Text belongs into the image: the package cannot know where under an unknown shape it would go.
- **The user's location is an image as well.** `MaqsMap.userLocationImage` goes by the same size limit, variant and alignment rect, with the middle of that rect on the location. It is drawn by an `MLNUserLocationAnnotationView` of ours, so MapLibre goes on moving it and following it, and VoiceOver reads what it read for the dot. Another image goes into the same view.
- **Between MapLibre's dot and an image, the location goes off and on again.** MapLibre asks for the view only when the location turns on (`setShowsUserLocation:`, read at `ios-v7.1.0`), and turning it off forgets the last fix and stops following. So the map hands the fix back at once and follows again without a second flight. A flight that was still running jumps to its end, as it does for a change of pitch, because MapLibre would go on from its zoom halfway.
- **One marker can move many times a second.** `MaqsMap.movingMarker` is for a position that plays back. It has a source and a layer of its own, `maqs-moving`, above every other marker, so a move sets one point, and the other markers are neither built nor put in order again. A move compares the marker's content with the last one's, images by identity, and with the same content it does not look at the image: no size, no digest, no drawing. The image has a name of its own, so that it and an equal marker's don't remove each other's. It takes no taps, because it would lie on what the user wants to touch, and VoiceOver leaves it out, because an element that moves all the time cannot be read. Its label is not drawn.
- **The user's gestures can be switched off one by one.** `MaqsMap.gestures` is a set of pan, zoom, rotate and tilt, by MapLibre's own switches, for an app whose map must not be turned by accident, say. A gesture that is off leaves nothing of itself in the others: without the pan a pinch goes about the middle and does not drag the map, and without the rotation the map does not snap to north. A double tap and a tap with two fingers go on zooming about the finger, also without the pan. They are zoom gestures, and the map could only refuse them, not have them zoom about the middle: for that it would need a second implementation of MapLibre's taps. Any change of the set ends the gesture under way, also one that adds a gesture, because a pinch that went on would go about another point and move the map by up to half a screen. The taps are not in the set: they tell the app something and move nothing.

**Consequences.**
- Overlapping markers that an app has today are drawn in the array's order from now on, not from the top of the screen to the bottom. An app that wants the old look for a map that is not turned sorts its markers by latitude, from north to south.
- Where two labels of unranked markers don't both fit, the one of the earlier marker is drawn, because MapLibre places labels in the order of the key as well.
- A marker in a tile that has just come can lie on a later one across the border until the map is idle. On a map that never is, that lasts until the end of the first camera move, or the first step of the moving marker, half a second later. A tile that took longer than that waits for the next tile, or for the idle map.
- `MarkerOrder` repeats how MapLibre chooses tiles, for a view tilted by up to 60 degrees. A MapLibre that cuts them differently could leave the order off by a border, and no test of the order itself would show it at every zoom and tilt. So `MapMarkerTilesTests` compares the tiles worked out with those MapLibre reports cutting, at whole and fractional zooms, turned and tilted, and *Updating MapLibre* in `CONTRIBUTING.md` has it run. Which tiles MapLibre keeps after they have left the view is not checked: one that comes back counts as new either way.
- The tiles are not worked out below zoom 3, for a view of more than a quarter of the earth, because its corners don't say which way round the earth it goes, nor for a tilted view whose far corners lie at the horizon or near it (more than 128 tiles, or a corner above it), because their number has no bound. MapLibre mostly tilts a map less than asked to keep the horizon out of sight, but not in a flight (`Transform::getMaxPitchForEdgeInsets` and `flyTo`, read at `ios-v7.1.0`). There any move of the camera may have brought a tile, so the order is put right after each move, or about twice a second at most while the map is never idle. That is more often than it needs, but never too seldom.
- MapLibre draws markers with a sort key one by one, not all of a tile at once, so each unranked marker is a draw call of its own. Measured with 300 artworks that share one image, on the simulator with a debug build, while the map follows fixes once a second: 300 draw calls instead of 4, about 4 ms on the main thread for the median frame instead of 1.7, and 23 % of the main thread instead of 10 %. The map kept its 60 frames a second. What it costs on a phone is not measured.
- Putting the order right costs one frame of 5 to 8 ms in that test, the slowest 13.5 ms. Doing it after every move kept the map drawing where it now rests between two fixes, but dropped no frame, and while the map turned 20 times a second the main thread was busy for 20 % of the time with it and 27 % without: the frames after it are often cheaper, for a reason not found. So the numbers don't show a saving there. It is kept to when a tile may have come because its cost grows with the markers and nothing needs it otherwise.
- Every pixel of an artwork is hashed, once per `UIImage` instance and scheme, on the main actor. An app that makes a new image for each marker pays for each; one that reuses an instance pays once, and equal images share one texture either way.
- An image for the location shows neither the heading or course nor how accurate the location is, which MapLibre's dot does with an arrow and a ring. An app that needs them has to say so itself.
- While the location goes off and on for a first image, `followMode` passes through `.none` within the call. An app that reads it afterwards, as SwiftUI does, sees no change.
- A move of the moving marker takes 0.5 ms on the main thread at the median and in the mean, 0.9 ms at the 95th percentile and 4.1 ms at worst. With the frames it causes, the main thread spends 1.3 ms more per move than on a map that draws as often with nothing moving (3.6 instead of 2.3 ms for two frames). Measured over 1,800 moves in a minute beside a line of 2,500 points, on the simulator with a debug build; not measured on a phone.
- MapLibre takes a symbol that is somewhere else after an update for a new one, and fades new ones in. It leaves the fade out when a tile it already has was laid out again (`SymbolLayout::createBucket` and `Placement`, read at `ios-v7.1.0`), which a move does, so the marker stays opaque however far it jumps; a test reads it back. In a tile that has only just come it can fade in once.
- While the marker moves nothing promises that the map is ever idle: on the simulator, moved in every frame, it was after about every fourth step (60 times in 240), by chance of timing. And while the camera holds still no move of it ends either, unlike on a map that follows the location. So the steps of the marker do for the other markers what an idle map does: half a second after a camera move, new markers or a new style the first step has the order put right, if a tile may have come, and VoiceOver's elements made again. Once each, so the cost of a step stays what it is.
- An idle map has VoiceOver's list of markers made again, because only then is it known what is drawn, and a marker that moves can make the map idle many times a second. So a marker keeps its element for as long as the map has it, drawn or not, and only what the element says and where it is are set again: with a new element each time VoiceOver would lose its place at every idle. That holds through a new style too, as for light and dark. Checked by the elements' identity in a test, not yet with VoiceOver on a phone.
- An image that also follows another trait than light and dark, such as the contrast, stays with the variant it came in.
- UIKit's copy of an image with other alignment insets no longer follows the scheme, whether the variants come from an asset catalog or from a `UIImageAsset` built in code (tried on iOS 27). Insets set in the catalog hold for both variants; in code each variant gets its insets first and is registered then.

**Rejected.**
- **An `MLNAnnotationView` per marker,** a view of the app's: hundreds of views move with the map on the main thread, they lie above every layer, and a still picture has no views.
- **Cutting the shadow off, or padding the image until its middle is the anchor:** the first loses what the app drew, the second makes the texture up to twice as high and the area a tap touches with it.
- **`symbol-z-order: source`:** it keeps the order of the data inside a tile only.
- **The location as a marker in the style:** it would jump from fix to fix, where MapLibre's view glides and stands still in the middle while the map follows.
- **The moving marker as one of `markers`:** every step would write out and lay out all of them again, and have MapLibre put them in order.

**Amendment (2026-12-26): VoiceOver's list follows every frame, not the idle map.** The consequences above have the list of markers made again when the map becomes idle, and by the moving marker's steps. In between, only a camera move or a change of the markers did it, and right after those the list still showed what the last frame had drawn. MapLibre is idle only once every tile has loaded (`Map::Impl::onDidFinishRenderingFrame`, `map_impl.cpp`, at `ios-v7.1.0`). While a tile is slow or keeps failing, the frames go on, a ranked marker gives way in one of them, and VoiceOver kept it as a button that nobody saw. The list is forgotten after every frame now (`mapViewDidFinishRenderingFrame(_:fullyRendered:)`) and made again when an accessibility call asks. So a frame costs nothing more, and an idle and the moving marker's steps have nothing left to do for it. Elements stay the same objects, as above. Test: `aMarkerThatGaveWayLeavesTheListOfAMapThatIsNotIdle`. Not checked with VoiceOver on a phone.

**Amendment (2026-12-27): an app hears where the moving marker is on the screen.** An app that lays a bubble over the marker would need the projection for every step and every frame of a camera move, and the map gives no app MapLibre's view. `MaqsMap.onMovingMarkerPoint` is called at the end of a drawn frame with the coordinate's point in the map view, when it is another than last time, and with nil when it leaves the view. A property the app observes would have been worked out for every map with a moving marker, whether anyone reads it or not. The app hears a step before MapLibre has the marker's tile ready, so for a frame or two the bubble can be ahead of the marker, and while the camera moves it is a frame behind, because the map has drawn by then; how that looks on a phone is not known. The first frame of each new view tells the point again, because the map outlives its views.

## 0043 — Downloads that stay off metered networks

**Date:** 2026-12-25 · **Status:** accepted; checked against a local server on a Mac, not yet on a phone; amends ADR 0014 on resume data, on joining a task restored after a relaunch, and on `remove` leaving such a task alone

**Context.** A region is often hundreds of megabytes, up to 1.9 GiB a file. An app could not keep an install off mobile data: every task the package makes may use any network, and the app never sees the tasks.

**Decision.**
- **`install(_:network:)` takes `.any` or `.unmetered`.** `install(_:)` stays and passes `.any`. It is a method of its own, because one method with a default value would no longer satisfy an app's own protocol that asks for `install(_:)`, nor match a reference to it. Unmetered is the system's word: `allowsExpensiveNetworkAccess` is off on each file's request, and Apple counts most mobile networks and personal hotspots as expensive. The manifest and `sources.json` are a few kilobytes and are fetched over any network, as before.
- **It is a choice of each install, not of the configuration.** A user can say "this one now, over mobile data" for one region. A session-wide setting would need a second background session, because a session's configuration is fixed once it exists.
- **Without such a network, a background install waits and a foreground one fails.** That is what the two kinds of session do by themselves. The wait shows as `downloading`, and it ends with an error after seven days, the system's limit for one file.
- **A task is never reused for the other choice.** The choice is part of a task's request and cannot be changed afterwards. Resume data carries that request, so each choice keeps its own resume file, `.resume` and `.unmetered.resume`. A new task reads the one for its choice and deletes both. The task made from it is checked as well: when its request has the other choice, it is dropped and the file starts over.
- **A restored task with the other choice is replaced.** After a relaunch the app may ask for the pack with another choice than the running task has. Joining it would download over mobile data what was asked to stay off it. It is cancelled, and resume data it ends with is dropped, because it belongs to a choice nobody wants any more.
- **An unmetered call stops such a task at once, a call for any network waits for the pack's turn.** A task over any network may be on mobile data, and a queued pack can wait long, also behind an unmetered install that waits for Wi-Fi. So the install cancels it when it is registered. An unmetered task costs the user nothing, so a call for any network leaves it running and uses its file if it finishes. If it has not finished by the pack's turn it is replaced, since it may be waiting for a network that does not come.
- **A restored task nobody wants any more is stopped, whatever its choice.** `cancelInstall` stops the pack's, also when the install was still queued and had not joined it, and keeps its resume data like any cancelled download. `remove` stops them too, with or without an install, and keeps nothing. A catalog refresh stops those whose file the manifest no longer lists, when it deletes such files: no install would ever ask for them. Like that deletion it is left out while an install is queued or running, whose plan can come from the manifest before.
- **A call that joins an install keeps that install's choice.** Two callers cannot both be right about one transfer, and the first one's is running. To change it, an app cancels and installs again.
- **Complete files are used either way.** They cost nothing more.

**Checked** on macOS 27 with a small local server, on 2026-12-25: the choice is still in the request of a task made from resume data, of a request the system follows a redirect with, and of a background task that a second process finds in the same session.

**Consequences.**
- Changing the choice in the middle of a file throws away what was downloaded of it, also from metered to unmetered.
- Between a launch and the app's call, a restored task goes on with its old choice, and to its end when the app neither asks for the pack again nor removes it. One launch leaves at most two such tasks, because one install runs at a time and downloads two files at once. An app that is relaunched again and again without asking for the same packs can gather more.
- A restored task whose file a newer catalog no longer lists goes on until the first refresh that ends while no install is queued or running. An install does not stop it, because it looks only for the files it would download now.
- An unmetered install that waits for a network holds up every later install, also one over any network, because installs run one at a time. An app can keep a waiting pack back itself: call `install` for it once there is Wi-Fi, or cancel it to let the others through.
- An app cannot tell a download that waits for a network from a slow one: both are `downloading`. A state of its own would need `urlSession(_:taskIsWaitingForConnectivity:)`, whose use with a background session was not looked into.
- Low Data Mode is a separate setting of the system (`allowsConstrainedNetworkAccess`), and neither choice looks at it.

**Not verified.** Nothing of this has run on a phone: that an unmetered download waits on mobile data and on a hotspot, that it goes on by itself once there is Wi-Fi, and what a running one does when the Wi-Fi goes away. The README's *Releasing* has the steps.

**Rejected.**
- **`allowsCellularAccess`:** it leaves out a personal hotspot, which is somebody's mobile data too.
- **Checking the network with `NWPathMonitor` before an install:** the network changes while a download runs, and an app in the background would not see it.
- **Using resume data of the other choice:** the task would download over the networks of its first request.

## 0044 — A legend's marks, drawn as the map draws them

**Date:** 2026-12-25 · **Status:** accepted; checked on the simulator, not yet on a phone; amended 2026-12-26: where the numbers live, and `TrackLayers`' copy of them (*Amendment*, below)

**Context.** An app that explains its map in a legend has to show the marks the map draws: a muted marker beside a plain one, the active line beside a hidden one. Until now it could only copy them, from the README's numbers or a screenshot, and a copy says nothing once the package draws them differently. A legend that disagrees with the map is worse than none, because it is what the user trusts.

**Decision.**
- **A marker comes as the image the map draws.** `MaqsMap.image(of:selected:dark:)` hands over what `MarkerImages` draws for a `MapMarker`, in the map's accent for the scheme asked for: the circle, the ring, the shadow, a muted marker's grey, an artwork at half its opacity. A marker is already an image on the map, and drawing it again from values would mean a second implementation of the circle, the counts and the plates.
- **A line comes as its strokes, values the app draws.** `MaqsMap.strokes(of:active:dark:)` gives `[MapLine.Stroke]`, bottom first, one for each layer that draws the line: a colour, an opacity, a width, a blur and dashes, in points, with round caps and joins. A legend sets its own length and its own layout, and an image of a line has neither. The values are SwiftUI's, never MapLibre's.
- **One source for the map and the legend.** The widths, margins, opacities, the blur and the dashes move into `LinePaint`, which the assembler's `maqs-lines-*` layers read and the strokes are made from. A test reads every stroke back from the paint of the layer that draws it, in light and dark, active or not, for lines with and without their own colour, width, casing and glow.
- **The scheme is a parameter.** As for still pictures, the app says light or dark: the map's scheme can differ from the app's, and a legend shows the map's.
- **Room to grow.** `Stroke` has no public initialiser, so a later version can give it a property, and a line can come with more or fewer strokes when its look changes. An app that draws every stroke it gets, by every property it knows, keeps drawing what the map draws.

**Consequences.**
- How closely a legend's drawing matches the map's depends on the app's own drawing: MapLibre blurs, dashes and caps a line by its own rules, and SwiftUI's need not be the same. The values say what the map asks MapLibre for, not what it puts on screen.
- `TrackLayers` draws tracks from its own copy of the same numbers; a track has no strokes for a legend, since none was asked for.
- A marker's label is not part of its image: the map draws it with MapLibre's text, which a legend writes itself.

**Rejected.**
- **An image of a line sample:** fixed in length and size, so it would not follow a legend's layout or Dynamic Type.
- **The colours and widths as public constants:** they are not enough without the rules that combine them (which lines glow, where the edge goes, what a line's own width changes), and every app would write those rules again.

**Amendment (2026-12-26): the numbers an app can set moved to `MapLineLook`.** With ADR 0045 the margins and opacities of the casing, its edge and the glow, the glow's blur and a hidden line's width and opacity are values of `MapConfiguration.lineLook`; `LinePaint` keeps the line widths and the dashes. There is still one source for the map and the legend: the strokes and the assembler's layers read both. `TrackLayers` reads the same look and has no copy of those numbers any more. A track still has no strokes for a legend.

## 0045 — An app sets how its lines look, once for the map

**Date:** 2026-12-26 · **Status:** accepted; checked on the simulator, not yet on a phone

**Context.** What lies under an app's line and what a hidden line looks like were constants. Over a busy base map they can be too faint: the edge under the light casing is half a point at 25 %, a hidden line is hard to tell from the roads of the dark style, and a line drawn along a road covers the road's name.

**Decision.**
- **One value for the map, `MapConfiguration.lineLook`.** A `MapLineLook` holds the margins of the casing, its edge and the glow, the opacities of the edge and the glow, the glow's blur, and a hidden line's width and opacity. The defaults are the constants from before, and with them the assembled style is the same text. A test holds it against that text, written out.
- **Part of the style, as the accent is.** The assembler writes the values into the lines' layers, and `TrackLayers` reads them when a style has loaded. A change loads another style, and what the app draws comes back as it does after any load.
- **`liesUnderLabels` moves the lines' layers right below the first label**, above the overlays' trail lines, and the tracks follow, because `TrackLayers` takes its place from the layer above the lines in the loaded style. Markers and the user's location stay on top. A tap still finds the lines: MapLibre looks for a line in the layers it is asked about, whatever is drawn over them.
- **Values are kept in range** when they are set, as a line's width is, and one that is not finite counts as its default, so no app can hand MapLibre a number it cannot draw.

**Consequences.**
- A change of the look costs a style load, so it is a setting and not something to animate.
- Where two chunks of a track meet, the glow and the edge overlap (ADR 0038). A stronger glow shows that more than the default one; an edge at full opacity not at all.
- A strong glow shows small spikes at sharp bends, where MapLibre blurs the round joins. The default glow has them too, too faint to notice.
- In a still picture a hidden line is drawn twice near a tile edge, and where the second line's dashes fall into the gaps of the first it can lose its dashes. That was so before this decision and is a known limit. A legend's strokes are not affected.
- The overlays' trails keep their own look: the look is for what the app draws.

**Rejected.**
- **A look per line:** more properties in every line's data and more expressions in every layer, for lines that are meant to look alike. Colour, width, casing and glow are a line's own already.
- **Leaving it to the app's own style:** the lines' layers are the package's, added to whatever style the app brings, and a style cannot reach them.
- **Names over the lines as the default:** it would change what every app shows.

## 0046 — The bends ahead are measured on the line of the road walked

**Date:** 2026-12-26 · **Status:** accepted; measured on made-up trips over published regions, not yet on a road or a phone; amends 0008, 0011 and 0016

**Context.** The lookahead reports the corners the files hold, with `min_radius_m`. That is the radius of the circle through the vertex before a corner, its apex and the vertex after it (ADR 0011). Before and after a hairpin those vertices are often far down the straights, so a hairpin of 12 m is stored with a median of 81 m on drawn arcs. A corner is also found on one OSM way at a time: of the tight bends on made-up trips in two regions, 16.3 % lie across a way end and 4.6 % have no corner at all. So the files cannot say how tight the next bend is. The design, with every measurement, is `docs/superpowers/specs/2026-12-26-bends-ahead-design.md`.

**Decision.**
- **`Lookahead.bends`, found on the device.** The walk reads the geometry of every road it follows anyway. It joins those lines into one and `BendFinder` finds the bends on that, by turn per metre: a vertex speaks for half the way to its neighbours and no further than an arc drawn to within 1.5 m of the road can reach; the first and the last vertex of a bend speak for no more road outside it than inside, or the straights would widen a short bend. `radius` is measured over the tightest 45°. Every file published so far is enough.
- **The line is longer than the question.** It starts about 80 m behind the user, on the user's own road, and goes on 150 m past the distance, so that a bend the user is in and one that begins just before the distance are whole. `corners`, `path`, `forks` and `end` are what they were without the extra metres, and a damaged value found only there ends the line instead of the answer. A file that can't be read at the moment still fails it.
- **`corners` and `min_radius_m` keep their meaning.** `docs/data-format.md` is normative and installed files hold those numbers. The documentation now says what they are not.
- **What the data can't tell is not guessed.** `vertexCount`, `setting` and `afterFork` say how good the evidence is; there is no percentage. The package reports bends and leaves to the app whether, when and how it says something about one.

**Consequences.**
- A bend is as good as the line OpenStreetMap draws. The files know nothing of the surface, the width, the camber or the sight.
- `entry` is a few metres early and `exit` as much late, up to about 15 m on a wide bend drawn with few points. Under 45° the radius is that of the whole bend with those metres in it, so a 20 m bend of 30° reads 30 m. A wide bend drawn with few points can come as two.
- Measured on made-up trips with an error of 5 m, drifting: 96 to 97 % of the bends were known in time at 30 to 90 km/h, 1 to 2 % missed, and 5 to 14 in 100 km were false. The true bends are those the same rule finds on the undisturbed line, so this says how early a bend is known, not whether the rule is right.
- The bends add little time: a lookahead of 1,000 m on two regional files takes 0.25 to 0.31 ms at the median on a Mac, 0.04 ms of it for the bends. A phone was not measured.
- Bends and corners follow two rules and don't pair up. A recorded track's score and corners (`Curvature`) still compare with the files' corners.
- The bends of the next answer are new values: an app matches them to the last answer's by turn and overlap, as `Lookahead.bends` says. At the end of a way the bend the user is in changes at once, because behind the user only their own segment is looked at.

**Rejected.**
- **Better corners in the files now:** every region would need a rebuild under a new format version, an installed one would say nothing until its update, and a bend would still end where its way ends. If a version 2 is due for another reason, `min_radius_m` can follow this method there.
- **The stored corners with a rule on top:** a hairpin and an easy bend of 80 m carry the same number, and no rule tells them apart. At 30 km/h that missed seven in ten of the bends a user has to slow down for, counted by this decision's rule, which leans against them.
- **Following every way on at a fork:** 80 false bends in 100 km instead of 11 for a user who keeps to the road, and nothing gained.
- **Nothing past the first fork:** 4 points fewer of the bends in time. `afterFork` lets an app choose that.

## 0047 — Areas get edges, and their colours change as feature states

**Date:** 2026-12-27 · **Status:** accepted; what a change costs in frames is measured on a simulator by `AreaFillMeasurement`, not on a phone

**Context.** An area was a fill with a hairline of its own colour, and an app that wanted a border drew a `MapLine` along the outline: the shape handed over twice, above the roads, and never thinner than a point, which on a country's municipalities seen from afar is a grey country. A change of one area's colour replaced a `match` over all of them in the layer's paint, after which MapLibre laid out every tile in view again. Feature states had been left out because a still picture cannot have them and would have needed the colours a second way.

**Decision.**
- **`MapArea.Edge`: a colour, a width and a dash,** drawn by line layers on the areas' own source, right above the fills and so under the roads and every line of the app. Without one nothing is added.
- **The colours are in the areas' data, and a feature state goes before them.** The style's expression reads the state, else the data, so a map and a picture share it. A change of colour is a state per area that changed. Until the first frame after a style load MapLibre drops states, so until then a change hands the outlines over again.
- **One layer per width and dash, thin ones first.** MapLibre has no dash per feature. A width could be a state as well, but neighbours share a border, and in one layer the later one's edge covers the middle of a wide one that marks a choice. So a width or a dash that changes costs a layout of the tiles in view, not the outlines. There are 16 layers at most, and an edge of any further look is drawn as the nearest of the first 16: an app that works a width out per area would otherwise get thousands. A layer that loses its last area stays until the tiles are laid out without it, so no frame is without the edge.
- **An edge is at most a 24th of its area on the screen, and hidden under 8 points at a whole zoom.** Between two whole zooms MapLibre blends the values of both, so an edge fades in there: none under 4 points, all of it from 16. An opacity hides it and not a width of 0, by which the shader would divide a dash. The size is the side of a square as large as the largest polygon, so a long valley and an archipelago come out as what they look like. 12 points across have half a point, 48 points two.

**Consequences.**
- A colour costs what the changed areas cost, not what all of them do.
- MapLibre keeps the vertices of the areas in memory after it has drawn them, because a state can rewrite them.
- An area's edge lies half outside it, and a tap there is the neighbour's, or nobody's on an outer border: a border is shared.
- Two dashed edges on a shared border can fill each other's gaps and look solid, so a dash is for one area among others.
- The outlines cost a little more to hand over: for 2,000 areas of 100 points the GeoJSON grows from 7.7 to 8.0 MB and takes 53 instead of 49 ms to build in an optimised build on an M1 Pro.

**Rejected.**
- **A width by zoom alone:** at one zoom a small area is all edge while a large one could carry its own. An app would have to tune the rule to the size of its areas.
- **A state for the width too, and the app orders the areas:** the order is the outlines' order, so to choose an area would hand all of them over.
- **`line-sort-key` in one layer:** it reads no state, so it costs the same layout, and dashes need layers anyway.
- **An app's lines for the borders:** the shape twice in memory, above the roads, with VoiceOver and taps of a line.

## 0048 — A region's entry is proposed from the data

**Date:** 2026-12-30 · **Status:** accepted; compared with the eighteen published regions, one region made with it

**Context.** An entry in `regions.yaml` was written by hand: relation ids looked up, bounds rounded, neighbouring extracts picked off a map, row counts multiplied. Of the fourteen of ADR 0037 one was wrong in a way only a trial build showed. Hundreds of regions can't be made like that, and the rules were already written down.

**Decision.** `maqs propose --extract <id>` prints the entry. It reads two things: Geofabrik's index (3.5 MB, kept in `.cache/`) for the extract's id, name and outline, and the administrative borders in the extract. It changes no file; a person reads the entry, settles its comments and pastes it.

| Field | Rule |
|---|---|
| `id` | the extract's own id in Geofabrik's index, dashes for slashes, so `georgia` and `us-georgia` differ |
| `name` | the relation's `name:it` and `name:en`, else its `name`. A country or state whose own border isn't complete is found by the index's ISO code, when the extract has that name too. Else Geofabrik's name, and a comment, where several relations have none together |
| `bbox` | the relations' bounds, rounded outward to four decimals (ADR 0037) |
| `clip.admin` | the relations of the highest level that hold 90 % of what the extract's areas hold: the country, or its regions where the country's border isn't complete in the extract. What they leave out is said from 1 % on |
| `places` | the whole box, with the extracts that another region needs anyway and whose outline meets it (ADRs 0020, 0037) |
| `areas` | the municipality is one of the `admin_level`s from 5 to 8 that cover 85 % of the land: the deepest where at least half the areas have a `wikidata` tag, else the deepest. Without one there are only the regions of level 4. Left out where it is 8, the default |
| `terrain_max_zoom` | 11 where no better survey than the 30 m world model covers half the land, and north of 60° N (ADR 0049) |
| `expect` | with `--report`, 0.6 and 2 times the build's counts, to two digits |

`--admin <relation>` makes a region of a part of an extract, with the id from the relation's name.

**Compared with the published regions.** Each was proposed again from the extracts of 2026-12-29 (`nord-est`: 2026-11-24), and with `--admin` where an extract holds several regions, so there the relations were given and not found. The eighteen entries stay as they are.

| Regions | What differs, and why |
|---|---|
| `lombardia`, `liguria`, `toscana`, `slovenia`, `baden-wuerttemberg`, `rheinland-pfalz`, `provence-alpes-cote-d-azur` | nothing |
| `triveneto`, `veneto`, `friuli-venezia-giulia`, `trentino-alto-adige` | up to 0.0001° at a side: their boxes were rounded to the nearest, before ADR 0037. `expect` differs in the second digit, and `veneto`'s `trails` range was drawn narrower |
| `friuli-venezia-giulia`, `trentino-alto-adige` | the names, which OpenStreetMap spells its own way ("Friuli – Venezia Giulia"), and the second one's id, which its name gives as `trentino-alto-adige-suedtirol` |
| `triveneto`, `piemonte-valle-d-aosta`, `austria-west`, `austria-east` | id and names: several relations have no name together, so a person gives them one |
| `veneto`, `friuli-venezia-giulia`, `piemonte-valle-d-aosta`, `austria-east`, `bayern` | one more neighbour, whose outline meets a corner of the box |
| `rhone-alpes` | nine relations instead of eight, the same land: the Rhône without Lyon and the Lyon metropolis, where the hand-made list has one relation that holds both. Geofabrik writes the name without its accents |
| `switzerland` | proposed without Liechtenstein, which is an extract of its own; the box is the same |
| `emilia-romagna` | refused: neither of the two extracts it is made from has its whole border |

For the fourteen regions of ADR 0037 `expect` came out the same to the digit, for the three counts their build report has.

**Consequences.**
- A person still decides three things, and the comments name them: the name of several relations together, land that no relation holds, and which level is the municipality.
- That last one is asked wherever two levels cover the land, or one does and another covers a quarter of it, so for nearly every region here but Slovenia. The comment gives each level's count, its share of the land and its share on Wikidata.
- Coverage alone can't tell a municipality from a settlement: in Croatia level 7 is 555 municipalities and level 8 is 6,754 settlements, and both cover the land. Size can't either: a municipality in Rhineland-Palatinate and a settlement in Croatia are both 8 to 9 km² on average. Wikidata can: it has 83 % of the first and 5 % of the second.
- The rule was tried on the regions here and on eleven countries, islands and states elsewhere. Croatia, Poland, Portugal, Serbia and the regions in Italy, Austria and Slovenia went through the command; for the others the shares were counted by hand:

| Where | The rule takes | Right? |
|---|---|---|
| The published regions, `piemonte-valle-d-aosta`, `emilia-romagna` and `toscana` among them | 8, with 96 to 100 % on Wikidata | yes |
| Croatia; Poland (2,480 gminas); Shikoku | 7 | yes |
| Laos, Colorado, Kyrgyzstan, Ecuador; Morocco; Namibia | 6; 8; none | yes |
| Portugal | 8, the 3,258 parishes, all on Wikidata | no: the 308 municipalities are level 7 |
| Serbia | 6, the 25 districts | no: the cities are level 7 (34 % of the land) and the other municipalities level 8 (74 %). A person joins them: `areas: { 4: region, 6: district, 7: municipality, 8: municipality }` |

- In the last two the comment asks, and shows every level that covers a quarter of the land, so both of Serbia's. Portugal needs a person's look: nothing in the data tells its parishes from municipalities. A look at the largest names of each level is enough.
- An extract with one country's code may hold more than the country, as `ireland-and-northern-ireland` does. Where its name is not one of the country's, the entry takes the extract's name and the comment asks for the names.
- Asked for all of `europe/italy/nord-est`, it lists twenty provinces and says that 5 % of the land is in none: Modena and Rimini miss the border ways of ADR 0037. So an extract of several regions is better proposed region by region.
- A region over the antimeridian, a whole continent and an extract without a complete border are refused, with the reason.
- The extract is downloaded whole, as a build needs it anyway. Asking for one that no region uses is one more file from Geofabrik.

**The first region made with it: `croatia`.** Its extract is one that `triveneto` and `slovenia` need already, for their places. It ends its terrain at zoom 11 since ADR 0049; the sizes below are from before. The entry is the command's, without a change: `areas: { 4: region, 7: municipality }` gives 21 counties and 555 municipalities. Zagreb is a county and has no municipality of its own, so a position there has only the county. A local build with the extracts of 2026-12-29 took 2 min 17 s after the download:

| Basemap | Land cover | Terrain | Trails | Places | Curvature | Boundaries | Total |
|---|---|---|---|---|---|---|---|
| 745.9 MB | 13.3 | 500.5 | 6.7 | 24.4 | 63.5 | 11.9 | 1,366.2 |

The tiles are cut by the box, as every region's are, and the country is a crescent: most of Bosnia and Herzegovina is in the file too, without places, roads or areas of its own.

**Rejected.**
- **Geofabrik's outline as the clip:** it always closes, but a clip is a list of relations today, and the outline runs beyond the border. It is a decision of its own.
- **The border by ISO code:** the index has codes for countries and American states only, not for the parts of Italy, Germany or France.
- **Writing into `regions.yaml`:** an id is permanent once released, so a person puts it there.

## 0049 — Terrain ends at zoom 11 where zoom 12 adds little

**Date:** 2026-12-31 · **Status:** accepted (owner decision: two levels of hill detail, and the published regions unchanged); `croatia` built and measured both ways

**Context.** Terrain is Mapterhorn's data. It has surveys of 20 m and better for some countries and the Copernicus 30 m world model everywhere else. All of it is stored to zoom 12, where a pixel is 13 m at 46° N, so zoom 12 of the world model is mostly the model enlarged. It is also the larger part of the file: each zoom has four times the tiles of the one before.

**Decision.** A region has a `terrain_max_zoom`, 12 by default or 11. `maqs propose` sets it by one rule: **12 when a survey better than the world model covers at least half of the region's land south of 60° N, else 11.** It prints the share.

- *Half of the land* decides for a region with both sources, so a strip along a surveyed neighbour changes nothing.
- *South of 60° N*, because the map's projection makes pixels smaller towards the poles. At 60° a zoom 11 pixel is 19 m, as a zoom 12 one is at the equator.
- The surveys' outlines come from Mapterhorn's own `coverage.pmtiles`, one zoom of it (6), 0.5 MB for the world, cut once with versatiles into `.cache/mapterhorn/` in about 40 seconds.
- The share is of the land the region's relations hold, cut at the shore. The sea and the neighbours in the box don't count.

**A neighbour keeps its detail.** A region's files fill its box, and inside the box of an installed region the map never goes online. About 90 % of Slovenia lies in Croatia's box, so zoom 11 alone would take zoom 12 from Slovenia's hills, with signal too. A zoom 11 region therefore has a second terrain file, `<region>-terrain-detail`, with the zoom 12 tiles that touch better-surveyed ground south of 60° N, 13.5 % of Croatia's box.

- `<region>-terrain` is a plain file of zoom 0 to 11 and the other one of zoom 12 alone, each with a header that says so, and the box of the surveyed ground in the second. Both pass `pmtiles verify`, which the build now runs on every tile archive.
- The manifest lists it under `terrain` with `role: "detail"`. A reader that doesn't know the role skips the entry and has zoom 11 in the whole box, without a hole.
- The coverage file's version is part of its build key, so new surveys rebuild it, and it alone.
- No other file needs Mapterhorn's host, `terrain-hd` aside, which no region has today. While that is down the build takes the last release's file, or goes on without one and says so in the build report. One host must not hold back every region's release.

| Installed | Slovenia | The rest of Croatia's box |
|---|---|---|
| Only `croatia` | zoom 12 where the survey lies, from Croatia's second file | zoom 11, but zoom 12 on the surveyed Italian side |
| Only `slovenia` | zoom 12 | online at zoom 12 with signal; without, what was seen before |
| Both | zoom 12, from Slovenia's file, for its whole box | as with `croatia` alone |

With `croatia` installed, signal changes nothing inside its box.

**What the rule gives.** For the published regions it was run over Geofabrik's outline inside the box, sea included, so the coastal ones have more on land than the table says.

| Regions | Better survey | Zoom |
|---|---|---|
| Triveneto, Veneto, Friuli-Venezia Giulia, Trentino-Alto Adige, Lombardy, Piedmont with Aosta, Emilia-Romagna, Austria, Switzerland, Slovenia, Bavaria, Baden-Württemberg, Rhineland-Palatinate, Rhône-Alpes | 86 to 100 % | 12 |
| Provence, Tuscany, Liguria | 79, 67, 56 % | 12 |
| **Croatia** | **1 %**, the edge of Slovenia's survey | **11** |
| Outlines of Poland, Spain, Colorado | 92, 70, 100 % | 12 |
| Outlines of Serbia, Laos, Ecuador, Morocco, Greece | 0 % | 11 |
| Finland, Sweden | 88 and 82 %, but 1 and 24 % south of 60° N | 11 |

The eighteen published regions come out at 12, as they are. Their entries, files and build keys don't change.

**Croatia, built both ways** from the same extracts:

| | Zoom 12 | Zoom 11 |
|---|---|---|
| Terrain | 500.5 MB | 239.0 MB: 156.4 to zoom 11 and 82.6 for the neighbours' zoom 12 |
| The whole region | 1,366.2 MB | 1,104.7 MB, by sum |
| Height at 6,000 random points in the middle of the box, difference between zoom 12 and 11 | | 0.2 m in the median, under 0.8 m for 95 % |
| Height at 5,000 of the box's peaks and passes, difference between zoom 12 and 11 | | 0.8 m in the median, under 4.7 m for 95 % |
| Those peaks against the height written in OSM, median difference | 3.2 m | 4.4 m |
| Ascent of all its hiking trails | 356.6 km | 353.6 km, 0.8 % less |

Pointed summits lose the most, 34 m at the worst of the 5,000. On the map, from about zoom 11.5 on, hills have less fine detail and are shaded a bit stronger.

**The step.** MapLibre's hillshade exaggerates the slopes of a tile more the lower its zoom, by about 1.23 per zoom; the smoother zoom 11 heights take back a part. Slopes came out 16 to 27 % stronger over five places. So there is a step where zoom 11 meets zoom 12. With both regions installed it follows the edge of Slovenia's box, inside Croatia (the row of tiles at 45.40° N, and 16.61° E); with `croatia` alone, the tiles at the edge of the survey, near the border. In drawings of the first with MapLibre GL JS, which shades the same way, it is hard to see at zoom 12 and a faint straight line at 13.5 in the mountains above Rijeka, about 3 of 255 in brightness.

**What readers do.** Each file's header says which zooms it has, and both products go by it, so the layer's version stays 1.

- `MaqsUI` has one terrain source for the whole map, up to the provider's zoom 12. For a tile inside installed regions the gateway tries their files in order until one has it: the highest last zoom first, and of two that end at 12 the one that starts lower. So Slovenia's own zoom 12 comes before Croatia's second file, and of two zoom 11 regions that overlap either one's second file can answer. Where no file has the tile the answer is 204, never an online tile, and MapLibre shades with the zoom 11 tile above it. That 204 is no hole, so a still picture stays complete. This holds for terrain only: a basemap or land cover tile past its file's end leaves the ground blank, and still counts as missing. A picture of the `test` region with its terrain ended at 11 pins it.
- `MaqsTerrain` takes the second file like any other of a pack, and gives heights from zoom 12 where it has the tile and from zoom 11 beside it. The bands of a profile or a look are an upper limit. It doesn't go online for zoom 12 inside such a region.
- The pipeline's own heights, for the ascent of trails, come from the first file alone.

**Consequences.**
- Changing a region's `terrain_max_zoom` later is safe for clients: the region's next build makes a file of the other size, and the build key changes with it.
- When Mapterhorn takes in a survey of a country, `maqs propose` gives 12 for it, but an entry doesn't change by itself. Delete the file in `.cache/mapterhorn/` first.
- Package versions from before this decision skip the second file: they draw zoom 11 in the whole box, the neighbours' ground included, and say of a still picture from about map zoom 11.5 on that it is not complete.
- `terrain-hd` is not affected: it exists only where a survey does.

**Rejected.**
- **Zoom 11 for the published regions too:** they have surveys, and zoom 11 moves the ground there by more.
- **A zoom 11 region's terrain cut at its outline:** without signal and without `slovenia`, Slovenia would have no hills at all.
- **Online tiles for zoom 12 inside a region:** nothing inside a region goes online, and without signal the detail would still be gone.
- **The zoom 12 tiles in the first file:** with a header that says 11, `pmtiles verify` refuses the file, and a tool that trusts the header never finds them. With one that says 12, readers would take every missing tile for a hole, and heights would fail there.
- **A build that fails while Mapterhorn is down:** the tiles themselves come from VersaTiles; only the outlines are missing, for a file the region can do without.
- **The rule at build time:** a region's file would change by itself when Mapterhorn's coverage does. In the entry, a person sees it.

## 0050 — Each region is renewed once a quarter, a third of them a month

**Date:** 2026-12-31 · **Status:** accepted (owner decision: every three months instead of every month); not yet run on GitHub. Amends 0012 (when the window of an old version ends), 0013 (a run publishes some regions, not all) and 0036 (a manifest may name files of older releases).

**Context.** Every run built all eighteen regions, every month, and published 13.6 GB of which hardly anything a user notices had changed. The regions are to grow to hundreds, and there is one release job. A run of everything meets limits one after another, all three estimates from 0.75 GB published and 0.33 GB of extracts a region:

- **The extract job's five hours (0013) at about 50 regions on a slow day.** On 1 January 2027 the thirteen extracts, 6.2 GB, took 1 h 54 min (run 53119659171), so five hours hold about 16 GB. On 23 December 2026 the same set took 15 min 33 s, and at that pace the limit is at about 350 regions. Earlier on 1 January one extract came at 0.45 MB/s; a whole run that slow ends at about 25.
- **The release job's disk** (82 to 87 GB seen free) at about 90.
- **GitHub's 1,000 files a release** at about 110, nine files a region, or 100 if every region had a `detail` file too (0049).

Minutes and storage of a quarter, eighteen regions, from the run of 23 December 2026 (185 runner minutes, 163 of them in the regions' legs):

| | Runner minutes | Published | Extracts downloaded | Largest run |
|---|---|---|---|---|
| Every region every month, until now | 555 | 41 GB | 39 | 185 min, 13.6 GB |
| Every region once a quarter | 185 | 13.6 GB | 13 | 185 min, 13.6 GB |
| **A third every month** | about 210 | 13.6 GB, and the base pack three times | 30 | about 85 min, 5.8 GB |

With `croatia` (0048) there are nineteen regions. A third is then seven, the three runs download 9, 12 and 11 extracts, and the largest run publishes 6.7 GB, by the sizes of `data-2027-01`; its runner minutes stay about the same. On a day as slow as 1 January it takes about an hour and a half longer.

The third costs some 25 minutes more, all of them for extracts that regions of two months share. Standard runners are free on a public repository, so what counts is the size of a run, not the sum.

**Decision.**
- **A scheduled run builds the third of the regions that was built longest ago** (`maqs/schedule.py`), and publishes a manifest that lists all of them. The cron stays monthly. Three runs renew everything. With hundreds of regions the same rule runs more often, 26 times a quarter for instance, with a larger number and a different cron; nothing is undone.
- **The queue is the latest manifest.** A region's age is the newest `data_date` of its files. No list says which month a region belongs to, so none has to be kept or balanced. The eighteen, all built on 1 January 2027, spread over February, March and April by themselves, with `croatia` on top in February.
- **A region the run didn't build keeps its entries as they are,** URL included. Its files stay on the release that has them, so nothing is uploaded again and no checksum changes; clients compare checksums, so no released app needs to change. The format always allowed this, because every entry has a `url` of its own.
- **A new region doesn't wait:** one no release has is due in the next scheduled run, on top of the third, or at once by hand. When it can't be built, the release goes out without it and the run ends red. Every other failed leg still stops the release: leaving out a region that is published would take it from the catalogue.
- **By hand at any time:** `-f region=<id> -f publish=true` publishes one region out of turn, `-f region=all -f publish=true` all of them, `-f region=base -f publish=true` the base packs. Without `publish` a dispatch with a region only builds, as before.
- **A kept region is compared with GitHub's digests before it is published again.** While every run built everything, a run that died while it replaced files was repaired by the next. Now its region would stay broken until its turn. `prepare` finds it, any run that publishes builds it again, and the release job stops by name when one is left.
- **One manifest per run.** When the month's own is gone, the release job takes the copy the plan read, never the month before: the regions it keeps would come back with older files.
- **An old version of a layer stays until the region's next build,** which is what "one release" meant while every release built every region.
- **The base packs are built by every run.** It is one leg of under a minute, and usually a copy (0036).
- **`prepare` stops when it can't read the latest manifest.** Only a 404, no manifest at all, means that every region is due. Before, any failure was a warning, because the manifest only saved time.

**Consequences.**
- A region's data is up to three months old, and four when its run fails and the next month makes up for it. Two neighbours can be three months apart, so near a shared border one can show a road the other doesn't have yet, and where a border was redrawn a position can be in two municipalities, or in none.
- **An old release can hold files in use.** One may be deleted only when neither the latest manifest nor the one before it names it ([`architecture.md`](architecture.md#data-releases)). The workflow deletes none.
- **A new region's extract** that can't be downloaded still stops a scheduled run, because one job downloads them all (0013). A run by hand for another region doesn't ask for it.
- **A region built while Mapterhorn is down** and without an earlier `detail` file to take (0049) goes without until its next build, which is now up to three months later instead of one. `croatia` can meet that in February. Publishing the region by hand once the host answers is the short way, and a warning on the run's page gives the command.
- A schema change reaches the regions over a quarter. When it can't wait, `region=all`.
- A changed box or name in `config/regions.yaml` reaches the manifest with the region's next build, together with the files it describes.
- **A second run in a month shares the month's release.** Regions that release doesn't have yet are only added. One it already has is replaced file by file, with the short window in which the live manifest names a replaced file, as 0013 describes for a re-run.
- That is why more runs a month need a tag for each run first: nine runs a month in one release would pass 1,000 files. It takes the tag's pattern in the manifest's schema, the workflow's tag and `maqs previous-manifest`, and is left for when the regions need it. So is skipping a region in which almost nothing changed.
- **Rollback:** dispatch `region=all` with `publish`, then revert. From a manifest that names several releases the old code would build every region anyway, but it carries an old version only from the release before.

**Rejected.**
- **Every region once a quarter:** the simplest today, a changed cron and nothing else, and the fewest minutes. It keeps the run that breaks first as regions are added, one failure costs the quarter, and it would have to be undone.
- **A fixed third by position or by a hash of the id:** a region added in the middle moves the others, or the thirds become uneven, and a failed run is lost for a quarter.
- **Copying the unchanged files into each release (0036):** each release would be complete and could outlive the others, for 13.6 GB and a whole download on the release job's disk every month. The two reasons 0036 gave against links are answered here: the window no longer depends on the tag, and which releases are in use can be read from the manifest.

---

## 0051 — A trail's path leaves out lifts and ferries

**Date:** 2027-01-01 · **Status:** accepted (owner decision); not yet in a data release. Amends 0006 and the brief's item 4, under which every member way was kept.

**Context.** An OSM hiking relation lists every way of the route, and a long route can ride a part of it. The assembly chained those ways like paths. So the E5 had the cable car up to Kohlern as 1.4 km of trail graded T, the E7 had the one from Malcesine to Monte Baldo, and the path from Munich to Venice crossed the lagoon. The geometry has no mark for a ride, and the length and the ascent counted it, so an app that leads someone along the path, or adds up how far and how high it goes, was wrong there.

Counted on the north-east Italy extract of 24 November 2026: 13 ways in 8 of 11,560 relations. Six are ferries, six are cable cars and gondolas, and one is a cable car closed for rebuilding (`disused:aerialway`). Two more ways have an `aerialway` tag and are walked: the zip lines of a via ferrata, tagged `highway=via_ferrata` too.

**Decision.**
- **A member way that is a lift or a ferry is left out before the legs are chained:** one without `highway` that has `route=ferry` or an `aerialway`, whatever prefix either key has. `aerialway=station` stays, because it is a building.
- **The trail has a gap there,** as where a way was never mapped, and an `ordered` trail becomes `gaps`. An `incomplete` one stays that. A ride at the very start or end of a route only makes it shorter, and the trail stays `ordered`: of the eight, the one that starts with the ferry from Barbana.
- **The build report names each one** with a `ride` anomaly.
- **`layer_schema_version` stays 1.** No column, value or encoding changes, and a reader has always had to expect gaps. The length, the ascent and the box of these trails get smaller, as after any edit in OpenStreetMap.

**Rejected.**
- **Marking the stretch instead,** with a column or a leg of its own. It would tell a ride from an unmapped gap, which an app may want one day. It is a format change, every reader would have to skip the stretch itself, and the ones already released would go on counting it.
- **Keeping only ways with `highway`.** It would also take out the huts, car parks and chapels some relations list, and with them tracks tagged only `abandoned:highway` or `assisted_trail`, which people do walk.

**Consequences.**
- A region gets this with its next build, so for up to three months some regions have it and some don't (0050), unless it is published by hand.
- **Not covered:** railways. The five relations of this extract with a `railway` way that is no `highway` walk a platform or a line that is gone, so nothing there rides. A funicular in another region would still be drawn.
- The committed fixture is from before: its one affected trail, Munich to Venice, keeps the rides until the fixtures are next rebuilt.
- **Rollback:** revert, then publish the affected regions again.

---

## 0052 — The package knows which hosts may serve tiles

**Date:** 2027-01-01 · **Status:** proposed, accepted with the merge of its pull request. Adds to 0025 (what the package accepts from the network) and 0031 (the schema as strict as the client).

**Context.** Every app reads `config/sources.json` from `main` at runtime, and the map asks the server it names for the tiles on screen. The client took any https host. So one push to `main`, for instance with a stolen GitHub login, could send the map requests of every phone to another server within a day, the age at which a cached copy is fetched again. Those requests say roughly where people look and, for the terrain around an observer, where they are. The file has to stay changeable, because it is how the map moves when a provider fails.

**The two ways.**

| | A list of hosts in the package | A signed `sources.json` |
|---|---|---|
| Stolen GitHub login | can choose between the listed hosts only | can change nothing without the key, but can put back any older signed file |
| Something new to keep | nothing | a private key, outside GitHub, since a key in Actions is in reach of the same login. Lost: no change until every app has an update. Stolen: as open as today |
| Every edit of the file | as now, by pull request | signed by hand on the maintainer's machine, and the signature published with it |
| Move to a host chosen in advance | edit `sources.json`; phones follow within a day | the same |
| Move to any other host | a package version and an app update | edit and sign; phones follow within a day |
| Code | a comparison | key handling, a second file or an envelope, a version number against old files, and a key rotation |

**Decision: the list.** It closes the hole with nothing to keep secret, and its one weakness, a host nobody thought of, is answered by listing the ways out now.

1. **`MaqsConfiguration.tileHosts`** holds the hosts a fetched or cached `sources.json` may name. Everything between `https://` and the next `/` of `tiles` and of `tilejson` has to equal one of them byte for byte. Nothing is parsed, so a port, a user name, a dot at the end or a longer name that starts the same is another host.
2. **Three hosts by default,** each run by the project that makes its tiles, where nobody else can publish files. All three answered on 2027-01-01.
   - `tiles.versatiles.org`, the provider of all three layers (0004).
   - `vector.openstreetmap.org`, the OpenStreetMap Foundation's Shortbread tiles (0001), for the basemap.
   - `tiles.mapterhorn.com`, the terrain at its source, WebP in Terrarium encoding at 512 px like ours.

   A listed host gets no request until `sources.json` names it. Shared hosts such as `s3.amazonaws.com` or a CDN's common name never belong here, since anybody can have a folder there.
3. **A file with another host is refused whole,** as `SourcesError.invalid("basemap.[0].tiles: host not allowed")`. The last good copy stays, or the built-in one if there is none. A copy that an older version cached is checked again when it is read, so an update of the app also drops a bad one. Plain http, damaged JSON and a file cut short end the same way, as before.
4. **The built-in copy** is checked against the default list whatever the app sets, so there is always a server.
5. **The schema has the same list** (0031), so a file that the apps would refuse fails in CI. A Swift test compares the two, and a change to either runs it.
6. **An app with its own `sourcesURL`** adds its host to `tileHosts`. That is the one case in which an app of today has to change something.

**If VersaTiles fails.**
- Basemap or terrain: an edit of `sources.json` to one of the other two, by pull request. The OpenStreetMap Foundation's server has a usage policy (0001). Read both projects' terms on the day, and ask them before staying. Their templates (`…/shortbread_v1/{z}/{x}/{y}.mvt`, `…/{z}/{x}/{y}.webp`) fit the format.
- Land cover has no second server. Leave `landcover` out of the file, and the map draws without it outside downloaded regions.
- Any other host: add it to the list and the schema, release the package, and let the apps update; only then edit `sources.json`, because an older app refuses the file and stays on the last good copy. Downloaded regions keep working all the while.

**Consequences.**
- Phones are covered from the app version that has this package version. Older ones go on accepting any https host, and nothing on the server side can change that.
- Somebody with the login can still switch the map to another listed host, or to a wrong path on one, and so blank the online map until the file is corrected. They learn nothing by it.
- The manifest and the region files are not covered. They come from this repository's releases, their checksums are in the manifest, and the same login could replace both. Those requests carry no position.
- `tileHosts` and `defaultTileHosts` are new public API, and additive.

**Rejected.**
- **A signature as well as the list:** two things to run for the one gain of moving to a host nobody listed without an app update.
- **Dropping the file and building the server in:** the safest, but a provider that fails would then need an update of every app.
- **A host name of the project's own that points to the provider of the day:** it would allow any move without an app update. But it needs a domain, a certificate at each provider and another login to guard, and whoever gets that login has the whole hole back. The maintainer can still add one to the list later.

**Rollback.** Revert; the file on `main` is the same either way.
