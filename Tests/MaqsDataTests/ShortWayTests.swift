import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

/// The rule of ``TrackMatcher`` for short ways at a junction: they count when the track needs them.
@Suite struct ShortWayTests {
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

    /// A road east whose middle piece (200), 60 m long, has another way (400) round it, `aside` metres away.
    private static func besideAShortWay(aside: Double) -> [RoadNetwork.Way] {
        [
            Way(100, [(1, 0, 0), (2, 500, 0)]), Way(200, [(2, 500, 0), (3, 560, 0)]),
            Way(300, [(3, 560, 0), (4, 1_000, 0)]), Way(400, [(2, 500, 0), (5, 530, aside), (3, 560, 0)]),
        ]
    }

    @Test func aShortWayThatOnlyTheErrorLeadsOverIsUnsure() async throws {
        // 7 m to the left at the junction, which is nearer to the way beside the road than to the road.
        var trace = SyntheticTrace(line: [(0, 0), (1_000, 0)], hasCourse: false)
        let onTheRoad = trace.fixes()
        trace.offset = -7
        let fixes = zip(onTheRoad, trace.fixes()).enumerated().map { index, fix in
            (34...37).contains(index) ? fix.1 : fix.0
        }
        let matched = try await roads(Self.besideAShortWay(aside: 12)).match(fixes)
        #expect(matched.stretches.map(\.way) == [100, 300])
        #expect(abs(matched.unsureLength - 64.6) < 1)
        #expect(abs(matched.matchedLength - 930) < 10)
        #expect(matched.offRoadLength == 0)
    }

    @Test func aShortWayThatTheTrackCannotDoWithoutCounts() async throws {
        let roundIt = SyntheticTrace(line: [(0, 0), (500, 0), (530, 30), (560, 0), (1_000, 0)], courseNoise: 8)
        let there = try await roads(Self.besideAShortWay(aside: 30)).match(roundIt.fixes())
        #expect(there.stretches.map(\.way) == [100, 400, 300])
        #expect(there.unsureLength == 0)
        // And one that is the only way on, whatever the error.
        for seed in 1...5 as ClosedRange<UInt64> {
            let trace = SyntheticTrace(line: [(0, 0), (1_000, 0)], noise: 10, courseNoise: 8, seed: seed)
            let along = try await roads(Array(Self.besideAShortWay(aside: 0).prefix(3))).match(trace.fixes())
            #expect(along.stretches.map(\.way) == [100, 200, 300])
            #expect(along.unsureLength == 0)
        }
    }

    @Test func aShortWayWithTooMuchRoundItIsUnsure() async throws {
        // 17 fixes on the way round, which every one of them needs.
        let url = try file(Self.besideAShortWay(aside: 30))
        let fixes = SyntheticTrace(line: [(0, 0), (500, 0), (530, 30), (560, 0), (1_000, 0)], speed: 5).fixes()
        #expect(try await Roads(files: [url]).match(fixes).stretches.map(\.way) == [100, 400, 300])
        // The least that every single fix gets by with isn't enough for the comparison, and that fails nothing.
        var (limit, matched) = (10_000, nil as MatchedTrack?)
        while matched == nil {
            limit += limit / 20
            matched = try? await Roads(files: [url], limit: limit).match(fixes)
        }
        #expect(matched?.stretches.map(\.way) == [100, 300])
        #expect(matched.map { abs($0.unsureLength - 85) < 1 } == true)
    }

    @Test func aShortWayThatManyFixesSpeakForCounts() async throws {
        // 4.2 m to the left is hardly nearer to the way beside the road, but the rider queues there for 40 s.
        let trace = SyntheticTrace(line: [(0, 0), (1_000, 0)], offset: -4.2, hasCourse: false)
        let queue = SyntheticTrace(line: [(500, 0), (560, 0)], speed: 1.5, offset: -4.2, hasCourse: false).fixes()
        var fixes = Array(trace.fixes().prefix(33))
        let rest = trace.fixes().dropFirst(38)
        for (list, start) in [(queue, 33.5), (Array(rest), 75.0)] {
            for (index, fix) in list.enumerated() {
                var fix = fix
                fix.time = Date(timeIntervalSinceReferenceDate: start + Double(index))
                fixes.append(fix)
            }
        }
        let matched = try await roads(Self.besideAShortWay(aside: 12)).match(fixes)
        #expect(matched.stretches.map(\.way) == [100, 400, 300])
        #expect(matched.unsureLength == 0)
    }
}
