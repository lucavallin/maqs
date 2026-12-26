# Bends Ahead Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `Roads.cornersAhead` also returns the bends of the road ahead, each with a radius that says how tight the road gets, measured on the line of the whole path.

**Architecture:** `BendFinder`, a pure function from a line to bends, moves from the prototype into `MaqsData`. `LookaheadWalk` keeps the line it travels, 80 m behind the user and 150 m past the distance asked for, and `Lookahead` gains `bends` beside `corners`. The pipeline, the files and the matcher stay as they are.

**Tech Stack:** Swift 6.2 tools, Swift 6 mode, SQLite, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-26-bends-ahead-design.md`

## Global Constraints

- Nothing about the consuming apps in code, docs, tests or commits. No speed, no braking and no rule for when to say something about a bend in `Sources/`.
- `corners`, `minRadius`, `Curvature.analyze` and the published files keep their values and meaning. No change to the pipeline, `config/` or a format version.
- No new dependency. `MaqsData` opens no connection. Coordinates are never logged.
- Read `.claude/rules/swift.md` and `swift-tests.md` first. Every public symbol has DocC, and the README, `docs/architecture.md` and `docs/decisions.md` change in the commit that makes them wrong.
- Before every commit: `swift build -Xswiftc -warnings-as-errors` and `swift test -Xswiftc -warnings-as-errors`.
- The finder's numbers, all from the spec: a drawn line within 1.5 m of the road, 500 m the widest radius, 20 m of straight road between two bends, 10° of wobble, 45° for the radius, 5 m vertex merge, 170° for a line that doubles back.

## Review Focus

- The user stands in the middle of a bend, or a few metres before a junction inside one: the bend is still there, whole, with a negative entry. (Task 2)
- The road crosses ±180° of longitude, or a way in two region files meets itself at the border: no bend that isn't there. (Tasks 1, 2)
- A way with two vertices, ways of a metre, a closed way entered at its closing node, a line that doubles back on itself: no crash, no endless radius, no NaN. (Tasks 1, 2)
- The distance asked for ends in the middle of a bend: the bend is whole, and `path`, `forks`, `corners` and `end` are what they were before this change. (Task 2)
- 10,000 m of a mountain road in one call, once a second: the call stays far below a fix's second and inside the read budget. (Task 3)

---

### Task 1: The bends of a line

**Files:**
- Create: `Sources/MaqsData/Curvature/BendFinder.swift`, `Tests/MaqsDataTests/BendFinderTests.swift`
- Delete: `Tests/MaqsDataTests/BendsAhead/BendFinder.swift` (the prototype then uses the package's)
- Modify: `Tests/MaqsDataTests/BendsAhead/BendsAheadMeasurement.swift` (`publishedRadius` moves there: the package has no use for it)

**Interfaces:**
- Consumes: `Geodesy.distance`, `Turn`.
- Produces (internal):

```swift
struct Bend {
    let turn: Turn
    /// Degrees from the start of the bend to its end.
    let angle: Double
    /// Metres, over the tightest stretch that turns 45°, or the whole bend when it turns less.
    let radius: Double
    /// Metres along the line.
    let entry, tightest, exit: Double
    /// How many vertices of the line draw it.
    let vertexCount: Int
    /// Where the vertex that turns most lies, in metres along the line, and its share of the whole turn.
    let peak: (at: Double, share: Double)
    let coordinate: CLLocationCoordinate2D
}
enum BendFinder {
    static func bends(on line: [CLLocationCoordinate2D]) -> [Bend]
}
```

- [ ] **Step 1: Failing tests**, on lines drawn with `RoadNetwork.coordinate(x:y:)`, a vertex at least every 1.5 m of error
  - `theRadiusIsTheArcs(radius:angle:)` for 12 m/180°, 20 m/90°, 64 m/120° and 100 m/60° between straights of 150 m: within 25 % (the drawn 1.5 m allow no better at 12 m), and the angle within 5°.
  - `straightsBesideAHairpinDoNotWidenIt`: the same hairpin with straights of 20 m and of 1,000 m gives radii within 5 % of each other.
  - `oneVertexIsABend`: 90° drawn with a single vertex gives one bend of 90°, `vertexCount` 1, a radius under 10 m.
  - `anSBendIsTwo`, `twoBendsOneWayWithTwentyMetresBetweenAreTwo`, `aSmallTurnTheOtherWayDoesNotSplitABend`.
  - `theOtherWayRoundIsTheSameBend`: the reversed line gives the same radius and angle, the other turn, and mirrored distances, each within 0.01.
  - `aLineThatDoublesBackIsNoBend`, `noVerticesNoBends` (0, 1 and 2 vertices, and three in one place), `aLineAcrossTheDateLine` (the same bends as the line moved to 11° E).
- [ ] **Step 2:** `swift test --filter BendFinderTests`. Expected: FAIL, `BendFinder` is not in `MaqsData`.
- [ ] **Step 3:** Move the prototype's file and drop `publishedRadius` and `Vertex.circle`. The longitude difference between neighbours is taken within ±180°.
- [ ] **Step 4:** Run. Expected: PASS. Then the prototype as in its header, on the committed `test` region. Expected: the same `RADIUS` rows as in the spec.
- [ ] **Step 5:** Commit: `feat(data): the bends of a road line, by its turn per metre`

### Task 2: `Lookahead.bends`

**Files:**
- Create: `Sources/MaqsData/Public/UpcomingBend.swift`, `Sources/MaqsData/Roads/LookaheadWalk+Bends.swift`, `Tests/MaqsDataTests/LookaheadBendTests.swift`
- Modify: `Public/Lookahead.swift`, `Roads/LookaheadWalk.swift`, `Roads/Roads.swift` (doc), `Public/Corner.swift` and `Public/UpcomingCorner.swift` (what `minRadius` is and is not), `MaqsData.docc/MaqsData.md`

**Interfaces:**
- Consumes: `BendFinder.bends(on:)` from Task 1.
- Produces:

```swift
/// A bend of the road ahead, measured along the path of a ``Lookahead``.
public struct UpcomingBend: Sendable, Equatable {
    /// A later version can add a case.
    public enum Setting: Sendable, Equatable { case road, junction, roundabout }
    public let turn: Turn
    public let angle: Double
    public let radius: Double
    /// Metres ahead of the position; `entry` is negative while the user is in the bend.
    public let entry: Double
    public let tightest: Double
    public let exit: Double
    public let coordinate: CLLocationCoordinate2D
    public let segment: RoadSegment.ID
    public let vertexCount: Int
    public let setting: Setting
    public let afterFork: Bool
}
// Lookahead
public let bends: [UpcomingBend]   // whose exit is ahead and whose entry is within the distance, nearest first
```

- Rules: the line starts up to 80 m behind the position on the user's own segment. The walk runs 150 m past the distance, and `corners`, `path`, `forks` and `end` are cut back to the distance (`noContinuation(at:)` past it becomes `reachedDistance`). `afterFork` compares the tightest place with the first fork. `junction`: half the turn or more is at one vertex within 6 m of a node where the path had more than one way on. `roundabout`: the tightest place is on a way with `junction` = `roundabout` or `circular`.

- [ ] **Step 1: Failing tests** on `RoadNetwork` files
  - `aBendAcrossTheEndOfAWayIsOne`: a 180° hairpin of 15 m cut in the middle: one bend, 170° or more, 12 to 18 m, while `corners` still has two.
  - `aBendTheUserIsInIsWhole`: from 10 m into the arc: the same radius and angle as from 200 m before it, a negative `entry`; 1 m past `exit` it is gone.
  - `theDistanceDoesNotCutABend`: a distance that ends in the arc gives the same bend as 200 m more.
  - `everythingElseIsAsBefore(distance:)`: for each network of `LookaheadTests+Networks` and distances of 50, 300 and 1,000 m, `corners`, `path`, `forks` and `end` equal those of a walk without the extra metres.
  - `turningAtAJunctionIsNoBendOfTheRoad` (`.junction`), `aBendWithASideRoadInItIsOne` (`.road`), `aRoundaboutSaysSo`, `aBendPastAForkIsMarked`.
  - `theOtherDirectionSwapsLeftAndRight`, `aRingEnteredAtItsClosingNode`, `aWayInTwoFilesIsOneRoad`, `aFileWithoutJunctionRows`, `aWayOfAMetreInABend`.
  - On the `test` region: every radius and angle is finite, above 0, and `entry <= tightest <= exit`.
- [ ] **Step 2:** `swift test --filter LookaheadBendTests`. Expected: FAIL, `bends` is missing.
- [ ] **Step 3:** Implement. The walk gives each leg's part of its geometry to one line as it goes and finds the bends once at the end. DocC of `bends` says how to know the same bend in the next answer (same turn, and the two spans overlap by more than half once the metres travelled are taken off), that a radius says nothing about the road's surface, width or camber, and that the road itself can differ from the drawn line.
- [ ] **Step 4:** Run the suite and the whole of `MaqsDataTests`. Expected: PASS.
- [ ] **Step 5:** README: the lookahead example prints `ahead.bends` with `radius` and `angle`. `docs/architecture.md`, *Roads*. ADR (next free number; it amends 0008, 0011 and 0016): bends are measured on the path and `min_radius_m` keeps its meaning in version 1. The README's repository guide for the new and moved files.
- [ ] **Step 6:** Commit: `feat(data): the bends of the road ahead, with how tight they are`

### Task 3: The cost, and the prototype on the real call

**Files:**
- Modify: `Tests/MaqsDataTests/QueryMeasurement.swift`, `Tests/MaqsDataTests/BendsAhead/RoadHorizon.swift`, `BendsAheadTrial.swift`, `ReadBudgetTests.swift`

**Interfaces:**
- Consumes: `Lookahead.bends` from Task 2.

- [ ] **Step 1:** The prototype's `untilAFork` and `likeliest` read `Lookahead.bends`; `RoadHorizon` keeps only the walk of every way on.
- [ ] **Step 2:** Run it on the published files as its header says, with 100 trips. Expected: every `BENDS` row within one point of the spec's tables. A larger difference is a bug in Task 2: stop and find it.
- [ ] **Step 3: Test** `tenKilometresOfBendsStayInTheBudget`: a crafted way of 10 km with a vertex every 5 m, 10,000 m asked for: an answer, not `corruptData`.
- [ ] **Step 4:** `QueryMeasurement` prints a lookahead of 1,000 m with and without the bends. Expected on a Mac, release build: under 1 ms median. The number goes into the ADR as a Mac number.
- [ ] **Step 5:** Commit: `test(data): the bends-ahead measurement reads the package's own answer`

## Not in this plan

- New corners in the files (`layer_schema_version` 2) and dropping the old ones: the spec's *Data* section has both, neither is needed for this.
- Tunnel tags, a warning for every way on at a junction, recorded trips, a phone measurement: the spec's *Limits*.
