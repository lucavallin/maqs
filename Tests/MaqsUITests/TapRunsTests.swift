import Testing

@testable import MaqsUI

@Suite struct TapRunsTests {
    @Test func aTapTargetIsToldByItsSource() {
        #expect(TapTarget(source: "maqs-markers") == .marker)
        #expect(TapTarget(source: "maqs-lines") == .line)
        #expect(TapTarget(source: "maqs-areas") == nil, "MapLibre is not asked about them")
        #expect(TapTarget(source: "maqs-moving") == nil, "the moving marker takes no taps")
        #expect(TapTarget(source: "maqs-track-12-3") == .track(number: 12))
        #expect(TapTarget(source: "maqs-track-") == nil)
        #expect(TapTarget(source: "maqs-trails-test") == .trail(region: "test"))
        #expect(TapTarget(source: "maqs-places-friuli-venezia-giulia") == .place(region: "friuli-venezia-giulia"))
        #expect(TapTarget(source: "basemap") == nil)
        #expect(TapTarget(source: "terrain") == nil)
        #expect(TapTarget(source: "maqs-markers-ranked") == nil)
    }

    /// The assembled style's content and overlay layers, from the top down: the content's layers sit together by
    /// source, the overlays' trails and places take turns.
    @Test func layersOfOneSourceNextToEachOtherAreOneRun() {
        let runs = TapRuns.group([
            ("maqs-markers-selected", "maqs-markers"), ("maqs-markers", "maqs-markers"),
            ("maqs-markers-ranked", "maqs-markers"),
            ("maqs-lines-active", "maqs-lines"), ("maqs-lines-solid", "maqs-lines"),
            ("maqs-places-test-markers", "maqs-places-test"), ("maqs-trails-test-plate", "maqs-trails-test"),
            ("maqs-places-test-names", "maqs-places-test"),
            ("maqs-trails-test-selected", "maqs-trails-test"), ("maqs-trails-test-line", "maqs-trails-test"),
        ])
        #expect(runs == [
            TapRun(target: .marker, layers: ["maqs-markers-selected", "maqs-markers", "maqs-markers-ranked"]),
            TapRun(target: .line, layers: ["maqs-lines-active", "maqs-lines-solid"]),
            TapRun(target: .place(region: "test"), layers: ["maqs-places-test-markers"]),
            TapRun(target: .trail(region: "test"), layers: ["maqs-trails-test-plate"]),
            TapRun(target: .place(region: "test"), layers: ["maqs-places-test-names"]),
            TapRun(target: .trail(region: "test"), layers: ["maqs-trails-test-selected", "maqs-trails-test-line"]),
        ])
    }

    /// The base style's layers sit between the overlays and the content; they and any layer that is not the map's own
    /// are not asked about, and the run around them stays one.
    @Test func layersThatAreNotTheMapsOwnAreSkippedWithoutSplittingARun() {
        let runs = TapRuns.group([
            ("maqs-markers", "maqs-markers"), ("label-city", "basemap"), ("app-markers", "maqs-markers"),
            ("maqs-hillshade", "terrain"), ("maqs-markers-ranked", "maqs-markers"),
        ])
        #expect(runs == [TapRun(target: .marker, layers: ["maqs-markers", "maqs-markers-ranked"])])
    }

    /// Overlapping regions give one hit each, so each region's trails are a run of their own.
    @Test func twoRegionsTrailsAreTwoRuns() {
        let runs = TapRuns.group([
            ("maqs-trails-veneto-line", "maqs-trails-veneto"),
            ("maqs-trails-friuli-venezia-giulia-line", "maqs-trails-friuli-venezia-giulia"),
        ])
        #expect(runs.map(\.target) == [.trail(region: "veneto"), .trail(region: "friuli-venezia-giulia")])
    }

    /// All chunks of a track are one run, its lines and its casings two, with another track's between them.
    @Test func theChunksOfATrackAreOneRun() {
        let runs = TapRuns.group([
            ("maqs-track-1-0-line", "maqs-track-1-0"), ("maqs-track-0-1-line", "maqs-track-0-1"),
            ("maqs-track-0-0-line", "maqs-track-0-0"), ("maqs-track-1-0-casing", "maqs-track-1-0"),
        ])
        #expect(runs == [
            TapRun(target: .track(number: 1), layers: ["maqs-track-1-0-line"]),
            TapRun(target: .track(number: 0), layers: ["maqs-track-0-1-line", "maqs-track-0-0-line"]),
            TapRun(target: .track(number: 1), layers: ["maqs-track-1-0-casing"]),
        ])
    }

    @Test func noLayerOfTheMapsOwnMeansNoRun() {
        #expect(TapRuns.group([]).isEmpty)
        #expect(TapRuns.group([("water", "basemap"), ("hillshade", "terrain")]).isEmpty)
    }
}
