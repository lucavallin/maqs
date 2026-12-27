#if canImport(MapLibre)
import CoreLocation
import Foundation
import MapLibre
import MaqsData
import MaqsTestSupport
import SwiftUI
import Testing
import UIKit

@testable import MaqsCore
@testable import MaqsUI

extension SharedGatewaySuite {
    /// The app's filled areas on real MapLibre views. The tiles go to a stub server that answers 404, so nothing but
    /// the app's content is there.
    @MainActor @Suite(.timeLimit(.minutes(1))) struct MapAreasTests {
        private let server = StubServer()
        private let directory: TemporaryDirectory
        private let center = TestRegion.center

        init() throws {
            directory = try TemporaryDirectory()
            GatewayState.shared.resetForTesting()
            NetworkTripwire.reset()
        }

        private func makeMap() throws -> MaqsMap {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let seams = MapSeams(gatewaySession: server.configuration, connectivity: { AsyncStream { $0.yield(.online) } },
                                 gatewayReadInterval: .milliseconds(20))
            return try MaqsMap(maqs: maqs, configuration: MapConfiguration(accent: .orange), seams: seams)
        }

        private func show(_ map: MaqsMap) async throws -> MapHost {
            let host = try await MapHost.show(map)
            host.mapView.setCenter(center, zoomLevel: 14, animated: false)
            try await host.waitUntilDrawn()
            return host
        }

        /// `center` moved by the given degrees. At zoom 14 the view shows 0.008 degrees of longitude and 0.009 of
        /// latitude either side of it, and a thousandth is about 23 and 34 points.
        private func at(_ lon: Double, _ lat: Double = 0) -> CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: center.latitude + lat, longitude: center.longitude + lon)
        }

        /// A ring around the box from `west` to `east`, `reach` high either side of the centre.
        private func ring(_ west: Double, _ east: Double, reach: Double = 0.006) -> [CLLocationCoordinate2D] {
            [at(west, -reach), at(east, -reach), at(east, reach), at(west, reach), at(west, -reach)]
        }

        private func source(_ host: MapHost) throws -> MLNShapeSource {
            try #require(host.mapView.style?.source(withIdentifier: "maqs-areas") as? MLNShapeSource)
        }

        /// The areas in the tiles MapLibre has made, each as the source writes its id.
        private func filled(_ host: MapHost) throws -> Set<String> {
            Set(try source(host).features(matching: nil).compactMap { $0.attribute(forKey: "maqs_id") as? String })
        }

        /// The colour the map fills an area with: the state MapLibre keeps for it, else what its data says.
        private func fill(_ host: MapHost, _ id: MapArea.ID) throws -> String? {
            let key = AreaFeatures.key(id)
            let feature = try source(host).features(matching: nil).first { $0.attribute(forKey: "maqs_id") as? String == key }
            return try source(host).featureState(featureID: key)?["maqs_fill"] as? String
                ?? feature?.attribute(forKey: "maqs_fill") as? String
        }

        /// The ids the loaded style draws an edge for, each as the source writes it.
        private func edged(_ host: MapHost) throws -> Set<String> {
            let layers = try #require(host.mapView.style).layers.filter { $0.identifier.hasPrefix("maqs-areas-edge-") }
            let ids = try layers.flatMap { layer -> [String] in
                // The filter as MapLibre gives it back: the `match`, and that it is true.
                let filter = try #require((layer as? MLNLineStyleLayer)?.predicate?.mgl_jsonExpressionObject as? [Any])
                let match = try #require(filter.compactMap { $0 as? [Any] }.first { $0.first as? String == "match" })
                return match[2] as? [String] ?? [match[2] as? String ?? "no label"]
            }
            // The label of a layer that is about to go.
            return Set(ids).subtracting(["none"])
        }

        /// Lets the map draw a change of the style. After new outlines the next idle can come too early (`MapHost.redraw`).
        private func waitForNextIdle(_ host: MapHost) async throws {
            let coordinator = host.coordinator
            let idles = coordinator.idlesSinceStyleLoad
            host.mapView.triggerRepaint()
            try await waitUntil { coordinator.idlesSinceStyleLoad > idles }
        }

        private func tap(_ host: MapHost, _ coordinate: CLLocationCoordinate2D) -> [MapHit] {
            var hits: [MapHit] = []
            host.map.onTap = { hits = $0.hits }
            host.coordinator.tap(at: host.mapView.convert(coordinate, toPointTo: host.mapView))
            return hits
        }

        // MARK: Looks

        @Test func anAreasColourFollowsTheColourScheme() async throws {
            let map = try makeMap()
            let adaptive = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .blue : .red })
            map.areas = [MapArea(id: "own", polygons: [[ring(-0.01, 0)]], color: adaptive, opacity: 0.5)]
            let host = try await show(map)
            defer { host.close() }
            #expect(try fill(host, "own") == "rgba(255,0,0,0.5)")
            let coordinator = host.coordinator
            let loads = coordinator.styleLoads

            host.setInterfaceStyle(.dark)

            try await waitUntil { coordinator.styleLoads > loads && coordinator.loadedStyle == map.styles?.dark }
            // MapLibre keeps the old tiles until those with the new data are ready, and can be idle in between.
            for _ in 0..<300 where try fill(host, "own") != "rgba(0,0,255,0.5)" { try await waitForNextIdle(host) }
            #expect(try fill(host, "own") == "rgba(0,0,255,0.5)")
        }

        /// Whoever starts the load: the scheme, and here a new label language, drop what was set at run time.
        @Test func areasSurviveAStyleLoad() async throws {
            let map = try makeMap()
            map.areas = [MapArea(id: "a", polygons: [[ring(-0.01, 0)]], color: .red), MapArea(id: "b", polygons: [[ring(0, 0.01)]])]
            let host = try await show(map)
            defer { host.close() }
            try #require(try filled(host) == ["area:a", "area:b"])
            let colors = try ["a", "b"].map { try fill(host, $0) }
            let coordinator = host.coordinator
            let loads = coordinator.styleLoads

            map.configuration.labelLanguage = "de"

            try await waitUntil { coordinator.styleLoads > loads && coordinator.idlesSinceStyleLoad > 0 }
            #expect(try filled(host) == ["area:a", "area:b"])
            #expect(colors.allSatisfy { $0 != nil })
            #expect(try ["a", "b"].map { try fill(host, $0) } == colors)
            #expect(tap(host, at(-0.005)) == [.area("a")])
        }

        /// A few thousand outlines are megabytes, so a change of looks alone must not set them again: the source keeps
        /// what the test put there.
        @Test func aNewColourLeavesTheOutlinesAlone() async throws {
            let map = try makeMap()
            map.areas = [MapArea(id: "a", polygons: [[ring(-0.01, 0)]]), MapArea(id: "b", polygons: [[ring(0, 0.01)]])]
            let host = try await show(map)
            defer { host.close() }
            try #require(try filled(host) == ["area:a", "area:b"])
            let loads = host.coordinator.styleLoads
            let outlines = try source(host)
            let empty = MLNShapeCollectionFeature(shapes: [])
            try await host.redraw { outlines.shape = empty }
            try #require(try filled(host).isEmpty)

            map.areas[0] = MapArea(id: "a", polygons: map.areas[0].polygons, color: Color(uiColor: .green), opacity: 1)
            try await waitForNextIdle(host)
            #expect(try fill(host, "a") == "rgba(0,255,0,1.0)")
            #expect(outlines.shape === empty, "the map set the outlines it already showed again")
            #expect(try filled(host).isEmpty)

            try await host.redraw {
                map.areas[1] = MapArea(id: "b", polygons: [[ring(0.002, 0.01)]])
            } until: {
                (try? filled(host)) == ["area:a", "area:b"]
            }
            #expect(try filled(host) == ["area:a", "area:b"])
            #expect(host.coordinator.styleLoads == loads)
        }

        /// After a style MapLibre cannot parse, the map has no style until the last good one is back.
        @Test func areasSetWhileTheMapHasNoStyleAreFilledOnceItHasOne() async throws {
            let map = try makeMap()
            let host = try await show(map)
            defer { host.close() }
            let coordinator = host.coordinator
            let loads = coordinator.styleLoads

            coordinator.apply("{", dark: false)
            try #require(coordinator.styleLoads == loads)
            map.areas = [MapArea(id: "a", polygons: [[ring(-0.01, 0)]])]
            try await waitUntil { coordinator.styleLoads > loads && coordinator.idlesSinceStyleLoad > 0 }

            #expect(try filled(host) == ["area:a"])
        }

        /// MapLibre reads an array in an expression as a call of the operator its first text names, and raises an
        /// exception Swift cannot catch when the rest does not fit. An app's ids can be any text, a country's code such
        /// as "at" too.
        @Test(arguments: [["at"], ["step"], ["round"], ["case"], ["semiliteral"], ["let"], ["literal"], ["rgb"], ["get"],
                          ["at", "case", "let", "round", "semiliteral", "step"], ["", "zone"]])
        func anIDCanBeTheNameOfAnOperator(ids: [String]) async throws {
            let map = try makeMap()
            map.areas = ids.map { MapArea(id: $0, polygons: [[ring(-0.01, 0.01)]], color: .red, edge: MapArea.Edge()) }
            let host = try await show(map)
            defer { host.close() }
            let drawn = try filled(host)
            #expect(drawn.count == ids.count)
            #expect(try edged(host) == drawn)

            // Once the map shows them, another filter and a state for each.
            map.areas = ids.enumerated().map { index, id in
                MapArea(id: id, polygons: [[ring(-0.01, 0.01)]], opacity: Double(index + 1) / 10, edge: MapArea.Edge(width: 2))
            }
            try await waitForNextIdle(host)
            #expect(try edged(host) == drawn)
            for (index, id) in ids.enumerated() {
                #expect(try fill(host, id)?.hasSuffix(",\(Double(index + 1) / 10))") == true)
            }
        }

        // MARK: Taps

        @Test func aTapReportsTheAreaBelowLinesAndMarkers() async throws {
            let map = try makeMap()
            map.areas = [MapArea(id: "ground", polygons: [[ring(-0.01, 0.01)]])]
            map.lines = [MapLine(id: "route", coordinates: [at(-0.02), at(0.02)])]
            map.markers = [MapMarker(id: "summit", coordinate: center)]
            let host = try await show(map)
            defer { host.close() }

            #expect(tap(host, center) == [.marker("summit"), .line("route"), .area("ground")])
            #expect(tap(host, at(0, 0.005)) == [.area("ground")])
            #expect(tap(host, at(0, 0.0064)) == [], "beside the area, though the 44 points around the tap reach it")
        }

        /// An area is what lies under the finger, not what is near it: next to a border only the one touched counts.
        @Test func aTapNextToABorderReportsOneArea() async throws {
            let map = try makeMap()
            map.areas = [MapArea(id: "west", polygons: [[ring(-0.01, 0)]]), MapArea(id: "east", polygons: [[ring(0, 0.01)]])]
            let host = try await show(map)
            defer { host.close() }

            #expect(tap(host, at(-0.0002)) == [.area("west")])
            #expect(tap(host, at(0.0002)) == [.area("east")])
        }

        /// The areas lie under the overlays too, so the trail that crosses one comes first.
        @Test func anAreaUnderATrailComesAfterIt() async throws {
            let maqs = try await TestRegion.install(on: server, layers: [.basemap, .trails], in: directory)
            let file = try #require(await maqs.installedPack(TestRegion.id)?.files[.trails]?.first { $0.role == nil }?.url)
            let trails = try Trails(files: [file])
            let near = try QueryArea(minLongitude: center.longitude - 0.05, minLatitude: center.latitude - 0.05,
                                     maxLongitude: center.longitude + 0.05, maxLatitude: center.latitude + 0.05)
            let first = try #require(await trails.trails(in: near).first)
            let trail = try #require(await trails.trail(region: first.region, featureID: first.featureID))
            let point = try #require(trail.path.joined().first {
                (near.minLatitude...near.maxLatitude).contains($0.latitude)
                    && (near.minLongitude...near.maxLongitude).contains($0.longitude)
            })
            let seams = MapSeams(gatewaySession: server.configuration, connectivity: { AsyncStream { $0.yield(.online) } })
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams)
            map.overlays = MapOverlays(trails: true)
            map.areas = [MapArea(id: "ground", polygons: [[ring(-0.1, 0.1, reach: 0.1)]])]
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(point, zoomLevel: 14, animated: false)
            try await host.waitForStyle { $0.layer(withIdentifier: "maqs-trails-test-line") != nil }
            try await host.waitUntilDrawn()

            let hits = tap(host, point)
            #expect(hits.contains(.trail(OverlayFeature(region: first.region, featureID: first.featureID))))
            #expect(hits.last == .area("ground"))
            #expect(hits.filter { if case .area = $0 { true } else { false } }.count == 1)
        }

        /// Of two areas on one spot the later one is on top. A hole is not part of its area, and an area that cannot be
        /// seen answers all the same. The map looks the area up in the outlines it was given last, drawn or not.
        @Test func aTapReportsTheAreaOnTop() async throws {
            let map = try makeMap()
            map.areas = [
                MapArea(id: "under", polygons: [[ring(-0.01, 0.01)]], opacity: 0),
                MapArea(id: "over", polygons: [[ring(-0.006, 0.006), ring(-0.002, 0.002, reach: 0.004)]]),
            ]
            let host = try await show(map)
            defer { host.close() }

            #expect(tap(host, at(-0.004)) == [.area("over")])
            #expect(tap(host, center) == [.area("under")])
            #expect(tap(host, at(0.008)) == [.area("under")])

            map.areas.reverse()
            #expect(tap(host, at(-0.004)) == [.area("under")])
        }
    }
}
#endif
