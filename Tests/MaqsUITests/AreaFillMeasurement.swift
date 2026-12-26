#if canImport(MapLibre)
import CoreLocation
import Foundation
import MapLibre
import MaqsTestSupport
import SwiftUI
import Testing

@testable import MaqsCore
@testable import MaqsUI

extension SharedGatewaySuite {
    /// Prints what it costs to fill as many areas as Switzerland has municipalities, with as many points (2,130 and
    /// 211,000, `outline(of:)`'s simplified outlines), and then to change the colour of a few. The target, drawn within
    /// 2 s on the simulator, is not asserted, because a loaded machine would make it flaky.
    @MainActor @Suite(.timeLimit(.minutes(5))) struct AreaFillMeasurement {
        @Test("filling a country's municipalities is measured")
        func fill() async throws {
            GatewayState.shared.resetForTesting()
            let server = StubServer()
            let directory = try TemporaryDirectory()
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let seams = MapSeams(gatewaySession: server.configuration, connectivity: { AsyncStream { $0.yield(.online) } })
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams)
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2), zoomLevel: 7, animated: false)
            try await host.waitUntilDrawn()

            /// The outline of the area in a grid's `column` and `row`: a circle of 99 corners, closed.
            func outline(_ column: Int, _ row: Int) -> [CLLocationCoordinate2D] {
                (0...99).map { corner in
                    let angle = Double(corner % 99) / 99 * 2 * .pi
                    return CLLocationCoordinate2D(latitude: 45.8 + Double(row) * 0.05 + 0.024 * sin(angle),
                                                  longitude: 6 + Double(column) * 0.08 + 0.038 * cos(angle))
                }
            }
            let palette: [Color] = [.red, .orange, .yellow, .green, .blue]
            var areas = (0..<2130).map { index in
                MapArea(id: String(index), polygons: [[outline(index % 55, index / 55)]], color: palette[index % 5])
            }
            func measure(_ what: String) async throws {
                let clock = ContinuousClock()
                let start = clock.now
                var set = Duration.zero
                try await host.redraw {
                    map.areas = areas
                    set = clock.now - start
                } until: {
                    // One area in the middle of the view; the tiles get all of them at once.
                    let source = host.mapView.style?.source(withIdentifier: "maqs-areas") as? MLNShapeSource
                    return source?.features(matching: NSPredicate(format: "maqs_id == 'area:1127'")).isEmpty == false
                }
                print("\(what): \(set) on the main actor, drawn after \(clock.now - start)")
            }
            try await measure("2,130 areas")
            for index in 0..<5 {
                areas[index] = MapArea(id: areas[index].id, polygons: areas[index].polygons, color: .purple)
            }
            try await measure("the colour of five of them")
            let clock = ContinuousClock()
            let first = areas[0].polygons[0][0]
            let west = CLLocationCoordinate2D(latitude: 45.8, longitude: first[0].longitude - 0.01)
            let outlines = host.coordinator.areaLayer?.outlines ?? []
            let start = clock.now
            let touched = AreaFeatures.top(outlines, at: west)
            print("areas: a tap looked up in \(clock.now - start)")
            #expect(touched == "0")
            #expect(host.mapView.visibleFeatures(in: host.mapView.bounds, styleLayerIdentifiers: ["maqs-areas"]).count > 1000)
        }
    }
}
#endif
