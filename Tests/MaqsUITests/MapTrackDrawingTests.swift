#if canImport(MapLibre)
import CoreLocation
import Foundation
import MapLibre
import MaqsTestSupport
import SwiftUI
import Testing
import UIKit

@testable import MaqsCore
@testable import MaqsUI

extension SharedGatewaySuite {
    /// The app's growing tracks on real MapLibre views.
    @MainActor @Suite(.timeLimit(.minutes(1))) struct MapTrackDrawingTests {
        private let server = StubServer()
        private let directory: TemporaryDirectory

        init() throws {
            directory = try TemporaryDirectory()
            GatewayState.shared.resetForTesting()
            NetworkTripwire.reset()
        }

        /// A map of `maqs`, or of a new one, online as soon as `connectivity` says so, which is at once by default: the map
        /// builds its style only then.
        private func makeMap(
            _ maqs: Maqs? = nil, connectivity: AsyncStream<Connectivity> = AsyncStream { $0.yield(.online) }
        ) throws -> MaqsMap {
            let seams = MapSeams(gatewaySession: server.configuration, connectivity: { connectivity },
                                 gatewayReadInterval: .milliseconds(20))
            return try MaqsMap(maqs: maqs ?? TestRegion.maqs(on: server, layers: [.basemap], in: directory),
                               configuration: MapConfiguration(accent: Color(uiColor: .green)), seams: seams)
        }

        /// Shows `map` around the region's centre and waits until it is drawn.
        private func show(_ map: MaqsMap, zoom: Double = 13) async throws -> MapHost {
            let host = try await MapHost.show(map)
            host.mapView.setCenter(TestRegion.center, zoomLevel: zoom, animated: false)
            try await host.waitUntilDrawn()
            return host
        }

        /// Points `range` of a synthetic west-to-east line that passes the region's centre at point 0, a metre or so
        /// apart, moved north by `north` degrees.
        private func points(_ range: Range<Int>, north: Double = 0) -> [CLLocationCoordinate2D] {
            range.map {
                CLLocationCoordinate2D(latitude: TestRegion.center.latitude + north,
                                       longitude: TestRegion.center.longitude + Double($0) * 0.00001)
            }
        }

        private func source(_ host: MapHost, _ id: String) -> MLNShapeSource? {
            host.mapView.style?.source(withIdentifier: id) as? MLNShapeSource
        }

        /// The style's sources and layers that belong to a track.
        private func trackIDs(_ host: MapHost) -> [String] {
            let style = host.mapView.style
            return ((style?.sources.map(\.identifier) ?? []) + (style?.layers.map(\.identifier) ?? []))
                .filter { $0.hasPrefix("maqs-track-") }.sorted()
        }

        private func lineColor(_ host: MapHost, _ layer: String) throws -> UInt32? {
            let line = try #require(host.mapView.style?.layer(withIdentifier: layer) as? MLNLineStyleLayer)
            return (line.lineColor.constantValue as? UIColor)?.sRGBValue
        }

        /// How many features the given layers draw in the view.
        private func drawnCount(_ host: MapHost, _ layers: Set<String>) -> Int {
            host.mapView.visibleFeatures(in: host.mapView.bounds, styleLayerIdentifiers: layers).count
        }

        /// Whether a track's line is drawn at `coordinate`.
        private func isTrack(_ host: MapHost, at coordinate: CLLocationCoordinate2D) -> Bool {
            let lines = Set(trackIDs(host).filter { $0.hasSuffix("-line") })
            let place = host.mapView.convert(coordinate, toPointTo: host.mapView)
            return !host.mapView.visibleFeatures(at: place, styleLayerIdentifiers: lines).isEmpty
        }

        private func tap(_ host: MapHost, _ map: MaqsMap, at coordinate: CLLocationCoordinate2D) -> [MapHit] {
            var hits: [MapHit] = []
            map.onTap = { hits = $0.hits }
            host.coordinator.tap(at: host.mapView.convert(coordinate, toPointTo: host.mapView))
            return hits
        }

        /// The source of a full chunk keeps the very shape it was given when it filled up.
        @Test func aTrackGrowsWithoutReplacingEarlierSources() async throws {
            let map = try makeMap()
            let track = MapTrack(id: "track")
            map.tracks = [track]
            let host = try await show(map, zoom: 12)
            defer { host.close() }
            #expect(trackIDs(host).isEmpty)

            track.append(points(0..<3_000))

            let first = try #require(source(host, "maqs-track-0-0")?.shape)
            let second = try #require(source(host, "maqs-track-0-1")?.shape)
            let last = try #require(source(host, "maqs-track-0-2")?.shape)
            for point in points(3_000..<3_050) { track.append([point]) }
            #expect(source(host, "maqs-track-0-0")?.shape === first)
            #expect(source(host, "maqs-track-0-1")?.shape === second)
            #expect(source(host, "maqs-track-0-2")?.shape !== last)
            #expect(source(host, "maqs-track-0-3") == nil)
            try await host.redraw {} until: {
                drawnCount(host, ["maqs-track-0-0-line"]) > 0 && drawnCount(host, ["maqs-track-0-2-line"]) > 0
            }
            #expect(drawnCount(host, ["maqs-track-0-0-line"]) > 0)
            #expect(drawnCount(host, ["maqs-track-0-2-line"]) > 0)
        }

        @Test func aTrackSurvivesTheDarkSwitch() async throws {
            let map = try makeMap()
            let adaptive = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .blue : .red })
            let own = MapTrack(id: "own", segments: [points(0..<2_500)], color: adaptive, width: 8, glows: true)
            let plain = MapTrack(id: "plain", segments: [points(0..<10, north: 0.002)])
            map.tracks = [own, plain]
            let host = try await show(map, zoom: 12)
            defer { host.close() }
            #expect(try lineColor(host, "maqs-track-0-2-line") == 0xFF0000)
            #expect(try lineColor(host, "maqs-track-1-0-line") == 0x00FF00, "the accent")
            #expect(host.mapView.style?.layer(withIdentifier: "maqs-track-0-0-casing-edge") != nil)
            #expect(host.mapView.style?.layer(withIdentifier: "maqs-track-0-0-glow") == nil)
            let coordinator = host.coordinator
            let loads = coordinator.styleLoads

            host.setInterfaceStyle(.dark)

            try await waitUntil {
                coordinator.styleLoads > loads && coordinator.loadedStyle == map.styles?.dark
                    && coordinator.idlesSinceStyleLoad > 0
            }
            for chunk in 0..<3 {
                #expect(source(host, "maqs-track-0-\(chunk)")?.shape != nil)
                #expect(drawnCount(host, ["maqs-track-0-\(chunk)-line"]) > 0, "chunk \(chunk)")
                #expect(host.mapView.style?.layer(withIdentifier: "maqs-track-0-\(chunk)-glow") != nil)
            }
            #expect(try lineColor(host, "maqs-track-0-2-line") == 0x0000FF)
            #expect(try lineColor(host, "maqs-track-0-0-casing") == MapPalette.dark.casing)
            #expect(host.mapView.style?.layer(withIdentifier: "maqs-track-0-0-casing-edge") == nil)
            #expect(host.mapView.style?.layer(withIdentifier: "maqs-track-1-0-glow") == nil)

            own.append(points(2_500..<3_100))
            #expect(source(host, "maqs-track-0-3")?.shape != nil, "it still grows")
        }

        @Test func twoMapsShareATrackAndOneCanGo() async throws {
            let track = MapTrack(id: "track", segments: [points(0..<100)])
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let firstMap = try makeMap(maqs), secondMap = try makeMap(maqs)
            firstMap.tracks = [track]
            secondMap.tracks = [track]
            var first: MapHost? = try await show(firstMap)
            let second = try await show(secondMap)
            defer { second.close() }
            weak var firstLayers: TrackLayers?
            firstLayers = first?.coordinator.trackLayers
            let drawnFirst = try #require(first.flatMap { source($0, "maqs-track-0-0")?.shape })
            let drawnSecond = try #require(source(second, "maqs-track-0-0")?.shape)

            track.append(points(100..<200))
            #expect(first.flatMap { source($0, "maqs-track-0-0")?.shape } !== drawnFirst)
            #expect(source(second, "maqs-track-0-0")?.shape !== drawnSecond)

            // The first map still has the track, so only its view going away ends the drawing.
            try #require(firstLayers != nil)
            first?.close()
            first = nil
            // SwiftUI lets go of the view a little later, and nothing observable says when.
            while firstLayers != nil {
                try Task.checkCancellation()
                await Task.yield()
            }
            let before = try #require(source(second, "maqs-track-0-0")?.shape)
            try await second.redraw {
                track.append(points(200..<1_100))
            } until: {
                drawnCount(second, ["maqs-track-0-1-line"]) > 0
            }
            #expect(source(second, "maqs-track-0-0")?.shape !== before)
            #expect(drawnCount(second, ["maqs-track-0-1-line"]) > 0)
        }

        @Test func removingATrackRemovesItsSourcesAndLayers() async throws {
            let map = try makeMap()
            let goes = MapTrack(id: "goes", segments: [points(0..<2_000)])
            let stays = MapTrack(id: "stays", segments: [points(0..<10, north: 0.002)])
            map.tracks = [goes, stays]
            let host = try await show(map)
            defer { host.close() }
            #expect(trackIDs(host).filter { $0.hasPrefix("maqs-track-0-") }.count == 8)

            map.tracks = [stays]
            goes.append(points(2_000..<2_100))

            #expect(trackIDs(host) == ["maqs-track-1-0", "maqs-track-1-0-casing", "maqs-track-1-0-casing-edge",
                                       "maqs-track-1-0-line"])

            try await host.redraw { map.tracks = [stays, goes] } until: { isTrack(host, at: points(0..<1)[0]) }
            #expect(source(host, "maqs-track-2-2")?.shape != nil, "back with the points it got meanwhile")
            #expect(tap(host, map, at: points(0..<1)[0]) == [.track("goes")])
        }

        @Test func aTapOnATrackHitsTheTrackAndALineTheLine() async throws {
            let map = try makeMap()
            let track = MapTrack(id: "track", segments: [points(-1_500..<1_500)])
            map.tracks = [track]
            map.lines = [MapLine(id: "route", coordinates: [points(-1_500..<(-1_499))[0], points(1_500..<1_501)[0]])]
            map.markers = [MapMarker(id: "here", coordinate: TestRegion.center)]
            let host = try await show(map)
            defer { host.close() }

            #expect(tap(host, map, at: TestRegion.center) == [.marker("here"), .track("track"), .line("route")])
            #expect(tap(host, map, at: points(0..<1, north: 0.01)[0]).isEmpty)
        }

        @Test func theGapBetweenTwoSegmentsIsNotDrawn() async throws {
            let map = try makeMap()
            let track = MapTrack(id: "track", segments: [points(-1_200..<(-800))])
            map.tracks = [track]
            let host = try await show(map)
            defer { host.close() }

            try await host.redraw {
                track.startNewSegment()
                track.append(points(800..<1_200))
            } until: {
                isTrack(host, at: points(1_000..<1_001)[0])
            }

            #expect(tap(host, map, at: points(-1_000..<(-999))[0]) == [.track("track")])
            #expect(tap(host, map, at: points(1_000..<1_001)[0]) == [.track("track")])
            #expect(tap(host, map, at: TestRegion.center).isEmpty)
        }

        /// Between the app's lines and its markers; every casing below every line, also those of a chunk or a track added
        /// later.
        @Test func tracksLieBetweenTheLinesAndTheMarkers() async throws {
            let map = try makeMap()
            let first = MapTrack(id: "first", segments: [points(0..<10)])
            map.tracks = [first]
            let host = try await show(map)
            defer { host.close() }
            map.tracks = [first, MapTrack(id: "second", segments: [points(0..<10, north: 0.002)])]
            first.append(points(10..<1_100))

            let layers = try #require(host.mapView.style?.layers.map(\.identifier))
            let start = try #require(layers.firstIndex(of: "maqs-lines-active"))
            let end = try #require(layers.firstIndex(of: "maqs-markers-ranked"))
            try #require(start < end)
            let between = layers[(start + 1)..<end].filter { $0.hasPrefix("maqs-track-") }
            #expect(between.count == 9 && trackIDs(host).count == 12, "nothing of a track lies elsewhere")
            let ranks = between.map { $0.hasSuffix("-edge") ? 0 : $0.hasSuffix("-casing") ? 1 : 2 }
            #expect(ranks == [0, 0, 0, 1, 1, 1, 2, 2, 2])
        }

        @Test func ofTwoTracksWithOneIDTheLastIsDrawn() async throws {
            let map = try makeMap()
            let old = MapTrack(id: "track", segments: [points(0..<10)])
            let new = MapTrack(id: "track", segments: [points(0..<10)], color: Color(uiColor: .blue))
            map.tracks = [old, new, new]
            let host = try await show(map)
            defer { host.close() }
            #expect(trackIDs(host).count == 4)
            #expect(try lineColor(host, "maqs-track-0-0-line") == 0x0000FF)
        }

        /// Points can come before any view shows the map, and between the view and its first style.
        @Test func pointsFromBeforeTheStyleLoadsAreDrawn() async throws {
            let (connectivity, report) = AsyncStream.makeStream(of: Connectivity.self)
            let map = try makeMap(connectivity: connectivity)
            let track = MapTrack(id: "track")
            map.tracks = [track]
            track.append(points(0..<5))
            let host = try await MapHost.show(map)
            defer { host.close() }
            try #require(host.coordinator.styleLoads == 0)
            track.append(points(5..<10))
            report.yield(.online)
            host.mapView.setCenter(TestRegion.center, zoomLevel: 17, animated: false)
            try await host.waitUntilDrawn()

            #expect(tap(host, map, at: points(0..<1)[0]) == [.track("track")])
            let shape = try #require(source(host, "maqs-track-0-0")?.shape as? MLNMultiPolylineFeature)
            #expect(shape.polylines.map(\.pointCount) == [10])
        }

        /// After a style MapLibre cannot parse, the map has no style until the last good one is back.
        @Test func pointsWhileTheMapHasNoStyleAreDrawnOnceItHasOne() async throws {
            let map = try makeMap()
            let track = MapTrack(id: "track", segments: [points(0..<10)])
            map.tracks = [track]
            let host = try await show(map)
            defer { host.close() }
            let coordinator = host.coordinator
            let loads = coordinator.styleLoads

            coordinator.apply("{", dark: false)
            try #require(coordinator.styleLoads == loads)
            track.append(points(10..<20))
            map.tracks = [track, MapTrack(id: "other", segments: [points(0..<10, north: 0.002)])]
            try await waitUntil { coordinator.styleLoads > loads }

            let shape = try #require(source(host, "maqs-track-0-0")?.shape as? MLNMultiPolylineFeature)
            #expect(shape.polylines.map(\.pointCount) == [20])
            #expect(source(host, "maqs-track-1-0") != nil)
        }

        /// MapLibre stops drawing in the background; what a track got meanwhile is there afterwards.
        @Test func pointsWhileTheAppIsInTheBackgroundAreDrawnAfterwards() async throws {
            let map = try makeMap()
            let track = MapTrack(id: "track", segments: [points(-20..<(-10))])
            map.tracks = [track]
            let host = try await show(map, zoom: 17)
            defer { host.close() }
            let center = NotificationCenter.default
            center.post(name: UIApplication.willResignActiveNotification, object: UIApplication.shared)
            center.post(name: UIApplication.didEnterBackgroundNotification, object: UIApplication.shared)

            for point in points(-10..<1_200) { track.append([point]) }

            try await host.redraw {
                center.post(name: UIApplication.willEnterForegroundNotification, object: UIApplication.shared)
                center.post(name: UIApplication.didBecomeActiveNotification, object: UIApplication.shared)
            } until: {
                isTrack(host, at: TestRegion.center)
            }
            #expect(source(host, "maqs-track-0-1")?.shape != nil)
            #expect(tap(host, map, at: TestRegion.center) == [.track("track")])
        }
    }
}
#endif
