import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

extension LookaheadTests {
    // MARK: Positions and files

    @Test("a continuation in a second file is followed")
    func secondFile() async throws {
        let directory = try TemporaryDirectory()
        let network = RoadNetwork([
            Way(100, [(1, 0, 0), (2, 0, 100)]),
            Way(200, [(2, 0, 100), (3, 0, 200)]),
        ])
        let first = directory.url.appending(path: "a.sqlite")
        let second = directory.url.appending(path: "b.sqlite")
        try network.write(to: first, only: [100], region: "a")
        try network.write(to: second, only: [200], region: "b")
        let roads = try Roads(files: [first, second])
        let result = try await lookahead(roads, on: 100, .forward, at: 0)
        #expect(result.path.map(\.segment) == [100, 200])
        #expect(result.forks.isEmpty)
    }

    @Test("along below 0 is clamped to 0, and along past the length to the length")
    func clamped() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(RoadNetwork([Way(100, [(1, 0, 0), (2, 0, 100)])]), in: directory)
        let total = try await length(of: 100, in: roads)
        #expect(try await lookahead(roads, on: 100, .forward, at: -5).path.first?.along == 0)
        #expect(try await lookahead(roads, on: 100, .forward, at: -5).end == .noContinuation(at: total))
        #expect(try await lookahead(roads, on: 100, .backward, at: total + 5).path.first?.along == total)
        #expect(try await lookahead(roads, on: 100, .backward, at: total + 5).end == .noContinuation(at: total))
    }

    @Test("the start segment is the first file's copy when two files hold the way")
    func startFromFirstFile() async throws {
        let directory = try TemporaryDirectory()
        let line: [RoadNetwork.Node] = [(1, 0, 0), (2, 0, 100)]
        let first = directory.url.appending(path: "a.sqlite")
        let second = directory.url.appending(path: "b.sqlite")
        try RoadNetwork([Way(100, line, ref: "A")]).write(to: first, region: "a")
        try RoadNetwork([Way(100, line, ref: "B")]).write(to: second, region: "b")
        let roads = try Roads(files: [first, second])
        let segment = try #require(await roads.segment(100))
        let start = try #require(try await roads.startForTesting(of: segment))
        #expect(start.region == "a")
        #expect(start.segment.ref == "A")
    }

    @Test("the start segment is still found by a scan when the passed geometry is off")
    func startByScan() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(RoadNetwork([Way(100, [(1, 0, 0), (2, 0, 100)])]), in: directory)
        let real = try #require(await roads.segment(100))
        let far = [CLLocationCoordinate2D(latitude: 10, longitude: 10), CLLocationCoordinate2D(latitude: 10.1, longitude: 10)]
        let made = RoadSegment(
            id: real.id, name: nil, ref: nil, highway: real.highway, surface: nil, junction: nil, maxspeed: nil,
            oneway: real.oneway, length: real.length, score: 0, startNode: 1, endNode: 2, geometry: far, corners: [])
        let start = try #require(try await roads.startForTesting(of: made))
        #expect(start.segment.geometry.count == real.geometry.count)
        let result = try await roads.cornersAhead(from: RoadPosition(segment: made, direction: .forward, along: 0))
        #expect(result.path.first?.segment == 100)
    }

    @Test("an out-of-range distance or a non-finite along is invalidInput before any file is read",
          arguments: [
              (0.0, 0.0, "distance"), (10_001.0, 0.0, "distance"), (.nan, 0.0, "distance"), (-1.0, 0.0, "distance"),
              (1_000.0, .nan, "along"), (1_000.0, .infinity, "along"),
          ] as [(Double, Double, String)])
    func invalidInput(distance: Double, along: Double, name: String) async throws {
        let directory = try TemporaryDirectory()
        let segment = try #require(await roads(Self.fork(), in: directory).segment(100))
        // No files: a check made after the lookup would throw unknownSegment instead.
        let empty = try Roads(files: [])
        let expected = name == "distance"
            ? "distance must be above 0 and at most 10000 metres" : "along must be a finite number"
        await #expect(throws: QueryError.invalidInput(expected)) {
            try await empty.cornersAhead(from: RoadPosition(segment: segment, direction: .forward, along: along),
                                         distance: distance)
        }
    }

    @Test("the edges of the distance are accepted")
    func distanceEdges() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(Self.fork(), in: directory)
        #expect(try await lookahead(roads, on: 100, .forward, at: 0, distance: 10_000).path.count == 2)
        #expect(try await lookahead(roads, on: 100, .forward, at: 0, distance: 1e-9).end == .reachedDistance)
    }

    @Test("a segment in none of the open files is unknownSegment")
    func unknownSegment() async throws {
        let directory = try TemporaryDirectory()
        let other = directory.url.appending(path: "other.sqlite")
        try RoadNetwork([Way(999, [(1, 0, 0), (2, 0, 100)])]).write(to: other, region: "other")
        let segment = try #require(await Roads(files: [other]).segment(999))
        let roads = try roads(Self.fork(), in: directory)
        await #expect(throws: QueryError.unknownSegment(999)) {
            try await roads.cornersAhead(from: RoadPosition(segment: segment, direction: .forward, along: 0))
        }
    }

    @Test("with no files cornersAhead throws unknownSegment")
    func noFiles() async throws {
        let directory = try TemporaryDirectory()
        let segment = try #require(await roads(Self.fork(), in: directory).segment(100))
        let empty = try Roads(files: [])
        await #expect(throws: QueryError.unknownSegment(100)) {
            try await empty.cornersAhead(from: RoadPosition(segment: segment, direction: .forward, along: 0))
        }
    }

    // No case uses NaN: SQLite stores a bound NaN as NULL, which these NOT NULL columns refuse.

    @Test("a stored segment length that is negative or not finite is corruptData", arguments: [-5.0, .infinity])
    func invalidLength(length: Double) async throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "roads.sqlite")
        try LayerFileWriter.curvature(segments: [
            SegmentRow(id: 1, length: length, startNode: 1, endNode: 2,
                       coordinates: [RoadNetwork.coordinate(x: 0, y: 0), RoadNetwork.coordinate(x: 0, y: 100)]),
        ], to: url)
        let roads = try Roads(files: [url])
        let segment = try #require(await roads.segment(1))
        await #expect(throws: QueryError.corruptData(file: "roads.sqlite", detail: "segment 1 has no valid length")) {
            try await roads.cornersAhead(from: RoadPosition(segment: segment, direction: .forward, along: 0))
        }
    }

    @Test("a stored junction distance that is not finite is corruptData", arguments: [Double.infinity, -.infinity])
    func invalidJunctionDistance(along: Double) async throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "roads.sqlite")
        try LayerFileWriter.curvature(
            segments: [
                SegmentRow(id: 1, length: 100, startNode: 1, endNode: 2,
                           coordinates: [RoadNetwork.coordinate(x: 0, y: 0), RoadNetwork.coordinate(x: 0, y: 100)]),
            ],
            junctions: [JunctionRow(segmentID: 1, node: 3, along: along)], to: url)
        let roads = try Roads(files: [url])
        let segment = try #require(await roads.segment(1))
        let expected = QueryError.corruptData(file: "roads.sqlite", detail: "a junction of segment 1 has no valid distance")
        await #expect(throws: expected) {
            try await roads.cornersAhead(from: RoadPosition(segment: segment, direction: .forward, along: 0))
        }
    }

    // MARK: A rider at the very end

    @Test("a rider at the very end continues onto the next segment, counting from 0 at the node")
    func atTheEnd() async throws {
        let directory = try TemporaryDirectory()
        let roads = try roads(RoadNetwork([
            Way(100, [(1, 0, 0), (2, 100, 0)]),
            Way(200, [(2, 100, 0), (5, 200, 20), (3, 300, 0)]),
        ]), in: directory)
        let first = try await length(of: 100, in: roads)
        let next = try #require(await roads.segment(200))
        let corner = try #require(next.corners.first)
        let result = try await lookahead(roads, on: 100, .forward, at: first)
        #expect(result.path == [
            PathStep(segment: 100, direction: .forward, along: first, distance: 0),
            PathStep(segment: 200, direction: .forward, along: 0, distance: 0),
        ])
        #expect(result.corners == [UpcomingCorner(
            turn: corner.turn, minRadius: corner.minRadius, entry: corner.entry, apex: corner.apexDistance,
            exit: corner.exit, apexCoordinate: corner.apex, segment: 200, afterFork: false)])
        #expect(result.end == .noContinuation(at: next.length))
        #expect(try await lookahead(roads, on: 100, .forward, at: first + 50).corners == result.corners)
        // The same at the first vertex, travelling backward.
        let back = try await lookahead(roads, on: 200, .backward, at: 0)
        #expect(back.path == [
            PathStep(segment: 200, direction: .backward, along: 0, distance: 0),
            PathStep(segment: 100, direction: .backward, along: first, distance: 0),
        ])
        #expect(back.end == .noContinuation(at: first))
    }

    // MARK: Two files

    @Test("the network written into two files gives the same lookahead as one file, with no forks")
    func twoFiles() async throws {
        let directory = try TemporaryDirectory()
        let network = RoadNetwork([
            Self.sBend,
            Way(200, [(2, 400, 0), (8, 500, 20), (9, 600, 0)]),
            Way(300, [(9, 600, 0), (10, 700, -20), (11, 800, 0)]),
        ])
        let one = directory.url.appending(path: "one.sqlite")
        let first = directory.url.appending(path: "a.sqlite")
        let second = directory.url.appending(path: "b.sqlite")
        try network.write(to: one)
        try network.write(to: first, region: "a")
        try network.write(to: second, region: "b")
        let single = try await lookahead(Roads(files: [one]), on: 100, .forward, at: 0, distance: 2_000)
        let both = try await lookahead(Roads(files: [first, second]), on: 100, .forward, at: 0, distance: 2_000)
        #expect(both == single)
        #expect(both.forks.isEmpty)
        #expect(both.path.map(\.segment) == [100, 200, 300])
        #expect(both.corners.count == 4)
    }
}
