#if canImport(MapLibre)
import CoreLocation
import MapLibre
import MaqsTestSupport
import Testing
import UIKit

@testable import MaqsCore
@testable import MaqsUI

extension SharedGatewaySuite {
    /// The one marker that moves, on real MapLibre views whose pixels are read back.
    @MainActor @Suite(.timeLimit(.minutes(1))) struct MapMovingMarkerTests {
        /// An image that counts how often the package looks at it: whatever is made of it, a size, a name or a picture,
        /// starts from its configuration.
        private final class WatchedImage: UIImage, @unchecked Sendable {
            // Only the main actor reads the image in these tests, which is why `@unchecked` holds.
            nonisolated(unsafe) private(set) var reads = 0

            override var configuration: UIImage.Configuration? {
                reads += 1
                return super.configuration
            }
        }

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

        /// The coordinate `right` and `up` points from the middle of a map at zoom 13.
        private func place(right: Double = 0, up: Double = 0) -> CLLocationCoordinate2D {
            let point = 360 / pow(2, 13.0) / 512
            return CLLocationCoordinate2D(
                latitude: center.latitude + up * point * cos(center.latitude * .pi / 180),
                longitude: center.longitude + right * point)
        }

        private func square(_ color: UIColor, side: CGFloat = 30) -> UIImage {
            UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { context in
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            }
        }

        private func marker(_ id: String, _ image: UIImage, at coordinate: CLLocationCoordinate2D) -> MapMarker {
            MapMarker(id: id, coordinate: coordinate, content: .artwork(MarkerArtwork(image: image)))
        }

        /// Shows a map set up by `prepare`, at zoom 13, with what its Metal view draws read back. Without the `MapPixels`
        /// the map draws nothing more, so a test holds on to it.
        private func show(_ prepare: (MaqsMap) -> Void) async throws -> (host: MapHost, map: MaqsMap, pixels: MapPixels) {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: MapSeams(
                gatewaySession: server.configuration, connectivity: { AsyncStream { $0.yield(.online) } },
                gatewayReadInterval: .milliseconds(20)))
            prepare(map)
            let host = try await MapHost.show(map)
            let pixels = try MapPixels(host.mapView)
            host.mapView.setCenter(center, zoomLevel: 13, animated: false)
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

        private func nextFrame(_ host: MapHost, _ pixels: MapPixels) async throws {
            let frames = pixels.frames
            host.mapView.triggerRepaint()
            try await waitUntil { pixels.frames > frames }
        }

        private func color(_ host: MapHost, _ pixels: MapPixels, _ coordinate: CLLocationCoordinate2D) throws -> Pixels.Color {
            try pixels.read().color(at: host.mapView.convert(coordinate, toPointTo: host.mapView))
        }

        /// What a source holds in the tiles MapLibre has drawn; a marker by a tile's edge can come back twice.
        private func features(_ host: MapHost, _ source: String) -> [any MLNFeature] {
            (host.mapView.style?.source(withIdentifier: source) as? MLNShapeSource)?.features(matching: nil) ?? []
        }

        /// Whether the moving marker is drawn at `coordinate` and nowhere else, to a tile's precision.
        private func isMoving(_ host: MapHost, at coordinate: CLLocationCoordinate2D) -> Bool {
            let drawn = features(host, "maqs-moving")
            return !drawn.isEmpty && drawn.allSatisfy {
                abs($0.coordinate.latitude - coordinate.latitude) < 1e-5
                    && abs($0.coordinate.longitude - coordinate.longitude) < 1e-5
            }
        }

        private func movingImageName(_ host: MapHost) throws -> String {
            try #require(features(host, "maqs-moving").first?.attribute(forKey: "maqs_image") as? String)
        }

        @Test func itIsDrawnOnTopOfASelectedMarker() async throws {
            let (host, _, pixels) = try await show { map in
                map.markers = [marker("red", square(.red), at: center)]
                map.selectedMarkerID = "red"
                map.movingMarker = marker("position", square(.blue), at: center)
            }
            defer { host.close() }
            #expect(try color(host, pixels, center) == Self.blue)
        }

        /// The markers' source is emptied behind the map's back, and the moving marker's image painted over: whatever set
        /// one of them again would show.
        @Test func movingItLeavesTheOtherMarkersAlone() async throws {
            let shared = square(.red)
            let watched = WatchedImage(cgImage: try #require(square(.blue).cgImage), scale: 3, orientation: .up)
            let (host, map, pixels) = try await show { map in
                map.markers = (0..<100).map {
                    marker("m\($0)", shared, at: place(right: Double($0 % 10) * 40 - 180, up: Double($0 / 10) * 50 - 225))
                }
                map.movingMarker = marker("position", watched, at: center)
            }
            defer { host.close() }
            for _ in 1...2 { try await redraw(host) {} }
            let coordinator = host.coordinator
            let style = try #require(host.mapView.style)
            #expect(isMoving(host, at: center))
            let name = try movingImageName(host)
            try #require(coordinator.markerOrder.isAtStake(for: coordinator.unrankedMarkers, zoom: 13), "one tile holds all markers")
            let source = try #require(style.source(withIdentifier: "maqs-markers") as? MLNShapeSource)
            try await redraw(host) { source.shape = MLNShapeCollectionFeature(shapes: []) }
            try #require(features(host, "maqs-markers").isEmpty)
            style.setImage(square(.green), forName: name)
            let (repairs, reads, frames) = (coordinator.markerOrderRepairs, watched.reads, pixels.frames)
            try #require(reads > 0)

            for step in 1...300 {
                map.movingMarker = marker("position", watched, at: place(right: Double(step) / 3))
                if step.isMultiple(of: 30) { try await redraw(host) {} }
            }

            #expect(pixels.frames > frames)
            #expect(isMoving(host, at: place(right: 100)))
            #expect(features(host, "maqs-markers").isEmpty, "a move set the other markers again")
            #expect(coordinator.markerOrderRepairs == repairs, "a move had the other markers put in order")
            #expect(watched.reads == reads, "a move looked at the image")
            #expect(try movingImageName(host) == name)
            let image = try #require(style.image(forName: name))
            #expect(try Pixels(image).colors == [Self.green], "a move added the image again")
        }

        // MARK: The other markers meanwhile

        /// The coordinate `right` points beside a border between two tiles at zoom 13, and `up` points above the middle.
        private func beside(_ right: Double, up: Double = 0) -> CLLocationCoordinate2D {
            let tile = 360 / pow(2, 13.0)
            return CLLocationCoordinate2D(latitude: place(up: up).latitude,
                                          longitude: (center.longitude / tile).rounded() * tile + right * tile / 512)
        }

        /// Two markers on either side of that border, which overlap unless they are ranked: ranked ones give way to each
        /// other. The left one is the later, so it lies on top.
        private func pairAcrossTheBorder(ranked: Bool = false) -> [MapMarker] {
            [("right", UIColor.blue, 1.0), ("left", .red, -1)].map { id, color, side in
                MapMarker(id: id, coordinate: beside(side * (ranked ? 40 : 10)),
                          content: .artwork(MarkerArtwork(image: square(color))), rank: ranked ? 1 : nil)
            }
        }

        private func elements(_ host: MapHost) -> [MarkerAccessibilityElement] {
            (0..<host.mapView.accessibilityElementCount()).compactMap {
                host.mapView.accessibilityElement(at: $0) as? MarkerAccessibilityElement
            }
        }

        private func spoken(_ host: MapHost) -> Set<String> {
            Set(elements(host).compactMap(\.accessibilityLabel))
        }

        /// Moves the marker once a frame, near the top of the view, until `isOver`.
        private func play(_ host: MapHost, _ map: MaqsMap, _ pixels: MapPixels, until isOver: () -> Bool) async throws {
            let position = square(.green)
            while !isOver() {
                map.movingMarker = marker("position", position, at: beside(Double(pixels.frames % 50) - 150, up: 200))
                try await nextFrame(host, pixels)
            }
        }

        private func play(_ host: MapHost, _ map: MaqsMap, _ pixels: MapPixels, for duration: Duration) async throws {
            let end = ContinuousClock.now + duration
            try await play(host, map, pixels) { ContinuousClock.now >= end }
        }

        /// The map has only the left marker's tile. A short move of the camera brings the other's, and then the camera holds
        /// still while the marker goes on. Whether that keeps the map from becoming idle is a matter of timing, so here the
        /// map is never told that it is. Ranked markers need no order, but VoiceOver has to find them.
        @Test(arguments: [false, true])
        func theOtherMarkersAreSettledWhileItMoves(ranked: Bool) async throws {
            let (host, map, pixels) = try await show { $0.markers = pairAcrossTheBorder(ranked: ranked) }
            defer { host.close() }
            try await redraw(host) { host.mapView.setCenter(beside(-260), zoomLevel: 13, animated: false) }
            for _ in 1...2 { try await redraw(host) {} }
            let coordinator = host.coordinator
            let neverIdle = IdleKeeper(coordinator)
            host.mapView.delegate = neverIdle
            defer { host.mapView.delegate = coordinator }
            let repairs = coordinator.markerOrderRepairs

            host.mapView.setCenter(beside(0), zoomLevel: 13, animated: false)
            try #require(!spoken(host).contains("right"), "its tile was there before the move")
            try await play(host, map, pixels, for: .seconds(2))

            #expect(spoken(host) == ["left", "right"])
            #expect(coordinator.markerOrderRepairs - repairs == (ranked ? 0 : 1))
            if !ranked { #expect(try color(host, pixels, beside(0)) == Self.red) }

            map.markers.append(marker("late", square(.blue), at: beside(120)))
            try #require(!spoken(host).contains("late"), "it was drawn at once")
            try await play(host, map, pixels, for: .seconds(2))

            #expect(spoken(host) == ["left", "right", "late"])
            #expect(coordinator.markerOrderRepairs - repairs == (ranked ? 0 : 2))
        }

        /// What brings tiles without a move of the camera by the app or the user.
        enum StillChange: CaseIterable {
            /// From light to dark: every tile comes again.
            case scheme
            /// From one marker to two: until then nobody needed to know which tiles there are.
            case secondMarker
            /// From a view that ends 50 points left of the border to one across it.
            case size
        }

        @Test(arguments: StillChange.allCases)
        func theOrderIsPutRightWhileItMovesOverAStillMap(after change: StillChange) async throws {
            let pair = pairAcrossTheBorder()
            let (host, map, pixels) = try await show { $0.markers = change == .secondMarker ? [pair[1]] : pair }
            defer { host.close() }
            if change == .size { host.resize(to: CGSize(width: 200, height: 600)) }
            try await redraw(host) { host.mapView.setCenter(beside(change == .size ? -150 : 0), zoomLevel: 13, animated: false) }
            for _ in 1...2 { try await redraw(host) {} }
            let coordinator = host.coordinator
            let neverIdle = IdleKeeper(coordinator)
            host.mapView.delegate = neverIdle
            defer { host.mapView.delegate = coordinator }
            try await play(host, map, pixels, for: .milliseconds(100))
            var repairs = coordinator.markerOrderRepairs

            switch change {
            case .scheme:
                let loads = coordinator.styleLoads
                host.setInterfaceStyle(.dark)
                try await play(host, map, pixels) { coordinator.styleLoads > loads }
                repairs = 0
            case .secondMarker: map.markers = pair
            case .size: host.resize(to: CGSize(width: 390, height: 600))
            }
            try await play(host, map, pixels, for: .seconds(2))

            #expect(coordinator.markerOrderRepairs - repairs == 1)
            #expect(try color(host, pixels, beside(0)) == Self.red)
            #expect(spoken(host) == ["left", "right"])
        }

        /// The map has its styles by then, so the new view has the markers before its first layout. The zoom is not a whole
        /// one, or the new camera could come out a hair below it, in the next larger tiles.
        @Test func aNewViewOfAPlayingMapPutsTheOrderRight() async throws {
            let (first, map, pixels) = try await show { $0.markers = pairAcrossTheBorder() }
            defer { first.close() }
            try await redraw(first) { first.mapView.setCenter(beside(0), zoomLevel: 13.2, animated: false) }
            try await play(first, map, pixels, for: .milliseconds(100))
            first.removeMap()
            while map.coordinator != nil {
                try Task.checkCancellation()
                await Task.yield()
            }
            first.close()

            let host = try await MapHost.show(map)
            defer { host.close() }
            let coordinator = host.coordinator
            let neverIdle = IdleKeeper(coordinator)
            host.mapView.delegate = neverIdle
            defer { host.mapView.delegate = coordinator }
            try #require(coordinator.styleLoads == 1 && coordinator.idlesSinceStyleLoad == 0, "the style came later")
            let newPixels = try MapPixels(host.mapView)
            try await play(host, map, newPixels, for: .seconds(2))

            #expect(coordinator.markerOrderRepairs == 1)
            #expect(try color(host, newPixels, beside(0)) == Self.red)
            #expect(spoken(host) == ["left", "right"])
        }

        /// Every idle has the list made again, and the moving marker makes the map idle many times a second. VoiceOver stands
        /// on an element, and goes on from there only while the list still holds that one.
        @Test func voiceOverKeepsItsPlaceWhileItMoves() async throws {
            let (host, map, pixels) = try await show { $0.markers = pairAcrossTheBorder(ranked: true) }
            defer { host.close() }
            try await redraw(host) { host.mapView.setCenter(beside(0), zoomLevel: 13, animated: false) }
            func element(_ id: String) -> MarkerAccessibilityElement? {
                elements(host).first { $0.accessibilityIdentifier == id }
            }
            func isOver(_ element: MarkerAccessibilityElement, _ coordinate: CLLocationCoordinate2D) -> Bool {
                let (frame, place) = (element.accessibilityFrameInContainerSpace, host.mapView.convert(coordinate, toPointTo: host.mapView))
                return abs(frame.midX - place.x) < 1 && abs(frame.midY - place.y) < 1
            }
            let left = try #require(element("left")), right = try #require(element("right"))
            let index = host.mapView.index(ofAccessibilityElement: right)
            #expect(isOver(left, beside(-40)) && isOver(right, beside(40)))

            try await redraw(host) {}
            #expect(element("left") === left, "after an idle")
            try await play(host, map, pixels, for: .seconds(1))
            #expect(element("left") === left && element("right") === right, "after steps of the marker")
            #expect(host.mapView.index(ofAccessibilityElement: right) == index)

            try await redraw(host) { host.mapView.setCenter(beside(30, up: 50), zoomLevel: 13, animated: false) }
            #expect(element("left") === left, "after a move of the camera")
            #expect(isOver(left, beside(-40)) && isOver(right, beside(40)))

            // It says and does what the marker is now.
            #expect(!left.accessibilityActivate())
            var hits: [MapHit] = []
            map.onTap = { hits = $0.hits }
            try await redraw(host) {
                map.markers = pairAcrossTheBorder(ranked: true).map {
                    MapMarker(id: $0.id, coordinate: $0.coordinate, content: $0.content, rank: $0.rank, accessibilityLabel: "Hut")
                }
                map.selectedMarkerID = "left"
            }
            #expect(element("left") === left)
            #expect(left.accessibilityLabel == "Hut")
            #expect(left.accessibilityTraits.contains([.button, .selected]))
            #expect(left.accessibilityActivate())
            #expect(hits == [.marker("left")])
            map.isInteractive = false
            #expect(element("left") === left)
            #expect(!left.accessibilityTraits.contains(.button) && !left.accessibilityActivate())

            try await redraw(host) {
                map.markers.removeAll { $0.id == "left" }
                #expect(elements(host).map(\.accessibilityIdentifier) == ["right"], "it was still drawn")
            }
            #expect(elements(host).map(\.accessibilityIdentifier) == ["right"])
            #expect(element("right") === right)
            #expect(host.mapView.index(ofAccessibilityElement: left) == NSNotFound)
            try await redraw(host) { map.markers = pairAcrossTheBorder(ranked: true) }
            let another = try #require(element("left"))
            #expect(another !== left, "the element of a marker the map no longer had")
        }

        @Test func voiceOverFindsAMarkerThatCameBackIntoTheViewWhereItWas() async throws {
            let (host, _, pixels) = try await show { $0.markers = [marker("a", square(.red), at: center)] }
            defer { host.close(); withExtendedLifetime(pixels) {} }
            let element = try #require(elements(host).first)

            try await redraw(host) { host.mapView.setCenter(place(right: 600), zoomLevel: 13, animated: false) }
            #expect(elements(host).isEmpty)
            try await redraw(host) { host.mapView.setCenter(center, zoomLevel: 13, animated: false) }

            #expect(elements(host).count == 1 && elements(host).first === element)
        }

        /// The list is asked for anew before the new style has drawn anything and at every frame until the map is idle, as after
        /// a move or a change of the markers.
        @Test func voiceOverKeepsItsPlaceThroughAChangeOfScheme() async throws {
            let markers = [marker("a", square(.red), at: beside(-120)), marker("b", square(.blue), at: beside(-40))]
            let (host, map, pixels) = try await show { $0.markers = markers }
            defer { host.close(); withExtendedLifetime(pixels) {} }
            try await redraw(host) { host.mapView.setCenter(beside(0), zoomLevel: 13, animated: false) }
            let before = elements(host)
            try #require(before.map(\.accessibilityIdentifier) == ["a", "b"])
            let coordinator = host.coordinator
            let loads = coordinator.styleLoads
            var looks = 0, others = 0
            let watcher = FrameWatcher(coordinator)
            watcher.onFrame = {
                guard coordinator.styleLoads > loads, coordinator.idlesSinceStyleLoad == 0 else { return }
                looks += 1
                coordinator.mapView.invalidateMarkerElements()
                if !elements(host).elementsEqual(before, by: ===) { others += 1 }
            }
            host.mapView.delegate = watcher
            defer { host.mapView.delegate = coordinator }

            host.setInterfaceStyle(.dark)
            try await waitUntil { coordinator.styleLoads > loads && coordinator.idlesSinceStyleLoad > 0 }

            try #require(looks > 1, "nobody looked before the map was idle")
            #expect(others == 0, "\(others) of \(looks) looks found another list")
            #expect(elements(host).elementsEqual(before, by: ===))

            // One the app removes is not listed any more, whether or not the next style has drawn it.
            watcher.onFrame = {}
            host.setInterfaceStyle(.light)
            try await waitUntil { coordinator.styleLoads > loads + 1 }
            map.markers = [markers[1]]
            #expect(elements(host).elementsEqual([before[1]], by: ===))
        }

        @Test func theMovingMarkerEndsWhereItWasLastPut() async throws {
            let image = square(.blue)
            let (host, map, pixels) = try await show { $0.movingMarker = marker("position", image, at: center) }
            defer { host.close() }
            let end = place(right: 150, up: 60)

            try await redraw(host) {
                for step in 1...300 {
                    map.movingMarker = marker("position", image, at: place(right: Double(step) / 2, up: Double(step) / 5))
                }
            }

            #expect(isMoving(host, at: end))
            #expect(try color(host, pixels, end) == Self.blue)
            #expect(try color(host, pixels, center) != Self.blue)
        }

        /// MapLibre takes a symbol that is somewhere else after an update for a new one, and fades new ones in. A marker
        /// that jumps farther than its own size at every step must not be see-through for it.
        @Test func itIsNotSeeThroughWhileItMoves() async throws {
            let image = square(.blue)
            let (host, map, pixels) = try await show { $0.movingMarker = marker("position", image, at: center) }
            defer { host.close() }
            try #require(try color(host, pixels, center) == Self.blue)

            for step in 1...30 {
                let next = place(right: step.isMultiple(of: 2) ? -120 : 120, up: Double(step) * 4)
                map.movingMarker = marker("position", image, at: next)
                while !isMoving(host, at: next) { try await nextFrame(host, pixels) }
                try await nextFrame(host, pixels)
                #expect(try color(host, pixels, next) == Self.blue, "step \(step)")
            }
        }

        @Test(arguments: [
            CLLocationCoordinate2D(latitude: .nan, longitude: 12.25), CLLocationCoordinate2D(latitude: 46.1, longitude: .infinity),
            CLLocationCoordinate2D(latitude: 91, longitude: 12.25),
        ])
        func aBadCoordinateHidesTheMovingMarker(_ bad: CLLocationCoordinate2D) async throws {
            let image = square(.blue)
            let (host, map, pixels) = try await show { $0.movingMarker = marker("position", image, at: center) }
            defer { host.close() }
            #expect(try color(host, pixels, center) == Self.blue)

            try await redraw(host) { map.movingMarker = marker("position", image, at: bad) }
            #expect(features(host, "maqs-moving").isEmpty)
            #expect(try color(host, pixels, center) != Self.blue)

            try await redraw(host) { map.movingMarker = marker("position", image, at: center) }
            #expect(try color(host, pixels, center) == Self.blue)
        }

        /// A marker that looks the same keeps its own image.
        @Test func nilRemovesItAndItsImage() async throws {
            let image = square(.blue), other = place(right: 100)
            let (host, map, pixels) = try await show { map in
                map.markers = [marker("same", image, at: other)]
                map.movingMarker = marker("position", image, at: center)
            }
            defer { host.close() }
            let style = try #require(host.mapView.style)
            let name = try movingImageName(host)
            #expect(style.image(forName: name) != nil)

            try await redraw(host) { map.movingMarker = nil }

            #expect(features(host, "maqs-moving").isEmpty)
            #expect(style.image(forName: name) == nil)
            #expect(try color(host, pixels, center) != Self.blue)
            #expect(try color(host, pixels, other) == Self.blue)

            try await redraw(host) { map.movingMarker = marker("position", image, at: center) }
            #expect(try color(host, pixels, center) == Self.blue)
            try await redraw(host) { map.markers = [] }
            #expect(try color(host, pixels, center) == Self.blue)
        }

        /// Another look takes the place of the last one, whose image goes; a new instance of the same picture adds none.
        @Test func anotherLookReplacesTheLastOne() async throws {
            let (host, map, pixels) = try await show { $0.movingMarker = marker("position", square(.blue), at: center) }
            defer { host.close() }
            let style = try #require(host.mapView.style)
            let blue = try movingImageName(host)

            try await redraw(host) { map.movingMarker = marker("position", square(.red), at: center) }
            #expect(try color(host, pixels, center) == Self.red)
            #expect(style.image(forName: blue) == nil)
            let red = try movingImageName(host)

            try await redraw(host) { map.movingMarker = marker("position", square(.red), at: place(right: 50)) }
            #expect(try movingImageName(host) == red)
            #expect(try color(host, pixels, place(right: 50)) == Self.red)

            try await redraw(host) { map.movingMarker = marker("position", UIImage(), at: center) }
            #expect(features(host, "maqs-moving").isEmpty, "an image of no size is not drawn")
            #expect(style.image(forName: red) == nil)

            try await redraw(host) { map.movingMarker = MapMarker(id: "position", coordinate: center, content: .count(7)) }
            let count = try movingImageName(host)
            try await redraw(host) { map.movingMarker = MapMarker(id: "position", coordinate: center, content: .count(8)) }
            #expect(try movingImageName(host) != count)
            #expect(style.image(forName: count) == nil)
        }

        /// The marker goes on moving while the other style is on its way, and after it has loaded.
        @Test func itSurvivesAChangeOfScheme() async throws {
            let asset = UIImageAsset()
            asset.register(square(.red), with: UITraitCollection(userInterfaceStyle: .light))
            asset.register(square(.blue), with: UITraitCollection(userInterfaceStyle: .dark))
            let adaptive = asset.image(with: UITraitCollection(userInterfaceStyle: .light))
            let (host, map, pixels) = try await show { $0.movingMarker = marker("position", adaptive, at: center) }
            defer { host.close() }
            #expect(try color(host, pixels, center) == Self.red)
            let coordinator = host.coordinator
            let loads = coordinator.styleLoads

            var last = center
            var step = 0.0
            func move() {
                step += 1
                last = place(right: -step, up: 60)
                map.movingMarker = marker("position", adaptive, at: last)
            }

            host.setInterfaceStyle(.dark)
            for _ in 1...5 { move() }
            try #require(coordinator.styleLoads == loads, "the style loaded before the moves")
            while coordinator.styleLoads == loads {
                try await nextFrame(host, pixels)
                move()
            }

            try await waitUntil { coordinator.loadedStyle == map.styles?.dark && coordinator.idlesSinceStyleLoad > 0 }
            #expect(isMoving(host, at: last))
            #expect(try color(host, pixels, last) == Self.blue)
            let end = place(right: 80)
            try await redraw(host) { map.movingMarker = marker("position", adaptive, at: end) }
            #expect(try color(host, pixels, end) == Self.blue)
        }

        /// It takes no taps and VoiceOver leaves it out: both go by what lies under it.
        @Test func aTapOnItReportsWhatLiesUnder() async throws {
            let (host, map, pixels) = try await show { map in
                map.lines = [MapLine(id: "route", coordinates: [place(right: -150), place(right: 150)])]
                map.markers = [marker("under", square(.red), at: center)]
                map.movingMarker = marker("position", square(.blue, side: 40), at: center)
            }
            defer { host.close() }
            var hits: [MapHit] = []
            map.onTap = { hits = $0.hits }
            #expect(try color(host, pixels, center) == Self.blue)

            host.coordinator.tap(at: host.mapView.convert(center, toPointTo: host.mapView))

            #expect(hits == [.marker("under"), .line("route")])
            let view = host.mapView
            let spoken = (0..<view.accessibilityElementCount()).compactMap {
                (view.accessibilityElement(at: $0) as? MarkerAccessibilityElement)?.accessibilityLabel
            }
            #expect(spoken == ["under"])
        }
    }
}
#endif
