#if canImport(MapLibre)
import CoreLocation
import MapLibre
import MaqsTestSupport
import SwiftUI
import Synchronization
import Testing
import UIKit

@testable import MaqsCore
@testable import MaqsUI

extension SharedGatewaySuite {
    /// `MarkerTile` works out for itself which tiles MapLibre cuts for a view. Here MapLibre says which it cut, so a version
    /// that chooses others fails these tests.
    @MainActor @Suite(.timeLimit(.minutes(1))) struct MapMarkerTilesTests {
        /// Notes the tiles MapLibre cuts.
        private final class TileWatcher: MapDelegateProxy, @unchecked Sendable {
            private let tiles = Mutex<Set<String>>([])

            var cut: Set<String> { tiles.withLock { $0 } }

            /// MapLibre does not say on which thread this comes.
            @objc(mapView:tileDidTriggerAction:x:y:z:wrap:overscaledZ:sourceID:)
            func mapView(_ mapView: MLNMapView, tileDidTriggerAction operation: MLNTileOperation, x: Int, y: Int, z: Int,
                         wrap: Int, overscaledZ: Int, sourceID: String) {
                guard sourceID == "maqs-markers", operation == .startParse else { return }
                tiles.withLock { _ = $0.insert("\(overscaledZ)/\(x)/\(y)") }
            }
        }

        struct Look: Sendable, CustomTestStringConvertible {
            var zoom: Double
            var pitch: CGFloat = 0
            var heading: Double = 0

            var testDescription: String { "zoom \(zoom), pitch \(pitch), heading \(heading)" }
        }

        private let server = StubServer()
        private let directory: TemporaryDirectory

        init() throws {
            directory = try TemporaryDirectory()
            GatewayState.shared.resetForTesting()
            NetworkTripwire.reset()
        }

        private func show(_ prepare: (MaqsMap) -> Void = { _ in }) async throws -> (host: MapHost, map: MaqsMap) {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: MapSeams(
                gatewaySession: server.configuration, connectivity: { AsyncStream { $0.yield(.online) } },
                gatewayReadInterval: .milliseconds(20)))
            prepare(map)
            return (try await MapHost.show(map), map)
        }

        private func camera(_ host: MapHost, at center: CLLocationCoordinate2D, _ look: Look) -> MLNMapCamera {
            let altitude = MLNAltitudeForZoomLevel(look.zoom, look.pitch, center.latitude, host.mapView.frame.size)
            return MLNMapCamera(lookingAtCenter: center, altitude: altitude, pitch: look.pitch, heading: look.heading)
        }

        /// Runs `change` and waits until the map has drawn it.
        private func redraw(_ host: MapHost, _ change: () -> Void) async throws {
            let coordinator = host.coordinator
            let idles = coordinator.idlesSinceStyleLoad
            change()
            host.mapView.triggerRepaint()
            try await waitUntil { coordinator.idlesSinceStyleLoad > idles }
        }

        private func marker(_ id: String, at coordinate: CLLocationCoordinate2D) -> MapMarker {
            MapMarker(id: id, coordinate: coordinate)
        }

        /// New markers have MapLibre cut every tile of the view again.
        @Test(arguments: [
            Look(zoom: 13), Look(zoom: 13.4), Look(zoom: 13.7, heading: 30), Look(zoom: 13.4, pitch: 45, heading: 120),
            Look(zoom: 13.7, pitch: 60, heading: 20), Look(zoom: 3.5), Look(zoom: 19.4, heading: 30),
        ])
        func theTilesWorkedOutAreThoseMapLibreCuts(_ view: Look) async throws {
            let center = TestRegion.center
            let (host, map) = try await show()
            defer { host.close() }
            host.mapView.setCamera(camera(host, at: center, view), animated: false)
            try await host.waitUntilDrawn()
            for _ in 1...2 { try await redraw(host) {} }
            try #require(abs(host.mapView.zoomLevel - view.zoom) < 0.01 && abs(map.camera.pitch - view.pitch) < 0.01)
            let watcher = TileWatcher(host.coordinator)
            host.mapView.delegate = watcher
            defer { host.mapView.delegate = host.coordinator }

            try await redraw(host) { map.markers = [marker("a", at: center)] }

            let expected = try #require(host.coordinator.tilesCovered)
            #expect(Set(expected.map { "\($0.zoom)/\($0.x)/\($0.y)" }) == watcher.cut)
        }

        /// Two markers beside each other, 5 points to either side of `center` at `zoom`.
        private func pair(at center: CLLocationCoordinate2D, zoom: Double) -> [MapMarker] {
            let offset = 5 * 360 / pow(2, zoom) / 512
            return [("a", -offset), ("b", offset)].map { id, offset in
                marker(id, at: CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude + offset))
            }
        }

        /// Runs `move`, after which the view's tiles are not known: one repair, whose frame ends in an idle, and no other.
        /// A move `takingTime` may end with one of its own, for the tiles it came past.
        private func expectOneRepair(_ host: MapHost, takingTime: Bool = false, after move: () -> Void) async throws {
            let coordinator = host.coordinator
            for _ in 1...3 { try await redraw(host) {} }
            let (idles, repairs) = (coordinator.idlesSinceStyleLoad, coordinator.markerOrderRepairs)

            try await redraw(host, move)
            for _ in 1...5 { try await redraw(host) {} }

            #expect(coordinator.tilesCovered == nil)
            let made = coordinator.markerOrderRepairs - repairs
            #expect(made == 1 || takingTime && made == 2, "\(made) repairs")
            // The move's, the repairs' and the five asked for here.
            #expect(coordinator.idlesSinceStyleLoad - idles <= 6 + made)
        }

        /// Far out the tiles are not worked out, so any move may have brought one.
        @Test func farOutOneRepairFollowsAMove() async throws {
            let center = CLLocationCoordinate2D(latitude: TestRegion.center.latitude, longitude: 0)
            let (host, _) = try await show { $0.markers = pair(at: center, zoom: 2.5) }
            defer { host.close() }
            host.mapView.setCamera(camera(host, at: center, Look(zoom: 2.5)), animated: false)
            try await host.waitUntilDrawn()

            try await expectOneRepair(host) {
                host.mapView.setCenter(CLLocationCoordinate2D(latitude: center.latitude, longitude: 1), animated: false)
            }
        }

        /// With the camera's middle low in the view MapLibre tilts the map less than asked, which keeps the horizon out of
        /// sight, but not in a flight (`Transform::flyTo`).
        @Test func aViewUpToTheHorizonIsFollowedByOneRepair() async throws {
            let center = TestRegion.center
            let (host, map) = try await show { map in
                map.markers = pair(at: center, zoom: 13)
                map.contentInsets = EdgeInsets(top: 444, leading: 0, bottom: 0, trailing: 0)
            }
            defer { host.close() }
            host.mapView.setCenter(center, zoomLevel: 13, animated: false)
            try await host.waitUntilDrawn()
            try #require(host.coordinator.tilesCovered != nil)

            try await expectOneRepair(host, takingTime: true) {
                host.mapView.fly(to: camera(host, at: center, Look(zoom: 13, pitch: 60)), withDuration: 0.2)
            }
            #expect(map.camera.pitch > 55, "pitch \(map.camera.pitch)")
        }
    }
}
#endif
