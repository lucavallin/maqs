#if canImport(MapLibre)
import CoreLocation
import Foundation
import MapLibre
import MaqsTestSupport
import Testing

@testable import MaqsCore
@testable import MaqsUI

extension SharedGatewaySuite {
    /// Prints what one more point costs the main thread while a map shows the track, for ADR 0038: the time inside
    /// `append`, which is what its `track append` signpost interval covers. The target, a median under 2 ms at 100 and at
    /// 30,000 points on a phone, is not asserted, because a loaded machine would make it flaky.
    @MainActor @Suite(.timeLimit(.minutes(5))) struct TrackAppendMeasurement {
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
            /// Whether the tiles hold the track's point `index`, its last: a corner of the last chunk's line.
            func isDrawn(_ index: Int) -> Bool {
                let place = point(index)
                func number(_ source: MLNSource) -> Int { Int(source.identifier.split(separator: "-").last ?? "") ?? -1 }
                let chunks = (host.mapView.style?.sources ?? []).filter { $0.identifier.hasPrefix("maqs-track-") }
                let last = chunks.max { number($0) < number($1) } as? MLNShapeSource
                let lines = (last?.features(matching: nil) ?? []).flatMap { feature in
                    (feature as? MLNMultiPolyline)?.polylines ?? [feature as? MLNPolyline].compactMap(\.self)
                }
                // A tile rounds to a hundred-thousandth of a degree here; the next point is ten times as far.
                return lines.contains { line in
                    UnsafeBufferPointer(start: line.coordinates, count: Int(line.pointCount)).contains {
                        abs($0.latitude - place.latitude) < 4e-5 && abs($0.longitude - place.longitude) < 4e-5
                    }
                }
            }
            // Early in a track and late, each time with the last chunk far from full and then nearly full.
            for start in [100, 920, 30_000, 30_580] {
                let track = MapTrack(id: "t", segments: [(0..<start).map(point)])
                let clock = ContinuousClock()
                let shown = clock.measure { map.tracks = [track] }
                try await host.redraw {} until: { isDrawn(start - 1) }
                var samples: [Duration] = []
                for index in start..<start + 5 {
                    samples.append(clock.measure { track.append([point(index)]) })
                    // The map draws between two points, as it does between two fixes. Each wait takes about 0.3 s, so the
                    // samples are few; ADR 0038's numbers come from 100 of them.
                    try await host.redraw {} until: { isDrawn(index) }
                }
                samples.sort()
                print("track append at \(start) points: median \(samples[2]), max \(samples[4]); "
                    + "whole track shown in \(shown)")
                #expect(track.pointCount == start + 5)
            }
        }
    }
}
#endif
