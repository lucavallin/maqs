import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

/// An R*Tree whose nodes lead to each other again and again. It reads them out of sight of the query it works for, which
/// gets no row and does no work itself.
@Suite struct EndlessTreeTests {
    private let directory: TemporaryDirectory
    private let near = CLLocationCoordinate2D(latitude: 46.1152, longitude: 12.2592)
    /// Four levels are 135,000 nodes: over this limit, and still an end.
    private let limit = 1_000_000

    init() throws {
        directory = try TemporaryDirectory()
    }

    /// The test region's file of `layer`, and a copy of it in which the R*Tree of `table` is endless.
    private func files(_ layer: String, _ table: String) throws -> (whole: URL, crafted: URL) {
        let whole = try Fixtures.url("test/test-\(layer).v1.sqlite")
        let crafted = directory.url.appending(path: "\(layer).sqlite")
        try FileManager.default.copyItem(at: whole, to: crafted)
        try LayerFileWriter.makeEndless("\(table)_rtree", levels: 4, in: crafted)
        return (whole, crafted)
    }

    /// Expects `search` to go over the limit, twice, and `lookUp`, which needs no R*Tree, to answer right after it.
    private func expectAnEnd(of search: () async throws -> Void, then lookUp: () async throws -> Bool) async throws {
        for _ in 0..<2 {
            var failure: (any Error)?
            do { try await search() } catch { failure = error }
            guard case .corruptData(_, let detail) = failure as? QueryError else {
                Issue.record("\(String(describing: failure))")
                continue
            }
            #expect(detail.contains("more data at one place"))
            let answered = try await lookUp()
            #expect(answered)
        }
    }

    private func box() throws -> QueryArea {
        try QueryArea(minLongitude: 12, minLatitude: 45.9, maxLongitude: 12.6, maxLatitude: 46.4)
    }

    @Test func aSearchForRoadsEnds() async throws {
        let (whole, crafted) = try files("curvature", "segments")
        let road = try #require(try await Roads(files: [whole]).segments(near: near, within: 500).first).segment
        let roads = try Roads(files: [crafted], limit: limit)
        let isThere = { try await roads.segment(road.id) != nil }
        try await expectAnEnd(of: { _ = try await roads.segments(near: near) }, then: isThere)
        let start = RoadPosition(segment: road, direction: .forward, along: 0)
        try await expectAnEnd(of: { _ = try await roads.cornersAhead(from: start) }, then: isThere)
        let matcher = RoadMatcher(roads: roads)
        let fixes = (0..<3).map {
            PositionFix(coordinate: near, accuracy: 5, time: Date(timeIntervalSinceReferenceDate: Double($0)))
        }
        try await expectAnEnd(of: { _ = try await matcher.update(fixes[0]) }, then: isThere)
        try await expectAnEnd(of: { _ = try await roads.match(fixes) }, then: isThere)
    }

    @Test func aSearchForPlacesEnds() async throws {
        let (whole, crafted) = try files("places", "places")
        let box = try box()
        let place = try #require(try await Places(files: [whole]).places(in: box).first)
        let places = try Places(files: [crafted], limit: limit)
        let isThere = { try await places.place(place.id) != nil }
        try await expectAnEnd(of: { _ = try await places.places(in: box) }, then: isThere)
        let cone = try BearingCone(origin: near, bearing: 0, halfAngle: 180, maxDistance: 10_000)
        try await expectAnEnd(of: { _ = try await places.places(in: cone) }, then: isThere)
    }

    @Test func aSearchForTrailsEnds() async throws {
        let (whole, crafted) = try files("trails", "trails")
        let box = try box()
        let trail = try #require(try await Trails(files: [whole]).trails(in: box).last)
        let trails = try Trails(files: [crafted], limit: limit)
        try await expectAnEnd(
            of: { _ = try await trails.trails(in: box) }, then: { try await trails.trail(trail.id) != nil })
    }

    @Test func aSearchForAreasEnds() async throws {
        let (whole, crafted) = try files("boundaries", "areas")
        let box = try box()
        let area = try #require(try await Areas(files: [whole]).areas(containing: near).first)
        let areas = try Areas(files: [crafted], limit: limit)
        let isThere = { try await areas.area(area.id) != nil }
        try await expectAnEnd(of: { _ = try await areas.areas(containing: near) }, then: isThere)
        try await expectAnEnd(of: { _ = try await areas.areas(level: .municipality, in: box) }, then: isThere)
    }
}
