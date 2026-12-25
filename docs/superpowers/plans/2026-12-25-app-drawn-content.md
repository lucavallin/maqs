# App-Drawn Content Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let an app draw its own markers and location on a `MaqsMap`, move one marker smoothly, choose which gestures a user has, and keep a download off metered networks.

**Architecture:** Markers stay in the one `maqs-markers` source: a new content case carries the app's image and anchor, and a sort key keeps the app's order. The moving marker gets a source and layer of its own, so a move never touches the others. The location becomes a custom annotation view when the app gives an image. A download's network choice travels from `install` to the `URLRequest`.

**Tech Stack:** Swift 6.2 tools, Swift 6 mode, SwiftUI, iOS 18, MapLibre Native 7.1.x, Swift Testing.

**Spec:** the Requirements below; the look and the storage rules they extend are `docs/superpowers/specs/2026-10-28-maqs-ui-design.md` and `2026-10-16-maqs-core-design.md`.

## Requirements

1. An app can give a marker as a finished image, drawn at its own size and shape, standing on its coordinate by its centre or its bottom edge, with another image while selected.
2. Markers without a rank are drawn in the order of the array, the last on top.
3. An app can replace the look of the user's location with an image.
4. One marker can move 30 times a second without any other marker being rebuilt.
5. An app can switch pan, zoom, rotate and tilt off one by one.
6. An install can be limited to networks that are not metered, also after a relaunch and after a resume.
7. An app that uses none of this sees no change.

## Global Constraints

- Nothing about the consuming apps in code, docs, tests or commits.
- Swift only: no change to the pipeline, `config/`, the published formats or `sources.json`.
- MapLibre only under `Sources/MaqsUI/Map/`, inside `#if canImport(MapLibre)`; no `MLN` type in the public API. No new dependency.
- Read `.claude/rules/maplibre.md`, `swift.md`, `swift-tests.md` and, for Task 5, `core.md` first. Every id added to a style starts with `maqs-`. Everything added at run time is added again after a style load.
- Coordinates are never logged. Invalid ones are dropped before they reach MapLibre.
- Every public symbol has DocC. A public API change updates the README in the same commit, and `docs/architecture.md` where it describes the part.
- Before every commit: `swift build` and `swift test` with `-Xswiftc -warnings-as-errors`, then the changed `MaqsUITests` suites on the simulator by UDID. The whole simulator leg runs on GitHub from a pushed branch before landing.
- Work in a worktree on branch `app-drawn-content`. Landing on `main` rebases first, since others work in this repository.

## Review Focus

- The phone switches between light and dark: app-drawn markers, the moving marker and the location image are all still there. (Tasks 1, 2, 3)
- The app gives a huge photo, or an image of size zero, as a marker: it is scaled down or skipped, never a crash or a huge texture. (Task 1)
- Hundreds of markers share one image: one texture, not hundreds. (Task 1)
- The location image is set or cleared while the map follows: following goes on. (Task 2)
- Wi-Fi drops in the middle of a download limited to unmetered networks, and the app is relaunched on mobile data: nothing is fetched until Wi-Fi is back. (Task 5)

---

### Task 1: Markers the app draws, in the app's order

**Files:**
- Create: `Sources/MaqsUI/Public/MarkerArtwork.swift`
- Modify: `Public/MarkerContent.swift`, `Public/MapMarker.swift` (doc), `Content/MarkerImages.swift`, `Content/ImageDigests.swift`, `Content/MarkerFeatures.swift`, `Content/MarkerAccessibility.swift`, `Style/StyleAssembler.swift`, `Map/MaqsMapView+Taps.swift`
- Test: `MarkerImagesTests.swift`, `MarkerFeaturesTests.swift`, `MarkerAccessibilityTests.swift`, `StyleAssemblerTests+Content.swift`, `MapContentTests.swift`, `MapSnapshotTests.swift`

**Interfaces:**
- Produces:

```swift
public struct MarkerArtwork: Sendable {
    public enum Anchor: Sendable, Equatable { case center, bottom }
    public let image: UIImage
    /// Drawn instead while the marker is selected; nil draws `image`.
    public let selectedImage: UIImage?
    public let anchor: Anchor
    public init(image: UIImage, selectedImage: UIImage? = nil, anchor: Anchor = .center)
}
// MarkerContent
case artwork(MarkerArtwork)
```

- The anchor is the centre or the bottom edge of the image's alignment rect: `alignmentRectInsets` keep a shadow out of it, so a pin stands on its tip.
- Rules: drawn at the image's point size with no ring, shadow, halo or scaling of the package's; a side over 256 pt is scaled down to 256 keeping its shape; an image with light and dark variants uses the map's scheme; a muted marker (`isHidden`) is drawn at half opacity; `label` is not drawn but still read by VoiceOver.
- Feature properties: `maqs_anchor` (`"bottom"` only, absent for centre), `maqs_order` (the index after duplicates are dropped), `maqs_lift` (half the image's height in points, for a bottom anchor only). `MarkerKey` gains `anchor` and `lift`, both in `==`.
- Style: `icon-anchor` is `["coalesce", ["get","maqs_anchor"], "center"]` on the three marker layers; `symbol-sort-key` is `["get","maqs_order"]` on `maqs-markers`. The ranked layer keeps its own sort key.

- [ ] **Step 1: Failing pure tests**
  - `artworkKeepsItsOwnSize`: a 40 × 60 pt image gives a 40 × 60 pt marker image; a 1,000 × 500 one gives 256 × 128.
  - `equalArtworkSharesOneName`, two instances of the same pixels; `artworkOfAnotherSizeHasAnotherName`; `selectedArtworkUsesItsSelectedImage`, and without one the selected and unselected names are equal.
  - `artworkOfNoSizeIsNotDrawn`: a `UIImage()` leaves its marker out of the features.
  - `aBottomAnchorReachesTheFeature`: `maqs_anchor` is `"bottom"`, `maqs_lift` is 30 for a height of 60; a centred one has neither key.
  - `artworkCarriesNoDrawnLabel`: `maqs_label` absent, `maqs_a11y` is the label.
  - `markersKeepTheAppsOrder`: `maqs_order` counts 0, 1, 2 and a duplicate id counts once, at its last place.
  - `voiceOverFramesABottomAnchoredMarkerWhereItIsDrawn`: the element's centre is `lift` above the coordinate's point.
- [ ] **Step 2:** `swift test --filter MaqsUITests` and the simulator suites. Expected: FAIL, the types are missing.
- [ ] **Step 3:** Implement. `MarkerImages.name`/`image` stay the one place both the live map and `MapSnapshotter` get images from.
- [ ] **Step 4: Failing, then passing map tests on the simulator**
  - `artworkIsDrawnOnItsCoordinate`: a red square anchored at the bottom is red 10 pt above the coordinate's point and not 10 pt below it.
  - `theLaterMarkerIsOnTop`: of two overlapping artworks the second one's colour shows; after swapping the array the other's does; also for two on either side of a tile border.
  - `artworkSurvivesAChangeOfScheme`.
  - `aTapOnTheTopOfATallMarkerHitsIt`: 50 pt above the coordinate of a 60 pt bottom-anchored image returns `.marker`.
  - `aStillPictureDrawsArtwork`.
- [ ] **Step 5:** README: the marker example gains an artwork marker. ADR (next free number) with the order rule and the 256 pt limit.
- [ ] **Step 6:** Commit: `feat(ui): markers an app draws itself, in the app's order`

### Task 2: The app's own location image

**Files:**
- Create: `Sources/MaqsUI/Map/LocationImageView.swift`
- Modify: `Map/MaqsMap.swift`, `Map/MaqsMapView+Coordinator.swift`, `Public/MapConfiguration.swift` (its doc says the location is always blue)
- Test: `MapCameraTests+Location.swift`

**Interfaces:**
- Produces: `MaqsMap.userLocationImage: UIImage?`, nil for MapLibre's own. Centred on the location, upright on the screen however the map turns or tilts, at its own size up to 256 pt. It shows no heading arrow and no accuracy ring; the doc says so.
- `LocationImageView: MLNUserLocationAnnotationView`, returned from `mapView(_:viewFor:)` for an `MLNUserLocation` when an image is set.

- [ ] **Step 1: Failing tests**
  - `theLocationIsDrawnWithTheAppsImage`: with a provided location, the location's view shows the image at its size; without an image it is MapLibre's own class.
  - `aNewLocationImageKeepsFollowing(mode:)` for `.position` and `.course`: set, replace and clear the image while following; `followMode` is unchanged and the view shows the current image.
  - `theLocationImageKeepsWhatVoiceOverReads`: the same label and value as MapLibre's own view.
  - `theLocationImageFollowsTheScheme`: an image with two variants.
- [ ] **Step 2:** Run. Expected: FAIL. **Step 3:** Implement. Replacing an image updates the existing view; only nil ↔ image needs MapLibre to ask for a view again, the way `install(_:)` turns the location off and on and resumes following. **Step 4:** Run. Expected: PASS.
- [ ] **Step 5:** README and commit: `feat(ui): an app's own image for the user's location`

### Task 3: One marker that moves

**Files:**
- Modify: `Map/MaqsMap.swift`, `Map/MaqsMapView+Coordinator.swift`, `Style/StyleAssembler.swift`
- Test: `StyleAssemblerTests+Content.swift`, `MapContentTests.swift`

**Interfaces:**
- Consumes: `MarkerImages.name`/`image` and `MarkerFeatures.geoJSON` from Task 1.
- Produces: `MaqsMap.movingMarker: MapMarker?`, drawn above every other marker from the source and layer `maqs-moving`, whose `icon-allow-overlap` and `icon-ignore-placement` are true. It is for a position that plays back: it takes no taps, VoiceOver leaves it out, and its label is not drawn.

- [ ] **Step 1: Failing tests**
  - `theMovingMarkerIsAboveASelectedOne`: layer order.
  - `movingItLeavesTheOtherMarkersAlone`: 100 markers shown, 300 moves; `maqs-markers` is set zero times more and one image is added in all.
  - `theMovingMarkerEndsWhereItWasLastPut`: after 300 moves in a row and an idle, the drawn feature is at the last coordinate.
  - `aBadCoordinateHidesTheMovingMarker`, `nilRemovesItAndItsImage`, `itSurvivesAChangeOfScheme`, `aTapOnItReportsWhatLiesUnder`.
- [ ] **Step 2:** Run. Expected: FAIL. **Step 3:** Implement. **Step 4:** Run. Expected: PASS.
- [ ] **Step 5:** Time 1,800 moves on the simulator beside 2,500 drawn line points. Expected: under 2 ms of main-thread time per move. Over it, stop and report. Write the number in the ADR as a simulator number.
- [ ] **Step 6:** README and commit: `feat(ui): one marker that moves many times a second`

### Task 4: Which gestures a user has

**Files:**
- Create: `Sources/MaqsUI/Public/MapGestures.swift`
- Modify: `Map/MaqsMap.swift`, `Map/MaqsMapView+Coordinator.swift`, `Map/OrnamentlessMapView.swift`
- Test: `MapCameraTests+Interaction.swift`

**Interfaces:**
- Produces: `struct MapGestures: OptionSet, Sendable` with `.pan`, `.zoom`, `.rotate`, `.tilt` and `.all`; `MaqsMap.gestures: MapGestures = .all`. `isInteractive = false` still switches off everything, taps included. Taps, long presses and the app's camera calls work whatever `gestures` says.

- [ ] **Step 1: Failing tests**
  - `eachGestureIsMapLibresOwnSwitch(gesture:)`: `isScrollEnabled`, `isZoomEnabled`, `isRotateEnabled`, `isPitchEnabled` each follow their option, set before and after the view shows.
  - `theAppStillTurnsAndTiltsAMapWithoutThoseGestures`: `setPitch(40)`, `show`, `zoom(by:)` and `resetNorth` work with `[.pan, .zoom]`, and following the course still turns the map.
  - `aMapWithoutAnyGestureStillReportsTaps`.
  - `nonInteractiveWinsOverGestures`, and turning `isInteractive` back on restores the chosen set.
- [ ] **Step 2:** Run. Expected: FAIL. **Step 3:** Implement. **Step 4:** Run. Expected: PASS.
- [ ] **Step 5:** README and commit: `feat(ui): pan, zoom, rotate and tilt can be switched off one by one`

### Task 5: Downloads that stay off metered networks

**Files:**
- Create: `Sources/MaqsCore/Public/DownloadNetwork.swift`
- Modify: `Maqs.swift`, `Install/Installer.swift`, `Network/DownloadSession.swift`, `Storage/StorageLayout.swift`
- Test: `DownloadSessionTests.swift`, `InstallerTests.swift`, `MaqsTests.swift`

**Interfaces:**
- Produces: `enum DownloadNetwork: Sendable { case any, unmetered }` and `func install(_ pack: PackID, network: DownloadNetwork = .any) async throws`. Unmetered means the system does not call the network expensive: not mobile data and not a personal hotspot.
- `DownloadSession.Request` gains `network`, and its `URLRequest` gets `allowsExpensiveNetworkAccess = (network == .any)`.
- Rules: with a background session an unmetered install waits until such a network is there; with a foreground session it fails with `network(statusCode: nil)`, as the DocC says. A call that joins a running install keeps that install's network; to change it, cancel and install again. Resume data carries its first request, so it is used only for the same choice: an unmetered download keeps it at `<key>.unmetered.resume`, and a change of choice deletes the other's and starts that file over. Files already complete are always reused.

- [ ] **Step 1: Failing tests**
  - `anUnmeteredInstallMarksEveryRequest` and `aPlainInstallMarksNone`, read from the stub protocol's requests; every file of the pack counts.
  - `resumeDataIsUsedOnlyForTheSameNetwork(from:to:)` over the four pairs: same choice resumes, another starts over and leaves neither resume file.
  - `aRestoredTaskOfAnotherNetworkIsReplaced`: a running task whose request allows metered networks is cancelled, not joined, by an unmetered download.
  - `joiningKeepsTheFirstNetwork`, `cancelThenInstallChangesIt`.
  - `removeDeletesBothKindsOfResumeData`, and the sweep that follows a catalog refresh does too.
- [ ] **Step 2:** `swift test --filter MaqsCoreTests`. Expected: FAIL. **Step 3:** Implement. **Step 4:** Run. Expected: PASS.
- [ ] **Step 5:** README, the install section of `docs/architecture.md`, an ADR with what is not verified: waiting on a real phone, on mobile data and a hotspot. Add that to the phone walk in the README's *Releasing*.
- [ ] **Step 6:** Commit: `feat(core): an install can stay off metered networks`

### Task 6: Landing

- [ ] **Step 1:** One marker of the demo becomes an artwork; its build and tests pass.
- [ ] **Step 2:** Review of the whole branch against this plan, then its fixes.
- [ ] **Step 3:** Push the branch; `swift.yml` passes on every leg.
- [ ] **Step 4:** Rebase on `main`, run `swift build` and `swift test` again, land, push, wait for the checks on `main`, then delete the branch and the worktree.

No version is tagged: that needs the owner's word.
