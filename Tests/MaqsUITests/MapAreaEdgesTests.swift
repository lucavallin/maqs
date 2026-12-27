#if canImport(MapLibre)
import CoreLocation
import MapLibre
import MaqsTestSupport
import SwiftUI
import Testing
import UIKit

@testable import MaqsCore
@testable import MaqsUI

extension SharedGatewaySuite {
    /// The edges of the app's areas, and colours that change, on real MapLibre views whose pixels are read back. The tiles
    /// go to a stub server that answers 404, so nothing but the app's content is there.
    @MainActor @Suite(.timeLimit(.minutes(1))) struct MapAreaEdgesTests {
        private let server = StubServer()
        private let directory: TemporaryDirectory
        private let center = TestRegion.center

        private static let red = Pixels.Color(red: 255, green: 0, blue: 0)
        private static let green = Pixels.Color(red: 0, green: 255, blue: 0)
        private static let blue = Pixels.Color(red: 0, green: 0, blue: 255)

        init() throws {
            directory = try TemporaryDirectory()
            GatewayState.shared.resetForTesting()
            NetworkTripwire.reset()
        }

        /// The coordinate `right` and `up` points from the middle of a map at zoom 14.
        private func place(_ right: Double, _ up: Double = 0) -> CLLocationCoordinate2D {
            let point = 360 / pow(2, 14.0) / 512
            return CLLocationCoordinate2D(latitude: center.latitude + up * point * cos(center.latitude * .pi / 180),
                                          longitude: center.longitude + right * point)
        }

        /// A rectangle by its sides in points from the middle.
        private func ring(_ west: Double, _ east: Double, reach: Double = 200) -> [CLLocationCoordinate2D] {
            [place(west, -reach), place(east, -reach), place(east, reach), place(west, reach), place(west, -reach)]
        }

        /// 200 by 400 points around the middle, so its edge can have 11 points and more.
        private func area(_ color: UIColor, edge: MapArea.Edge? = nil) -> MapArea {
            MapArea(id: "a", polygons: [[ring(-100, 100)]], color: Color(uiColor: color), opacity: 1, edge: edge)
        }

        private func edge(_ color: UIColor, _ width: Double = 8, dash: [Double] = []) -> MapArea.Edge {
            MapArea.Edge(color: Color(uiColor: color), width: width, dash: dash)
        }

        private func show(_ prepare: (MaqsMap) -> Void) async throws -> (host: MapHost, map: MaqsMap, pixels: MapPixels) {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: MapSeams(
                gatewaySession: server.configuration, connectivity: { AsyncStream { $0.yield(.online) } },
                gatewayReadInterval: .milliseconds(20)))
            prepare(map)
            let host = try await MapHost.show(map)
            let pixels = try MapPixels(host.mapView)
            host.mapView.setCenter(center, zoomLevel: 14, animated: false)
            return (host, map, pixels)
        }

        private func color(_ host: MapHost, _ pixels: MapPixels, _ right: Double, _ up: Double = 0) throws -> Pixels.Color {
            try pixels.read().color(at: host.mapView.convert(place(right, up), toPointTo: host.mapView))
        }

        /// Draws frames until the pixel has `wanted`, 300 at most: new tiles come from another thread.
        private func expect(_ wanted: Pixels.Color, _ host: MapHost, _ pixels: MapPixels, _ right: Double, _ up: Double = 0,
                            sourceLocation: SourceLocation = #_sourceLocation) async throws {
            for _ in 0..<300 {
                if pixels.frames > 0, try color(host, pixels, right, up) == wanted { return }
                try await nextFrame(host, pixels)
            }
            #expect(try color(host, pixels, right, up) == wanted, sourceLocation: sourceLocation)
        }

        private func source(_ host: MapHost) throws -> MLNShapeSource {
            try #require(host.mapView.style?.source(withIdentifier: "maqs-areas") as? MLNShapeSource)
        }

        private func edgeLayers(_ host: MapHost) -> [String] {
            (host.mapView.style?.layers ?? []).map(\.identifier).filter { $0.hasPrefix("maqs-areas-edge-") }
        }

        /// Draws frames until the style has `count` layers of edges, 300 at most: one that is no longer needed stays until
        /// the map is idle.
        private func expectEdgeLayers(_ count: Int, _ host: MapHost, _ pixels: MapPixels,
                                      sourceLocation: SourceLocation = #_sourceLocation) async throws {
            for _ in 0..<300 where edgeLayers(host).count != count { try await nextFrame(host, pixels) }
            #expect(edgeLayers(host).count == count, sourceLocation: sourceLocation)
        }

        private func nextFrame(_ host: MapHost, _ pixels: MapPixels) async throws {
            let frames = pixels.frames
            host.mapView.triggerRepaint()
            try await waitUntil { pixels.frames > frames }
        }

        private func tap(_ host: MapHost, _ right: Double, _ up: Double = 0) -> [MapHit] {
            var hits: [MapHit] = []
            host.map.onTap = { hits = $0.hits }
            host.coordinator.tap(at: host.mapView.convert(place(right, up), toPointTo: host.mapView))
            return hits
        }

        // MARK: One change

        /// The fill's and the edge's colour change in the tiles the map has: the source keeps the shape it was given.
        @Test func aNewColourIsDrawnWithTheOutlinesLeftAlone() async throws {
            let (host, map, pixels) = try await show { $0.areas = [area(.red, edge: edge(.blue))] }
            defer { host.close() }
            try await expect(Self.red, host, pixels, 0)
            try await expect(Self.blue, host, pixels, -100)
            let source = try source(host)
            let shape = try #require(source.shape)
            try await host.redraw({}, until: { true })

            map.areas = [area(.green, edge: edge(.red))]
            try await expect(Self.green, host, pixels, 0)
            try await expect(Self.red, host, pixels, -100)
            #expect(source.shape === shape)

            // And back, which the data still says: the state has to say it now.
            map.areas = [area(.red, edge: edge(.blue))]
            try await expect(Self.red, host, pixels, 0)
            try await expect(Self.blue, host, pixels, -100)
            #expect(source.shape === shape)
        }

        /// An edge that comes, grows wide or goes costs a layout and no outlines.
        @Test func anotherEdgeLeavesTheOutlinesAlone() async throws {
            let (host, map, pixels) = try await show { $0.areas = [area(.red)] }
            defer { host.close() }
            try await expect(Self.red, host, pixels, 0)
            try #require(edgeLayers(host).isEmpty)
            let source = try source(host)
            let shape = try #require(source.shape)
            try await host.redraw({}, until: { true })

            map.areas = [area(.red, edge: edge(.blue, 4))]
            try await expect(Self.blue, host, pixels, -100)
            #expect(try color(host, pixels, -96) == Self.red)

            map.areas = [area(.red, edge: edge(.blue, 10))]
            try await expect(Self.blue, host, pixels, -97)
            try await expectEdgeLayers(1, host, pixels)

            map.areas = [area(.red)]
            try await expect(Self.red, host, pixels, -97)
            try await expectEdgeLayers(0, host, pixels)
            #expect(source.shape === shape)
        }

        /// The layer of the wide edge goes only once the thin one is drawn, so no frame is without an edge.
        @Test func anEdgeThatGetsThinnerDoesNotBlink() async throws {
            let (host, map, pixels) = try await show { $0.areas = [area(.red, edge: edge(.blue, 10))] }
            defer { host.close() }
            try await expect(Self.blue, host, pixels, -97)
            for width in [4.0, 10, 4] {
                map.areas = [area(.red, edge: edge(.blue, width))]
                let wanted = width == 4 ? Self.red : Self.blue
                var frames = 0
                while frames < 300, try color(host, pixels, -97) != wanted || edgeLayers(host).count > 1 {
                    try await nextFrame(host, pixels)
                    try #require(try color(host, pixels, -100) == Self.blue, "\(frames) frames after \(width) points")
                    frames += 1
                }
                #expect(try color(host, pixels, -97) == wanted && edgeLayers(host).count == 1)
            }
        }

        /// MapLibre drops a state while it has no source to keep it for, which is until the first frame of a style. The
        /// colours change in the turn in which the style has loaded, so no frame can come first.
        @Test func aColourThatChangesBeforeTheFirstFrameIsDrawn() async throws {
            let (host, map, pixels) = try await show { $0.areas = [area(.red, edge: edge(.blue))] }
            defer { host.close() }
            try await expect(Self.red, host, pixels, 0)
            let own = try #require(host.mapView.delegate)
            let watcher = StyleWatcher(own)
            host.mapView.delegate = watcher
            defer { withExtendedLifetime(watcher) { host.mapView.delegate = own } }
            var hadDrawn: Bool?
            var shapes: [MLNShape?] = []
            watcher.onLoad = {
                hadDrawn = host.coordinator.areaLayer?.hasDrawn
                shapes.append((try? source(host))?.shape)
                map.areas = [area(.green, edge: edge(.red))]
                shapes.append((try? source(host))?.shape)
            }
            host.setInterfaceStyle(.dark)
            try await expect(Self.green, host, pixels, 0)
            try await expect(Self.red, host, pixels, -100)
            #expect(hadDrawn == false)
            #expect(shapes.count == 2 && shapes[0] != nil && shapes[0] !== shapes[1], "the outlines are handed over again")
        }

        /// A source that has its name in the next style too keeps its states, which would hide the next style's colours.
        @Test func aColourChangedBeforeAStyleLoadFollowsTheScheme() async throws {
            func adaptive(_ light: UIColor, _ dark: UIColor) -> UIColor { UIColor { $0.userInterfaceStyle == .dark ? dark : light } }
            let (host, map, pixels) = try await show { $0.areas = [area(.red, edge: edge(.green))] }
            defer { host.close() }
            try await expect(Self.red, host, pixels, 0)
            map.areas = [area(adaptive(.green, .blue), edge: edge(adaptive(.blue, .red)))]
            try await expect(Self.green, host, pixels, 0)

            host.setInterfaceStyle(.dark)
            try await expect(Self.blue, host, pixels, 0)
            try await expect(Self.red, host, pixels, -100)
            map.areas = [area(.green, edge: edge(.blue))]
            try await expect(Self.green, host, pixels, 0)
            try await expect(Self.blue, host, pixels, -100)
        }

        // MARK: Looks

        /// An edge has the width it asks for on a shape with room for it, and hardly any on one 24 points across.
        @Test func aSmallAreaHasAThinEdge() async throws {
            let small = MapArea(id: "small", polygons: [[ring(130, 154, reach: 12)]], color: Color(uiColor: .red), opacity: 1, edge: edge(.blue, 10))
            let (host, _, pixels) = try await show { $0.areas = [area(.red, edge: edge(.blue, 10)), small] }
            defer { host.close() }
            try await expect(Self.blue, host, pixels, -103)
            try await expect(Self.red, host, pixels, 142)
            #expect(try color(host, pixels, 127) == color(host, pixels, 120), "3 points beside it is the map")
            #expect(try color(host, pixels, 133) == Self.red, "3 points inside it is its fill")
        }

        /// The pixels of an area 6 points across at zoom 14, with 10 points of the map around it, drawn at `zoom`.
        private func speck(at zoom: Double, dash: [Double] = []) async throws -> [Pixels.Color] {
            let area = MapArea(id: "speck", polygons: [[ring(-3, 3, reach: 3)]], color: Color(uiColor: .red), opacity: 1,
                               edge: edge(.blue, 2, dash: dash))
            let (host, _, pixels) = try await show { $0.areas = [area] }
            defer { host.close() }
            host.mapView.setCenter(center, zoomLevel: zoom, animated: false)
            try await expect(Self.red, host, pixels, 0)
            for _ in 1...3 { try await nextFrame(host, pixels) }
            let frame = try pixels.read()
            let middle = host.mapView.convert(center, toPointTo: host.mapView)
            return try stride(from: -13.0, through: 13, by: 1.0 / 3).flatMap { right in
                try stride(from: -13.0, through: 13, by: 1.0 / 3).map { up in
                    try frame.color(at: CGPoint(x: middle.x + right, y: middle.y + up))
                }
            }
        }

        /// From afar a country's areas are not to be a mesh of their edges.
        @Test func anAreaOfAFewPointsHasNoEdge() async throws {
            let blue = try await speck(at: 14).filter { Int($0.blue) > Int($0.red) + 40 }
            #expect(blue.isEmpty, "\(blue)")
        }

        /// Half a zoom further in the same area has some of its edge. MapLibre's shader divides the dash by the width it had
        /// at zoom 14: were that 0, the pixels would be anything. The map is light, the fill red and the edge blue, so no
        /// mixture of them is dark.
        @Test func aDashOnAnAreaOfAFewPointsIsDrawnBetweenTwoZooms() async throws {
            for zoom in [14.25, 14.5, 14.9] {
                let dark = try await speck(at: zoom, dash: [4, 2]).filter { max($0.red, $0.green, $0.blue) < 100 }
                #expect(dark.isEmpty, "zoom \(zoom): \(dark)")
            }
        }

        @Test func aDashedEdgeHasGaps() async throws {
            let (host, _, pixels) = try await show { $0.areas = [area(.red, edge: edge(.blue, 6, dash: [20, 20]))] }
            defer { host.close() }
            try await expect(Self.red, host, pixels, 0)
            try await host.redraw({}, until: { true })
            let frame = try pixels.read()
            // Two points inside the outline, so a gap shows the fill.
            let along = try stride(from: -150.0, through: 150, by: 1).map { up in
                try frame.color(at: host.mapView.convert(place(-98, up), toPointTo: host.mapView))
            }
            let (dashes, gaps) = (along.count { $0 == Self.blue }, along.count { $0 == Self.red })
            #expect(dashes > 90 && gaps > 90, "\(dashes) and \(gaps) of \(along.count)")
        }

        /// Two neighbours share a border. The one with the wide edge is marked all around, though the other comes later.
        @Test func aWideEdgeLiesOverALaterNeighboursThinOne() async throws {
            let (host, _, pixels) = try await show { map in
                map.areas = [
                    MapArea(id: "west", polygons: [[ring(-150, 0)]], color: Color(uiColor: .red), opacity: 1, edge: edge(.blue, 6)),
                    MapArea(id: "east", polygons: [[ring(0, 150)]], color: Color(uiColor: .red), opacity: 1, edge: edge(.green, 2)),
                ]
            }
            defer { host.close() }
            try await expect(Self.green, host, pixels, 150)
            try await expect(Self.blue, host, pixels, 0)
        }

        /// The edges are part of the ground: a line's casing covers them, as it covers the fill.
        @Test func anEdgeLiesUnderTheLinesAndTheirCasings() async throws {
            let (host, _, pixels) = try await show { map in
                map.areas = [area(.red, edge: edge(.blue, 11))]
                map.lines = [MapLine(id: "route", coordinates: [place(-100, -150), place(-100, 0)], color: Color(uiColor: .green), width: 4)]
            }
            defer { host.close() }
            try await expect(Self.green, host, pixels, -100, -75)
            #expect(try color(host, pixels, -100, 75) == Self.blue)
            #expect(try color(host, pixels, -97, 75) == Self.blue)
            #expect(try color(host, pixels, -97, -75) == Pixels.Color(red: 255, green: 255, blue: 255), "the casing")
            let ids = try #require(host.mapView.style).layers.map(\.identifier)
            let fill = try #require(ids.firstIndex(of: "maqs-areas"))
            #expect([ids[fill + 1]] == edgeLayers(host))
        }

        // MARK: Taps

        /// Half of an edge lies outside its area, where a tap is the neighbour's: a border is shared.
        @Test func aTapOnAnEdgeIsATapOnItsArea() async throws {
            let (host, _, pixels) = try await show { map in
                map.areas = [area(.red, edge: edge(.blue, 10))]
                map.markers = [MapMarker(id: "hut", coordinate: place(-100, 150))]
            }
            defer { host.close() }
            try await expect(Self.blue, host, pixels, -100)
            try await host.waitUntilDrawn()

            #expect(tap(host, -97) == [.area("a")])
            #expect(tap(host, -103) == [])
            #expect(tap(host, -97, 150) == [.marker("hut"), .area("a")])
        }
    }
}
#endif
