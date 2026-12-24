import CoreLocation
import Foundation
import Testing

@testable import MaqsUI

/// The track itself; what a map draws of it is `MapTrackDrawingTests`.
@MainActor @Suite struct MapTrackTests {
    /// Stands in for a map: the chunks each change named.
    private final class Observer: MapTrackObserver {
        var changes: [IndexSet] = []
        func trackDidChange(_ track: MapTrack, chunks: IndexSet) { changes.append(chunks) }
    }

    private func points(_ range: Range<Int>) -> [CLLocationCoordinate2D] {
        range.map { CLLocationCoordinate2D(latitude: 46 + Double($0) * 0.00001, longitude: 12.25) }
    }

    @Test func pointsGoOnFromTheLastSegmentItWasMadeWith() {
        let track = MapTrack(id: "t", segments: [points(0..<3), points(10..<12)])
        track.append(points(12..<13))
        track.startNewSegment()
        track.append(points(20..<22) + [CLLocationCoordinate2D(latitude: .nan, longitude: 0)])

        #expect(track.pointCount == 8)
        #expect(track.segments.map { $0.map(\.latitude) }
            == [points(0..<3), points(10..<13), points(20..<22)].map { $0.map(\.latitude) })
    }

    @Test func aTrackWithoutPointsHasNoSegments() {
        let track = MapTrack(id: "t")
        track.append([])
        #expect(track.pointCount == 0 && track.segments.isEmpty)
    }

    @Test func theWidthIsKeptAsALinesIs() {
        #expect(MapTrack(id: "t").width == nil)
        #expect(MapTrack(id: "t", width: 0).width == 1)
        #expect(MapTrack(id: "t", width: 50).width == 20)
        #expect(MapTrack(id: "t", width: .nan).width == nil)
    }

    @Test func eachMapHearsOnceOfTheChunksThatChanged() {
        let track = MapTrack(id: "t", segments: [points(0..<3_000)])
        let first = Observer(), second = Observer()
        track.addObserver(first)
        track.addObserver(first)
        track.addObserver(second)

        track.append(points(3_000..<3_001))
        track.startNewSegment()
        track.append([])
        track.removeObserver(first)
        track.append(points(3_001..<3_002))

        #expect(first.changes == [[2]])
        #expect(second.changes == [[2], [2]])
    }

    @Test func aTrackDoesNotKeepAMapAliveAndOthersGoOn() {
        let track = MapTrack(id: "t")
        let stays = Observer()
        weak var gone: Observer?
        do {
            let goes = Observer()
            gone = goes
            track.addObserver(goes)
            track.addObserver(stays)
        }
        #expect(gone == nil)
        track.append(points(0..<2))
        #expect(stays.changes == [[0]])
    }
}
