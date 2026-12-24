import CoreLocation
import Foundation
import MaqsTestSupport
import Synchronization
import Testing
@testable import MaqsData

@Suite struct TrackMatcherTests {
    private typealias Way = RoadNetwork.Way

    private let directory: TemporaryDirectory

    init() throws {
        directory = try TemporaryDirectory()
    }

    /// A new curvature file of `ways`.
    private func file(_ ways: [RoadNetwork.Way], region: String = "synthetic") throws -> URL {
        let url = directory.url.appending(path: "\(UUID().uuidString).sqlite")
        try RoadNetwork(ways).write(to: url, junctions: .derived, region: region)
        return url
    }

    private func roads(_ ways: [RoadNetwork.Way]) throws -> Roads {
        try Roads(files: [file(ways)])
    }

    /// 3 km drawn as two ways that bend gently and meet at (1500, 100), with a side road half way along the first.
    private static let long = [
        Way(100, [(1, 0, 0), (5, 700, 60), (2, 1_500, 100)]),
        Way(200, [(2, 1_500, 100), (6, 2_300, 20), (3, 3_000, 0)]),
        Way(300, [(5, 700, 60), (4, 760, 700)]),
    ]
    private static let longLine: [(x: Double, y: Double)] = [(0, 0), (700, 60), (1_500, 100), (2_300, 20), (3_000, 0)]

    private func expect(
        _ stretches: [RoadStretch], are expected: [(way: Int64, from: Double, to: Double)], within tolerance: Double,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(stretches.map(\.way) == expected.map(\.way), sourceLocation: sourceLocation)
        for (stretch, expected) in zip(stretches, expected) {
            #expect(abs(stretch.from - expected.from) <= tolerance, sourceLocation: sourceLocation)
            #expect(abs(stretch.to - expected.to) <= tolerance, sourceLocation: sourceLocation)
        }
    }

    // MARK: On the roads

    @Test("a track gives its ways in order", arguments: [(5, 1), (5, 2), (15, 1), (15, 2)] as [(Double, UInt64)])
    func aTrackGivesItsWaysInOrder(noise: Double, seed: UInt64) async throws {
        let roads = try roads(Self.long)
        let track = SyntheticTrace(line: Self.longLine, noise: noise, courseNoise: 8, seed: seed)
        let matched = try await roads.match(track.fixes())
        let lengths = (try #require(await roads.segment(100)).length, try #require(await roads.segment(200)).length)
        expect(matched.stretches, are: [(100, 0, lengths.0), (200, 0, lengths.1)], within: 4 * noise)
        // Where one way ends and the next begins there is no hole.
        #expect(matched.stretches.first?.to == lengths.0 && matched.stretches.last?.from == 0)
        #expect(matched.matchedLength == matched.stretches.reduce(0) { $0 + $1.to - $1.from })
        #expect(matched.offRoadLength == 0 && matched.unsureLength == 0)
        #expect(matched.dataDate == "2026-10-27")
    }

    @Test func aTrackWithoutCoursesIsMatchedToo() async throws {
        let track = SyntheticTrace(line: Self.longLine.reversed(), noise: 5, hasCourse: false)
        let matched = try await roads(Self.long).match(track.fixes())
        #expect(matched.stretches.map(\.way) == [200, 100])
        #expect(matched.matchedLength > 2_950)
    }

    @Test func aRoadTravelledBackComesAgain() async throws {
        let roads = try roads([Way(100, [(1, 0, 0), (2, 2_000, 0)])])
        let trace = SyntheticTrace(line: [(100, 0), (850, 0), (100, 0)], noise: 5, courseNoise: 8)
        let matched = try await roads.match(trace.fixes())
        expect(matched.stretches, are: [(100, 100, 850), (100, 100, 850)], within: 20)
        #expect(abs(matched.matchedLength - 1_500) < 60)
    }

    @Test func aParallelRoadThirtyMetresAwayIsNotCovered() async throws {
        let ways = [Way(100, [(1, 0, 0), (2, 2_000, 0)]), Way(200, [(3, 0, 30), (4, 2_000, 30)])]
        for seed in 1...5 as ClosedRange<UInt64> {
            let trace = SyntheticTrace(line: [(0, 0), (2_000, 0)], noise: 10, courseNoise: 8, seed: seed)
            #expect(try await roads(ways).match(trace.fixes()).stretches.map(\.way) == [100])
        }
    }

    @Test func standingStillAddsNothing() async throws {
        let trace = SyntheticTrace(line: Self.longLine, noise: 5, courseNoise: 8)
        let fixes = trace.fixes()
        var later = Array(fixes.dropFirst(30))
        for index in later.indices { later[index].time += 120 }
        let track = fixes.prefix(30) + trace.standing(at: 435, from: 30, count: 120) + later
        let matched = try await roads(Self.long).match(Array(track))
        #expect(matched.stretches.map(\.way) == [100, 200])
        #expect(matched.offRoadLength == 0 && matched.unsureLength == 0)
    }

    @Test func aWayInTwoRegionsIsOneRoad() async throws {
        let network = RoadNetwork([
            Way(100, [(1, 0, 0), (2, 500, 0)]), Way(200, [(2, 500, 0), (3, 1_000, 0)]),
            Way(300, [(3, 1_000, 0), (4, 1_500, 0)]),
        ])
        let first = directory.url.appending(path: "first.sqlite")
        let second = directory.url.appending(path: "second.sqlite")
        try network.write(to: first, only: [100, 200], junctions: .derived, region: "first")
        try network.write(to: second, only: [200, 300], junctions: .derived, region: "second")
        try LayerFileWriter.execute("UPDATE metadata SET data_date = '2026-09-30'", in: second)
        let fixes = SyntheticTrace(line: [(0, 0), (1_500, 0)], noise: 5, courseNoise: 8).fixes()
        let matched = try await Roads(files: [first, second]).match(fixes)
        #expect(matched.stretches.map(\.way) == [100, 200, 300])
        #expect(matched.dataDate == "2026-09-30")
    }

    // MARK: Off the known roads

    @Test func aStreetTheLayerLeavesOutIsOffRoad() async throws {
        let roads = try roads([Way(100, [(1, 0, 0), (2, 1_000, 0)])])
        // North from the middle of the road, then back to it and on.
        let trace = SyntheticTrace(
            line: [(0, 0), (500, 0), (500, 300), (500, 0), (1_000, 0)], noise: 3, courseNoise: 8)
        let matched = try await roads.match(trace.fixes())
        expect(matched.stretches, are: [(100, 0, 500), (100, 500, 1_000)], within: 30)
        #expect(abs(matched.offRoadLength - 600) < 80)
        #expect(matched.unsureLength == 0)
    }

    @Test func withoutRoadsTheWholeTrackIsOffRoad() async throws {
        let trace = SyntheticTrace(line: Self.longLine)
        for files in [[], [try file([Way(100, [(1, 0, 9_000), (2, 500, 9_000)])])]] {
            let matched = try await Roads(files: files).match(trace.fixes())
            #expect(matched.stretches.isEmpty && matched.matchedLength == 0 && matched.unsureLength == 0)
            #expect(abs(matched.offRoadLength - trace.length) < trace.speed + 1)
            #expect(matched.dataDate == (files.isEmpty ? "" : "2026-10-27"))
        }
    }

    @Test("the error of the fixes doesn't add up to a longer way", arguments: [5, 10] as [Double])
    func theErrorOfTheFixesDoesNotAddUp(noise: Double) async throws {
        // Round the blocks of a town, 15 m between two fixes.
        let line: [(x: Double, y: Double)] = [(0, 0), (400, 0), (400, 300), (900, 300), (900, -200), (1_600, -200)]
        for seed in 1...3 as ClosedRange<UInt64> {
            let trace = SyntheticTrace(line: line, noise: noise, courseNoise: 8, seed: seed)
            let matched = try await Roads(files: []).match(trace.fixes())
            #expect(abs(matched.offRoadLength / trace.length - 1) < 0.15)
        }
    }

    @Test func theDateIsThatOfTheFilesUsed() async throws {
        let near = try file([Way(100, [(1, 0, 0), (2, 1_000, 0)])], region: "near")
        let far = try file([Way(200, [(3, 0, 50_000), (4, 1_000, 50_000)])], region: "far")
        try LayerFileWriter.execute("UPDATE metadata SET data_date = '2026-09-30'", in: far)
        let roads = try Roads(files: [far, near])
        let onTheRoad = SyntheticTrace(line: [(0, 0), (1_000, 0)]).fixes()
        #expect(try await roads.match(onTheRoad).dataDate == "2026-10-27")
        // Without a road of any of them, all of them said so.
        let elsewhere = SyntheticTrace(line: [(0, 9_000), (1_000, 9_000)]).fixes()
        #expect(try await roads.match(elsewhere).dataDate == "2026-09-30")
    }

    @Test func theRoadOverAGapIsUsedToo() async throws {
        // The tunnel is in a file of its own, and no fix is near it.
        let network = RoadNetwork(Self.tunnel())
        let (outside, inside) = (
            directory.url.appending(path: "outside.sqlite"), directory.url.appending(path: "inside.sqlite"))
        try network.write(to: outside, only: [100, 300], junctions: .derived, region: "outside")
        try network.write(to: inside, only: [200], junctions: .derived, region: "inside")
        try LayerFileWriter.execute("UPDATE metadata SET data_date = '2026-09-30'", in: inside)
        // The last fix is 100 m before the tunnel.
        var fixes = Self.throughTheTunnel(in: 120)
        fixes.removeAll { (20...151).contains($0.time.timeIntervalSinceReferenceDate) }
        let matched = try await Roads(files: [outside, inside]).match(fixes)
        #expect(matched.stretches.map(\.way) == [100, 200, 300])
        #expect(matched.dataDate == "2026-09-30")
    }

    @Test("a file that doesn't say how old it is fails before any work", arguments: [true, false])
    func aFileWithoutADateFailsBeforeAnyWork(hasColumn: Bool) async throws {
        let url = try file(Self.long)
        try LayerFileWriter.execute(
            hasColumn
                ? "DROP TABLE metadata; CREATE TABLE metadata (schema_version INTEGER, layer TEXT, region TEXT, data_date TEXT); "
                    + "INSERT INTO metadata VALUES (1, 'curvature', 'synthetic', NULL)"
                : "ALTER TABLE metadata DROP COLUMN data_date", in: url)
        let roads = try Roads(files: [url])
        let pauses = Mutex(0)
        let expected: QueryError = hasColumn
            ? .corruptData(file: url.lastPathComponent, detail: "metadata has a NULL data_date")
            : .incompatibleFile(file: url.lastPathComponent, missing: "metadata.data_date")
        await #expect(throws: expected) {
            _ = try await roads.match(SyntheticTrace(line: Self.longLine).fixes(), piece: .zero) {
                pauses.withLock { $0 += 1 }
            }
        }
        #expect(pauses.withLock { $0 } == 0)
    }

    // MARK: Gaps

    /// A road east with a tunnel (200) from (500, 0) to (2500, 0) that turns `bend` metres aside half way.
    private static func tunnel(bend: Double = 0) -> [RoadNetwork.Way] {
        [
            Way(100, [(1, 0, 0), (2, 500, 0)]), Way(200, [(2, 500, 0), (5, 1_500, bend), (3, 2_500, 0)]),
            Way(300, [(3, 2_500, 0), (4, 3_000, 0)]),
        ]
    }

    /// The fixes from 0 to (500, 0), and those from (2500, 0) on, `seconds` later.
    private static func throughTheTunnel(in seconds: Double) -> [PositionFix] {
        let before = SyntheticTrace(line: [(0, 0), (500, 0)], speed: 20)
        var after = SyntheticTrace(line: [(2_500, 0), (3_000, 0)], speed: 20)
        after.start = before.start + 25 + seconds
        return before.fixes() + after.fixes()
    }

    /// The way through the tunnel is 19 % longer than the straight line at a bend of 640 m, and 21 % at one of 690 m.
    /// In 31 seconds it takes 69 m/s at a bend of 400 m, and 71 m/s at one of 460 m.
    @Test("a tunnel counts when the road through it is the plain connection", arguments: [
        (0, 120, true), (640, 120, true), (690, 120, false), (0, 31, true), (400, 31, true), (460, 31, false),
    ] as [(Double, Double, Bool)])
    func aTunnelCountsWhenTheRoadThroughItIsThePlainConnection(bend: Double, seconds: Double, counts: Bool) async throws {
        let roads = try roads(Self.tunnel(bend: bend))
        let matched = try await roads.match(Self.throughTheTunnel(in: seconds))
        if counts {
            let length = try #require(await roads.segment(200)).length
            expect(matched.stretches, are: [(100, 0, 500), (200, 0, length), (300, 0, 500)], within: 1)
            #expect(matched.unsureLength == 0)
        } else {
            expect(matched.stretches, are: [(100, 0, 500), (300, 0, 500)], within: 1)
            #expect(abs(matched.unsureLength - 2_000) < 5)
        }
        #expect(matched.offRoadLength == 0)
    }

    @Test func aGapFromAStreetIsUnsureAndNotCovered() async throws {
        // The last fixes before the gap are on a street 200 m north of the road.
        var before = SyntheticTrace(line: [(0, 200), (500, 200)], speed: 20)
        before.start -= 100
        let after = SyntheticTrace(line: [(1_000, 0), (2_000, 0)], speed: 20)
        let matched = try await roads([Way(100, [(1, 0, 0), (2, 2_000, 0)])]).match(before.fixes() + after.fixes())
        expect(matched.stretches, are: [(100, 1_000, 2_000)], within: 5)
        #expect(abs(matched.offRoadLength - 500) < 1)
        #expect(abs(matched.unsureLength - hypot(500, 200)) < 1)
    }

    @Test func aGapLongerThanAnyTunnelIsNotBridged() async throws {
        // The same straight road, 24 and 26 km of it without a fix.
        for (metres, counts) in [(24_000, true), (26_000, false)] as [(Double, Bool)] {
            let way = Way(100, [(1, 0, 0), (2, metres + 1_000, 0)])
            let before = SyntheticTrace(line: [(0, 0), (500, 0)], speed: 20)
            var after = SyntheticTrace(line: [(500 + metres, 0), (1_000 + metres, 0)], speed: 20)
            after.start += 1_800
            let matched = try await roads([way]).match(before.fixes() + after.fixes())
            #expect(matched.stretches.count == (counts ? 1 : 2))
            #expect((matched.unsureLength == 0) == counts)
        }
    }

    // MARK: Fixes that say nothing

    /// The long road's fixes, with one more inserted after the 40th.
    private func inserting(_ change: (inout PositionFix) -> Void) -> (clean: [PositionFix], track: [PositionFix]) {
        let clean = SyntheticTrace(line: Self.longLine, noise: 5, courseNoise: 8).fixes()
        var fix = clean[40]
        fix.time += 0.5
        change(&fix)
        return (clean, Array(clean[...40] + [fix] + clean[41...]))
    }

    @Test func aCoarseFixIsLeftOut() async throws {
        let roads = try roads(Self.long)
        for accuracy in [50.5, 90, 3_000] as [Double] {
            // Off the road and dated between its neighbours: counted, it would end the stretch.
            let (clean, track) = inserting { fix in
                fix.accuracy = accuracy
                fix.coordinate = RoadNetwork.coordinate(x: 600, y: 900)
            }
            let (expected, matched) = (try await roads.match(clean), try await roads.match(track))
            #expect(matched.stretches == expected.stretches)
            #expect(matched.offRoadLength == 0 && matched.unsureLength == 0)
        }
    }

    @Test func aTrackOfCoarseFixesHasNothingToSay() async throws {
        let fixes = SyntheticTrace(line: Self.longLine, noise: 60).fixes()
        let matched = try await roads(Self.long).match(fixes)
        #expect(matched.stretches.isEmpty && matched.offRoadLength == 0 && matched.unsureLength == 0)
    }

    @Test("one fix with a wrong date changes nothing", arguments: [
        1e9, 3_600, 20, -20, -3_600, .nan, .infinity, -.infinity,
    ] as [Double])
    func oneFixWithAWrongDateChangesNothing(seconds: Double) async throws {
        let roads = try roads(Self.long)
        let (clean, track) = inserting { $0.time += seconds }
        let (expected, matched) = (try await roads.match(clean), try await roads.match(track))
        #expect(matched.stretches == expected.stretches)
        #expect(matched.offRoadLength == 0 && matched.unsureLength == 0)
    }

    @Test func fixesWithoutARealPlaceAreLeftOut() async throws {
        let roads = try roads(Self.long)
        let changes: [(inout PositionFix) -> Void] = [
            { $0.coordinate = kCLLocationCoordinate2DInvalid }, { $0.coordinate.latitude = .nan },
            { $0.accuracy = -1 }, { $0.accuracy = .nan }, { $0.accuracy = .infinity },
        ]
        for change in changes {
            let (clean, track) = inserting(change)
            #expect(try await roads.match(track).stretches == roads.match(clean).stretches)
        }
    }

    @Test func aClockSetBackIsAGapAndTheTrackGoesOn() async throws {
        let roads = try roads(Self.long)
        var fixes = SyntheticTrace(line: Self.longLine, courseNoise: 8).fixes()
        for index in 60..<fixes.count { fixes[index].time -= 3_600 }
        let matched = try await roads.match(fixes)
        // Only the 15 m between the two fixes are unknown.
        #expect(matched.stretches.map(\.way) == [100, 100, 200])
        #expect(abs(matched.unsureLength - 15) < 1)
        #expect(matched.offRoadLength == 0)
        #expect(matched.matchedLength > 2_950)
    }

    @Test func fixesThatComeLateAreLeftOut() async throws {
        let roads = try roads(Self.long)
        let clean = SyntheticTrace(line: Self.longLine, noise: 5, courseNoise: 8).fixes()
        // Three of them a second time, and one twice in a row.
        let track = clean[...50] + clean[45...47] + [clean[50]] + clean[51...]
        #expect(try await roads.match(Array(track)).stretches == roads.match(clean).stretches)
    }

    @Test func anEmptyTrackGivesNothing() async throws {
        let roads = try roads(Self.long)
        let one = try #require(SyntheticTrace(line: Self.longLine).fixes().first)
        for track in [[], [one]] {
            let matched = try await roads.match(track)
            #expect(matched.stretches.isEmpty)
            #expect(matched.matchedLength == 0 && matched.offRoadLength == 0 && matched.unsureLength == 0)
            #expect(matched.dataDate == "2026-10-27")
        }
    }

    // MARK: A long track

    @Test func aSmallCacheChangesNothing() throws {
        let files = try LayerFile.openAll([file(Self.long)], as: .curvature)
        let track = SyntheticTrace(line: Self.longLine, noise: 5, courseNoise: 8).fixes()
        let results = try [RoadGraph.maximumSize, 0].map { size in
            var matcher = try TrackMatcher(track, files: files, graphSize: size)
            while try matcher.advance() {}
            return matcher.result().stretches
        }
        #expect(results[0] == results[1])
        #expect(results[0].count == 2)
    }

    @Test func aLongTrackCanBeCancelled() async throws {
        let roads = try roads(Self.long)
        let fixes = SyntheticTrace(line: Self.longLine).fixes()
        let pauses = Mutex(0)
        let task = Task {
            try await roads.match(fixes, piece: .zero) {
                pauses.withLock { $0 += 1 }
                if pauses.withLock({ $0 }) == 5 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: QueryError.cancelled) { try await task.value }
        // It stopped at the pause it was cancelled in, long before the end.
        #expect(pauses.withLock { $0 } == 5)
    }

    @Test func otherCallsAreAnsweredInBetween() async throws {
        let roads = try roads(Self.long)
        let fixes = SyntheticTrace(line: Self.longLine).fixes()
        let answers = Mutex<[Int64]>([])
        _ = try await roads.match(fixes, piece: .zero) {
            // Would never return if the match kept the reader for itself.
            if let segment = try? await roads.segment(200) { answers.withLock { $0.append(segment.id) } }
        }
        // One pause for each of the 201 fixes and for each way between two of them.
        #expect(answers.withLock { $0.count } == 2 * fixes.count - 1)
    }

    @Test func theSearchOverAGapIsDoneInPiecesToo() async throws {
        let roads = try roads(Self.tunnel())
        let fixes = Self.throughTheTunnel(in: 120)
        let pauses = Mutex(0)
        let matched = try await roads.match(fixes, piece: .zero) { pauses.withLock { $0 += 1 } }
        #expect(matched.stretches.map(\.way) == [100, 200, 300])
        // More than one for each fix and for each way between two of them: one for each road the search follows, too.
        #expect(pauses.withLock { $0 } > 2 * fixes.count)
    }

    @Test func newFilesStartTheMatchAgain() async throws {
        let roads = try roads(Self.long)
        let fixes = SyntheticTrace(line: Self.longLine).fixes()
        // The same roads under other ids.
        let renamed = try file(Self.long.map { Way($0.id + 1, $0.nodes) })
        try LayerFileWriter.execute("UPDATE metadata SET data_date = '2026-11-30'", in: renamed)
        for pause in [3, fixes.count + 20] {
            let first = try file(Self.long)
            try await roads.setFiles([first])
            let pauses = Mutex(0)
            let matched = try await roads.match(fixes, piece: .zero) {
                let count = pauses.withLock { count in
                    count += 1
                    return count
                }
                if count == pause { try? await roads.setFiles([renamed]) }
            }
            #expect(matched.stretches.map(\.way) == [101, 201])
            #expect(matched.dataDate == "2026-11-30")
            #expect(pauses.withLock { $0 } > pause + fixes.count)
        }
    }

    @Test func aDamagedFileIsAnError() async throws {
        let line = Self.longLine.map { RoadNetwork.coordinate(x: $0.x, y: $0.y) }
        var row = SegmentRow(id: 1, osmWayID: 100, length: 3_000, startNode: 1, endNode: 2, coordinates: line)
        row.geometry = "\u{1}"
        let damaged = directory.url.appending(path: "damaged.sqlite")
        try LayerFileWriter.curvature(segments: [row], to: damaged)
        let roads = try Roads(files: [damaged])
        await #expect {
            _ = try await roads.match(SyntheticTrace(line: Self.longLine).fixes())
        } throws: { error in
            if case .corruptData(file: "damaged.sqlite", detail: _) = error as? QueryError { true } else { false }
        }
    }
}
