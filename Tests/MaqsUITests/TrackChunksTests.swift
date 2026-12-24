import CoreLocation
import Foundation
import Testing

@testable import MaqsUI

@Suite struct TrackChunksTests {
    /// Points `range` of a straight synthetic line, one metre or so apart.
    private func points(_ range: Range<Int>) -> [CLLocationCoordinate2D] {
        range.map { CLLocationCoordinate2D(latitude: 46 + Double($0) * 0.00001, longitude: 12.25) }
    }

    private func chunks(_ count: Int) -> TrackChunks {
        var chunks = TrackChunks()
        chunks.append(points(0..<count))
        return chunks
    }

    /// The runs a chunk draws, as `[longitude, latitude]` pairs; nothing for a chunk that draws nothing.
    private func runs(_ chunks: TrackChunks, _ chunk: Int) throws -> [[[Double]]] {
        let object = try #require(try JSONSerialization.jsonObject(with: chunks.geoJSON(chunk: chunk)) as? [String: Any])
        if let features = object["features"] as? [Any] {
            #expect(object["type"] as? String == "FeatureCollection" && features.isEmpty)
            return []
        }
        #expect(object["type"] as? String == "Feature")
        let geometry = try #require(object["geometry"] as? [String: Any])
        #expect(geometry["type"] as? String == "MultiLineString")
        return try #require(geometry["coordinates"] as? [[[Double]]])
    }

    private func pairs(_ points: some Sequence<CLLocationCoordinate2D>) -> [[Double]] {
        points.map { [$0.longitude, $0.latitude] }
    }

    @Test(arguments: [10, 5_000, 30_000])
    func appendingOnePointChangesOnlyTheLastChunk(count: Int) throws {
        var chunks = chunks(count)
        #expect(chunks.takeChanged() == IndexSet(integersIn: 0..<chunks.count))
        #expect(chunks.takeChanged().isEmpty, "a change is reported once")
        let before = (0..<chunks.count).map { chunks.geoJSON(chunk: $0) }
        try #require(!before.isEmpty)

        chunks.append(points(count..<count + 1))

        #expect(chunks.takeChanged() == [before.count - 1])
        #expect(chunks.count == before.count)
        #expect((0..<before.count - 1).allSatisfy { chunks.geoJSON(chunk: $0) == before[$0] })
        #expect(try runs(chunks, before.count - 1).last?.last == pairs(points(count..<count + 1)).first)
        #expect(chunks.pointCount == count + 1)
    }

    @Test func aFullChunkIsSealedAndTheNextRepeatsItsLastPoint() throws {
        var chunks = chunks(TrackChunks.size)
        try #require(chunks.count == 1)
        let full = chunks.geoJSON(chunk: 0)
        #expect(try runs(chunks, 0) == [pairs(points(0..<TrackChunks.size))])
        _ = chunks.takeChanged()

        chunks.append(points(TrackChunks.size..<TrackChunks.size + 2))

        #expect(chunks.count == 2)
        #expect(chunks.takeChanged() == [1])
        #expect(chunks.geoJSON(chunk: 0) == full)
        #expect(try runs(chunks, 1) == [pairs(points(TrackChunks.size - 1..<TrackChunks.size + 2))])
        #expect(chunks.pointCount == TrackChunks.size + 2, "the repeated point counts once")
    }

    /// However the points come, a chunk holds the same ones.
    @Test func pointsOneByOneFillTheChunksAsAllAtOnceDo() throws {
        var single = TrackChunks()
        for point in points(0..<3_000) { single.append([point]) }
        let whole = chunks(3_000)
        try #require(whole.count == 3)
        #expect(single.count == whole.count)
        #expect((0..<min(single.count, whole.count)).allSatisfy { single.geoJSON(chunk: $0) == whole.geoJSON(chunk: $0) })
    }

    /// In the middle of a chunk, one point before its edge, on it and one after.
    @Test(arguments: [10, TrackChunks.size - 1, TrackChunks.size, TrackChunks.size + 1])
    func aNewSegmentIsNotJoinedToTheOldOne(count: Int) throws {
        var chunks = chunks(count)
        chunks.startNewSegment()
        chunks.startNewSegment()
        chunks.append(points(5_000..<5_010))

        let end = pairs(points(count - 1..<count)), start = pairs(points(5_000..<5_001))
        let drawn = try (0..<chunks.count).flatMap { try runs(chunks, $0) }
        try #require(!drawn.isEmpty)
        #expect(drawn.allSatisfy { !($0.contains(end[0]) && $0.contains(start[0])) })
        #expect(drawn.last?.last == pairs(points(5_009..<5_010)).first)
        #expect(chunks.segments.map(pairs) == [pairs(points(0..<count)), pairs(points(5_000..<5_010))])
    }

    @Test func aNewSegmentWithoutPointsChangesNothing() {
        var chunks = TrackChunks()
        chunks.startNewSegment()
        #expect(chunks.count == 0 && chunks.takeChanged().isEmpty && chunks.segments.isEmpty)
        chunks.append(points(0..<3))
        _ = chunks.takeChanged()
        let before = chunks.count
        chunks.startNewSegment()
        #expect(before == 1 && chunks.count == before && chunks.takeChanged().isEmpty)
    }

    @Test func badCoordinatesAreDropped() throws {
        var chunks = TrackChunks()
        let good = points(0..<3)
        chunks.append([
            good[0], CLLocationCoordinate2D(latitude: .nan, longitude: 12), good[1],
            CLLocationCoordinate2D(latitude: 46, longitude: .infinity), CLLocationCoordinate2D(latitude: 91, longitude: 12),
            CLLocationCoordinate2D(latitude: 46, longitude: -180.1), good[2],
        ])
        try #require(chunks.count == 1)
        #expect(chunks.pointCount == 3)
        #expect(try runs(chunks, 0) == [pairs(good)])
        _ = chunks.takeChanged()

        chunks.append([CLLocationCoordinate2D(latitude: .nan, longitude: .nan)])

        #expect(chunks.takeChanged().isEmpty)
    }

    @Test func onePointAloneDrawsNothing() throws {
        var chunks = chunks(1)
        try #require(chunks.count == 1)
        #expect(try runs(chunks, 0).isEmpty)
        chunks.startNewSegment()
        chunks.append(points(5..<7))
        #expect(try runs(chunks, 0) == [pairs(points(5..<7))], "the lone point stays out, the run beside it draws")
        #expect(chunks.segments.map(\.count) == [1, 2])
    }

    /// Numbers Swift writes with an exponent or a sign are still JSON, and come back exact.
    @Test func smallAndNegativeCoordinatesComeBackExact() throws {
        var chunks = TrackChunks()
        let odd = [(0.00001, -0.0000001), (-0.0, 0.000000001), (-89.123_456_789_012_3, -179.999_999_999_999_9), (90, 180)]
            .map { CLLocationCoordinate2D(latitude: $0.0, longitude: $0.1) }
        chunks.append(odd)
        try #require(chunks.count == 1)
        #expect(try runs(chunks, 0) == [pairs(odd)])
    }

    /// Runs shorter and longer than a chunk come back as they went in, whatever chunks they fell into.
    @Test func theSegmentsAreTheRunsAppended() {
        var chunks = TrackChunks()
        let runs = [points(0..<700), points(1_000..<1_700), points(3_000..<6_000), points(7_000..<7_002)]
        for run in runs {
            chunks.startNewSegment()
            chunks.append(run)
        }
        #expect(chunks.segments.map(pairs) == runs.map(pairs))
        #expect(chunks.pointCount == runs.map(\.count).reduce(0, +))
    }
}
