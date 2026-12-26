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
    /// What a map and a still picture draw with a ``MapLineLook``.
    @MainActor @Suite(.timeLimit(.minutes(2))) struct MapLineLookDrawingTests {
        private static let red = Pixels.Color(red: 255, green: 0, blue: 0)
        private static let green = Pixels.Color(red: 0, green: 255, blue: 0)
        private static let blue = Pixels.Color(red: 0, green: 0, blue: 255)

        private let server = StubServer()
        private let directory: TemporaryDirectory

        init() throws {
            directory = try TemporaryDirectory()
            GatewayState.shared.resetForTesting()
            NetworkTripwire.reset()
        }

        // MARK: Helpers

        private var seams: MapSeams {
            MapSeams(gatewaySession: server.configuration, connectivity: { AsyncStream { $0.yield(.online) } },
                     gatewayReadInterval: .milliseconds(20))
        }

        private func makeMap(_ configuration: MapConfiguration) throws -> MaqsMap {
            try MaqsMap(maqs: TestRegion.maqs(on: server, layers: [.basemap], in: directory),
                        configuration: configuration, seams: seams)
        }

        /// The coordinate `right` and `up` points from the middle of a map at zoom 13.
        private func place(_ right: Double, _ up: Double) -> CLLocationCoordinate2D {
            let (center, point) = (TestRegion.center, 360 / pow(2, 13.0) / 512)
            return CLLocationCoordinate2D(
                latitude: center.latitude + up * point * cos(center.latitude * .pi / 180),
                longitude: center.longitude + right * point)
        }

        /// A west-to-east run of `count` points, `up` points above the middle.
        private func run(from left: Double, to right: Double, up: Double, count: Int = 2) -> [CLLocationCoordinate2D] {
            (0..<count).map { place(left + (right - left) * Double($0) / Double(count - 1), up) }
        }

        /// White ground with a wide red label, `MMM`, at each of `places`, and nothing of the base map's.
        private func labelled(_ places: [CLLocationCoordinate2D]) -> MapStyle {
            let points = places.map {
                #"{"type": "Feature", "properties": {}, "geometry": {"type": "Point", "coordinates": [\#($0.longitude), \#($0.latitude)]}}"#
            }
            return .custom(light: Data(
                """
                {"version": 8, "sources": {
                  "basemap": {"type": "vector"},
                  "names": {"type": "geojson", "data": {"type": "FeatureCollection", "features": [\(points.joined(separator: ","))]}}},
                 "layers": [
                  {"id": "ground", "type": "background", "paint": {"background-color": "#ffffff"}},
                  {"id": "name", "type": "symbol", "source": "names",
                   "layout": {"text-field": "MMM", "text-font": ["noto_sans_bold"], "text-size": 40, "text-allow-overlap": true},
                   "paint": {"text-color": "#ff0000"}}]}
                """.utf8), dark: nil)
        }

        private func show(_ map: MaqsMap, dark: Bool = false) async throws -> MapHost {
            let host = try await MapHost.show(map, interfaceStyle: dark ? .dark : .light)
            host.mapView.setCenter(TestRegion.center, zoomLevel: 13, animated: false)
            try await host.waitUntilDrawn()
            return host
        }

        private func tap(_ host: MapHost, at coordinate: CLLocationCoordinate2D) -> [MapHit] {
            var hits: [MapHit] = []
            host.map.onTap = { hits = $0.hits }
            host.coordinator.tap(at: host.mapView.convert(coordinate, toPointTo: host.mapView))
            return hits
        }

        private func layerIDs(_ host: MapHost) -> [String] {
            host.mapView.style?.layers.map(\.identifier) ?? []
        }

        private func layer(_ host: MapHost, _ id: String) throws -> MLNLineStyleLayer {
            try #require(host.mapView.style?.layer(withIdentifier: id) as? MLNLineStyleLayer, "\(id)")
        }

        private func number(_ expression: NSExpression) -> Double? {
            (expression.constantValue as? NSNumber)?.doubleValue
        }

        // MARK: The look

        /// A line and a track with the same colour, width and glow: the track's layers against the strokes of the active
        /// line, which `StyleAssemblerTests` holds against the lines' layers.
        @Test(arguments: [false, true])
        func tracksAndLinesFollowTheLookAlike(dark: Bool) async throws {
            let look = StyleAssemblerTests.otherLook
            let map = try makeMap(MapConfiguration(accent: Color(uiColor: .green), lineLook: look))
            let points = run(from: -50, to: 50, up: 0)
            map.tracks = [
                MapTrack(id: "plain", segments: [points]),
                MapTrack(id: "own", segments: [points], color: Color(uiColor: .blue), width: 7, glows: true),
            ]
            let host = try await show(map, dark: dark)
            defer { host.close() }

            let lines = [
                MapLine(id: "plain", coordinates: points),
                MapLine(id: "own", coordinates: points, glows: true, color: Color(uiColor: .blue), width: 7),
            ]
            for (track, line) in lines.enumerated() {
                let strokes = map.strokes(of: line, active: true, dark: dark)
                let under = dark ? (line.glows ? ["glow"] : []) : ["casing-edge"]
                let suffixes = under + ["casing", "line"]
                try #require(strokes.count == suffixes.count)
                for (stroke, suffix) in zip(strokes, suffixes) {
                    let drawn = try layer(host, "maqs-track-\(track)-0-\(suffix)")
                    #expect((drawn.lineColor.constantValue as? UIColor)?.sRGBValue == UIColor(stroke.color).sRGBValue, "\(suffix)")
                    #expect(number(drawn.lineWidth) == stroke.width, "\(suffix)")
                    #expect(number(drawn.lineOpacity) == stroke.opacity, "\(suffix)")
                    #expect(number(drawn.lineBlur) == stroke.blur, "\(suffix)")
                }
            }
            #expect(number(try layer(host, "maqs-lines-hidden").lineWidth) == look.hiddenWidth)
        }

        @Test func anotherLookOnAShownMapKeepsWhatItShows() async throws {
            let map = try makeMap(MapConfiguration(accent: Color(uiColor: .green)))
            let track = MapTrack(id: "track", segments: [run(from: -100, to: 0, up: 0, count: 1_100)])
            map.lines = [MapLine(id: "line", coordinates: run(from: -100, to: 100, up: 80))]
            map.tracks = [track]
            map.markers = [MapMarker(id: "a", coordinate: place(-60, -80)), MapMarker(id: "b", coordinate: place(60, -80))]
            map.selectedMarkerID = "b"
            let host = try await show(map)
            defer { host.close() }
            #expect(number(try layer(host, "maqs-track-0-1-casing-edge").lineOpacity) == 0.25)
            let coordinator = host.coordinator
            let loads = coordinator.styleLoads

            map.configuration.lineLook = MapLineLook(edgeMargin: 5.5, edgeOpacity: 1, hiddenWidth: 6, liesUnderLabels: true)
            try await waitUntil { coordinator.styleLoads > loads && coordinator.idlesSinceStyleLoad > 0 }

            #expect(number(try layer(host, "maqs-lines-casing-edge").lineOpacity) == 1)
            #expect(number(try layer(host, "maqs-lines-hidden").lineWidth) == 6)
            for chunk in 0..<2 {
                let edge = try layer(host, "maqs-track-0-\(chunk)-casing-edge")
                #expect(number(edge.lineOpacity) == 1 && number(edge.lineWidth) == 9.5, "chunk \(chunk)")
            }
            #expect(track.pointCount == 1_100)
            #expect(tap(host, at: place(-90, 0)) == [.track("track")], "the first chunk")
            #expect(tap(host, at: place(0, 0)) == [.track("track")], "the last one")
            #expect(tap(host, at: place(0, 80)) == [.line("line")])
            #expect(tap(host, at: place(-60, -80)) == [.marker("a")])
            #expect(tap(host, at: place(60, -80)) == [.marker("b")])
            let selected = host.mapView.visibleFeatures(in: host.mapView.bounds,
                                                        styleLayerIdentifiers: ["maqs-markers-selected"])
            #expect(selected.compactMap { $0.attribute(forKey: "maqs_id") as? String } == ["b"])

            try await host.redraw {
                track.append(run(from: 1, to: 100, up: 0, count: 100))
            } until: {
                tap(host, at: place(90, 0)) == [.track("track")]
            }
        }

        // MARK: Under the labels

        /// Every layer of the app's lines and of a track, also of a chunk that comes later, between the overlays' trails and
        /// the first label; the markers on top.
        @Test func underTheLabelsLinesAndTracksLieRightAboveTheTrails() async throws {
            let maqs = try await TestRegion.installEveryMapLayer(on: server, in: directory)
            let map = try TestRegion.mapShowingEveryOverlay(maqs, seams: seams)
            map.configuration.lineLook.liesUnderLabels = true
            let track = MapTrack(id: "track", segments: [run(from: -100, to: 0, up: 0, count: 100)])
            map.tracks = [track]
            let host = try await MapHost.show(map)
            defer { host.close() }
            try await host.waitForStyle { style in
                style.layer(withIdentifier: "maqs-places-test-names") != nil
                    && style.layer(withIdentifier: "maqs-track-0-0-line") != nil
            }
            track.append(run(from: 1, to: 100, up: 0, count: 1_000))

            let layers = try #require(host.mapView.style?.layers)
            let ids = layers.map(\.identifier)
            let trails = try #require(ids.firstIndex(of: "maqs-trails-test-selected"))
            let label = try #require(layers.firstIndex { $0 is MLNSymbolStyleLayer })
            #expect(ids[(trails + 1)..<label] == [
                "maqs-lines-hidden", "maqs-lines-casing-edge", "maqs-lines-casing", "maqs-lines-solid", "maqs-lines-active",
                "maqs-track-0-0-casing-edge", "maqs-track-0-1-casing-edge", "maqs-tracks-edges-top",
                "maqs-track-0-0-casing", "maqs-track-0-1-casing", "maqs-tracks-casings-top",
                "maqs-track-0-0-line", "maqs-track-0-1-line",
            ])
            #expect(!layers[label...].contains { $0 is MLNLineStyleLayer || $0 is MLNFillStyleLayer })
            // MapLibre has a layer of its own above them on a live map.
            #expect(layers[label...].map(\.identifier).filter { $0.hasPrefix("maqs-m") }
                == ["maqs-markers-ranked", "maqs-markers", "maqs-markers-selected", "maqs-moving"])
        }

        /// The pixels along a line and a track that each run through a label, the track by an append, and a tap on each
        /// label.
        @Test(arguments: [false, true])
        func labelsLieOverLinesAndTracksWhenTheLookSaysSo(underLabels: Bool) async throws {
            let map = try makeMap(MapConfiguration(
                style: labelled([place(0, 80), place(0, -80)]), lineLook: MapLineLook(liesUnderLabels: underLabels)))
            map.lines = [MapLine(id: "line", coordinates: run(from: -150, to: 150, up: 80), color: Color(uiColor: .green), width: 20)]
            let track = MapTrack(id: "track", segments: [run(from: -150, to: -100, up: -80)],
                                 color: Color(uiColor: .blue), width: 20)
            map.tracks = [track]
            let host = try await MapHost.show(map)
            defer { host.close() }
            // Without the `MapPixels` the map draws nothing more.
            let pixels = try MapPixels(host.mapView)
            defer { withExtendedLifetime(pixels) {} }
            host.mapView.setCenter(TestRegion.center, zoomLevel: 13, animated: false)
            try await host.waitUntilDrawn()
            func colors(from left: Int, to right: Int, up: Double) throws -> Set<Pixels.Color> {
                let drawn = try pixels.read()
                return Set(try (left...right).map {
                    try drawn.color(at: host.mapView.convert(place(Double($0), up), toPointTo: host.mapView))
                })
            }

            try await host.redraw {
                track.append(run(from: -99, to: 150, up: -80, count: 250))
            } until: {
                tap(host, at: place(0, -80)) == [.track("track")] && tap(host, at: place(140, -80)) == [.track("track")]
            }

            let onTheLine = try colors(from: -50, to: 50, up: 80), onTheTrack = try colors(from: -50, to: 50, up: -80)
            if underLabels {
                #expect(onTheLine.isSuperset(of: [Self.red, Self.green]))
                #expect(onTheTrack.isSuperset(of: [Self.red, Self.blue]))
            } else {
                #expect(onTheLine == [Self.green])
                #expect(onTheTrack == [Self.blue])
            }
            #expect(tap(host, at: place(0, 80)) == [.line("line")])
            #expect(tap(host, at: place(0, -80)) == [.track("track")])
        }

        /// The hits are topmost first, so a place comes before a line that lies under it.
        @Test(arguments: [false, true])
        func aTapReportsAPlaceAndTheLineInTheOrderTheyLie(underLabels: Bool) async throws {
            let maqs = try await TestRegion.installEveryMapLayer(on: server, in: directory)
            let file = try #require(await maqs.installedPack(TestRegion.id)?.files[.places]?.first { $0.role == nil }?.url)
            let places = try Places(files: [file])
            let region = try QueryArea(minLongitude: 12.21, minLatitude: 46.08, maxLongitude: 12.29, maxLatitude: 46.13)
            let marked = try #require(await places.places(in: region).first).coordinate
            let map = try TestRegion.mapShowingEveryOverlay(maqs, seams: seams)
            map.configuration.lineLook.liesUnderLabels = underLabels
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(marked, zoomLevel: 14, animated: false)
            try await host.waitForStyle { $0.layer(withIdentifier: "maqs-places-test-markers") != nil }
            try await host.waitUntilDrawn()

            try await host.redraw {
                map.lines = [MapLine(id: "line", coordinates: [-0.002, 0.002].map {
                    CLLocationCoordinate2D(latitude: marked.latitude, longitude: marked.longitude + $0)
                })]
            } until: {
                tap(host, at: marked).contains(.line("line"))
            }

            let hits = tap(host, at: marked)
            let line = try #require(hits.firstIndex(of: .line("line")))
            let place = try #require(hits.firstIndex { if case .place = $0 { true } else { false } })
            #expect((place < line) == underLabels)
        }

        // MARK: Still pictures

        /// The colours across a line, and along a hidden one and a label, in a picture with every value of the look far from
        /// its default.
        @Test(arguments: [false, true])
        func aStillPictureFollowsTheLook(dark: Bool) async throws {
            let look = MapLineLook(
                casingMargin: 10, edgeMargin: 20, edgeOpacity: 1, glowMargin: 30, glowOpacity: 1, glowBlur: 0,
                hiddenWidth: 12, hiddenOpacity: 1, liesUnderLabels: true)
            let snapshotter = try MapSnapshotter(
                maqs: TestRegion.maqs(on: server, layers: [.basemap], in: directory),
                configuration: MapConfiguration(style: labelled([place(0, 40)]), lineLook: look), seams: seams)
            NetworkTripwire.install()
            var request = MapSnapshotRequest(
                frame: .center(TestRegion.center, zoom: 13), size: CGSize(width: 300, height: 200), dark: dark,
                lines: [
                    MapLine(id: "line", coordinates: run(from: -130, to: 130, up: 40), glows: true,
                            color: Color(uiColor: .green), width: 6),
                    MapLine(id: "hidden", coordinates: run(from: -130, to: 130, up: -60), style: .hidden),
                ], drawsCredits: false)
            // As in `MapSnapshotTests`: the first picture of a process can take long on a CI runner.
            request.timeout = .seconds(60)
            let snapshot = try await snapshotter.snapshot(request)
            Attachment.record(try #require(snapshot.image.pngData()), named: "look-\(dark ? "dark" : "light").png")
            let pixels = try Pixels(snapshot.image)
            func color(_ right: Double, _ up: Double) throws -> Pixels.Color {
                try pixels.color(at: snapshot.point(for: place(right, up)))
            }
            func rgb(_ value: UInt32) -> Pixels.Color {
                Pixels.Color(red: UInt8(value >> 16 & 0xFF), green: UInt8(value >> 8 & 0xFF), blue: UInt8(value & 0xFF))
            }
            let palette = MapPalette.scheme(dark: dark), ground = rgb(0xFFFFFF)

            // From the middle: 3 points of the line, 8 of the casing, then the edge to 13 or the glow to 18.
            #expect(try color(-100, 40) == Self.green)
            #expect(try color(-100, 45.5) == rgb(palette.casing))
            #expect(try color(-100, 50.5) == (dark ? Self.green : rgb(palette.text)))
            #expect(try color(-100, 55.5) == (dark ? Self.green : ground))
            #expect(try color(-100, 61) == ground)
            // 6 points of the hidden line's dashes, with gaps between them.
            func along(_ up: Double) throws -> Set<Pixels.Color> { Set(try (-120...120).map { try color(Double($0), up) }) }
            #expect(try along(-60).isSuperset(of: [rgb(palette.text), ground]))
            #expect(try along(-55.5).contains(rgb(palette.text)))
            #expect(try along(-52.5) == [ground])
            #expect(Set(try (-50...50).map { try color(Double($0), 40) }).isSuperset(of: [Self.red, Self.green]))
        }
    }
}
#endif
