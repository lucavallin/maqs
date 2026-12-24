import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

@Suite struct RoadMatcherTests {
    private typealias Way = RoadNetwork.Way

    private let directory: TemporaryDirectory

    init() throws {
        directory = try TemporaryDirectory()
    }

    /// A new curvature file of `ways`.
    private func file(_ ways: [RoadNetwork.Way]) throws -> URL {
        let url = directory.url.appending(path: "\(UUID().uuidString).sqlite")
        try RoadNetwork(ways).write(to: url, junctions: .derived)
        return url
    }

    private func roads(_ ways: [RoadNetwork.Way]) throws -> Roads {
        try Roads(files: [file(ways)])
    }

    private func answers(_ matcher: RoadMatcher, _ fixes: [PositionFix]) async throws -> [Answer] {
        var answers: [Answer] = []
        for fix in fixes { answers.append(Answer(try await matcher.update(fix))) }
        return answers
    }

    /// A match without its segment, to compare.
    private enum Answer: Equatable {
        case road(Int64, TravelDirection)
        case unsure
        case off

        init(_ match: RoadMatch) {
            self = switch match {
            case .road(let position): .road(position.segment.id, position.direction)
            case .unsure: .unsure
            case .offKnownRoads: .off
            }
        }

        var road: Int64? {
            if case .road(let id, _) = self { id } else { nil }
        }
    }

    /// The part of `answers` that is a road.
    private func matched(_ answers: [Answer]) -> Double {
        Double(answers.count { $0.road != nil }) / Double(answers.count)
    }

    /// 3 km drawn as two ways that bend gently and meet at (1500, 100), with a side road half way along the first.
    private static let long = [
        Way(100, [(1, 0, 0), (5, 700, 60), (2, 1_500, 100)]),
        Way(200, [(2, 1_500, 100), (6, 2_300, 20), (3, 3_000, 0)]),
        Way(300, [(5, 700, 60), (4, 760, 700)]),
    ]
    private static let longLine: [(x: Double, y: Double)] = [
        (0, 0), (700, 60), (1_500, 100), (2_300, 20), (3_000, 0),
    ]

    // MARK: On the road

    @Test("a ride along a road stays on it", arguments: [(5, 1), (5, 2), (5, 3), (15, 1), (15, 2), (15, 3)] as [(Double, UInt64)])
    func aRideAlongARoadStaysOnIt(noise: Double, seed: UInt64) async throws {
        let matcher = RoadMatcher(roads: try roads(Self.long))
        let trace = SyntheticTrace(line: Self.longLine, noise: noise, courseNoise: 8, seed: seed)
        let fixes = trace.fixes()
        let answers = try await answers(matcher, fixes)

        #expect(matched(answers) >= 0.95)
        #expect(!answers.contains(.road(300, .forward)) && !answers.contains(.road(300, .backward)))
        #expect(!answers.contains(.road(100, .backward)) && !answers.contains(.road(200, .backward)))
        // Well before and after the place where the ways meet, 1,502 m along, each fix has the right one.
        for (second, answer) in answers.enumerated() {
            guard let road = answer.road else { continue }
            let travelled = Double(second) * trace.speed
            if travelled < 1_502 - 4 * noise { #expect(road == 100) }
            if travelled > 1_502 + 4 * noise { #expect(road == 200) }
        }
    }

    @Test func thePositionMovesAlongTheRoad() async throws {
        let matcher = RoadMatcher(roads: try roads(Self.long))
        let trace = SyntheticTrace(line: Self.longLine, noise: 5, courseNoise: 8)
        for (second, fix) in trace.fixes().enumerated() {
            guard case .road(let position) = try await matcher.update(fix) else { continue }
            let along = position.along + (position.segment.id == 200 ? 1_502 : 0)
            #expect(abs(along - Double(second) * trace.speed) < 25)
        }
    }

    @Test func theFirstFixesOfARideSettleWithinSeconds() async throws {
        let matcher = RoadMatcher(roads: try roads(Self.long))
        let answers = try await answers(matcher, Array(SyntheticTrace(line: Self.longLine).fixes().prefix(4)))
        #expect(answers.last == .road(100, .forward))
    }

    @Test func aParallelRoadThirtyMetresAwayDoesNotSteal() async throws {
        let ways = [Way(100, [(1, 0, 0), (2, 2_000, 0)]), Way(200, [(3, 0, 30), (4, 2_000, 30)])]
        for seed in 1...5 as ClosedRange<UInt64> {
            let matcher = RoadMatcher(roads: try roads(ways))
            let trace = SyntheticTrace(line: [(0, 0), (2_000, 0)], noise: 5, courseNoise: 8, seed: seed)
            let answers = try await answers(matcher, trace.fixes())
            #expect(!answers.contains { $0.road == 200 })
            #expect(matched(answers) >= 0.95)
        }
    }

    @Test func oneWayCarriagewaysAreToldApartByTheCourse() async throws {
        // Two carriageways 12 m apart, each one-way: the fixes lie half way between them.
        let ways = [
            Way(100, [(1, 0, 0), (2, 2_000, 0)], oneway: 1), Way(200, [(3, 2_000, 12), (4, 0, 12)], oneway: 1),
        ]
        for (line, road) in [([(0, 6), (2_000, 6)], 100), ([(2_000, 6), (0, 6)], 200)] as [([(x: Double, y: Double)], Int64)] {
            let matcher = RoadMatcher(roads: try roads(ways))
            let answers = try await answers(matcher, SyntheticTrace(line: line, courseNoise: 8).fixes())
            #expect(answers.dropFirst(3).allSatisfy { $0 == .road(road, .forward) })
        }
    }

    @Test func aSwitchbackIsRiddenLegByLeg() async throws {
        // One way whose two legs are 20 m apart.
        let line: [(x: Double, y: Double)] = [(0, 0), (400, 0), (410, 10), (400, 20), (0, 20)]
        let nodes = line.enumerated().map { (id: Int64($0.offset + 1), x: $0.element.x, y: $0.element.y) }
        let matcher = RoadMatcher(roads: try roads([Way(100, nodes)]))
        let trace = SyntheticTrace(line: line, speed: 10, noise: 5, courseNoise: 8)
        var matched = 0
        for (second, fix) in trace.fixes().enumerated() {
            guard case .road(let position) = try await matcher.update(fix) else { continue }
            matched += 1
            #expect(position.direction == .forward)
            #expect(abs(position.along - Double(second) * trace.speed) < 30)
        }
        #expect(matched >= 74)
    }

    @Test func aUTurnFlipsTheDirection() async throws {
        let matcher = RoadMatcher(roads: try roads([Way(100, [(1, 0, 0), (2, 2_000, 0)])]))
        let trace = SyntheticTrace(line: [(100, 0), (850, 0), (100, 0)], noise: 5, courseNoise: 8)
        let answers = try await answers(matcher, trace.fixes())
        // The turn is at the 50th second.
        #expect(answers[5..<50].allSatisfy { $0 != .road(100, .backward) })
        #expect(answers[50...55].contains(.road(100, .backward)))
        #expect(answers[56...].allSatisfy { $0 != .road(100, .forward) })
        #expect(matched(Array(answers[56...])) >= 0.95)
    }

    @Test func aForkIsUnsureUntilTheRoadsPart() async throws {
        // Two roads that part at about 7°: 50 m past the fork they are 6 m apart, and 200 m past it 24 m.
        let matcher = RoadMatcher(roads: try roads([
            Way(100, [(1, 0, 0), (2, 500, 0)]),
            Way(200, [(2, 500, 0), (3, 1_500, 60)]),
            Way(300, [(2, 500, 0), (4, 1_500, -60)]),
        ]))
        let trace = SyntheticTrace(line: [(0, 0), (500, 0), (1_500, -60)], speed: 10)
        let answers = try await answers(matcher, trace.fixes())
        #expect(answers[1..<50].allSatisfy { $0 == .road(100, .forward) })
        // The fork is at the 50th second.
        #expect(answers[50...53].allSatisfy { $0 == .unsure })
        #expect(!answers.contains { $0.road == 200 })
        #expect(answers[60...].allSatisfy { $0 == .road(300, .forward) })
    }

    @Test func standingStillKeepsTheRoad() async throws {
        let matcher = RoadMatcher(roads: try roads(Self.long))
        let trace = SyntheticTrace(line: Self.longLine, noise: 5, courseNoise: 8)
        _ = try await answers(matcher, Array(trace.fixes().prefix(30)))
        // Two minutes, each fix with another error.
        let standing = try await answers(matcher, trace.standing(at: 435, from: 30, count: 120))
        #expect(standing.allSatisfy { $0 == .road(100, .forward) })
        // Then on, and the wait was not a gap.
        for second in 1...10 {
            let match = try await matcher.update(trace.exact(at: 435 + Double(second) * 15, after: 149 + Double(second)))
            #expect(Answer(match) == .road(100, .forward))
        }
    }

    // MARK: Off the known roads

    @Test func aSideStreetTheLayerLeavesOutIsNotTheMainRoad() async throws {
        let ways = [Way(100, [(1, 0, 0), (2, 1_000, 0)])]
        // North from the middle of the road, then back to it and on.
        let trace = SyntheticTrace(line: [(0, 0), (500, 0), (500, 300), (500, 0), (1_000, 0)], speed: 10, noise: 5, courseNoise: 8)
        for seed in 1...5 as ClosedRange<UInt64> {
            var trace = trace
            trace.seed = seed
            let answers = try await answers(RoadMatcher(roads: try roads(ways)), trace.fixes())
            #expect(matched(Array(answers[5..<50])) >= 0.9)
            // From 60 m up the street until 60 m before the road again.
            #expect(answers[56...104].allSatisfy { $0 == .off })
            #expect(matched(Array(answers[120...])) >= 0.95)
        }
    }

    @Test func aStreetBesideTheRoadIsNotTheRoad() async throws {
        let ways = [Way(100, [(1, 0, 0), (2, 2_000, 0)])]
        for seed in 1...5 as ClosedRange<UInt64> {
            let trace = SyntheticTrace(line: [(0, 0), (2_000, 0)], noise: 5, courseNoise: 8, offset: 25, seed: seed)
            let answers = try await answers(RoadMatcher(roads: try roads(ways)), trace.fixes())
            #expect(matched(answers) <= 0.05)
            #expect(answers.last == .off)
        }
    }

    @Test func withoutRoadsNearTheRiderIsOffTheKnownRoads() async throws {
        let far = SyntheticTrace(line: [(0, 5_000), (300, 5_000)])
        #expect(try await answers(RoadMatcher(roads: try roads(Self.long)), far.fixes()).allSatisfy { $0 == .off })
        #expect(try await answers(RoadMatcher(roads: try Roads(files: [])), far.fixes()).allSatisfy { $0 == .off })
    }

    // MARK: Gaps, bad fixes and starting again

    @Test("after more than 30 seconds, or a jump, the fixes before no longer count", arguments: [
        (30, 450, false), (31, 450, true), (3, 380, true),
    ] as [(Double, Double, Bool)])
    func aLongGapStartsAfresh(seconds: Double, metres: Double, afresh: Bool) async throws {
        let matcher = RoadMatcher(roads: try roads(Self.long))
        // Without a course only the fixes before can tell the direction.
        let trace = SyntheticTrace(line: Self.longLine, hasCourse: false)
        let before = try await answers(matcher, Array(trace.fixes().prefix(21)))
        #expect(before.last == .road(100, .forward))
        let after = try await matcher.update(trace.exact(at: 300 + metres, after: 20 + seconds))
        #expect(Answer(after) == (afresh ? .unsure : .road(100, .forward)))
    }

    @Test func badFixesAreIgnored() async throws {
        let roads = try roads(Self.long)
        let fixes = SyntheticTrace(line: Self.longLine, noise: 5, courseNoise: 8).fixes()
        let good = try #require(fixes.dropFirst(20).first)
        var bad: [PositionFix] = []
        for coordinate in [kCLLocationCoordinate2DInvalid, CLLocationCoordinate2D(latitude: .nan, longitude: 12)] {
            var fix = good
            fix.coordinate = coordinate
            bad.append(fix)
        }
        for accuracy in [-1, .nan, .infinity] as [Double] {
            var fix = good
            fix.accuracy = accuracy
            bad.append(fix)
        }
        // The time of the fix before, and an earlier one, somewhere else on the network.
        for index in [19, 5] {
            var fix = fixes[150]
            fix.time = fixes[index].time
            bad.append(fix)
        }

        let clean = try await answers(RoadMatcher(roads: roads), fixes)
        let matcher = RoadMatcher(roads: roads)
        // Before the first good fix there is nothing to repeat.
        #expect(try await answers(matcher, Array(bad.prefix(5))).allSatisfy { $0 == .unsure })
        var disturbed: [Answer] = []
        for (index, fix) in fixes.enumerated() {
            if index == 20 {
                #expect(clean[19].road == 100)
                #expect(try await answers(matcher, bad).allSatisfy { $0 == clean[19] })
            }
            disturbed.append(Answer(try await matcher.update(fix)))
        }
        #expect(disturbed == clean)
    }

    /// The position on road 100 or 200 of ``long`` as metres from the start of the line; nil when not on either.
    private func travelled(_ match: RoadMatch) -> Double? {
        guard case .road(let position) = match, position.direction == .forward else { return nil }
        return switch position.segment.id {
        case 100: position.along
        case 200: position.along + 1_502
        default: nil
        }
    }

    @Test("a fix dated in the future does not freeze the matcher", arguments: [
        (.distantFuture, 25), (Date(timeIntervalSinceReferenceDate: 3_600), 25),
        // Less than the gap ahead: the fixes until then count as late ones.
        (Date(timeIntervalSinceReferenceDate: 45), 50),
    ] as [(Date, Int)])
    func aFixDatedInTheFuture(time: Date, settled: Int) async throws {
        let matcher = RoadMatcher(roads: try roads(Self.long))
        let trace = SyntheticTrace(line: Self.longLine, noise: 5, courseNoise: 8)
        let fixes = trace.fixes()
        _ = try await answers(matcher, Array(fixes.prefix(20)))
        var future = fixes[20]
        future.time = time
        _ = try await matcher.update(future)
        for (second, fix) in fixes.enumerated().dropFirst(21).prefix(60) {
            let match = try await matcher.update(fix)
            guard second > settled else { continue }
            let place = try #require(travelled(match), "second \(second)")
            #expect(abs(place - Double(second) * trace.speed) < 25)
        }
    }

    @Test func aClockSetBackDoesNotFreezeTheMatcher() async throws {
        let matcher = RoadMatcher(roads: try roads(Self.long))
        let trace = SyntheticTrace(line: Self.longLine, noise: 5, courseNoise: 8)
        for (second, fix) in trace.fixes().enumerated().prefix(60) {
            var fix = fix
            if second >= 20 { fix.time -= 3_600 }
            let match = try await matcher.update(fix)
            guard second > 25 else { continue }
            let place = try #require(travelled(match), "second \(second)")
            #expect(abs(place - Double(second) * trace.speed) < 25)
        }
    }

    // MARK: Coarse fixes

    /// `fix` moved 600 m north, with an accuracy of a kilometre.
    private func coarse(_ fix: PositionFix) -> PositionFix {
        var fix = fix
        fix.coordinate.latitude += 600 / Geodesy.metresPerDegreeLatitude
        fix.accuracy = 1_000
        return fix
    }

    @Test func aCoarseFirstFixSaysNothing() async throws {
        let matcher = RoadMatcher(roads: try roads(Self.long))
        let fixes = SyntheticTrace(line: Self.longLine).fixes()
        #expect(try await answers(matcher, fixes.prefix(3).map(coarse)).allSatisfy { $0 == .unsure })
        // The good ones then settle as fast as at the start of a ride.
        #expect(try await answers(matcher, Array(fixes[3..<7])).last == .road(100, .forward))
    }

    @Test func aCoarseFixOnTheWayKeepsTheRoad() async throws {
        let matcher = RoadMatcher(roads: try roads(Self.long))
        var fixes = Array(SyntheticTrace(line: Self.longLine, noise: 5, courseNoise: 8).fixes().prefix(60))
        for second in [20, 21, 40] { fixes[second] = coarse(fixes[second]) }
        let answers = try await answers(matcher, fixes)
        #expect(answers.dropFirst(5).allSatisfy { $0 == .road(100, .forward) })
    }

    @Test("without a usable fix for longer than the gap the road is no longer sure", arguments: [1_000.0, -1])
    func noUsableFixForLongerThanTheGap(accuracy: Double) async throws {
        let matcher = RoadMatcher(roads: try roads(Self.long))
        var fixes = Array(SyntheticTrace(line: Self.longLine).fixes().prefix(100))
        for second in 20..<70 {
            fixes[second] = coarse(fixes[second])
            fixes[second].accuracy = accuracy
        }
        let answers = try await answers(matcher, fixes)
        // The last usable fix is the one at the 19th second.
        #expect(answers[5...49].allSatisfy { $0 == .road(100, .forward) })
        #expect(answers[50..<70].allSatisfy { $0 == .unsure })
        #expect(answers[74..<95].allSatisfy { $0 == .road(100, .forward) })
    }

    @Test("without a real date the answer is unsure and the ride goes on", arguments: [.nan, .infinity, -.infinity] as [Double])
    func fixesWithoutARealDate(seconds: Double) async throws {
        let matcher = RoadMatcher(roads: try roads(Self.long))
        var fixes = Array(SyntheticTrace(line: Self.longLine).fixes().prefix(60))
        for second in 20..<40 { fixes[second].time = Date(timeIntervalSinceReferenceDate: seconds) }
        let answers = try await answers(matcher, fixes)
        #expect(answers[5..<20].allSatisfy { $0 == .road(100, .forward) })
        #expect(answers[20..<40].allSatisfy { $0 == .unsure })
        #expect(answers[40...].allSatisfy { $0 == .road(100, .forward) })
    }

    @Test func resetForgetsTheFixes() async throws {
        let matcher = RoadMatcher(roads: try roads(Self.long))
        let fixes = SyntheticTrace(line: Self.longLine, hasCourse: false).fixes()
        #expect(try await answers(matcher, Array(fixes.prefix(20))).last == .road(100, .forward))
        await matcher.reset()
        #expect(Answer(try await matcher.update(fixes[20])) == .unsure)
        await matcher.reset()
        // An earlier time is no longer one that goes back.
        #expect(try await answers(matcher, Array(fixes.prefix(20))).last == .road(100, .forward))
    }

    // MARK: Files

    @Test func theMatchFeedsCornersAhead() async throws {
        // Bends of about 27° at 200 m and 310 m.
        let line: [(x: Double, y: Double)] = [(0, 0), (200, 0), (300, 50), (500, 50)]
        let roads = try roads([Way(100, line.enumerated().map { (Int64($0.offset + 1), $0.element.x, $0.element.y) })])
        let matcher = RoadMatcher(roads: roads)
        var ahead: [Double] = []
        for fix in SyntheticTrace(line: line, speed: 10).fixes().prefix(18) {
            guard case .road(let position) = try await matcher.update(fix) else { continue }
            ahead.append(try #require(await roads.cornersAhead(from: position).corners.first).apex)
        }
        #expect(ahead.count >= 14)
        #expect(ahead == ahead.sorted(by: >))
        #expect(ahead.last ?? .infinity < 60)
    }

    @Test func aWayInTwoRegionsIsOneRoad() async throws {
        // The regions share way 200, as two do at their border; each has a road the other lacks.
        let network = RoadNetwork([
            Way(100, [(1, 0, 0), (2, 500, 0)]), Way(200, [(2, 500, 0), (3, 1_000, 0)]),
            Way(300, [(3, 1_000, 0), (4, 1_500, 0)]),
        ])
        let first = directory.url.appending(path: "first.sqlite")
        let second = directory.url.appending(path: "second.sqlite")
        try network.write(to: first, only: [100, 200], junctions: .derived, region: "first")
        try network.write(to: second, only: [200, 300], junctions: .derived, region: "second")
        let matcher = RoadMatcher(roads: try Roads(files: [first, second]))
        let answers = try await answers(matcher, SyntheticTrace(line: [(0, 0), (1_500, 0)], courseNoise: 8).fixes())
        #expect(answers.dropFirst(3).allSatisfy { $0.road != nil })
        #expect(Set(answers.compactMap(\.road)) == [100, 200, 300])
    }

    @Test func withoutTheJunctionsTableAnUnlinkedRoadIsFoundAgain() async throws {
        let url = directory.url.appending(path: "ends-only.sqlite")
        try RoadNetwork(Self.long).write(to: url, junctions: .none)
        let roads = try Roads(files: [url])
        // Where ways meet at their ends nothing changes.
        let straight = SyntheticTrace(line: Self.longLine, noise: 5, courseNoise: 8)
        #expect(try await matched(answers(RoadMatcher(roads: roads), straight.fixes())) >= 0.95)
        // The side road leaves way 100 half way along it, after 702 m, which this file doesn't say.
        let turning = SyntheticTrace(line: [(0, 0), (700, 60), (760, 700)], noise: 5, courseNoise: 8)
        let answers = try await answers(RoadMatcher(roads: roads), turning.fixes())
        #expect(answers[5..<45].allSatisfy { $0 == .road(100, .forward) })
        #expect(answers[62...].allSatisfy { $0 == .road(300, .forward) })
    }

    @Test func twoMatchersOnOneReaderDoNotDisturbEachOther() async throws {
        let first = SyntheticTrace(line: Self.longLine, noise: 5, courseNoise: 8, seed: 1).fixes()
        let second = SyntheticTrace(line: Self.longLine.reversed(), noise: 5, courseNoise: 8, seed: 2).fixes()
        let firstAlone = try await answers(RoadMatcher(roads: try roads(Self.long)), first)
        let secondAlone = try await answers(RoadMatcher(roads: try roads(Self.long)), second)
        let shared = try roads(Self.long)
        let (one, other) = (RoadMatcher(roads: shared), RoadMatcher(roads: shared))
        var together: (first: [Answer], second: [Answer]) = ([], [])
        for (a, b) in zip(first, second) {
            together.first.append(Answer(try await one.update(a)))
            together.second.append(Answer(try await other.update(b)))
        }
        #expect(together.first == firstAlone)
        #expect(together.second == secondAlone)
        #expect(firstAlone.last == .road(200, .forward) && secondAlone.last == .road(100, .backward))
    }

    @Test func overlappingUpdatesNeverMixTheirStates() async throws {
        let roads = try roads(Self.long)
        let matcher = RoadMatcher(roads: roads)
        let fixes = SyntheticTrace(line: Self.longLine, noise: 5, courseNoise: 8).fixes()
        #expect(try await answers(matcher, Array(fixes.prefix(5))).last == .road(100, .forward))
        // Four at a time in any order: one that comes after a later one is ignored.
        for start in stride(from: 5, to: fixes.count, by: 4) {
            let batch = fixes[start..<min(start + 4, fixes.count)]
            let matches = try await withThrowingTaskGroup(of: RoadMatch.self) { group in
                for fix in batch { group.addTask { try await matcher.update(fix) } }
                return try await group.reduce(into: [RoadMatch]()) { $0.append($1) }
            }
            for match in matches {
                let place = try #require(travelled(match), "from second \(start)")
                #expect(place > Double(start - 1) * 15 - 25 && place < Double(start + 3) * 15 + 25)
            }
        }
    }

    @Test func replacingTheFilesKeepsTheRide() async throws {
        let roads = try roads(Self.long)
        let matcher = RoadMatcher(roads: roads)
        let fixes = SyntheticTrace(line: Self.longLine, hasCourse: false).fixes()
        #expect(try await answers(matcher, Array(fixes.prefix(20))).last == .road(100, .forward))
        // The same roads under other row ids.
        try await roads.setFiles([file(Self.long.reversed())])
        #expect(Answer(try await matcher.update(fixes[20])) == .road(100, .forward))
        try await roads.setFiles([])
        var standing = fixes[21]
        standing.coordinate = fixes[20].coordinate
        standing.speed = 0
        #expect(Answer(try await matcher.update(standing)) == .off)
        #expect(Answer(try await matcher.update(fixes[22])) == .off)
    }

    @Test func aFixThatCannotBeReadIsNotCounted() async throws {
        let good = try file(Self.long)
        let roads = try Roads(files: [good])
        let matcher = RoadMatcher(roads: roads)
        let fixes = SyntheticTrace(line: Self.longLine, hasCourse: false).fixes()
        #expect(try await answers(matcher, Array(fixes.prefix(20))).last == .road(100, .forward))
        let damaged = directory.url.appending(path: "damaged.sqlite")
        let line = Self.longLine.map { RoadNetwork.coordinate(x: $0.x, y: $0.y) }
        var row = SegmentRow(id: 1, osmWayID: 100, length: 3_000, startNode: 1, endNode: 2, coordinates: line)
        row.geometry = "\u{1}"
        try LayerFileWriter.curvature(segments: [row], corners: [], junctions: [], to: damaged, region: "synthetic")
        try await roads.setFiles([damaged])
        await #expect {
            _ = try await matcher.update(fixes[20])
        } throws: { error in
            if case .corruptData(file: "damaged.sqlite", detail: _) = error as? QueryError { true } else { false }
        }
        try await roads.setFiles([good])
        // The same fix again: its time was not taken.
        #expect(Answer(try await matcher.update(fixes[20])) == .road(100, .forward))
    }
}
