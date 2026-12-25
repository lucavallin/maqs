#if canImport(MapLibre)
import CoreLocation
import MapLibre
import Observation
import Testing
import UIKit

@testable import MaqsCore
@testable import MaqsUI

extension SharedGatewaySuite.MapCameraTests {
    // MARK: Flying to the location only once

    /// Every change of the mode a map reports. A change is counted as it happens, so one there and back shows too.
    @MainActor private final class ModeChanges {
        private(set) var count = 0
        private let map: MaqsMap

        init(_ map: MaqsMap) {
            self.map = map
            observe()
        }

        private func observe() {
            withObservationTracking {
                _ = map.followMode
            } onChange: { [weak self] in
                // The map changes its mode on the main actor.
                MainActor.assumeIsolated {
                    self?.count += 1
                    self?.observe()
                }
            }
        }
    }

    /// Hands the map a fix 100 m north of `start`, less than a point at zoom 9, and one 480 m farther. MapLibre flies with a
    /// fix a point or more away.
    private func ride(_ map: MaqsMap, _ host: MapHost, from start: CLLocationCoordinate2D) async throws {
        for north in [0.0009, 0.0052] {
            map.provide(location(offset(start, lat: north), course: 0))
            try await waitForIdle(host)
        }
        let end = offset(start, lat: 0.0052)
        #expect(near(map.camera.center, end), "centre \(map.camera.center), not \(end)")
    }

    /// A map that follows in `mode` at zoom 9, at the location.
    private func followingMap(_ mode: FollowMode) async throws -> (MaqsMap, MapHost, CLLocationCoordinate2D) {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        try await followFromAFirstFix(map, host, mode: mode)
        map.zoom(by: 9 - host.mapView.zoomLevel)
        try await waitForIdle(host)
        try #require(abs(map.camera.zoom - 9) < 0.01 && map.followMode == mode)
        return (map, host, offset(TestRegion.center, lat: -0.004))
    }

    /// Two fingers that turn the map by about 29 degrees; `meanwhile` runs before they let go.
    private func turn(_ host: MapHost, meanwhile: () async throws -> Void = {}) async throws {
        let mapView = host.mapView, handler = Selector(("handleRotateGesture:"))
        try #require(mapView.responds(to: handler), "MapLibre names its handler otherwise now")
        let turn = PlayedTurn()
        for (state, angle) in [(UIGestureRecognizer.State.began, 0.0), (.changed, 0.25), (.changed, 0.5)] {
            turn.played = (state, angle)
            mapView.perform(handler, with: turn)
        }
        try await meanwhile()
        turn.played = (.ended, 0.5)
        mapView.perform(handler, with: turn)
    }

    /// A pinch that turns the map has MapLibre follow the position.
    @Test(arguments: [FollowMode.heading, .course], [false, true])
    func turningTheMapWithAPinchKeepsTheZoom(mode: FollowMode, followsAgain: Bool) async throws {
        let (map, host, start) = try await followingMap(mode)
        defer { host.close() }
        let changes = ModeChanges(map)

        try await turn(host)
        #expect(map.followMode == .position)
        if followsAgain {
            map.follow(mode)
            #expect(map.followMode == mode)
        }
        try await ride(map, host, from: start)

        #expect(abs(map.camera.zoom - 9) < 0.01, "zoom \(map.camera.zoom)")
        #expect(changes.count == (followsAgain ? 2 : 1), "it reported another mode in between")
    }

    /// The fingers hold the map while the location moves on: MapLibre would fly there before they let go.
    @Test func aFixDuringTheTurnKeepsTheZoom() async throws {
        let (map, host, start) = try await followingMap(.heading)
        defer { host.close() }
        let fix = offset(start, lat: 0.0052), mapView = host.mapView

        try await turn(host) {
            map.provide(location(fix))
            while !near(mapView.centerCoordinate, fix) {
                try Task.checkCancellation()
                await Task.yield()
            }
        }

        try await waitForIdle(host)
        #expect(abs(map.camera.zoom - 9) < 0.01, "zoom \(map.camera.zoom)")
        #expect(abs(abs(signed(map.camera.heading)) - 0.5 * 180 / .pi) < 0.1, "heading \(map.camera.heading)")
        #expect(map.followMode == .position)
    }

    @Test(arguments: [(FollowMode.position, FollowMode.course), (.position, .heading), (.course, .position), (.heading, .course)])
    func anotherModeKeepsTheZoom(from mode: FollowMode, to other: FollowMode) async throws {
        let (map, host, start) = try await followingMap(mode)
        defer { host.close() }
        let changes = ModeChanges(map)

        map.follow(other)
        try await ride(map, host, from: start)

        #expect(abs(map.camera.zoom - 9) < 0.01, "zoom \(map.camera.zoom)")
        #expect(map.followMode == other)
        #expect(changes.count == 1)
    }

    @Test func northUpWhileFollowingKeepsTheZoom() async throws {
        let (map, host, start) = try await followingMap(.heading)
        defer { host.close() }

        map.resetNorth()
        try await ride(map, host, from: start)

        #expect(abs(map.camera.zoom - 9) < 0.01, "zoom \(map.camera.zoom)")
        #expect(map.followMode == .position)
    }

    /// Also when the map followed before and was let go, and when another mode is chosen before the first fix.
    @Test(arguments: [FollowMode.position, .heading, .course])
    func aFirstFollowStillFlies(mode: FollowMode) async throws {
        let (map, host, start) = try await followingMap(mode)
        defer { host.close() }
        map.follow(.none)
        map.follow(mode)
        try await ride(map, host, from: start)
        #expect(abs(map.camera.zoom - 14) < 0.01, "zoom \(map.camera.zoom) after letting go")

        let (other, second) = try await shownMap { $0.userLocation = .provided }
        defer { second.close() }
        second.mapView.setZoomLevel(9, animated: false)
        other.follow(mode == .position ? .heading : .position)
        other.follow(mode)
        try await ride(other, second, from: start)
        #expect(abs(other.camera.zoom - 14) < 0.01, "zoom \(other.camera.zoom) before a fix")
    }
}

/// A turn a test plays, step by step.
private final class PlayedTurn: UIRotationGestureRecognizer {
    var played: (state: UIGestureRecognizer.State, rotation: CGFloat) = (.possible, 0)

    override var state: UIGestureRecognizer.State {
        get { played.state }
        set {}
    }
    override var rotation: CGFloat {
        get { played.rotation }
        set {}
    }
    override var velocity: CGFloat { 0 }
    override func location(in view: UIView?) -> CGPoint { CGPoint(x: 195, y: 300) }
}
#endif
