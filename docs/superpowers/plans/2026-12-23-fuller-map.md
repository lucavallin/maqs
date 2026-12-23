# Fuller Map Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give `MaqsUI` what an app needs to replace a platform map: a device check, line colours, cheap growing tracks, a non-interactive mode, zoom and pan calls, and still images. Then tag `0.1.0`.

**Architecture:** Lines keep their one GeoJSON source and gain per-feature colour and width. A growing track is a separate observable object, drawn as fixed-size chunks, so an append touches only the last chunk. Still images reuse `StyleAssembler` and the tile gateway through MapLibre's `MLNMapSnapshotter`.

**Tech Stack:** Swift 6.2 tools, Swift 6 mode, SwiftUI, iOS 18, MapLibre Native 7.1.0, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-23-regions-roads-and-routing-design.md` (approved 2026-12-23), section 2 without filled areas and CarPlay, and *Order* steps 1 and 2.

## Global Constraints

- Nothing about the consuming apps in code, docs, tests or commits. The owner approved committing and pushing to `main` on 2026-12-23; tagging a version still needs the owner's word.
- Simulator first (owner, 2026-12-23): no task waits for the phone. Steps that say "on the phone" run on the simulator for correctness; the phone's numbers are measured when it is reachable, and until then are written down as not measured.
- MapLibre only under `Sources/MaqsUI/Map/`, inside `#if canImport(MapLibre)`; no `MLN` type in the public API. No new dependency.
- Read `.claude/rules/maplibre.md`, `swift.md` and `swift-tests.md` first. Every id added to a style starts with `maqs-`. Everything added at run time is added again after a style load.
- Coordinates are never logged. Invalid ones are dropped before they reach MapLibre.
- Every public symbol has DocC. A public API change updates the README example in the same commit.
- Before every commit: `swift build` and `swift test` with `-Xswiftc -warnings-as-errors`, then the `Maqs-Package` scheme on a simulator addressed by UDID. The Mac is shared: one simulator build at a time.

## Review Focus

- The phone switches between light and dark during a recording: the whole track is still there, in the new colours. (Task 3)
- The GPS loses signal and comes back: the track has a gap, not a straight line across it. (Task 3)
- The app asks for a still image with no signal outside the downloaded regions: it gets an image marked incomplete within the timeout, not an endless wait. (Task 6)
- A still image is asked for a single point or an empty line: a sensible zoom, not a crash. (Task 6)
- Two maps show the same track and one goes away: the other keeps drawing. (Task 3)

---

### Task 1: The map on a real iPhone

**Files:** Modify: `docs/decisions.md` (amend ADR 0017), `.claude/rules/maplibre.md` for any new trap.

- [ ] **Step 1:** Build MaqsDemo in Release and install it with `xcrun devicectl`. If the phone isn't reachable, do step 2's offline and drawing checks on the simulator, leave the measurements open, and go on with Task 2.
- [ ] **Step 2:** With one region installed, record an Instruments run (`Animation Hitches`, then `Allocations`): pan and zoom over mountains with hillshade for two minutes online, then two minutes in airplane mode.
- [ ] **Step 3:** Let it follow the location for 30 minutes with the screen on, and note battery and thermal state at both ends.
- [ ] **Step 4:** Write down hitch ratio, peak memory, battery used, whether anything failed to draw offline, and whether the hillshade seams show. A crash, a blank tile offline or a hitch ratio above 5 ms/s becomes a bug, investigated before Task 7.
- [ ] **Step 5:** Commit: `docs(adr): the map measured on an iPhone`

### Task 2: Line colour, width and casing

**Files:**
- Modify: `Sources/MaqsUI/Public/MapLine.swift`, `Content/LineFeatures.swift`, `Style/StyleAssembler.swift`, `Map/MaqsMapView+Coordinator.swift`
- Test: `LineFeaturesTests.swift`, `StyleAssemblerTests+Content.swift`, `MapContentTests.swift`

**Interfaces:**
- Produces: `MapLine.color: Color?`, `width: Double?` (points, clamped to 1...20, non-finite reads as nil), `hasCasing: Bool`; both initialisers take `color: Color? = nil, width: Double? = nil, hasCasing: Bool = true` last, and `==` covers all three. `LineFeatures.geoJSON(_ lines: [MapLine], activeID: String?, colors: [MapLine.ID: String]) -> Data`, whose hex colours the coordinator resolves for the loaded style, as it does the accent. Feature properties: `maqs_color`, `maqs_width` (absent when nil), `maqs_casing`.

- [ ] **Step 1: Failing tests**
  - `aLinesColourAndWidthReachItsFeature`, and absent values leave the keys out.
  - `aWidthOutsideTheRangeIsClamped`: 0 becomes 1, 50 becomes 20, NaN is absent.
  - `theStylePrefersTheLinesOwnColourAndWidth`: `line-color` is `["coalesce", ["get","maqs_color"], <today's colour>]`, `line-width` the same over 4 (solid) and 5 (active); the casing is the line's width plus 4 and filtered on `maqs_casing`.
  - `aLineWithoutAColourLooksAsBefore`: today's paint values are the fallbacks.
  - On the simulator, `aDynamicColourFollowsTheColourScheme`: a colour that is red in light and blue in dark gives the matching `maqs_color` after `setInterfaceStyle(.dark)`.
- [ ] **Step 2:** Run them. Expected: FAIL. **Step 3:** Implement. **Step 4:** Both test legs pass.
- [ ] **Step 5:** In the demo, draw 300 lines of 500 points in six colours and pan on the phone. Expected: hitch ratio under 5 ms/s; otherwise record it and stop to ask.
- [ ] **Step 6:** README example and commit: `feat(ui): a colour, a width and a casing switch per line`

### Task 3: Growing tracks

**Files:**
- Create: `Sources/MaqsUI/Public/MapTrack.swift`, `Sources/MaqsUI/Content/TrackChunks.swift`, `Sources/MaqsUI/Map/TrackLayers.swift`
- Modify: `Map/MaqsMap.swift`, `Map/MaqsMapView+Coordinator.swift`, `Map/MaqsMapView+Taps.swift`
- Test: `Tests/MaqsUITests/TrackChunksTests.swift`, `Tests/MaqsUITests/MapTrackTests.swift`

**Interfaces:**
- Produces:

```swift
@MainActor @Observable public final class MapTrack: Identifiable {
    public let id: String
    public init(id: String, segments: [[CLLocationCoordinate2D]] = [], color: Color? = nil,
                width: Double? = nil, glows: Bool = false)
    /// Adds points to the end of the current run.
    public func append(_ coordinates: [CLLocationCoordinate2D])
    /// Ends the current run; the next points start a new one, with a gap between.
    public func startNewSegment()
    public var pointCount: Int { get }
}
extension MaqsMap { public var tracks: [MapTrack] { get set } }
```

  `TrackChunks` (pure): `static let size = 1024`; `mutating func append(_:)`, `mutating func startNewSegment()`, `var count: Int`, `func geoJSON(chunk: Int) -> Data`, `mutating func takeChanged() -> IndexSet`. A chunk starts with the last point of the one before it unless a new run starts, so the line has no hole.

- [ ] **Step 1: Failing tests for `TrackChunks`**
  - `appendingOnePointChangesOnlyTheLastChunk`, at 10, 5,000 and 30,000 points.
  - `aFullChunkIsSealedAndTheNextRepeatsItsLastPoint`
  - `aNewSegmentIsNotJoinedToTheOldOne`, also when it falls on a chunk's edge.
  - `badCoordinatesAreDropped`, and one point alone draws nothing.
- [ ] **Step 2:** Run them (macOS). Expected: FAIL. Implement; pass.
- [ ] **Step 3: Failing map tests on the simulator**
  - `aTrackGrowsWithoutReplacingEarlierSources`: after 3,000 points the first two sources were set once each.
  - `aTrackSurvivesTheDarkSwitch`: all chunks are back after the style load.
  - `twoMapsShareATrackAndOneCanGo`
  - `removingATrackRemovesItsSourcesAndLayers`
  - `aTapOnATrackHitsItsLine`: `MapHit.line(track.id)`.
- [ ] **Step 4:** Run them. Expected: FAIL. Implement: per chunk one source `maqs-track-<n>-<chunk>`; all casing layers below all line layers, tracks above `lines` and below markers. The map observes a track with a weak callback, not by comparing points.
- [ ] **Step 5:** Both legs pass. In the demo add a *Growing track* mode that appends one synthetic point per 0.1 s; on the phone, measure the append with an `OSSignposter` interval. Expected: median under 2 ms at 100 and at 30,000 points. Record it in ADR 0038 with the chunk size.
- [ ] **Step 6:** Commit: `feat(ui): tracks that grow at a flat cost`

### Task 4: A map nobody can move

**Files:** Modify `Map/MaqsMap.swift`, `Map/MaqsMapView+Coordinator.swift`; test `MapCameraTests.swift`.

**Interfaces:** Produces `MaqsMap.isInteractive: Bool` (default true).

- [ ] **Step 1: Failing tests:** `aNonInteractiveMapLetsTouchesThrough` (`hitTest` in the map's middle returns no view of the map), `theAppCanStillMoveIt` (`show(_:zoom:)` works), `turningItBackOnRestoresGesturesAndTaps`.
- [ ] **Step 2:** Run, implement with `isUserInteractionEnabled`, run both legs.
- [ ] **Step 3:** Commit: `feat(ui): a switch for a map's gestures and taps`

### Task 5: Zoom and pan as calls, and two maps at once

**Files:** Modify `Map/MaqsMap.swift`, `Map/MaqsMapView+Coordinator.swift`; test `MapCameraTests.swift`, `MapLoadingTests.swift`.

**Interfaces:** Produces `func zoom(by levels: Double)` and `func pan(by offset: CGSize)` (points of screen; positive width shows what lies to the right). Non-finite input is ignored.

- [ ] **Step 1: Failing tests:** `zoomingByOneAddsOneLevel` and stops at the style's limits; `zoomingKeepsFollowing` (the follow mode is unchanged); `panningMovesTheCentreAndStopsFollowing`; `badInputIsIgnored`; `twoMapsKeepTheirOwnCameraStyleAndFollowMode` (one light and one dark, both drawn, over one `Maqs`).
- [ ] **Step 2:** Run, implement, run both legs.
- [ ] **Step 3:** Commit: `feat(ui): zoom and pan without a finger, and two maps side by side`

### Task 6: Still images

**Files:**
- Create: `Sources/MaqsUI/Public/MapSnapshot.swift`, `Sources/MaqsUI/Map/MapSnapshotter.swift`
- Modify: `Style/StyleAssembler.swift` (lines as data in the style), `Gateway/GatewayState.swift` (count failed tiles), `Attribution/` (credits drawn into an image)
- Test: `Tests/MaqsUITests/MapSnapshotTests.swift`, `StyleAssemblerTests+Content.swift`

**Interfaces:**
- Consumes: the line properties of Task 2.
- Produces:

```swift
public struct MapSnapshotRequest: Sendable {
    public enum Frame: Sendable {
        case center(CLLocationCoordinate2D, zoom: Double)
        case bounds(BoundingBox, insets: EdgeInsets)
    }
    public var frame: Frame
    public var size: CGSize          // points
    public var scale: Double         // 1...3
    public var dark: Bool
    public var lines: [MapLine]
    public var markers: [MapMarker]
    public var drawsCredits: Bool    // default true
    public var timeout: Duration     // default .seconds(15)
}
public struct MapSnapshot: Sendable {
    public let image: UIImage
    public let isComplete: Bool
    public let credits: [MapCredit]
    public func point(for coordinate: CLLocationCoordinate2D) -> CGPoint
}
@MainActor public final class MapSnapshotter {
    public init(maqs: Maqs, configuration: MapConfiguration = MapConfiguration()) throws(MapError)
    public func snapshot(_ request: MapSnapshotRequest) async throws(MapError) -> MapSnapshot
}
```

  `MapError` gains `snapshotFailed` and `invalidSnapshotRequest`.

- [ ] **Step 1: Prove the route first.** A simulator test that runs `MLNMapSnapshotter` on an assembled style (written to a temporary file, since it takes a URL) over the fixture region, with the network tripwire on. Expected: the gateway serves its tiles and the image isn't blank. If the snapshotter bypasses the gateway, stop: the fallback is an offscreen `MaqsMapView`, a different design to agree first.
- [ ] **Step 2: Failing tests**
  - `anInstalledRegionDrawsWithoutTheNetwork`: complete, not blank, tripwire silent.
  - `theImageHasTheSizeAndScaleAsked`: 300 × 200 at 3 is 900 × 600 pixels.
  - `aLinesEndsFallOnItsPoints`: the pixel at `point(for:)` of a red line's middle is red.
  - `lightAndDarkDiffer`
  - `missingTilesGiveAnIncompleteImage`: offline outside every region returns within the timeout with `isComplete == false`.
  - `aSinglePointAndAnEmptyBoxGetZoom15`
  - `aSizeOfZeroOrTooLargeIsRefused`: `invalidSnapshotRequest` outside 1...4,096 pixels a side.
  - `cancellingStopsTheWork`, and `tenAtOnceRunOneByOne`.
  - `theCreditsAreInTheImageUnlessTurnedOff`; `credits` is filled either way.
- [ ] **Step 3:** Run them. Expected: FAIL. Implement; marker images go in through the snapshotter delegate's style callback; the temporary style file, which holds the app's coordinates, is written with file protection and deleted when the call ends, whatever the outcome.
- [ ] **Step 4:** Both legs pass. In the demo add a *Share picture* button.
- [ ] **Step 5:** README example, `docs/architecture.md`, ADR 0039. Commit: `feat(ui): still map images`

### Task 7: Version 0.1.0

- [ ] **Step 1:** Confirm that what ADR 0034 requires before the first tag still holds: ADR 0029's versioned records are in the code and MapLibre is pinned at 7.1.0 or later (both true on 2026-12-23).
- [ ] **Step 2:** README: how to depend on `0.1.0`, that a minor version may change the public API until 1.0, and the changed limits. Delete the finished roadmap items.
- [ ] **Step 3:** Run `/review-change` on everything since `ab997b7` and fix what it finds.
- [ ] **Step 4:** Run every check in `CLAUDE.md`'s *Commands*, the demo's tests included.
- [ ] **Step 5:** Push. After CI is green, ask the owner to approve the tag, then: `git tag v0.1.0`, push the tag, create no GitHub release (it would take the `latest` slot, ADR 0013).
