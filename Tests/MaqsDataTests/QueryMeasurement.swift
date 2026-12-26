import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

/// Timings of the two slowest queries on synthetic files, printed for the record. The spec's targets (a 1 km
/// lookahead under 5 ms, a 100 km full-circle cone over 30,000 places under 100 ms, macOS debug build) are logged,
/// not asserted: a loaded CI machine would make a timing assertion flaky.
@Suite struct QueryMeasurement {
    private typealias Way = RoadNetwork.Way

    /// A road of 100 ways of 100 m heading north with a side road leaving every node: 200 segments.
    private static func network() -> RoadNetwork {
        var ways: [Way] = []
        for index in 0..<100 {
            let y = Double(index) * 100
            let wobble = index % 2 == 0 ? 10.0 : -10.0
            ways.append(Way(Int64(1_000 + index), [(Int64(index), 0, y), (Int64(index + 1), wobble, y + 100)]))
            ways.append(Way(Int64(2_000 + index), [(Int64(index + 1), wobble, y + 100), (Int64(5_000 + index), 80, y + 150)]))
        }
        return RoadNetwork(ways)
    }

    /// One 3 km way heading north with a vertex every 10 m and a gentle wobble, and a side road leaving every 60 m:
    /// 49 junction rows on one long geometry, which the 2-vertex ways of ``network()`` never exercise.
    private static func denseWay() -> RoadNetwork {
        let nodes = (0...300).map { index in
            let y = Double(index) * 10
            return (id: Int64(index), x: 20 * sin(y / 150), y: y)
        }
        var ways = [Way(1_000, nodes)]
        for index in stride(from: 6, to: 300, by: 6) {
            let node = nodes[index]
            ways.append(Way(Int64(2_000 + index), [node, (Int64(5_000 + index), node.x + 80, node.y + 30)]))
        }
        return RoadNetwork(ways)
    }

    /// 30,000 places in a deterministic spread over about 100 km: 150 x 200 points, 0.01 degrees apart.
    private static func grid() -> [PlaceRow] {
        let origin = RoadNetwork.origin
        var rows: [PlaceRow] = []
        for column in 0..<150 {
            for row in 0..<200 {
                let id = Int64(column * 200 + row + 1)
                let coordinate = CLLocationCoordinate2D(
                    latitude: origin.latitude - 0.7 + Double(row) * 0.007,
                    longitude: origin.longitude - 1.0 + Double(column) * 0.0134)
                rows.append(PlaceRow(id: id, name: "P\(id)", coordinate: coordinate, rankScore: Double(id % 100)))
            }
        }
        return rows
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
    }

    @Test("a lookahead is measured")
    func lookahead() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "roads.sqlite")
        try Self.network().write(to: url, junctions: .derived)
        let roads = try Roads(files: [url])
        let segment = try #require(await roads.segment(1_000))
        let position = RoadPosition(segment: segment, direction: .forward, along: 0)
        var samples: [Double] = []
        var result: Lookahead?
        for _ in 0..<100 {
            let clock = ContinuousClock()
            let start = clock.now
            result = try await roads.cornersAhead(from: position, distance: 1_000)
            samples.append(Self.milliseconds(clock.now - start))
        }
        samples.sort()
        print("lookahead 1 km, 200 segments: median \(samples[50]) ms, p90 \(samples[90]) ms (target < 5 ms)")
        #expect(result?.path.isEmpty == false)
    }

    @Test("a lookahead along a dense way is measured")
    func denseLookahead() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "roads.sqlite")
        try Self.denseWay().write(to: url, junctions: .derived)
        let roads = try Roads(files: [url])
        let segment = try #require(await roads.segment(1_000))
        let position = RoadPosition(segment: segment, direction: .forward, along: 0)
        var samples: [Double] = []
        var result: Lookahead?
        for _ in 0..<100 {
            let clock = ContinuousClock()
            let start = clock.now
            result = try await roads.cornersAhead(from: position, distance: 1_000)
            samples.append(Self.milliseconds(clock.now - start))
        }
        samples.sort()
        print("lookahead 1 km, one 3 km way of 301 vertices with 49 junction rows: median \(samples[50]) ms, "
            + "p90 \(samples[90]) ms (target < 5 ms)")
        // Straight on at every side road within the kilometre (60 m, 120 m, … 960 m), never leaving the way.
        #expect(result?.path.map(\.segment) == [1_000])
        #expect(result?.forks.count == 16)
        #expect(result?.end == .reachedDistance)
    }

    @Test("what the bends add to a lookahead is measured")
    func bends() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "roads.sqlite")
        try Self.denseWay().write(to: url, junctions: .derived)
        let files = try LayerFile.openAll([url], as: .curvature)
        let start = try #require(try SegmentRows.lookUp(1_000, in: files))
        var medians: [Double] = []
        for findsBends in [false, true] {
            var samples: [Double] = []
            for _ in 0..<100 {
                files.budget?.restart()
                let clock = ContinuousClock()
                let began = clock.now
                var walk = LookaheadWalk(files: files, distance: 1_000, findsBends: findsBends)
                let result = try walk.run(from: start, direction: .forward, along: 0)
                samples.append(Self.milliseconds(clock.now - began))
                #expect(result.end == .reachedDistance)
            }
            medians.append(samples.sorted()[50])
        }
        print("lookahead 1 km, one 3 km way: median \(medians[0]) ms, with the bends \(medians[1]) ms")
    }

    @Test("a narrow cone is measured")
    func narrowCone() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "places.sqlite")
        let rows = Self.grid()
        try LayerFileWriter.places(rows, to: url)
        let places = try Places(files: [url])
        // The README's cone: most rows in its box fall outside it.
        let cone = try BearingCone(origin: RoadNetwork.origin, bearing: 30, halfAngle: 5, maxDistance: 100_000)
        var samples: [Double] = []
        var found: [PlaceInCone] = []
        for _ in 0..<15 {
            let clock = ContinuousClock()
            let start = clock.now
            found = try await places.places(in: cone)
            samples.append(Self.milliseconds(clock.now - start))
        }
        samples.sort()
        print("5° cone, \(rows.count) places, \(found.count) found: median \(samples[7]) ms, p90 \(samples[13]) ms")
        #expect(found.count == 883)
    }

    @Test("a full-circle cone is measured")
    func fullCircleCone() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "places.sqlite")
        let rows = Self.grid()
        try LayerFileWriter.places(rows, to: url)
        let places = try Places(files: [url])
        let cone = try BearingCone(origin: RoadNetwork.origin, bearing: 0, halfAngle: 180, maxDistance: 100_000)
        let clock = ContinuousClock()
        let start = clock.now
        let found = try await places.places(in: cone)
        let elapsed = Self.milliseconds(clock.now - start)
        print("full-circle cone, \(rows.count) places, \(found.count) found: \(elapsed) ms (target < 100 ms)")
        #expect(!found.isEmpty)
    }
}
