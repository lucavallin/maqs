#if canImport(MapLibre)
import CoreLocation
import MapLibre
import MaqsTestSupport
import Testing
import UIKit

@testable import MaqsCore
@testable import MaqsUI

extension SharedGatewaySuite {
    /// Markers an app draws itself, and the order markers lie in, on real MapLibre views whose pixels are read back.
    @MainActor @Suite(.timeLimit(.minutes(1))) struct MapArtworkTests {
        private let server = StubServer()
        private let directory: TemporaryDirectory

        init() throws {
            directory = try TemporaryDirectory()
            GatewayState.shared.resetForTesting()
            NetworkTripwire.reset()
        }

        private func seams() -> MapSeams {
            MapSeams(
                gatewaySession: server.configuration, connectivity: { AsyncStream { $0.yield(.online) } },
                gatewayReadInterval: .milliseconds(20))
        }

        /// `coordinate` moved by the given degrees.
        private func offset(_ coordinate: CLLocationCoordinate2D, lat: Double = 0, lon: Double = 0) -> CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: coordinate.latitude + lat, longitude: coordinate.longitude + lon)
        }

        private func point(_ host: MapHost, _ coordinate: CLLocationCoordinate2D) -> CGPoint {
            host.mapView.convert(coordinate, toPointTo: host.mapView)
        }

        /// The ids of the markers in the tiles MapLibre has drawn.
        private func drawnIDs(_ style: MLNStyle) -> Set<String> {
            let source = style.source(withIdentifier: "maqs-markers") as? MLNShapeSource
            return Set((source?.features(matching: nil) ?? []).compactMap { $0.attribute(forKey: "maqs_id") as? String })
        }

        private func artwork(_ color: UIColor, _ width: CGFloat = 40, _ height: CGFloat = 60) -> UIImage {
            UIGraphicsImageRenderer(size: CGSize(width: width, height: height)).image { context in
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            }
        }

        private static let red = Pixels.Color(red: 255, green: 0, blue: 0)
        private static let green = Pixels.Color(red: 0, green: 255, blue: 0)
        private static let blue = Pixels.Color(red: 0, green: 0, blue: 255)

        /// Shows `markers` on a map around `center`, with what its Metal view draws read back.
        private func show(
            _ markers: [MapMarker], at center: CLLocationCoordinate2D = TestRegion.center, zoom: Double = 13
        ) async throws -> (host: MapHost, map: MaqsMap, pixels: MapPixels) {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            map.markers = markers
            let host = try await MapHost.show(map)
            let pixels = try MapPixels(host.mapView)
            host.mapView.setCenter(center, zoomLevel: zoom, animated: false)
            try await host.waitUntilDrawn()
            return (host, map, pixels)
        }

        /// Runs `change` and waits until the map has drawn it.
        private func redraw(_ host: MapHost, _ change: () -> Void) async throws {
            let coordinator = host.coordinator
            let idles = coordinator.idlesSinceStyleLoad
            change()
            host.mapView.triggerRepaint()
            try await waitUntil { coordinator.idlesSinceStyleLoad > idles }
        }

        /// The colour `right` and `down` points from where `coordinate` is on the map.
        private func color(
            _ host: MapHost, _ pixels: MapPixels, _ coordinate: CLLocationCoordinate2D, right: CGFloat = 0, down: CGFloat = 0
        ) throws -> Pixels.Color {
            let place = point(host, coordinate)
            return try pixels.read().color(at: CGPoint(x: place.x + right, y: place.y + down))
        }

        @Test func artworkIsDrawnOnItsCoordinate() async throws {
            let center = TestRegion.center
            let (host, _, pixels) = try await show(
                [MapMarker(id: "pin", coordinate: center, content: .artwork(MarkerArtwork(image: artwork(.red), anchor: .bottom)))])
            defer { host.close() }

            #expect(try color(host, pixels, center, down: -10) == Self.red)
            #expect(try color(host, pixels, center, down: -58) == Self.red)
            #expect(try color(host, pixels, center, right: 18, down: -10) == Self.red)
            for (right, down) in [(0.0, 10.0), (0, -62), (22, -10), (-22, -10)] {
                #expect(try color(host, pixels, center, right: right, down: down) != Self.red, "\(right), \(down)")
            }
        }

        /// The red part stands on the coordinate, by its middle or its bottom edge, and the edge around it lies where
        /// it falls. A still picture draws it in the same place (`MapSnapshotTests`).
        @Test(arguments: [MarkerArtwork.Anchor.center, .bottom])
        func artworkStandsOnItsAlignmentRect(anchor: MarkerArtwork.Anchor) async throws {
            let center = TestRegion.center
            let (host, _, pixels) = try await show(
                [MapMarker(id: "pin", coordinate: center, content: .artwork(MarkerArtwork(image: ArtworkPlaces.image(), anchor: anchor)))])
            defer { host.close() }

            for (right, down, expected) in ArtworkPlaces.of(anchor) {
                #expect(try color(host, pixels, center, right: right, down: down) == (expected ? Self.red : Self.green),
                        "\(right), \(down)")
            }
        }

        /// A border between two tiles of the markers' source at zoom 13, near the region's centre, where a tile is 512
        /// points wide; `right` points to the right of it.
        private func border(right: Double = 0) -> CLLocationCoordinate2D {
            let tile = 360 / pow(2, 13.0)
            let longitude = (TestRegion.center.longitude / tile).rounded() * tile
            return CLLocationCoordinate2D(latitude: TestRegion.center.latitude, longitude: longitude + right * tile / 512)
        }

        /// Two artworks 20 points apart, side by side in one tile, one above the other, and on either side of a tile
        /// border: the later in the array is on top, whichever way round they stand, and a tap names it first.
        @Test(arguments: ["beside", "above", "across a border"])
        func theLaterMarkerIsOnTop(_ place: String) async throws {
            let point = 360 / pow(2, 13.0) / 512
            let (first, second) = switch place {
            case "beside": (offset(TestRegion.center, lon: -10 * point), offset(TestRegion.center, lon: 10 * point))
            case "above": (offset(TestRegion.center, lat: -7 * point), offset(TestRegion.center, lat: 7 * point))
            default: (border(right: -10), border(right: 10))
            }
            let middle = CLLocationCoordinate2D(latitude: (first.latitude + second.latitude) / 2,
                                                longitude: (first.longitude + second.longitude) / 2)
            let red = MapMarker(id: "red", coordinate: first, content: .artwork(MarkerArtwork(image: artwork(.red))))
            let blue = MapMarker(id: "blue", coordinate: second, content: .artwork(MarkerArtwork(image: artwork(.blue))))
            let (host, map, pixels) = try await show([red, blue], at: middle)
            defer { host.close() }
            var hits: [MapHit] = []
            map.onTap = { hits = $0.hits }

            #expect(try color(host, pixels, middle) == Self.blue)
            host.coordinator.tap(at: self.point(host, middle))
            #expect(hits == [.marker("blue"), .marker("red")])

            try await redraw(host) { map.markers = [blue, red] }

            #expect(try color(host, pixels, middle) == Self.red)
            host.coordinator.tap(at: self.point(host, middle))
            #expect(hits == [.marker("red"), .marker("blue")])
        }

        /// MapLibre draws a tile that comes later over the ones it has. The left marker is the later one in the array
        /// and its tile is there first: the map shows only that until it moves.
        @Test func theLaterMarkerIsOnTopOfOneInATileThatComesAfter() async throws {
            let (host, _, pixels) = try await show(pairAcrossTheBorder(), at: border(right: -260))
            defer { host.close() }

            try await redraw(host) { host.mapView.setCenter(border(), zoomLevel: 13, animated: false) }
            // The map may ask for one more frame once every tile has come.
            try await redraw(host) {}

            #expect(try color(host, pixels, border()) == Self.red)
        }

        /// Two markers on either side of a tile border, the left one the later in the array.
        private func pairAcrossTheBorder() -> [MapMarker] {
            [
                MapMarker(id: "blue", coordinate: border(right: 10), content: .artwork(MarkerArtwork(image: artwork(.blue)))),
                MapMarker(id: "red", coordinate: border(right: -10), content: .artwork(MarkerArtwork(image: artwork(.red)))),
            ]
        }

        /// Ends the running move and starts another, a slow turn, as each reading of the compass does to a map that follows
        /// it.
        private func startTurn(_ host: MapHost, step: Int, for duration: TimeInterval) {
            let camera = host.mapView.camera
            camera.heading = step.isMultiple(of: 2) ? 3 : 357
            host.mapView.setCamera(camera, withDuration: duration, animationTimingFunction: nil)
        }

        /// Starts a turn and waits for the next frame. Turns that follow one another keep the map from becoming idle.
        private func turn(_ host: MapHost, _ pixels: MapPixels, step: Int, for duration: TimeInterval) async throws {
            startTurn(host, step: step, for: duration)
            let frames = pixels.frames
            try await waitUntil { pixels.frames > frames }
        }

        /// The right marker's tile comes while the camera keeps moving. No idle says when it is there, so the end of a move
        /// puts the order right.
        @Test func aTileThatComesWhileTheMapIsNeverIdleIsPutInOrder() async throws {
            let (host, _, pixels) = try await show(pairAcrossTheBorder(), at: border(right: -260))
            defer { host.close() }
            let coordinator = host.coordinator
            let idles = coordinator.idlesSinceStyleLoad
            #expect(coordinator.markerOrderRepairs == 0, "one tile needs none")

            host.mapView.setCenter(border(), zoomLevel: 13, animated: false)
            var step = 0
            while coordinator.markerOrderRepairs == 0 {
                step += 1
                try await turn(host, pixels, step: step, for: 100)
            }
            try await turn(host, pixels, step: step + 1, for: 100)

            #expect(coordinator.idlesSinceStyleLoad == idles)
            #expect(try color(host, pixels, border()) == Self.red)
            #expect(coordinator.markerOrderRepairs == 1)
        }

        /// Putting the order right asks for a frame, and that frame ends in an idle: it must not ask for another.
        @Test func aMoveIsFollowedByOneRepairAndThenRest() async throws {
            let (host, _, pixels) = try await show(pairAcrossTheBorder(), at: border(right: -260))
            defer { host.close() }
            let coordinator = host.coordinator
            let idles = coordinator.idlesSinceStyleLoad

            try await redraw(host) { host.mapView.setCenter(border(), zoomLevel: 13, animated: false) }
            for _ in 1...5 { try await redraw(host) {} }

            #expect(coordinator.markerOrderRepairs == 1)
            // The move's, the repair's and the five asked for here.
            #expect(coordinator.idlesSinceStyleLoad - idles <= 7)
            #expect(try color(host, pixels, border()) == Self.red)
        }

        /// A map that follows the location and the heading ends a move at every fix and every turn of the phone, for
        /// hours. As long as no tile comes, that must not have the markers prepared again.
        @Test func movesInsideTheSameTilesRepairNothing() async throws {
            let (host, map, pixels) = try await show(pairAcrossTheBorder(), at: border())
            defer { host.close() }
            for _ in 1...2 { try await redraw(host) {} }
            let coordinator = host.coordinator
            let repairs = coordinator.markerOrderRepairs

            var headings: Set<Double> = []
            for step in 1...60 {
                try await turn(host, pixels, step: step, for: 0.3)
                headings.insert(map.camera.heading)
            }
            try await redraw(host) { host.mapView.setCenter(border(right: 5), zoomLevel: 13, animated: false) }

            #expect(headings.count > 30, "the moves ended")
            #expect(coordinator.markerOrderRepairs == repairs)
            #expect(try color(host, pixels, border()) == Self.red)
        }

        @Test func artworkSurvivesAChangeOfScheme() async throws {
            let center = TestRegion.center
            let asset = UIImageAsset()
            asset.register(artwork(.red), with: UITraitCollection(userInterfaceStyle: .light))
            asset.register(artwork(.blue), with: UITraitCollection(userInterfaceStyle: .dark))
            let adaptive = asset.image(with: UITraitCollection(userInterfaceStyle: .light))
            let other = offset(center, lat: 0.01)
            let (host, map, pixels) = try await show([
                MapMarker(id: "adaptive", coordinate: center, content: .artwork(MarkerArtwork(image: adaptive))),
                MapMarker(id: "plain", coordinate: other, content: .artwork(MarkerArtwork(image: artwork(.green)))),
            ])
            defer { host.close() }
            #expect(try color(host, pixels, center) == Self.red)
            #expect(try color(host, pixels, other) == Self.green)
            let coordinator = host.coordinator
            let loads = coordinator.styleLoads

            host.setInterfaceStyle(.dark)

            try await waitUntil {
                coordinator.styleLoads > loads && coordinator.loadedStyle == map.styles?.dark
                    && coordinator.idlesSinceStyleLoad > 0
            }
            #expect(try color(host, pixels, center) == Self.blue)
            #expect(try color(host, pixels, other) == Self.green)
        }

        @Test func anArtworkOfNoSizeIsLeftOutOfTheMap() async throws {
            let center = TestRegion.center
            let (host, _, pixels) = try await show([
                MapMarker(id: "empty", coordinate: center, content: .artwork(MarkerArtwork(image: UIImage()))),
                MapMarker(id: "red", coordinate: center, content: .artwork(MarkerArtwork(image: artwork(.red)))),
            ])
            defer { host.close() }
            let style = try #require(host.mapView.style)
            #expect(drawnIDs(style) == ["red"])
            #expect(try color(host, pixels, center) == Self.red)
        }

        /// A selected artwork is drawn as its other image, above the later markers.
        @Test func aSelectedArtworkShowsItsSelectedImageOnTop() async throws {
            let center = TestRegion.center
            let (host, map, pixels) = try await show([
                MapMarker(id: "a", coordinate: center,
                          content: .artwork(MarkerArtwork(image: artwork(.red), selectedImage: artwork(.green)))),
                MapMarker(id: "b", coordinate: center, content: .artwork(MarkerArtwork(image: artwork(.blue)))),
            ])
            defer { host.close() }
            #expect(try color(host, pixels, center) == Self.blue)
            try await redraw(host) { map.selectedMarkerID = "a" }
            #expect(try color(host, pixels, center) == Self.green)
        }

        @Test func aTapOnTheTopOfATallMarkerHitsIt() async throws {
            let center = TestRegion.center
            let (host, map, _) = try await show(
                [MapMarker(id: "pin", coordinate: center, content: .artwork(MarkerArtwork(image: artwork(.red), anchor: .bottom)))])
            defer { host.close() }
            var hits: [MapHit] = []
            map.onTap = { hits = $0.hits }
            let place = point(host, center)

            host.coordinator.tap(at: CGPoint(x: place.x, y: place.y - 50))
            #expect(hits == [.marker("pin")])
            host.coordinator.tap(at: CGPoint(x: place.x, y: place.y + 30))
            #expect(hits.isEmpty)
        }

        /// The shadow or glow around an artwork is no part of what a tap touches: here 38 points of it lie under the
        /// pin, farther down than the square around a tap reaches.
        @Test func aTapOnTheShadowOfAnArtworkMissesIt() async throws {
            let center = TestRegion.center
            let (host, map, _) = try await show(
                [MapMarker(id: "pin", coordinate: center, content: .artwork(MarkerArtwork(image: ArtworkPlaces.image(), anchor: .bottom)))])
            defer { host.close() }
            var hits: [MapHit] = []
            map.onTap = { hits = $0.hits }
            let place = point(host, center)

            host.coordinator.tap(at: CGPoint(x: place.x, y: place.y + 30))
            #expect(hits.isEmpty)
            host.coordinator.tap(at: CGPoint(x: place.x, y: place.y - 50))
            #expect(hits == [.marker("pin")])
        }

        /// VoiceOver's frame is over the middle of what is drawn, and activating it taps the marker.
        @Test func voiceOverReachesAnArtworkWhereItIsDrawn() async throws {
            let center = TestRegion.center
            let tall = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 220)).image { context in
                UIColor.red.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 40, height: 200))
            }.withAlignmentRectInsets(UIEdgeInsets(top: 0, left: 0, bottom: 20, right: 0))
            let (host, map, _) = try await show([MapMarker(
                id: "pin", coordinate: center, content: .artwork(MarkerArtwork(image: tall, anchor: .bottom)), label: "Hut")])
            defer { host.close() }
            var hits: [MapHit] = []
            map.onTap = { hits = $0.hits }

            let view = host.mapView
            let elements = (0..<view.accessibilityElementCount()).compactMap {
                view.accessibilityElement(at: $0) as? UIAccessibilityElement
            }
            let element = try #require(elements.first { $0.accessibilityLabel == "Hut" })
            let place = point(host, center)
            #expect(abs(element.accessibilityFrameInContainerSpace.midX - place.x) < 1)
            #expect(abs(element.accessibilityFrameInContainerSpace.midY - (place.y - 100)) < 1)
            #expect(element.accessibilityActivate())
            #expect(hits == [.marker("pin")])
        }
    }
}
#endif
