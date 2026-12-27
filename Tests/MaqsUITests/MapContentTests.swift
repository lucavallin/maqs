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
    /// The app's lines and markers, the selected trail and taps, on real MapLibre views. The overlays come from the
    /// installed `test` region; tiles outside it go to a stub server that answers 404.
    @MainActor @Suite(.timeLimit(.minutes(1))) struct MapContentTests {
        private let server = StubServer()
        private let directory: TemporaryDirectory
        /// The `test` region's box, `[12.21, 46.08, 12.29, 46.13]`.
        private let box: QueryArea

        init() throws {
            directory = try TemporaryDirectory()
            box = try QueryArea(minLongitude: 12.21, minLatitude: 46.08, maxLongitude: 12.29, maxLatitude: 46.13)
            GatewayState.shared.resetForTesting()
            NetworkTripwire.reset()
        }

        private func seams(_ connectivity: Connectivity = .online) -> MapSeams {
            MapSeams(
                gatewaySession: server.configuration, connectivity: { AsyncStream { $0.yield(connectivity) } },
                gatewayReadInterval: .milliseconds(20))
        }

        /// `coordinate` moved by the given degrees.
        private func offset(_ coordinate: CLLocationCoordinate2D, lat: Double = 0, lon: Double = 0) -> CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: coordinate.latitude + lat, longitude: coordinate.longitude + lon)
        }

        /// The features of a content source in the tiles MapLibre has drawn, by `maqs_id`: one that crosses a tile edge
        /// comes back once per tile. The source's `shape` cannot tell: MapLibre holds the wrapper of a source from the
        /// style JSON weakly, so every lookup makes a new one, without the shape set on the last.
        private func features(_ style: MLNStyle, _ source: String) -> [String: any MLNFeature] {
            let all = (style.source(withIdentifier: source) as? MLNShapeSource)?.features(matching: nil) ?? []
            return Dictionary(all.compactMap { feature in
                (feature.attribute(forKey: "maqs_id") as? String).map { ($0, feature) }
            }, uniquingKeysWith: { first, _ in first })
        }

        /// The image names the drawn features of `maqs-markers` refer to.
        private func markerImageNames(_ style: MLNStyle) -> [String] {
            features(style, "maqs-markers").values.compactMap { $0.attribute(forKey: "maqs_image") as? String }
        }

        /// The filter of the test region's selected-trail layer, as style JSON.
        private func selectionFilter(_ host: MapHost) throws -> NSArray? {
            let layer = try #require(host.mapView.style?.layer(withIdentifier: "maqs-trails-test-selected") as? MLNLineStyleLayer)
            return layer.predicate?.mgl_jsonExpressionObject as? NSArray
        }

        /// The installed file of `layer`'s reader (not the overlay).
        private func readerFile(_ maqs: Maqs, _ layer: Layer) async throws -> URL {
            try #require(await maqs.installedPack(TestRegion.id)?.files[layer]?.first { $0.role == nil }?.url)
        }

        /// The first trail `MaqsData` lists in the region, and a point of its path inside the region's box.
        private func firstTrail(_ trails: Trails) async throws -> (TrailSummary, CLLocationCoordinate2D) {
            let first = try #require(await trails.trails(in: box).first)
            let trail = try #require(await trails.trail(region: first.region, featureID: first.featureID))
            let inside = trail.path.joined().filter {
                (box.minLatitude...box.maxLatitude).contains($0.latitude)
                    && (box.minLongitude...box.maxLongitude).contains($0.longitude)
            }
            try #require(!inside.isEmpty, "the first trail has no point inside the test region")
            return (first, inside[inside.count / 2])
        }

        private func point(_ host: MapHost, _ coordinate: CLLocationCoordinate2D) -> CGPoint {
            host.mapView.convert(coordinate, toPointTo: host.mapView)
        }

        @Test func contentSurvivesAStyleLoad() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(accent: .orange), seams: seams())
            let center = TestRegion.center
            map.lines = [
                MapLine(id: "route", coordinates: [offset(center, lon: -0.01), offset(center, lon: 0.01)]),
                MapLine(id: "track", coordinates: [offset(center, lat: -0.01), offset(center, lat: 0.01)], style: .hidden),
            ]
            map.activeLineID = "route"
            map.markers = [
                MapMarker(id: "start", coordinate: offset(center, lon: -0.01), content: .count(1)),
                MapMarker(id: "trail", coordinate: center, content: .plate("926"), label: "Col Visentin"),
                MapMarker(id: "end", coordinate: offset(center, lon: 0.01), isHidden: true),
            ]
            map.selectedMarkerID = "start"
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(center, zoomLevel: 13, animated: false)
            try await host.waitUntilDrawn()
            let coordinator = host.coordinator
            #expect(coordinator.loadedStyle == map.styles?.light)
            let lightNames = Set(markerImageNames(try #require(host.mapView.style)))
            let loads = coordinator.styleLoads

            host.setInterfaceStyle(.dark)

            try await waitUntil {
                coordinator.styleLoads > loads && coordinator.loadedStyle == map.styles?.dark
                    && coordinator.idlesSinceStyleLoad > 0
            }
            let style = try #require(host.mapView.style)
            #expect(features(style, "maqs-lines").count == 2)
            #expect(features(style, "maqs-markers").count == 3)
            let darkNames = markerImageNames(style)
            #expect(darkNames.count == 3)
            #expect(lightNames.count == 3 && lightNames.isDisjoint(with: darkNames))
            for name in darkNames {
                #expect(style.image(forName: name) != nil, "\(name) is not in the style")
            }
            let accent = UIColor(Color.orange).resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
            #expect(darkNames.contains(MarkerImages.name(for: .count(1), hidden: false, selected: true, accent: accent, dark: true)))
            for kind in MarkerImages.placeKinds + ["other"] {
                #expect(style.image(forName: MarkerImages.placeKindName(kind, dark: true)) != nil)
            }
            #expect(style.image(forName: MarkerImages.plateName(dark: true)) != nil)
        }

        @Test func changedContentReplacesTheShapesWithoutAStyleLoad() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            let host = try await MapHost.show(map)
            defer { host.close() }
            let center = TestRegion.center
            host.mapView.setCenter(center, zoomLevel: 13, animated: false)
            try await host.waitUntilDrawn()
            let coordinator = host.coordinator
            let loads = coordinator.styleLoads
            let style = try #require(host.mapView.style)

            try await host.redraw {
                map.lines = [MapLine(id: "route", coordinates: [center, offset(center, lon: 0.01)])]
                map.markers = [MapMarker(id: "a", coordinate: center), MapMarker(id: "b", coordinate: offset(center, lat: 0.01))]
                map.selectedMarkerID = "b"
            } until: {
                !features(style, "maqs-lines").isEmpty && !features(style, "maqs-markers").isEmpty
            }

            #expect(features(style, "maqs-lines").count == 1)
            let names = markerImageNames(style)
            #expect(names.count == 2 && Set(names).count == 2)
            for name in names {
                #expect(style.image(forName: name) != nil, "\(name) is not in the style")
            }
            #expect(host.coordinator.styleLoads == loads)
        }

        /// The features the given layers draw in the view, as their `maqs_id`s.
        private func drawnIDs(_ host: MapHost, _ layers: Set<String>) -> Set<String> {
            Set(host.mapView.visibleFeatures(in: host.mapView.bounds, styleLayerIdentifiers: layers).compactMap {
                $0.attribute(forKey: "maqs_id") as? String
            })
        }

        @Test func aDynamicColourFollowsTheColourScheme() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            let center = TestRegion.center
            let adaptive = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .blue : .red })
            map.lines = [
                MapLine(id: "own", coordinates: [offset(center, lon: -0.01), offset(center, lon: 0.01)], color: adaptive),
                MapLine(id: "plain", coordinates: [offset(center, lat: -0.01), offset(center, lat: 0.01)]),
            ]
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(center, zoomLevel: 13, animated: false)
            try await host.waitUntilDrawn()
            let coordinator = host.coordinator
            let light = features(try #require(host.mapView.style), "maqs-lines")
            #expect(light["own"]?.attribute(forKey: "maqs_color") as? String == "#FF0000")
            #expect(light.keys.contains("plain") && light["plain"]?.attribute(forKey: "maqs_color") == nil)
            let loads = coordinator.styleLoads

            host.setInterfaceStyle(.dark)

            try await waitUntil {
                coordinator.styleLoads > loads && coordinator.loadedStyle == map.styles?.dark
                    && coordinator.idlesSinceStyleLoad > 0
            }
            let dark = features(try #require(host.mapView.style), "maqs-lines")
            #expect(dark["own"]?.attribute(forKey: "maqs_color") as? String == "#0000FF")
            #expect(dark.keys.contains("plain") && dark["plain"]?.attribute(forKey: "maqs_color") == nil)
        }

        /// Of two lines with one id the last wins, and so does its colour, or its having none.
        @Test func aReplacedLinesColourDoesNotStay() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            let center = TestRegion.center
            let path = [offset(center, lon: -0.01), offset(center, lon: 0.01)]
            map.lines = [
                MapLine(id: "a", coordinates: path, color: .red), MapLine(id: "a", coordinates: path),
                MapLine(id: "b", coordinates: path), MapLine(id: "b", coordinates: path, color: Color(uiColor: .green)),
            ]
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(center, zoomLevel: 13, animated: false)
            try await host.waitUntilDrawn()

            let drawn = features(try #require(host.mapView.style), "maqs-lines")
            #expect(drawn.keys.sorted() == ["a", "b"])
            #expect(drawn["a"]?.attribute(forKey: "maqs_color") == nil)
            #expect(drawn["b"]?.attribute(forKey: "maqs_color") as? String == "#00FF00")
        }

        @Test func aLineWithoutACasingIsDrawnWithoutOne() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            let center = TestRegion.center
            map.lines = [
                MapLine(id: "bare", coordinates: [offset(center, lon: -0.01), offset(center, lon: 0.01)], hasCasing: false),
                MapLine(id: "cased", coordinates: [offset(center, lat: -0.01), offset(center, lat: 0.01)], width: 12),
            ]
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(center, zoomLevel: 13, animated: false)
            try await host.waitUntilDrawn()

            #expect(drawnIDs(host, ["maqs-lines-solid"]) == ["bare", "cased"])
            #expect(drawnIDs(host, ["maqs-lines-casing"]) == ["cased"])
            #expect(drawnIDs(host, ["maqs-lines-casing-edge"]) == ["cased"])
        }

        /// The markers the map already shows, with the same selection, set no new data: the source keeps what the test
        /// put there.
        @Test func markersAsShownLeaveTheSourceAlone() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            let center = TestRegion.center
            let markers = [
                MapMarker(id: "a", coordinate: center, content: .count(1), label: "A"),
                MapMarker(id: "b", coordinate: offset(center, lat: 0.01)),
            ]
            map.markers = markers
            map.selectedMarkerID = "a"
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(center, zoomLevel: 13, animated: false)
            try await host.waitUntilDrawn()
            let style = try #require(host.mapView.style)
            try #require(features(style, "maqs-markers").count == 2)
            let source = try #require(style.source(withIdentifier: "maqs-markers") as? MLNShapeSource)
            let empty = MLNShapeCollectionFeature(shapes: [])
            try await host.redraw { source.shape = empty }
            try #require(features(style, "maqs-markers").isEmpty)

            try await host.redraw { map.markers = markers }

            #expect(source.shape === empty, "the map set the markers it already showed again")
            #expect(features(style, "maqs-markers").isEmpty)
        }

        /// A style load drops the markers' data even when their images keep their names, as with a new label language,
        /// so the markers are set again.
        @Test func markersComeBackAfterAStyleLoadThatKeepsTheirImages() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(labelLanguage: "it"), seams: seams())
            let center = TestRegion.center
            map.markers = [
                MapMarker(id: "a", coordinate: center, content: .count(1)),
                MapMarker(id: "b", coordinate: offset(center, lat: 0.01)),
            ]
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(center, zoomLevel: 13, animated: false)
            try await host.waitUntilDrawn()
            let coordinator = host.coordinator
            let before = Set(markerImageNames(try #require(host.mapView.style)))
            try #require(before.count == 2)
            let loads = coordinator.styleLoads

            map.configuration.labelLanguage = "de"

            try await waitUntil { coordinator.styleLoads > loads && coordinator.idlesSinceStyleLoad > 0 }
            let style = try #require(host.mapView.style)
            #expect(features(style, "maqs-markers").count == 2)
            #expect(Set(markerImageNames(style)) == before)
            for name in before {
                #expect(style.image(forName: name) != nil, "\(name) is not in the style")
            }
        }

        /// A marker image stays in the style only while a marker shows it; the overlays' images stay.
        @Test func imagesOfMarkersNoLongerShownLeaveTheStyle() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            let center = TestRegion.center
            map.markers = (1...50).map {
                MapMarker(id: "m\($0)", coordinate: offset(center, lat: Double($0) * 0.0002), content: .count($0))
            }
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(center, zoomLevel: 13, animated: false)
            try await host.waitUntilDrawn()
            let coordinator = host.coordinator
            let style = try #require(host.mapView.style)
            let accent = map.accentColor(dark: false)
            let names = (1...50).map {
                MarkerImages.name(for: .count($0), hidden: false, selected: false, accent: accent, dark: false)
            }
            try #require(names.allSatisfy { style.image(forName: $0) != nil }, "the 50 marker images are not in the style")
            let loads = coordinator.styleLoads

            try await host.redraw { map.markers = Array(map.markers.prefix(1)) }

            #expect(coordinator.styleLoads == loads)
            #expect(features(style, "maqs-markers").keys.sorted() == ["m1"])
            #expect(style.image(forName: names[0]) != nil)
            let left = names.dropFirst().filter { style.image(forName: $0) != nil }
            #expect(left.isEmpty, "\(left.count) images of markers no longer shown are still in the style")
            for kind in MarkerImages.placeKinds + ["other"] {
                #expect(style.image(forName: MarkerImages.placeKindName(kind, dark: false)) != nil)
            }
            #expect(style.image(forName: MarkerImages.plateName(dark: false)) != nil)
        }

        /// VoiceOver cannot see what MapLibre draws, so each drawn marker is a button among the map's accessibility
        /// children; activating it reports a tap on it.
        @Test func drawnMarkersAreButtonsVoiceOverCanActivate() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            let center = TestRegion.center
            map.markers = [MapMarker(id: "peak", coordinate: center, label: "Monte Pizzoc", rank: 2565)]
            var taps: [MapTap] = []
            map.onTap = { taps.append($0) }
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(center, zoomLevel: 13, animated: false)
            try await host.waitUntilDrawn()

            let view = host.mapView
            let children = (0..<view.accessibilityElementCount()).compactMap { view.accessibilityElement(at: $0) as? NSObject }
            #expect(children.filter { $0.accessibilityLabel == "Monte Pizzoc" }.count == 1, "MapLibre adds no button of its own")
            let marker = try #require(children.first { $0.accessibilityLabel == "Monte Pizzoc" })
            #expect(marker.accessibilityTraits.contains(.button))
            #expect(marker.accessibilityActivate())
            #expect(taps.first?.hits.contains(.marker("peak")) == true)
        }

        /// A marker the app does nothing with is read beside those that are buttons, with nothing to activate. A finger on
        /// it is reported all the same, and a marker can change from the one to the other.
        @Test func aMarkerReadAsTextIsNoButton() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            let center = TestRegion.center
            func start(readsAsText: Bool) -> MapMarker {
                MapMarker(id: "start", coordinate: center, label: "Start", readsAsText: readsAsText)
            }
            let hut = MapMarker(id: "hut", coordinate: CLLocationCoordinate2D(latitude: center.latitude + 0.01,
                                                                              longitude: center.longitude), label: "Hut")
            map.markers = [start(readsAsText: true), hut]
            var taps: [MapTap] = []
            map.onTap = { taps.append($0) }
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(center, zoomLevel: 13, animated: false)
            try await host.waitUntilDrawn()
            func element(_ label: String) throws -> MarkerAccessibilityElement {
                try #require((0..<host.mapView.accessibilityElementCount()).lazy.compactMap {
                    host.mapView.accessibilityElement(at: $0) as? MarkerAccessibilityElement
                }.first { $0.accessibilityLabel == label })
            }

            let text = try element("Start")
            #expect(text.accessibilityTraits == .staticText)
            #expect(!text.accessibilityActivate())
            #expect(taps.isEmpty)
            #expect(try element("Hut").accessibilityTraits == .button)
            host.coordinator.tap(at: host.mapView.convert(center, toPointTo: host.mapView))
            #expect(taps.first?.hits == [.marker("start")])

            try await host.redraw { map.markers = [start(readsAsText: false), hut] }
            #expect(try element("Start").accessibilityTraits == .button)
            #expect(try element("Start").accessibilityActivate())
        }

        /// With no network and nothing installed every tile fails, and MapLibre is never idle. A list VoiceOver asked for
        /// before the first marker was drawn must not stay empty, though the camera and the markers stay as they are.
        @Test func markersDrawnAfterVoiceOverLookedAreListedOffline() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams(.offline))
            map.markers = [MapMarker(id: "peak", coordinate: TestRegion.center, label: "Monte Pizzoc")]
            map.show(TestRegion.center, zoom: 13)
            let host = try await MapHost.show(map)
            defer { host.close() }
            let coordinator = host.coordinator
            func listed() -> [String] {
                (0..<host.mapView.accessibilityElementCount()).compactMap {
                    (host.mapView.accessibilityElement(at: $0) as? MarkerAccessibilityElement)?.accessibilityLabel
                }
            }
            try await host.waitForStyle { _ in true }
            try #require(listed().isEmpty, "the marker was drawn already")

            // Asks what is drawn without the view's list, which the look above has made.
            while coordinator.markerAccessibilityElements().isEmpty {
                try Task.checkCancellation()
                await Task.yield()
            }

            #expect(listed() == ["Monte Pizzoc"])
            #expect(coordinator.idlesSinceStyleLoad == 0, "the map was idle, which proves nothing about one that is not")
        }

        /// A drawn marker with no label is read by the plate it shows, which its data carries to VoiceOver's button,
        /// not by its id.
        @Test func aDrawnMarkerWithNoLabelIsReadByThePlateItShows() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            map.markers = [MapMarker(id: "6F1C2A", coordinate: TestRegion.center, content: .plate("926"))]
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(TestRegion.center, zoomLevel: 13, animated: false)
            try await host.waitUntilDrawn()

            let view = host.mapView
            let labels = (0..<view.accessibilityElementCount()).compactMap {
                (view.accessibilityElement(at: $0) as? NSObject)?.accessibilityLabel
            }
            #expect(labels.contains("926"))
            #expect(!labels.contains("6F1C2A"))
        }

        @Test func aTapOnAFixtureTrailReturnsTheRowMaqsDataReads() async throws {
            let maqs = try await TestRegion.install(on: server, layers: [.basemap, .trails], in: directory)
            let trails = try Trails(files: [try await readerFile(maqs, .trails)])
            let (first, onTrail) = try await firstTrail(trails)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            map.overlays = MapOverlays(trails: true)
            var taps: [MapTap] = []
            map.onTap = { taps.append($0) }
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(onTrail, zoomLevel: 14, animated: false)
            try await host.waitForStyle { $0.layer(withIdentifier: "maqs-trails-test-line") != nil }
            try await host.waitUntilDrawn()

            host.coordinator.tap(at: point(host, onTrail))

            let tap = try #require(taps.first)
            #expect(taps.count == 1)
            #expect(abs(tap.coordinate.latitude - onTrail.latitude) < 1e-5)
            #expect(abs(tap.coordinate.longitude - onTrail.longitude) < 1e-5)
            let features = tap.hits.compactMap { hit -> OverlayFeature? in
                if case .trail(let feature) = hit { feature } else { nil }
            }
            #expect(Set(features).count == features.count, "a trail is hit once, whatever the tiles")
            let feature = try #require(features.first { $0.featureID == first.featureID })
            #expect(feature.region == "test")
            let read = try #require(await trails.trail(region: feature.region, featureID: feature.featureID))
            #expect(read.summary.id == first.id)
        }

        @Test func aTapOnAFixturePlaceReturnsTheRowMaqsDataReads() async throws {
            let maqs = try await TestRegion.install(on: server, layers: [.basemap, .places], in: directory)
            let places = try Places(files: [try await readerFile(maqs, .places)])
            let first = try #require(await places.places(in: box).first)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            map.overlays = MapOverlays(places: nil)
            var taps: [MapTap] = []
            map.onTap = { taps.append($0) }
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(first.coordinate, zoomLevel: 14, animated: false)
            try await host.waitForStyle { $0.layer(withIdentifier: "maqs-places-test-markers") != nil }
            try await host.waitUntilDrawn()

            host.coordinator.tap(at: point(host, first.coordinate))

            let hits = try #require(taps.first).hits
            #expect(hits.contains(.place(OverlayFeature(region: "test", featureID: first.featureID))))
            #expect(!hits.contains { if case .trail = $0 { true } else { false } })
            let read = try #require(await places.place(region: "test", featureID: first.featureID))
            #expect(read == first)
        }

        /// Settlements are a name only, below the base map's labels. Where the overlay draws a name, a tap on it reports
        /// the place. Where the base map labels the same settlement, the overlay's name gives way and draws nothing to
        /// tap, so the test taps a name the overlay drew, at zoom 12, below the base map's hamlet labels (zoom 13).
        @Test func aTapOnAFixtureSettlementNameReturnsThePlace() async throws {
            let maqs = try await TestRegion.install(on: server, layers: [.basemap, .places], in: directory)
            let places = try Places(files: [try await readerFile(maqs, .places)])
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            map.overlays = MapOverlays(places: nil)
            var taps: [MapTap] = []
            map.onTap = { taps.append($0) }
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(TestRegion.center, zoomLevel: 12, animated: false)
            try await host.waitForStyle { $0.layer(withIdentifier: "maqs-places-test-names") != nil }
            try await host.waitUntilDrawn()
            let names = host.mapView.visibleFeatures(in: host.mapView.bounds, styleLayerIdentifiers: ["maqs-places-test-names"])
            let drawn = try #require(names.first, "the overlay drew no settlement name")
            let featureID = try #require((drawn.attribute(forKey: "id") as? NSNumber)?.int64Value)

            host.coordinator.tap(at: point(host, drawn.coordinate))

            let hits = try #require(taps.first).hits
            #expect(hits.contains(.place(OverlayFeature(region: "test", featureID: featureID))))
            let read = try #require(await places.place(region: "test", featureID: featureID))
            #expect([PlaceKind.village, .hamlet, .isolatedDwelling].contains(read.kind))
        }

        @Test func aSelectedTrailIsDrawnInTheAccentLayerOnly() async throws {
            let maqs = try await TestRegion.install(on: server, layers: [.basemap, .trails], in: directory)
            let trails = try Trails(files: [try await readerFile(maqs, .trails)])
            let (first, onTrail) = try await firstTrail(trails)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            map.overlays = MapOverlays(trails: true)
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(onTrail, zoomLevel: 14, animated: false)
            try await host.waitForStyle { $0.layer(withIdentifier: "maqs-trails-test-selected") != nil }
            try await host.waitUntilDrawn()
            let coordinator = host.coordinator
            #expect(try selectionFilter(host) == ["==", ["get", "id"], -1])
            let idles = coordinator.idlesSinceStyleLoad

            map.selectedOverlayFeature = OverlayFeature(region: "test", featureID: first.featureID)

            #expect(try selectionFilter(host) == ["==", ["get", "id"], first.featureID])
            try await waitUntil { coordinator.idlesSinceStyleLoad > idles }
            let drawn = host.mapView.visibleFeatures(in: host.mapView.bounds, styleLayerIdentifiers: ["maqs-trails-test-selected"])
            #expect(!drawn.isEmpty)
            #expect(drawn.allSatisfy { ($0.attribute(forKey: "id") as? NSNumber)?.int64Value == first.featureID })

            map.selectedOverlayFeature = OverlayFeature(region: "veneto", featureID: first.featureID)
            #expect(try selectionFilter(host) == ["==", ["get", "id"], -1])

            map.selectedOverlayFeature = OverlayFeature(region: "test", featureID: first.featureID)
            let loads = coordinator.styleLoads
            host.setInterfaceStyle(.dark)
            try await waitUntil { coordinator.styleLoads > loads && coordinator.loadedStyle == map.styles?.dark }
            #expect(try selectionFilter(host) == ["==", ["get", "id"], first.featureID])

            map.selectedOverlayFeature = nil
            #expect(try selectionFilter(host) == ["==", ["get", "id"], -1])
        }

        @Test func aTapOnAMarkerAndALineReturnsBothTopmostFirst() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            let center = TestRegion.center
            map.lines = [MapLine(id: "route", coordinates: [offset(center, lon: -0.02), offset(center, lon: 0.02)])]
            map.markers = [MapMarker(id: "summit", coordinate: center)]
            var taps: [MapTap] = []
            map.onTap = { taps.append($0) }
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(center, zoomLevel: 14, animated: false)
            try await host.waitUntilDrawn()

            host.coordinator.tap(at: point(host, center))
            host.coordinator.tap(at: CGPoint(x: 30, y: 30))

            #expect(taps.map(\.hits) == [[.marker("summit"), .line("route")], []])
        }

        @Test func theMapHasASingleTapRecognizerOfItsOwn() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            let host = try await MapHost.show(map)
            defer { host.close() }

            let recognizer = host.coordinator.tapRecognizer
            #expect(recognizer.view === host.mapView)
            #expect(recognizer.numberOfTapsRequired == 1 && recognizer.numberOfTouchesRequired == 1)
            #expect(recognizer.isEnabled)
        }
    }
}
#endif
