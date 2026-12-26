#if canImport(MapLibre)
import CoreLocation
import MapLibre
import MaqsTestSupport
import Testing
import UIKit

@testable import MaqsCore
@testable import MaqsUI

/// The other markers while one moves, or while the map draws something else: their order, and VoiceOver's elements.
extension SharedGatewaySuite.MapMovingMarkerTests {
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
        try await host.redraw { host.mapView.setCenter(beside(-260), zoomLevel: 13, animated: false) }
        for _ in 1...2 { try await host.redraw {} }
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
        try await host.redraw { host.mapView.setCenter(beside(change == .size ? -150 : 0), zoomLevel: 13, animated: false) }
        for _ in 1...2 { try await host.redraw {} }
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
        try await first.redraw { first.mapView.setCenter(beside(0), zoomLevel: 13.2, animated: false) }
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

    /// Zoomed out, two ranked markers no longer fit side by side, and one gives way in a later frame. A map that still
    /// waits for a tile, or whose tiles keep failing, draws that frame and is not idle: VoiceOver's list, asked for right
    /// after the move, must not keep the marker that is no longer drawn.
    @Test func aMarkerThatGaveWayLeavesTheListOfAMapThatIsNotIdle() async throws {
        let (host, _, pixels) = try await show { $0.markers = pairAcrossTheBorder(ranked: true) }
        defer { host.close() }
        try await host.redraw { host.mapView.setCenter(beside(0), zoomLevel: 13, animated: false) }
        let coordinator = host.coordinator
        let neverIdle = IdleKeeper(coordinator)
        host.mapView.delegate = neverIdle
        defer { host.mapView.delegate = coordinator }

        host.mapView.setCenter(beside(0), zoomLevel: 11, animated: false)
        try #require(spoken(host) == ["left", "right"], "the map had already drawn the move")
        while coordinator.markerAccessibilityElements().count > 1 { try await nextFrame(host, pixels) }

        #expect(elements(host).count == 1)
    }

    /// Every frame has the list made again, and the moving marker draws many a second. VoiceOver stands
    /// on an element, and goes on from there only while the list still holds that one.
    @Test func voiceOverKeepsItsPlaceWhileItMoves() async throws {
        let (host, map, pixels) = try await show { $0.markers = pairAcrossTheBorder(ranked: true) }
        defer { host.close() }
        try await host.redraw { host.mapView.setCenter(beside(0), zoomLevel: 13, animated: false) }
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

        try await host.redraw {}
        #expect(element("left") === left, "after an idle")
        try await play(host, map, pixels, for: .seconds(1))
        #expect(element("left") === left && element("right") === right, "after steps of the marker")
        #expect(host.mapView.index(ofAccessibilityElement: right) == index)

        try await host.redraw { host.mapView.setCenter(beside(30, up: 50), zoomLevel: 13, animated: false) }
        #expect(element("left") === left, "after a move of the camera")
        #expect(isOver(left, beside(-40)) && isOver(right, beside(40)))

        // It says and does what the marker is now.
        #expect(!left.accessibilityActivate())
        var hits: [MapHit] = []
        map.onTap = { hits = $0.hits }
        try await host.redraw {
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

        try await host.redraw {
            map.markers.removeAll { $0.id == "left" }
            #expect(elements(host).map(\.accessibilityIdentifier) == ["right"], "it was still drawn")
        }
        #expect(elements(host).map(\.accessibilityIdentifier) == ["right"])
        #expect(element("right") === right)
        #expect(host.mapView.index(ofAccessibilityElement: left) == NSNotFound)
        try await host.redraw { map.markers = pairAcrossTheBorder(ranked: true) }
        let another = try #require(element("left"))
        #expect(another !== left, "the element of a marker the map no longer had")
    }

    @Test func voiceOverFindsAMarkerThatCameBackIntoTheViewWhereItWas() async throws {
        let (host, _, pixels) = try await show { $0.markers = [marker("a", square(.red), at: center)] }
        defer { host.close(); withExtendedLifetime(pixels) {} }
        let element = try #require(elements(host).first)

        try await host.redraw { host.mapView.setCenter(place(right: 600), zoomLevel: 13, animated: false) }
        #expect(elements(host).isEmpty)
        try await host.redraw { host.mapView.setCenter(center, zoomLevel: 13, animated: false) }

        #expect(elements(host).count == 1 && elements(host).first === element)
    }

    /// The list is asked for anew before the new style has drawn anything and at every frame until the map is idle, as after
    /// a move or a change of the markers.
    @Test func voiceOverKeepsItsPlaceThroughAChangeOfScheme() async throws {
        let markers = [marker("a", square(.red), at: beside(-120)), marker("b", square(.blue), at: beside(-40))]
        let (host, map, pixels) = try await show { $0.markers = markers }
        defer { host.close(); withExtendedLifetime(pixels) {} }
        try await host.redraw { host.mapView.setCenter(beside(0), zoomLevel: 13, animated: false) }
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
}
#endif
