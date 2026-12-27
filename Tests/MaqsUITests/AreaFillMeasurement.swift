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
    /// 211,000, `outline(of:)`'s simplified outlines), and then to change the look of a few: how long the main actor is
    /// taken, and how long it is until the screen shows it. Nothing of that is asserted, because a loaded machine would make
    /// it flaky.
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
            let pixels = try MapPixels(host.mapView)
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
            /// An area in the middle of the view, and the places on it that show its fill and its edge.
            let seen = 1127
            let middle = CLLocationCoordinate2D(latitude: 46.8, longitude: 8.16)
            let border = CLLocationCoordinate2D(latitude: 46.8, longitude: 8.198)
            /// Sets `areas` and waits until the pixel at `place` is another, for each of `changes` in turn.
            func measure(_ what: String, at place: CLLocationCoordinate2D, _ changes: [() -> Void]) async throws {
                let clock = ContinuousClock()
                for change in changes {
                    let point = host.mapView.convert(place, toPointTo: host.mapView)
                    try await host.redraw({}, until: { true })
                    let before = try pixels.read().color(at: point)
                    change()
                    let start = clock.now
                    map.areas = areas
                    let set = clock.now - start
                    var frames = 0
                    repeat {
                        let drawn = pixels.frames
                        host.mapView.triggerRepaint()
                        try await waitUntil { pixels.frames > drawn }
                        frames += 1
                    } while try pixels.read().color(at: point) == before
                    print("areas: \(what): \(set) on the main actor, on the screen after \(clock.now - start), \(frames) frames")
                }
            }
            func color(_ colors: [Color]) -> [() -> Void] {
                colors.map { color in { areas[seen] = MapArea(id: areas[seen].id, polygons: areas[seen].polygons, color: color) } }
            }
            try await measure("2,130 areas", at: middle, [{}])
            try await measure("the colour of one", at: middle, color([.purple, .black, .white, .purple, .black]))

            func edge(_ edges: [(color: Color, width: Double)], of all: Bool = false) -> [() -> Void] {
                edges.map { edge in
                    {
                        for index in all ? Array(areas.indices) : [seen] {
                            areas[index] = MapArea(id: areas[index].id, polygons: areas[index].polygons, color: areas[index].color,
                                                   opacity: 0.35, edge: MapArea.Edge(color: edge.color, width: edge.width))
                        }
                    }
                }
            }
            try await measure("an edge for each", at: border, edge([(.black, 1)], of: true))
            try await measure("the edge of one in another colour", at: border, edge([(.white, 1), (.red, 1), (.white, 1), (.red, 1)]))
            try await measure("the edge of one in another width", at: border, edge([(.red, 0.25), (.red, 1), (.red, 0.25), (.red, 1)]))
            areas = areas.map { MapArea(id: $0.id, polygons: [$0.polygons[0]] + [[outline(60, 60)]], color: $0.color,
                                        opacity: 1, edge: $0.edge) }
            try await measure("2,130 other outlines with edges", at: middle, [{}])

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
