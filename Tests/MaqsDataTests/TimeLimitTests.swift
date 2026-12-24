import CoreLocation
import Foundation
import MaqsTestSupport
import Synchronization
import Testing
@testable import MaqsData

/// The limit on the processor time of a call, on a clock that the tests set.
@Suite struct TimeLimitTests {
    /// A clock that stands still, or goes on by `tick` each time it is looked at.
    private final class Clock: Sendable {
        private let now = Mutex<UInt64>(0)
        private let tick: UInt64

        init(tick: UInt64 = 0) { self.tick = tick }

        func set(_ time: UInt64) { now.withLock { $0 = time } }

        var read: @Sendable () -> UInt64 {
            { self.now.withLock { $0 += self.tick; return $0 } }
        }
    }

    private static let second: UInt64 = 1_000_000_000
    private let directory: TemporaryDirectory

    init() throws {
        directory = try TemporaryDirectory()
    }

    private func isOverTheLimit(_ error: any Error) -> Bool {
        guard case .corruptData(_, let detail) = error as? QueryError else { return false }
        return detail.contains("more data at one place")
    }

    private func open(_ clock: Clock) throws -> LayerFile {
        try #require(try LayerFile.openAll(
            [Fixtures.url("test/test-curvature.v1.sqlite")], as: .curvature, clock: clock.read).first)
    }

    // MARK: Where the clock is looked at

    /// As in many short searches of an index with long keys.
    @Test func aQueryAfterTheLimitDoesNotStart() throws {
        let clock = Clock()
        let file = try open(clock)
        file.connection.budget.restart()
        let statement = try file.connection.prepare("SELECT 1")
        #expect(try statement.step())
        statement.reset()
        clock.set(21 * Self.second)
        #expect { _ = try statement.step() } throws: { isOverTheLimit($0) }
        statement.reset()
        file.connection.budget.restart()
        #expect(try statement.step())
    }

    @Test func aQueryEndsAtTheLimit() throws {
        let clock = Clock(tick: Self.second / 10)
        let file = try open(clock)
        file.connection.budget.restart()
        let statement = try file.connection.prepare("""
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 100000)
            SELECT i FROM n WHERE i = 100000
            """)
        #expect { _ = try statement.step() } throws: { isOverTheLimit($0) }
        statement.reset()
    }

    @Test func openingAFileHasTheLimitToo() {
        #expect { _ = try open(Clock(tick: 11 * Self.second)) } throws: { isOverTheLimit($0) }
    }

    // MARK: What counts

    @Test func theTimeGrowsWithTheUnitsAdded() {
        let clock = Clock()
        let budget = ReadBudget(clock: clock.read)
        budget.restart(adding: ReadBudget.call)
        clock.set(29 * Self.second)
        budget.checkTime()
        #expect(!budget.isExceeded)
        clock.set(31 * Self.second)
        budget.checkTime()
        #expect(budget.isExceeded)
    }

    @Test func workApartHasItsOwnTime() throws {
        let clock = Clock()
        let budget = ReadBudget(clock: clock.read)
        clock.set(9 * Self.second)
        try budget.apart { () throws(QueryError) in
            clock.set(18 * Self.second)
            budget.checkTime()
            #expect(!budget.isExceeded)
        }
        budget.checkTime()
        #expect(!budget.isExceeded && budget.use.nanoseconds == 9 * Self.second)
        clock.set(30 * Self.second)
        budget.checkTime()
        #expect(budget.isExceeded)
    }

    // MARK: A search in pieces

    /// A track over 5 km of tiny roads with no fix on them but at both ends. The search over the gap takes 900 steps.
    private func gap(_ clock: Clock, between pieces: (Int) -> Void) throws -> (track: MatchedTrack, pieces: Int) {
        let url = directory.url.appending(path: "\(UUID().uuidString).sqlite")
        let ways = (0..<900).map { (index: Int64) -> RoadNetwork.Way in
            let x = Double(index) * 6
            return RoadNetwork.Way(1_000 + index, [(index, x, 0), (index + 1, x + 6, 0)])
        }
        try RoadNetwork(ways).write(to: url, junctions: .derived)
        func ends(_ x: Double, at second: Double) -> [PositionFix] {
            (0..<6).map { index in
                PositionFix(
                    coordinate: RoadNetwork.coordinate(x: x + Double(index) * 15, y: 0), accuracy: 5,
                    time: Date(timeIntervalSinceReferenceDate: second + Double(index)), course: 90, speed: 15)
            }
        }
        let fixes = ends(0, at: 0) + ends(5_200, at: 200)
        let files = try LayerFile.openAll([url], as: .curvature, clock: clock.read)
        var matcher = try TrackMatcher(fixes, files: files)
        var count = 0
        while try matcher.advance() {
            pieces(count)
            count += 1
        }
        return (matcher.result(), count)
    }

    /// Each thread has its own clock, and what others do between two pieces isn't this call's.
    @Test func theClockOfAnotherThreadDoesNotCount() throws {
        let clock = Clock()
        let (track, pieces) = try gap(clock) { clock.set($0.isMultiple(of: 2) ? 1_000 * Self.second : 5) }
        #expect(pieces > 900 && track.matchedLength > 5_000)
    }

    @Test func thePiecesOfASearchAddUp() throws {
        // A piece takes a few looks and stays far below the limit.
        let (track, _) = try gap(Clock(tick: Self.second / 50)) { _ in }
        #expect(abs(track.matchedLength - 150) < 1)
        #expect(abs(track.unsureLength - 5_115) < 10)
    }
}
