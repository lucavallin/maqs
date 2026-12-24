#if canImport(MapLibre)
import CoreLocation
import MapLibre
import SwiftUI
import Testing
import UIKit

@testable import MaqsUI

extension SharedGatewaySuite.MapCameraTests {
    // MARK: A map nobody can move

    /// The view of the map that a touch in the middle of the map reaches, asked of the map view and of its window; `nil`
    /// when the touch passes the map by.
    private func touchedView(_ host: MapHost) -> UIView? {
        let mapView = host.mapView
        let middle = CGPoint(x: mapView.bounds.midX, y: mapView.bounds.midY)
        if let view = mapView.hitTest(middle, with: nil) { return view }
        guard let window = mapView.window,
              let view = window.hitTest(mapView.convert(middle, to: window), with: nil),
              view.isDescendant(of: mapView) else { return nil }
        return view
    }

    /// The window's scheme changes too, because SwiftUI updates the view then and the style loads again.
    @Test func aNonInteractiveMapLetsTouchesThrough() async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }
        #expect(touchedView(host) != nil)

        map.isInteractive = false

        #expect(touchedView(host) == nil)

        let loads = host.coordinator.styleLoads
        host.setInterfaceStyle(.dark)
        try await waitUntil { host.coordinator.styleLoads > loads }
        #expect(touchedView(host) == nil)
    }

    @Test func aMapMadeNonInteractiveBeforeItShowsLetsTouchesThrough() async throws {
        let map = try newMap()
        map.isInteractive = false

        let host = try await MapHost.show(map)
        defer { host.close() }

        #expect(touchedView(host) == nil)
    }

    /// MapLibre switches the view's touches off and on again itself when it turns a rotated map below zoom 3 to north,
    /// after a location update for example.
    @Test func mapLibreCannotGiveANonInteractiveMapItsGesturesBack() async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }
        map.isInteractive = false

        host.mapView.isUserInteractionEnabled = false
        host.mapView.isUserInteractionEnabled = true

        #expect(touchedView(host) == nil)
    }

    @Test func theAppCanStillMoveIt() async throws {
        let (map, host) = try await shownMap {
            $0.isInteractive = false
            $0.userLocation = .provided
        }
        defer { host.close() }
        let target = offset(TestRegion.center, lat: 0.01, lon: 0.01)

        map.show(target, zoom: 14)
        try await waitForIdle(host)

        #expect(near(map.camera.center, target))
        #expect(abs(map.camera.zoom - 14) < 0.01)

        try await followFromAFirstFix(map, host)

        #expect(map.followMode == .position)
    }

    @Test func turningItBackOnRestoresGesturesAndTaps() async throws {
        let map = try newMap()
        map.isInteractive = false
        var taps = 0
        map.onTap = { _ in taps += 1 }
        map.onLongPress = { _ in taps += 1 }
        let host = try await MapHost.show(map)
        defer { host.close() }
        let recognizers = host.mapView.gestureRecognizers ?? []
        let middle = CGPoint(x: host.mapView.bounds.midX, y: host.mapView.bounds.midY)
        try #require(touchedView(host) == nil)
        host.coordinator.tap(at: middle)
        host.coordinator.longPress(at: middle)
        #expect(taps == 0)

        map.isInteractive = true

        #expect(touchedView(host) != nil)
        #expect(host.mapView.gestureRecognizers == recognizers)
        #expect(recognizers.allSatisfy { $0.isEnabled })
        #expect(recognizers.contains(host.coordinator.tapRecognizer))
        host.coordinator.tap(at: middle)
        host.coordinator.longPress(at: middle)
        #expect(taps == 2)
    }

    /// A finger already on the map when it is locked would go on moving it. Real touches are checked in the demo; here
    /// a recognizer stands in for one under way.
    @Test func lockingTheMapEndsAGestureUnderWay() async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }
        let gesture = SwitchedRecognizer(), unused = SwitchedRecognizer()
        unused.isEnabled = false
        host.mapView.addGestureRecognizer(gesture)
        host.mapView.addGestureRecognizer(unused)
        gesture.switches = []
        unused.switches = []

        map.isInteractive = false

        #expect(gesture.switches == [false, true])
        #expect(unused.switches.isEmpty)
        #expect(host.mapView.decelerationRate == MLNMapViewDecelerationRate.immediate.rawValue, "or the map coasts on")

        map.isInteractive = true

        #expect(gesture.switches == [false, true])
        #expect(host.mapView.decelerationRate == MLNMapViewDecelerationRate.normal.rawValue)
    }

    /// Interactive, MapLibre makes the user's location an adjustable button that zooms the map, and a marker is a button
    /// that taps it. On a map nobody can move both are text, still there to be read.
    @Test func voiceOverReadsANonInteractiveMapAsText() async throws {
        var taps = 0
        let (map, host) = try await shownMap {
            $0.userLocation = .provided
            $0.markers = [MapMarker(id: "hut", coordinate: TestRegion.center, label: "Hut")]
            $0.onTap = { _ in taps += 1 }
        }
        defer { host.close() }
        let mapView = host.mapView
        map.provide(location(TestRegion.center))
        try await waitUntil { mapView.userLocation?.location != nil }
        try await waitForIdle(host)
        func element(_ isIt: (NSObject) -> Bool) throws -> NSObject {
            try #require(try AccessibilityTree.read { AccessibilityTree.elements(in: mapView).first(where: isIt) })
        }
        func marker() throws -> NSObject { try element { $0.accessibilityLabel == "Hut" } }
        let user = try #require(mapView.userLocation)
        let spoken = try #require(mapView.view(for: user)?.accessibilityLabel)
        func puck() throws -> NSObject { try element { $0.accessibilityLabel == spoken } }
        let button = try marker(), adjustable = try puck()
        #expect(button.accessibilityTraits.contains(.button))
        #expect(adjustable.accessibilityTraits.contains([.button, .adjustable]))

        map.isInteractive = false

        let text = try marker(), place = try puck()
        for found in [text, place] {
            #expect(found.accessibilityTraits.contains(.staticText), "\(found.accessibilityLabel ?? "")")
            #expect(found.accessibilityTraits.isDisjoint(with: [.button, .adjustable]))
        }
        #expect(!text.accessibilityActivate())
        _ = button.accessibilityActivate()
        #expect(taps == 0, "the button VoiceOver still holds taps nothing")
        #expect(place.accessibilityValue == adjustable.accessibilityValue)
        #expect(!place.accessibilityFrame.isEmpty)
        #expect(try puck() === place, "VoiceOver keeps its place")
        let zoom = mapView.zoomLevel
        place.accessibilityIncrement()
        place.accessibilityDecrement()
        place.accessibilityDecrement()
        #expect(mapView.zoomLevel == zoom)

        map.isInteractive = true

        let buttonAgain = try marker(), adjustableAgain = try puck()
        #expect(buttonAgain.accessibilityTraits.contains(.button))
        #expect(adjustableAgain.accessibilityTraits.contains([.button, .adjustable]))
        #expect(!adjustableAgain.accessibilityTraits.contains(.staticText))
    }
}

/// Records how it is switched on and off.
private final class SwitchedRecognizer: UIGestureRecognizer {
    var switches: [Bool] = []

    override var isEnabled: Bool {
        didSet { switches.append(isEnabled) }
    }
}
#endif
