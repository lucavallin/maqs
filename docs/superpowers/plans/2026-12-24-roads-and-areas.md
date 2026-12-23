# Roads and Areas Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Answer "which road am I on", "which area is this" and "how much of its road have I covered" from the installed files, and let the map fill areas.

**Architecture:** The pipeline gains a `boundaries` layer: one SQLite file per region with the administrative areas, their outlines, and the curvature layer's roads cut at area borders, so the device adds up intervals instead of doing geometry. `MaqsData` gains an `Areas` reader and a hidden-Markov matcher with an explicit off-road state, run inside the `Roads` actor. `MaqsUI` fills polygons the app passes.

**Tech Stack:** Python 3.12, pyosmium, Shapely 2.1 (new, pipeline only), Swift 6.2 tools in Swift 6 mode, SQLite, Swift Testing, MapLibre Native 7.1.0.

**Spec:** `docs/superpowers/specs/2026-12-23-regions-roads-and-routing-design.md` (approved 2026-12-23), sections 3 and 4 and *Filled areas* of section 2.

## Global Constraints

- Nothing about the consuming apps in code, docs, tests or commits. Product rules stay out: no "visited", no thresholds for what counts as covered.
- No new Swift dependency. Shapely is a pipeline dependency only, pinned by `uv.lock`; its reason and licence (BSD-3-Clause, GEOS LGPL-2.1) go into ADR 0040.
- `boundaries` is `layer_schema_version` 1. Adding a layer keeps `manifest_version`; the schema, `docs/data-format.md` and the pipeline's own strict checks change in the same commit.
- OSM relation ids and way ids are what an app may store. Row ids never leave `MaqsData`.
- No real person's track in tests, fixtures, docs or measurements. Traces are made from road geometry.
- Coordinates and area names are never logged.
- Release assets under 1.9 GiB each; the `test` region end to end under 5 minutes; one download per extract and run.
- Before every commit, from `pipeline/`: `uv run pytest && uv run ruff check . && uv run ruff format --check .`. With Swift changes: `swift build` and `swift test` with `-Xswiftc -warnings-as-errors`, then the `Maqs-Package` scheme on a simulator addressed by UDID.

## Decisions this plan makes

- **Three levels, one default mapping:** OSM `admin_level` 4 is `region`, 6 is `district`, 8 is `municipality`. A region's entry may override it with `areas:`. A country without a level has none: Slovenia has no district, and a German city that is its own district has no municipality.
- **Areas form a tree by containment.** A road piece belongs to the smallest area that holds it, and an area's roads are those of its subtree.
- **The app passes outlines to the map, not ids.** With ids the map would need a tile overlay per region, and an area in two installed regions would be filled twice. The spec's wording is replaced; an app reads the outline from `Areas` and hands it over.
- **The matcher has three answers:** a position on a road, not on a known road, and unsure.

## Review Focus

- A rider on a residential street 20 m beside a main road: not on a known road, never the main road for more than a few fixes. (Task 5)
- A tunnel: no fixes for two minutes, then the exit. The recorded track counts the tunnel as covered when the road through it is the plain connection; the live matcher starts afresh. (Tasks 5 and 6)
- A point exactly on the border between two municipalities: one of them, always the same one. (Task 4)
- Stretches saved with last month's data against this month's areas: a way that no longer exists is reported as not found, not dropped in silence. (Task 6)
- The coast: a municipality's outline stops at the shore although its OSM relation reaches into the sea, and its islands are still there. (Task 1)

---

### Task 1: The areas of a region

**Files:**
- Create: `pipeline/src/maqs/boundaries/__init__.py`, `areas.py` (relations to areas), `coast.py` (cut at the shore), `step.py`; `pipeline/tests/test_boundaries_areas.py`, `test_boundaries_coast.py`, `test_boundaries_step.py`
- Modify: `pipeline/pyproject.toml`, `uv.lock`, `pipeline/src/maqs/sqlite_out.py`, `layers.py`, `build.py`, `validate.py`, `config.py`, `config/schemas/regions.schema.json`, `docs/data-format.md`, `docs/architecture.md`, `docs/decisions.md` (ADR 0040)

**Interfaces:**
- Produces, in `<region>-boundaries.v1.sqlite`:

```sql
CREATE TABLE areas (
  id INTEGER PRIMARY KEY, osm_relation_id INTEGER NOT NULL UNIQUE,
  level TEXT NOT NULL,              -- region | district | municipality
  name TEXT NOT NULL, name_it TEXT, name_de TEXT, name_fr TEXT, name_fur TEXT, name_sl TEXT, name_en TEXT,
  parent_relation_id INTEGER,       -- the smallest larger area that holds it, in this file
  min_lon REAL NOT NULL, min_lat REAL NOT NULL, max_lon REAL NOT NULL, max_lat REAL NOT NULL,
  outline TEXT NOT NULL, outline_simple TEXT NOT NULL
);
CREATE INDEX areas_parent ON areas(parent_relation_id);
CREATE VIRTUAL TABLE areas_rtree USING rtree(id, min_lon, max_lon, min_lat, max_lat);
CREATE VIRTUAL TABLE areas_fts USING fts5(name, name_it, name_de, name_fr, name_fur, name_sl, name_en,
  content='areas', content_rowid='id', tokenize='unicode61 remove_diacritics 2');
```

  An outline is polyline6 rings: `;` separates the rings of a polygon (outer first), `,` separates polygons; neither is in the polyline alphabet. Rings are closed. `Region.area_levels: dict[int, str]`, default `{4: "region", 6: "district", 8: "municipality"}`. `BoundariesStep` runs last and `boundaries` joins `STANDARD_LAYERS`.
- An area is in the file when at least 99 % of its land lies inside the region's clip; a region without a clip (`test`) holds every area that meets its box. Outlines are read from the region's extract, not from its cut, so they are whole.

- [ ] **Step 1: Failing tests for areas** (small synthetic OSM files)
  - `test_levels_follow_the_admin_level`, and `areas:` overrides them; an unknown level name is a ConfigError.
  - `test_an_area_inside_the_clip_is_kept_whole_and_a_neighbour_is_not`
  - `test_the_parent_is_the_smallest_larger_area_that_holds_it`: municipality in a district; without districts, in the region; at the top, NULL.
  - `test_a_relation_that_does_not_close_is_reported_and_skipped`: a warning with its id in the build report, no failure.
  - `test_simplified_neighbours_still_share_their_border`: no gap and no overlap between two simplified neighbours.
- [ ] **Step 2: Failing tests for the coast**
  - `test_the_sea_part_is_cut_off`, `test_an_island_stays`, `test_an_inland_area_is_untouched`, `test_a_lake_shore_is_not_a_coast`.
- [ ] **Step 3:** Run them. Expected: FAIL. **Step 4:** Implement.
  - Land: OSM coastlines have land on their left. Polygonise the area's border together with the coastline ways of the extract that meet it; a face is land when it lies left of a coastline edge of its own, and an area no coastline crosses is left alone. No planet-wide coastline file is downloaded.
  - Simplify with Shapely's `coverage_simplify`, one level at a time, in metres, tolerance 50 m.
- [ ] **Step 5:** Build the layer for `test`, `switzerland`, `emilia-romagna` and `liguria` from the cached extracts. Check: Liguria has 4 provinces and 234 municipalities and Emilia-Romagna 9 and 330, with any difference explained from OSM; Swiss cantons are 26 and Liechtenstein's 11 municipalities are there; no outline reaches into the sea. Record sizes and times.
- [ ] **Step 6:** Commit: `feat(boundaries): the administrative areas of a region`

### Task 2: Roads per area

**Files:**
- Create: `pipeline/src/maqs/boundaries/roads.py`, `pipeline/tests/test_boundaries_roads.py`
- Modify: `boundaries/step.py`, `sqlite_out.py`, `validate.py`, `docs/data-format.md`

**Interfaces:**
- Consumes: Task 1's areas, and `segments` of the region's finished curvature file, which the step requires as `trails` requires the terrain.
- Produces:

```sql
CREATE TABLE road_pieces (
  osm_way_id INTEGER NOT NULL, from_m REAL NOT NULL, to_m REAL NOT NULL,
  area_relation_id INTEGER NOT NULL     -- the smallest area that holds the piece
);
CREATE INDEX road_pieces_way ON road_pieces(osm_way_id, from_m);
CREATE TABLE area_roads (
  area_relation_id INTEGER NOT NULL, highway TEXT NOT NULL, length_m REAL NOT NULL,
  PRIMARY KEY (area_relation_id, highway)
) WITHOUT ROWID;                        -- the whole subtree
```

  `from_m` and `to_m` are metres along the stored curvature geometry, measured as `length_m` is.

- [ ] **Step 1: Failing tests**
  - `test_a_way_across_a_border_becomes_two_pieces`, which meet at the same distance and add up to `length_m`.
  - `test_a_way_that_runs_along_a_border_goes_to_one_area`: no slivers under 1 m, no double count.
  - `test_a_stretch_outside_every_area_has_no_piece`
  - `test_an_areas_length_is_its_subtree`: a district equals the sum of its municipalities plus what lies in none.
  - `test_the_sum_over_the_top_areas_matches_the_segments_inside_them`, within 0.1 %.
- [ ] **Step 2:** Run (FAIL), implement, pass.
- [ ] **Step 3:** Build `switzerland`: under 5 extra minutes, file under 150 MB. Record both.
- [ ] **Step 4:** Commit: `feat(boundaries): road length per area and class`

### Task 3: The layer in the release and the package

**Files:**
- Modify: `config/schemas/manifest.schema.json`, `Sources/MaqsCore/Public/Layer.swift`, `Sources/MaqsData/Store/LayerFile.swift`, `scripts/update-fixtures.sh` and the committed fixtures, `README.md`, `DATA_LICENSE.md` if it lists layers, `docs/data-format.md`, `.github/workflows/build-maps.yml` only if it names layers
- Test: `Tests/MaqsCoreTests` (manifest decoding, catalog), `pipeline/tests/test_manifest.py`

**Interfaces:** Produces public `MaqsCore.Layer.boundaries`, and `LayerFile.open(_:as: .boundaries)`.

- [ ] **Step 1: Failing tests:** `aManifestWithBoundariesListsThem` when the app asks for the layer, `anAppThatDoesNotAskIsNotOfferedThem`, and `aLayerThePackageDoesNotKnowIsIgnored` (it passes today; it proves that older versions survive the new layer).
- [ ] **Step 2:** Implement. Rebuild the fixtures with the project's script, which also adds French names and lets the older-fixture branch in `LayerFileWriterTests.swift` go. The fixtures grow by less than 1 MB.
- [ ] **Step 3:** All checks. Commit: `feat(boundaries): the layer in the manifest, the catalog and the fixtures`

### Task 4: `Areas`

**Files:**
- Create: `Sources/MaqsData/Public/Area.swift`, `AreaOutline.swift`, `Sources/MaqsData/Areas/Areas.swift`, `AreaRows.swift`, `Sources/MaqsData/Geometry/PolygonContains.swift`; `Tests/MaqsDataTests/AreasTests.swift`, `PolygonContainsTests.swift`

**Interfaces:**
- Produces:

```swift
public struct Area: Sendable, Identifiable, Equatable {
    public typealias ID = Int64                 // the OSM relation id
    public enum Level: String, Sendable, CaseIterable { case region, district, municipality }
    public let id: ID, level: Level, name: String, localizedNames: [String: String], parent: ID?
}
public struct AreaOutline: Sendable, Equatable { public let polygons: [[[CLLocationCoordinate2D]]] }
public actor Areas {
    public init(files: [URL]) throws(QueryError)
    public func setFiles(_ urls: [URL]) throws(QueryError)
    public func areas(containing position: CLLocationCoordinate2D) throws(QueryError) -> [Area]   // smallest first
    public func area(_ id: Area.ID) throws(QueryError) -> Area?
    public func children(of id: Area.ID) throws(QueryError) -> [Area]
    public func areas(level: Area.Level, in box: QueryArea) throws(QueryError) -> [Area]
    public func search(_ text: String, limit: Int = 20) throws(QueryError) -> [Area]
    public func outline(of id: Area.ID, simplified: Bool = true) throws(QueryError) -> AreaOutline?
    public func roadLengths(in id: Area.ID) throws(QueryError) -> [String: Double]               // metres by highway class
}
```

  An area in several files answers once, from the first file that holds it.

- [ ] **Step 1: Failing tests**
  - `aPointGivesItsAreasSmallestFirst`, `aPointInAHoleIsNotInside`, `aPointOutsideEverythingGivesNothing`
  - `aBorderPointBelongsToExactlyOneMunicipality`, the same one whatever the order of the files.
  - `anAreaInTwoFilesComesBackOnce`
  - `searchFindsAnyLanguage`: *Bolzano* and *Bozen*, with and without accents.
  - `aDamagedOutlineIsCorruptData`; the invalid inputs of the other readers.
- [ ] **Step 2:** Run (FAIL), implement, both test legs pass. `areas(containing:)` takes under 20 ms on Switzerland's file on a Mac; record it.
- [ ] **Step 3:** README example, DocC. Commit: `feat(data): areas, their outlines and road lengths`

### Task 5: Which road am I on

**Files:**
- Create: `Sources/MaqsData/Public/PositionFix.swift`, `RoadMatch.swift`, `RoadMatcher.swift`; `Sources/MaqsData/Matching/MatchModel.swift` (probabilities, pure), `RoadGraphSearch.swift` (distance along roads between two candidates), `MatchState.swift`; `Tests/MaqsDataTests/Support/SyntheticTrace.swift`, `MatchModelTests.swift`, `RoadMatcherTests.swift`
- Modify: `Roads/Roads.swift`, `docs/decisions.md` (ADR 0041, amending ADR 0016)

**Interfaces:**
- Produces:

```swift
public struct PositionFix: Sendable {
    public var coordinate: CLLocationCoordinate2D, accuracy: Double, time: Date
    public var course: Double?, speed: Double?          // degrees from north, m/s; nil when unknown
}
public enum RoadMatch: Sendable { case road(RoadPosition), unsure, offKnownRoads }
public actor RoadMatcher {
    public init(roads: Roads)
    public func update(_ fix: PositionFix) async throws(QueryError) -> RoadMatch
    public func reset()
}
```

- Model: a forward pass over candidates within `min(100, max(30, 2 × accuracy))` metres, at most 8, plus one off-road state. Distance to the road is scored as a normal distribution with σ = `max(5, accuracy)`; course counts above 3 m/s and respects one-way roads; a step between candidates is scored by the difference between the distance along the roads and the straight line. `unsure` when the best road does not beat the second-best other road, or the off-road state, by a fixed margin. A gap over 30 s or a jump faster than 100 m/s starts afresh. The weights are constants in `MatchModel`, tuned in step 3 and recorded in the ADR.

- [ ] **Step 1: Failing tests on hand-made roads** (`SyntheticTrace` walks a line at a speed and adds seeded noise, gaps and offsets)
  - `aRideAlongARoadStaysOnIt`, with 5 m and 15 m noise.
  - `aParallelRoadThirtyMetresAwayDoesNotSteal`, `aSideStreetTheLayerLeavesOutIsNotTheMainRoad`
  - `aUTurnFlipsTheDirection`, within 5 fixes of the turn.
  - `aForkIsUnsureUntilTheRoadsPart`, then right.
  - `theMatchFeedsCornersAhead`: the position is accepted by `cornersAhead(from:)`.
  - `standingStillKeepsTheRoad`, `aLongGapStartsAfresh`, `badFixesAreIgnored` (invalid coordinate, negative accuracy, time going back).
- [ ] **Step 2:** Run (FAIL), implement, pass.
- [ ] **Step 3:** Measure on real road geometry: 200 seeded trips of 20 km over the locally built Swiss and Emilian files, noise 5 and 10 m, one fix a second, each with detours over residential streets taken from the extract. Targets, counted by distance: wrong road under 0.5 %, off-road called a road under 5 %, on-road left unmatched under 5 %; an update takes under 5 ms on average on a Mac. The script stays in the scratchpad, the results go into ADR 0041. A missed target is reported, with the numbers, not tuned away in the test.
- [ ] **Step 4:** README example, `docs/architecture.md`, the README's out-of-scope line on map-matching goes. Commit: `feat(data): match a position to a road`

### Task 6: What a track covered

**Files:**
- Create: `Sources/MaqsData/Public/RoadStretch.swift`, `MatchedTrack.swift`, `CoveredRoads.swift`; `Sources/MaqsData/Matching/TrackMatcher.swift`; `Sources/MaqsData/Areas/Areas+Covered.swift`; `Tests/MaqsDataTests/TrackMatcherTests.swift`, `CoveredRoadsTests.swift`

**Interfaces:**
- Consumes: Task 5's model and graph search; Task 2's `road_pieces`; Task 4's `Areas`.
- Produces:

```swift
public struct RoadStretch: Sendable, Hashable, Codable {
    public let way: RoadSegment.ID, from: Double, to: Double     // metres along the way, from < to
}
public struct MatchedTrack: Sendable {
    public let stretches: [RoadStretch]     // in the order ridden
    public let matchedLength: Double, offRoadLength: Double, unsureLength: Double
    public let dataDate: String             // the oldest data date of the files used, YYYY-MM-DD
}
extension Roads {
    public func match(_ track: [PositionFix]) async throws(QueryError) -> MatchedTrack
}
public struct CoveredRoads: Sendable {
    public let lengths: [Area.ID: [String: Double]]   // metres by highway class, for the areas and their parents
    public let unknownWays: Set<RoadSegment.ID>       // in none of the open files
}
extension Areas {
    public func coveredRoads(by stretches: [RoadStretch]) throws(QueryError) -> CoveredRoads
}
```

- [ ] **Step 1: Failing tests**
  - `aTrackGivesItsWaysInOrder`, `aRoadRiddenTwiceIsCoveredOnce`, also when the two rides overlap in part and in opposite directions.
  - `aTunnelCountsWhenTheRoadThroughItIsThePlainConnection`: the gap is bridged when the distance along the road is within 20 % of the straight line and the implied speed under 70 m/s; otherwise nothing is.
  - `aStretchAcrossABorderIsSplitByArea`, `coveredNeverExceedsTheTotal` for every area and class, `aRingRoadCoveredWholeEqualsItsLength`.
  - `aWayThatIsGoneIsReported`, `overlappingRegionsDoNotCountTwice`.
  - `aLongTrackCanBeCancelled`, `anEmptyTrackGivesNothing`.
- [ ] **Step 2:** Run (FAIL), implement a Viterbi pass over the same model, pass. Cancelling needs a way out of typed throws: `QueryError.cancelled`.
- [ ] **Step 3:** Measure with Task 5's trips: wrong road under 0.3 %, missed under 3 %; eight hours at one fix a second in under 20 s and 200 MB on a Mac. Record in ADR 0041.
- [ ] **Step 4:** README example. Commit: `feat(data): the roads a track covered, and how much of an area that is`

### Task 7: Filled areas on the map

**Files:**
- Create: `Sources/MaqsUI/Public/MapArea.swift`, `Sources/MaqsUI/Content/AreaFeatures.swift`, `Tests/MaqsUITests/AreaFeaturesTests.swift`
- Modify: `Map/MaqsMap.swift`, the coordinator, `Style/StyleAssembler.swift`, `MapHit.swift`, `MapSnapshot.swift`, the demo

**Interfaces:**
- Produces: `MapArea(id: String, polygons: [[[CLLocationCoordinate2D]]], color: Color? = nil, opacity: Double = 0.35)`, `MaqsMap.areas: [MapArea]`, `MapHit.area(MapArea.ID)`, `MapSnapshotRequest.areas`. Areas draw above land cover and hillshade and below roads and labels. The accent is the default colour; opacity is clamped to 0...1.

- [ ] **Step 1: Failing tests:** `anAreaKeepsItsHoles`, `badRingsAreDropped`, `areasSitBelowRoadsAndLabels`, `anAreasColourFollowsTheColourScheme`, `aTapReportsTheAreaBelowLinesAndMarkers`, `areasSurviveAStyleLoad`, `aStillImageShowsAreas`.
- [ ] **Step 2:** Run (FAIL), implement, both legs pass.
- [ ] **Step 3:** In the demo, fill every Swiss municipality in one of five colours by the length of its roads. Expected on the simulator: drawn within 2 s, no error; the phone's smoothness is written down as not measured until it is.
- [ ] **Step 4:** README example. Commit: `feat(ui): filled areas`

### Task 8: Publish

- [ ] **Step 1:** Run the review over the whole plan and fix what it finds.
- [ ] **Step 2:** Push. The next full `build-maps` run publishes the layer; dispatch one only when no full run is due within a week.
- [ ] **Step 3:** Add `expect` ranges for `areas` from the build reports. Delete the finished roadmap items.
