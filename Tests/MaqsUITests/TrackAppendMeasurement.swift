#if canImport(MapLibre)
import CoreLocation
import Foundation
import MaqsTestSupport
import Testing

@testable import MaqsCore
@testable import MaqsUI

extension SharedGatewaySuite {
    /// Prints what one more point costs the main thread while a map shows the track, for ADR 0038: the time inside
    /// `append`, which is what its `track append` signpost interval covers. The target, a median under 2 ms at 100 and at
    /// 30,000 points on a phone, is not asserted, because a loaded machine would make it flaky.
    @MainActor @Suite(.timeLimit(.minutes(2))) struct TrackAppendMeasurement {
        @Test("an append to a track is measured")
        func append() async throws {
            GatewayState.shared.resetForTesting()
            let server = StubServer()
            let directory = try TemporaryDirectory()
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let seams = MapSeams(gatewaySession: server.configuration, connectivity: { AsyncStream { $0.yield(.online) } })
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams)
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(TestRegion.center, zoomLevel: 12, animated: false)
            try await host.waitUntilDrawn()

            func point(_ index: Int) -> CLLocationCoordinate2D {
                let angle = Double(index) / 200
                return CLLocationCoordinate2D(latitude: TestRegion.center.latitude + sin(angle) * 0.02,
                                              longitude: TestRegion.center.longitude + cos(angle * 1.01) * 0.02)
            }
            func waitForNextIdle() async throws {
                let coordinator = host.coordinator
                let idles = coordinator.idlesSinceStyleLoad
                host.mapView.triggerRepaint()
                try await waitUntil { coordinator.idlesSinceStyleLoad > idles }
            }
            // Early in a track and late, each time with the last chunk far from full and then nearly full.
            for start in [100, 920, 30_000, 30_580] {
                let track = MapTrack(id: "t", segments: [(0..<start).map(point)])
                let clock = ContinuousClock()
                let shown = clock.measure { map.tracks = [track] }
                try await waitForNextIdle()
                var samples: [Duration] = []
                for index in start..<start + 20 {
                    samples.append(clock.measure { track.append([point(index)]) })
                    // The map draws between two points, as it does between two fixes. Each wait takes about 0.3 s, so the
                    // samples are few; ADR 0038's numbers come from 100 of them.
                    try await waitForNextIdle()
                }
                samples.sort()
                print("track append at \(start) points: median \(samples[10]), max \(samples[19]); "
                    + "whole track shown in \(shown)")
                #expect(track.pointCount == start + 20)
            }
        }
    }
}
#endif
