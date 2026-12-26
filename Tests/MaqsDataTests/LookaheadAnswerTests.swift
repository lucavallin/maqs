import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

/// What the lookahead answers on real roads, against numbers written down before it looked for bends.
@Suite struct LookaheadAnswerTests {
    /// A fingerprint of answers: everything that is not a distance in one number, and the distances added up, since
    /// their last digits can differ between systems.
    private struct Fingerprint {
        var calls = 0
        var corners = 0
        var words: UInt64 = 0xcbf2_9ce4_8422_2325
        var metres = 0.0

        mutating func add(_ text: String) {
            for byte in text.utf8 { words = (words ^ UInt64(byte)) &* 0x100_0000_01b3 }
        }

        mutating func add(_ ahead: Lookahead) {
            calls += 1
            corners += ahead.corners.count
            for corner in ahead.corners {
                add("\(corner.turn) \(corner.segment) \(corner.afterFork);")
                metres += corner.minRadius + corner.entry + corner.apex + corner.exit
            }
            for step in ahead.path {
                add("\(step.segment) \(step.direction);")
                metres += step.along + step.distance
            }
            for fork in ahead.forks {
                let branches = ([fork.chosen] + fork.alternatives).map { "\($0.segment) \($0.direction)" }
                add("\(branches) \(fork.reason);")
                metres += fork.distance
            }
            switch ahead.end {
            case .reachedDistance: add("reached;")
            case .noContinuation(let distance):
                add("ended;")
                metres += distance
            }
        }
    }

    /// Corners, path, forks and end from every road of the `test` region, both ways, from its start, its end and
    /// between.
    ///
    /// The numbers are those of the walk as it was before ``Lookahead/bends``, so the bends have changed nothing else.
    /// A deliberate change of the walk, the corners or the fixture writes them anew.
    @Test func theTestRegionAnswersAsBeforeTheBends() async throws {
        let url = try Fixtures.url("test/test-curvature.v1.sqlite")
        let file = try #require(try LayerFile.openAll([url], as: .curvature).first)
        let statement = try file.connection.prepare("SELECT osm_way_id FROM segments ORDER BY id")
        var ids: [Int64] = []
        while try statement.step() { ids.append(statement.int64(at: 0)) }
        statement.reset()
        let roads = try Roads(files: [url])
        var found = Fingerprint()
        for id in ids {
            let segment = try #require(try await roads.segment(id))
            for direction in [TravelDirection.forward, .backward] {
                for (share, distance) in [(0.0, 300.0), (0.4, 1_000), (1, 50), (0.7, 5_000)] {
                    found.add(try await roads.cornersAhead(
                        from: RoadPosition(segment: segment, direction: direction, along: share * segment.length),
                        distance: distance))
                }
            }
        }
        #expect(found.calls == 1_128)
        #expect(found.corners == 10_300)
        #expect(found.words == 5_916_388_102_312_684_451)
        #expect(abs(found.metres - 56_250_662.892) < 0.1)
    }
}
