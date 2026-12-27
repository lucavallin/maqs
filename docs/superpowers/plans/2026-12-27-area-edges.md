# Area Edges, the Moving Marker's Place and Read-Only Markers Implementation Plan

**Goal:** An area can have an edge; one area's look changes without a new layout of the rest; an app can keep a view of its own over the moving marker; a marker can be read by VoiceOver without being a button.

**Architecture:** The areas' colours move into the areas' own data, and MapLibre's feature state overrides them per area. Edges are line layers on the areas' source, one per width and dash, right above the fill. The map view reports the moving marker's point at the end of a frame.

**Tech Stack:** Swift 6, Swift Testing, MapLibre Native 7.1.0. No new dependency, no style load, no change of the data files.

## Global Constraints

- Generic: nothing about a consuming app in code, docs, tests or commits.
- Additive: no public signature changes. New options come with a new initialiser beside the old one.
- With no edge, no point asked for and no read-only marker, the map draws, does and says what it did.
- Before every commit `swift build` and `swift test` with `-Xswiftc -warnings-as-errors`; the map's own tests on a simulator.

## What MapLibre 7.1.0 offers (read in its headers and its source at `ios-v7.1.0`)

- `MLNShapeSource.setFeatureState(featureID:state:)`, for features with an `id`. `fill-color` and `line-color` can read it. The tile's vertices of the changed features are rewritten in place: no parse, no tiles, no layout. The vertices then stay in memory.
- **A state is dropped without a word** when the renderer has no such source yet, which is from a style load to the first frame. A source that keeps its name over a style load keeps its states. In one frame a removal is applied after a new state, so "reset and set again" leaves nothing.
- `line-dasharray` cannot depend on the feature, only on the zoom. So a dash needs a layer.
- A filter, `line-sort-key` and a new data-driven expression each lay the tiles in view out again, off the main actor.

## Decisions this plan makes

- **Colours in the data, state on top.** Each feature carries `maqs_fill` and `maqs_edge`; the style reads `["coalesce", ["feature-state", …], ["get", …]]`. `docs/architecture.md` says feature state was not used because a still picture could not have it: with the colours in the data, map and picture share one expression, and state is only for a change. Before the first frame, and when a state does not read back, the outlines are handed over again, with the new colours in them.
- **One layer per width and dash, thin ones first,** each filtered to its areas by id. A border is shared by two areas, and the later one's edge would cover half of a wide one that marks a choice; with wide layers above thin ones it does not, whatever the order of the areas. A change of colour is a state; a change of width or dash is a filter, which spares the main actor the outlines but not MapLibre the layout.
- **The width follows the shape, not the zoom alone:** `min(width, across / 24)`, and nothing under 8 points across, where `across` is the side of a square as large as the area's largest polygon, on the screen. At 12 points across that is half a point, and 2 points from 48. A rule by zoom alone would fit one size of area: at one zoom a small area is all edge while a large one could carry it. Under 8 points the edge would be thinner than a third of a point, less than a pixel, and MapLibre does not draw a line fainter than half a pixel's worth, so a country of such shapes would turn grey.
- **Order as today:** the edges lie right above the fills: over the ground, under the roads and labels, the overlays, every line of the app with its casing, and the markers.
- **Taps as today.** The map finds a touched area in its own polygons, so half of an edge lies outside its area and belongs to the neighbour there. MapLibre is not asked about the new layers.
- **The point of the moving marker's coordinate,** in the map view's coordinates, at the end of a drawn frame and only when it is another than last time. nil when the coordinate leaves the view, also behind the horizon of a tilted map, and when the marker goes.
- **`MapMarker.readsAsText` is about VoiceOver alone.** A tap still reports the marker, as it does for one that is dimmed.

## Not in this plan

- An edge that lies over the roads; a dash or width per zoom; VoiceOver for areas; a point for markers that stand still.

---

### Task 1: Edges

**Files:** create `Style/AreaPaint.swift`, `Content/AreaLook.swift`, `Tests/…/AreaPaintTests.swift`; modify `Public/MapArea.swift`, `Content/AreaFeatures.swift`, `Content/AreaOutline.swift`, `Map/AreaLayer.swift`, `Map/MapSnapshotter.swift`, `Style/StyleAssembler.swift`, `Style/StyleAssembler+Snapshot.swift`, `Map/MaqsMapView+Coordinator.swift`; tests beside them.

- [ ] Pure tests, failing: an edge's width and dash are kept usable; an area with another edge is unequal and has the same outline; `across` of a square, of the largest of several polygons, at 0 and 60 degrees north; the width rule at integer zooms, evaluated by a small reader of the expression; layers grouped by width and dash, thin first, solid first, the last of two areas with one id; no edge, no layer.
- [ ] Style tests, failing: the picture's edge layers lie right above the fill and under the first road; without an edge the layers are the map's.
- [ ] Simulator tests: an edge is drawn and its colour changes with the source's shape untouched (the test keeps the source empty, as `aNewColourLeavesTheOutlinesAlone` does); a change before the first frame is drawn; a changed colour survives a style load; a wide edge covers a thin one of a later area; a line's casing covers an edge; a tap on an edge is the area's, and a marker still comes first; an edge is gone when the area is small; a still picture has it.
- [ ] Code, then `AreaFillMeasurement` measures edges and a single change; the script runs it on the commit before as well.

### Task 2: The moving marker's place

**Files:** create `Content/MovingMarkerPoint.swift` and its tests; modify `Map/MaqsMap.swift`, `Map/MovingMarkerLayer.swift`, `Map/MaqsMapView+Coordinator.swift`, `MapMovingMarkerTests+Others.swift`.

- [ ] Pure tests, failing: the first point is told, the same one is not told twice, outside the view and gone are both nil and told once, nothing is told before there was a point.
- [ ] Simulator tests: a move and a camera move are told, off screen is nil, at most one call a frame, no call and no conversion without a handler.

### Task 3: A marker that is read but isn't a button

**Files:** `Public/MapMarker.swift`, `Content/MarkerFeatures.swift`, `Content/MarkerAccessibility.swift`, `Map/MaqsMapView+Taps.swift` and their tests.

- [ ] Pure tests, failing: such a marker is not actionable beside one that is; its data says so and every other marker's is as before; a map notices the change.
- [ ] Simulator test: the element has the text trait and no action, and a tap on the marker is still reported.

### Task 4: Docs

- [ ] README (example, repository guide), `docs/architecture.md`, the DocC page, ADR 0047, `.claude/rules/maplibre.md` (the state traps), all in the commits of the code they describe.
