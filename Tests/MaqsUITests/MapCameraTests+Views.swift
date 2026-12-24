#if canImport(MapLibre)
import CoreLocation
import SwiftUI
import Testing
import UIKit

@testable import MaqsUI

/// A map whose view goes and comes back as a new one, which is what SwiftUI makes of a map that leaves the screen, and
/// a location that was there before the view.
extension SharedGatewaySuite.MapCameraTests {
    /// The view of `host` leaves the screen; the map stays.
    private func leave(_ host: MapHost) async throws {
        host.removeMap()
        while host.map.coordinator != nil {
            try Task.checkCancellation()
            await Task.yield()
        }
        host.close()
    }

    private func expect(_ camera: MapCamera, is other: MapCamera, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(near(camera.center, other.center), "centre \(camera.center), not \(other.center)",
                sourceLocation: sourceLocation)
        #expect(abs(camera.zoom - other.zoom) < 0.01, "zoom \(camera.zoom), not \(other.zoom)",
                sourceLocation: sourceLocation)
        #expect(abs(signed(camera.heading - other.heading)) < 0.01, "heading \(camera.heading), not \(other.heading)",
                sourceLocation: sourceLocation)
        #expect(abs(camera.pitch - other.pitch) < 0.01, "pitch \(camera.pitch), not \(other.pitch)",
                sourceLocation: sourceLocation)
    }

    /// A shown map moved, turned and tilted, whose view has left the screen, and where it looked then.
    private func movedMapWithoutAView(_ configure: (MaqsMap) -> Void = { _ in }) async throws -> (MaqsMap, MapCamera) {
        let (map, host) = try await shownMap(configure)
        host.mapView.setCenter(offset(TestRegion.center, lat: 0.01, lon: -0.01), zoomLevel: 11.5, animated: false)
        host.mapView.setDirection(60, animated: false)
        map.setPitch(40)
        try await waitForIdle(host)
        let camera = map.camera
        try #require(abs(camera.zoom - 11.5) < 0.01 && abs(camera.pitch - 40) < 0.01)
        try await leave(host)
        return (map, camera)
    }

    // MARK: The camera

    /// The last size, less the phone's safe area at the top, is under the 64 points a side MapLibre counts at least.
    @Test(arguments: [CGSize(width: 390, height: 600), CGSize(width: 250, height: 300), CGSize(width: 60, height: 110)])
    func aMapThatComesBackLooksWhereItDid(size: CGSize) async throws {
        let (map, camera) = try await movedMapWithoutAView {
            $0.contentInsets = EdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 0)
        }

        let host = try await MapHost.show(map, size: size)
        defer { host.close() }
        try #require(!host.mapView.bounds.isEmpty)

        expect(map.camera, is: camera)
        try await host.waitUntilDrawn()
        try await waitForIdle(host)
        expect(map.camera, is: camera)
        #expect(near(host.mapView.centerCoordinate, camera.center))
    }

    @Test func aViewWithoutASizeLeavesTheCamera() async throws {
        let (map, camera) = try await movedMapWithoutAView()

        let host = try await MapHost.show(map, size: .zero)
        defer { host.close() }
        map.contentInsets = EdgeInsets(top: 0, leading: 0, bottom: 100, trailing: 0)
        expect(map.camera, is: camera)
        host.resize(to: CGSize(width: 390, height: 600))

        expect(map.camera, is: camera)
    }

    @Test func aPlaceShownBetweenTwoViewsWins() async throws {
        let (map, _) = try await movedMapWithoutAView()
        let target = offset(TestRegion.center, lat: -0.02, lon: 0.02)

        map.show(target, zoom: 14)
        let host = try await MapHost.show(map)
        defer { host.close() }

        #expect(near(map.camera.center, target), "centre \(map.camera.center)")
        #expect(abs(map.camera.zoom - 14) < 0.01, "zoom \(map.camera.zoom)")
    }

    /// Without a zoom `show` keeps the current one, and that is the last view's.
    @Test func aPlaceShownBetweenTwoViewsWithoutAZoomKeepsTheRest() async throws {
        let (map, camera) = try await movedMapWithoutAView()
        let target = offset(TestRegion.center, lat: -0.02, lon: 0.02)

        map.show(target, zoom: nil)
        let host = try await MapHost.show(map)
        defer { host.close() }

        expect(map.camera, is: MapCamera(center: target, zoom: camera.zoom, heading: camera.heading,
                                         pitch: camera.pitch, visibleBounds: camera.visibleBounds))
    }

    @Test func aPlaceShownWhileTheViewHasNoSizeWaitsForOne() async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }
        let target = offset(TestRegion.center, lat: -0.02, lon: 0.02)
        host.resize(to: .zero)

        map.show(target, zoom: 14)
        host.resize(to: CGSize(width: 390, height: 600))

        #expect(near(map.camera.center, target), "centre \(map.camera.center)")
        #expect(abs(map.camera.zoom - 14) < 0.01, "zoom \(map.camera.zoom)")
    }

    // MARK: Following

    /// MapLibre flies to the location once, and from below zoom 10.5 the flight zooms in. The first view had it.
    @Test(arguments: [FollowMode.position, .heading])
    func aFollowingMapThatComesBackGoesOnAtItsZoom(mode: FollowMode) async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        try await followFromAFirstFix(map, host, mode: mode)
        map.zoom(by: -5)
        try await waitForIdle(host)
        let camera = map.camera
        try await leave(host)
        let next = offset(TestRegion.center, lat: 0.05)

        let again = try await MapHost.show(map)
        defer { again.close() }
        expect(map.camera, is: camera)
        map.provide(location(next))

        try await again.waitUntilDrawn()
        try await waitForIdle(again)
        #expect(near(map.camera.center, next), "centre \(map.camera.center), not \(next)")
        #expect(abs(map.camera.zoom - 8) < 0.01, "zoom \(map.camera.zoom)")
        #expect(map.followMode == mode)
    }

    @Test func aFollowingMapThatComesBackBeforeAFixLooksWhereItDid() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        map.follow(.position)
        let camera = map.camera
        try await leave(host)

        let again = try await MapHost.show(map)
        defer { again.close() }
        try await again.waitUntilDrawn()

        expect(map.camera, is: camera)
        #expect(map.followMode == .position)
    }

    // MARK: A location provided before the view

    @Test func aLocationProvidedBeforeTheViewIsShownAndFollowed() async throws {
        let map = try newMap()
        map.userLocation = .provided
        let fix = location(TestRegion.center)

        map.provide(fix)
        map.provide(location(CLLocationCoordinate2D(latitude: .nan, longitude: 0)))
        let host = try await MapHost.show(map)
        defer { host.close() }

        let shown = try #require(host.mapView.userLocation?.location)
        #expect(near(shown.coordinate, fix.coordinate))
        #expect(shown.timestamp == fix.timestamp)
        map.follow(.position)
        try await host.waitUntilDrawn()
        try await waitForIdle(host)
        #expect(near(map.camera.center, fix.coordinate), "centre \(map.camera.center)")
    }

    @Test func aFollowingMapGoesToTheLocationProvidedBeforeItsView() async throws {
        let map = try newMap()
        map.userLocation = .provided
        map.follow(.position)
        map.provide(location(TestRegion.center))

        let host = try await MapHost.show(map)
        defer { host.close() }

        try await host.waitUntilDrawn()
        try await waitForIdle(host)
        #expect(near(map.camera.center, TestRegion.center), "centre \(map.camera.center)")
        #expect(map.followMode == .position)
    }

    @Test(arguments: [UserLocationMode.hidden, .system])
    func aProvidedLocationIsForgottenWhenTheModeChanges(to mode: UserLocationMode) async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        map.provide(location(TestRegion.center))
        try #require(host.mapView.userLocation?.location != nil)
        try await leave(host)

        map.userLocation = mode
        map.userLocation = .provided
        let again = try await MapHost.show(map)
        defer { again.close() }

        #expect(again.mapView.showsUserLocation)
        #expect(again.mapView.userLocation?.location == nil)
    }
}
#endif
