#if canImport(MapLibre)
import CoreLocation
import MapLibre
import MaqsTestSupport
import Testing
import UIKit

@testable import MaqsCore
@testable import MaqsUI

/// Where the moving marker is on the screen, as the app hears it.
extension SharedGatewaySuite.MapMovingMarkerTests {
    /// What the app heard, and after how many frames.
    private final class Heard {
        var points: [CGPoint?] = []
        var frames: [Int] = []
    }

    /// Whether `point` is `right` and `up` points from the middle of the map view, where the map's centre is drawn. The view
    /// is smaller than its window: SwiftUI keeps it out of the safe area.
    private func isAt(_ point: CGPoint??, in host: MapHost, right: Double = 0, up: Double = 0) -> Bool {
        guard let point = point ?? nil else { return false }
        let bounds = host.mapView.bounds
        return abs(point.x - bounds.midX - right) < 0.5 && abs(point.y - bounds.midY + up) < 0.5
    }

    @Test func theAppHearsWhereItIsAsItOrTheMapMoves() async throws {
        let image = square(.blue)
        let heard = Heard()
        let (host, map, pixels) = try await show { map in
            map.movingMarker = marker("position", image, at: center)
            map.onMovingMarkerPoint = { heard.points.append($0) }
        }
        defer { host.close() }
        try await nextFrame(host, pixels)
        #expect(isAt(heard.points.last, in: host), "\(heard.points)")

        map.movingMarker = marker("position", image, at: place(right: 50, up: 100))
        try await nextFrame(host, pixels)
        #expect(isAt(heard.points.last, in: host, right: 50, up: 100), "\(heard.points)")

        host.mapView.setCenter(place(right: 50), zoomLevel: 13, animated: false)
        try await nextFrame(host, pixels)
        #expect(isAt(heard.points.last, in: host, up: 100), "\(heard.points)")

        // Frames in which nothing moved say nothing.
        let count = heard.points.count
        for _ in 1...3 { try await nextFrame(host, pixels) }
        #expect(heard.points.count == count)
    }

    @Test func offTheScreenAndGoneItIsNowhere() async throws {
        let image = square(.blue)
        let heard = Heard()
        let (host, map, pixels) = try await show { map in
            map.movingMarker = marker("position", image, at: center)
            map.onMovingMarkerPoint = { heard.points.append($0) }
        }
        defer { host.close() }
        try await nextFrame(host, pixels)
        try #require(heard.points.last.map { $0 != nil } == true)

        map.movingMarker = marker("position", image, at: place(right: 300))
        try await nextFrame(host, pixels)
        #expect(heard.points.last == .some(nil))
        map.movingMarker = marker("position", image, at: center)
        try await nextFrame(host, pixels)
        #expect(isAt(heard.points.last, in: host))
        map.movingMarker = nil
        try await nextFrame(host, pixels)
        #expect(heard.points.last == .some(nil))
        let count = heard.points.count
        try await nextFrame(host, pixels)
        #expect(heard.points.count == count)
    }

    /// A screen that comes back makes a new view of the map it kept, and has forgotten where its bubble was. The camera and
    /// the marker are where they were. A marker that went in between is gone for an app that remembers the bubble.
    @Test func aNewViewTellsThePointAgain() async throws {
        let image = square(.blue)
        let heard = Heard()
        let (first, map, pixels) = try await show { map in
            map.movingMarker = marker("position", image, at: center)
            map.onMovingMarkerPoint = { heard.points.append($0) }
        }
        try await nextFrame(first, pixels)
        try #require(isAt(heard.points.last, in: first))
        first.close()
        heard.points = []

        let second = try await MapHost.show(map)
        try await second.waitUntilDrawn()
        #expect(isAt(heard.points.last, in: second), "\(heard.points)")
        second.close()
        map.movingMarker = nil
        heard.points = []

        let third = try await MapHost.show(map)
        defer { third.close() }
        try await third.waitUntilDrawn()
        #expect(heard.points == [nil])
    }

    /// On a map tilted to 60 degrees a place far behind the camera has a point through the back of the lens.
    @Test func behindTheCameraItIsNowhere() async throws {
        let image = square(.blue)
        let heard = Heard()
        let (host, map, pixels) = try await show { map in
            map.movingMarker = marker("position", image, at: center)
            map.onMovingMarkerPoint = { heard.points.append($0) }
        }
        defer { host.close() }
        let camera = host.mapView.camera
        host.mapView.setCamera(MLNMapCamera(lookingAtCenter: center, acrossDistance: camera.viewingDistance, pitch: 60,
                                            heading: 0), animated: false)
        try await nextFrame(host, pixels)
        #expect(isAt(heard.points.last, in: host), "\(heard.points)")

        for up in [-1000.0, -2000, -5000, -20000, -100_000] {
            map.movingMarker = marker("position", image, at: place(up: up))
            try await nextFrame(host, pixels)
            #expect(heard.points.last == .some(nil), "\(up) points south")
        }
    }

    /// However often the marker is moved, a frame is what the app hears of.
    @Test func theAppHearsItOnceAFrame() async throws {
        let image = square(.blue)
        let heard = Heard()
        let (host, map, pixels) = try await show { $0.movingMarker = marker("position", image, at: center) }
        defer { host.close() }
        map.onMovingMarkerPoint = { heard.points.append($0); heard.frames.append(pixels.frames) }
        for step in 1...30 {
            for part in 0..<5 {
                map.movingMarker = marker("position", image, at: place(right: Double(step) + Double(part) / 5))
            }
            try await nextFrame(host, pixels)
        }
        #expect(heard.points.count > 20)
        #expect(Set(heard.frames).count == heard.frames.count, "\(heard.frames)")
    }

    /// A handler set on a still map hears the point without a move, and without a handler the map works out none.
    @Test func onlyAnAppThatAsksIsTold() async throws {
        let (host, map, pixels) = try await show { $0.movingMarker = marker("position", square(.blue), at: center) }
        defer { host.close() }
        try await nextFrame(host, pixels)
        #expect(map.movingMarkerPoint.value == nil)

        let heard = Heard()
        map.onMovingMarkerPoint = { heard.points.append($0) }
        try await waitUntil { pixels.frames > 0 && map.movingMarkerPoint.value != nil }
        #expect(heard.points.count == 1 && isAt(heard.points.last, in: host), "\(heard.points)")
        map.onMovingMarkerPoint = nil
        host.mapView.setCenter(place(right: 50), zoomLevel: 13, animated: false)
        try await nextFrame(host, pixels)
        #expect(heard.points.count == 1)
    }
}
#endif
