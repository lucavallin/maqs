#if canImport(MapLibre)
import CoreLocation
import MapLibre
import SwiftUI
import Testing
import UIKit
import UIKit.UIGestureRecognizerSubclass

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

    // MARK: Which gestures a user has

    /// The gestures MapLibre would act on now.
    private func mapLibresGestures(_ mapView: MLNMapView) -> MapGestures {
        var gestures: MapGestures = []
        if mapView.isScrollEnabled { gestures.insert(.pan) }
        if mapView.isZoomEnabled { gestures.insert(.zoom) }
        if mapView.isRotateEnabled { gestures.insert(.rotate) }
        if mapView.isPitchEnabled { gestures.insert(.tilt) }
        return gestures
    }

    @Test(arguments: [MapGestures.pan, .zoom, .rotate, .tilt])
    func eachGestureIsMapLibresOwnSwitch(gesture: MapGestures) async throws {
        let map = try newMap()
        #expect(map.gestures == .all)
        map.gestures.remove(gesture)
        let host = try await MapHost.show(map)
        defer { host.close() }
        let fresh = MLNMapView(frame: .zero, styleJSON: #"{"version":8,"sources":{},"layers":[]}"#)
        #expect(mapLibresGestures(host.mapView) == MapGestures.all.subtracting(gesture))

        map.gestures = gesture

        #expect(mapLibresGestures(host.mapView) == gesture)

        map.gestures = .all

        #expect(mapLibresGestures(host.mapView) == .all)
        #expect(host.mapView.gestureRecognizers?.allSatisfy { $0.isEnabled } == true)
        #expect(host.mapView.toleranceForSnappingToNorth == fresh.toleranceForSnappingToNorth)
        #expect(host.mapView.anchorRotateOrZoomGesturesToCenterCoordinate
            == fresh.anchorRotateOrZoomGesturesToCenterCoordinate)
    }

    @Test func theAppStillTurnsAndTiltsAMapWithoutThoseGestures() async throws {
        let (map, host) = try await shownMap {
            $0.gestures = [.pan, .zoom]
            $0.userLocation = .provided
        }
        defer { host.close() }
        let target = offset(TestRegion.center, lat: 0.01, lon: 0.01)
        host.mapView.setDirection(90, animated: false)
        try await waitForIdle(host)
        try #require(abs(map.camera.heading - 90) < 0.01)

        map.setPitch(40)
        try await waitForIdle(host)
        #expect(abs(map.camera.pitch - 40) < 0.01, "pitch \(map.camera.pitch)")

        map.show(target, zoom: 14)
        try await waitForIdle(host)
        #expect(near(map.camera.center, target))

        map.zoom(by: 1)
        try await waitForIdle(host)
        #expect(abs(map.camera.zoom - 15) < 0.01, "zoom \(map.camera.zoom)")

        map.resetNorth()
        try await waitForIdle(host)
        #expect(abs(signed(map.camera.heading)) < 0.01, "heading \(map.camera.heading)")

        try await followFromAFirstFix(map, host, mode: .course)
        map.provide(location(TestRegion.center, course: 90))
        try await waitUntil { abs(map.camera.heading - 90) < 0.01 }
        #expect(map.followMode == .course)
    }

    /// Real touches are checked in the demo; here the recognizers that report them are still on and MapLibre's are off.
    @Test func aMapWithoutAnyGestureStillReportsTaps() async throws {
        var taps = 0, presses = 0
        let (map, host) = try await shownMap {
            $0.gestures = []
            $0.onTap = { _ in taps += 1 }
            $0.onLongPress = { _ in presses += 1 }
        }
        defer { host.close() }
        let middle = CGPoint(x: host.mapView.bounds.midX, y: host.mapView.bounds.midY)
        let ours: [UIGestureRecognizer] = [host.coordinator.tapRecognizer, host.coordinator.longPressRecognizer]
        let on = (host.mapView.gestureRecognizers ?? []).filter { $0.isEnabled }

        #expect(touchedView(host) != nil)
        #expect(ours.allSatisfy(on.contains))
        // MapLibre's tap, which selects the user's location, moves nothing.
        #expect(on.filter { !ours.contains($0) }.allSatisfy { ($0 as? UITapGestureRecognizer)?.numberOfTapsRequired == 1 })
        host.coordinator.tap(at: middle)
        host.coordinator.longPress(at: middle)
        #expect(taps == 1)
        #expect(presses == 1)
        #expect(map.gestures == [])
    }

    @Test func nonInteractiveWinsOverGestures() async throws {
        let (map, host) = try await shownMap {
            $0.gestures = [.pan, .zoom]
            $0.isInteractive = false
        }
        defer { host.close() }
        #expect(touchedView(host) == nil)

        map.gestures = [.pan, .tilt]

        #expect(touchedView(host) == nil)

        map.isInteractive = true

        #expect(touchedView(host) != nil)
        #expect(mapLibresGestures(host.mapView) == [.pan, .tilt])

        map.isInteractive = false
        map.isInteractive = true

        #expect(mapLibresGestures(host.mapView) == [.pan, .tilt], "ending a gesture under way turns none on")
    }

    /// MapLibre drops the end of a gesture it hears of after its switch is off, and then never reports the camera again.
    /// A gesture that is added ends one too: see ``givingThePanBackDuringAPinchDoesNotMoveTheMap()``.
    @Test func changingTheGesturesEndsTheOneUnderWayFirst() async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }
        let mapView = host.mapView
        let gesture = SwitchedRecognizer()
        mapView.addGestureRecognizer(gesture)
        var found: [MapGestures] = [], rates: [CGFloat] = []
        gesture.onSwitchOff = {
            found.append(mapLibresGestures(mapView))
            rates.append(mapView.decelerationRate)
        }

        map.gestures = [.pan, .zoom]

        #expect(gesture.switches == [false, true])
        #expect(found == [.all])
        #expect(rates == [MLNMapViewDecelerationRate.immediate.rawValue], "or the map coasts on")
        #expect(mapView.decelerationRate == MLNMapViewDecelerationRate.normal.rawValue)

        map.gestures = .all

        #expect(gesture.switches == [false, true, false, true])
        #expect(found == [.all, [.pan, .zoom]])
        #expect(rates == [MLNMapViewDecelerationRate.immediate.rawValue, MLNMapViewDecelerationRate.immediate.rawValue])
        #expect(mapView.decelerationRate == MLNMapViewDecelerationRate.normal.rawValue)

        map.gestures = .all

        #expect(gesture.switches.count == 4, "the same set again changes nothing")
    }

    /// Puts a pinch the test plays in the place of the map's own.
    private func playedPinch(on host: MapHost) throws -> PlayedPinch {
        let mapView = host.mapView
        let handler = Selector(("handlePinchGesture:"))
        try #require(mapView.responds(to: handler), "MapLibre names its handler otherwise now")
        mapView.removeGestureRecognizer(try #require(mapView.gestureRecognizers?.first { $0 is UIPinchGestureRecognizer }))
        let pinch = PlayedPinch()
        pinch.onStep = { [unowned mapView] in mapView.perform(handler, with: $0) }
        mapView.addGestureRecognizer(pinch)
        return pinch
    }

    /// Hands MapLibre a pinch that moves by `drag` points while two fingers are down, zooms in by one level and drags on
    /// with the finger that is left.
    private func pinch(_ host: MapHost, drag: CGFloat) throws {
        let pinch = try playedPinch(on: host)
        let start = CGPoint(x: 100, y: 200)
        let steps: [(UIGestureRecognizer.State, Int, CGFloat, CGFloat)] = [
            (.began, 2, 1, 0), (.changed, 2, 1, drag), (.changed, 2, 2, drag),
            (.changed, 1, 2, drag), (.changed, 1, 2, 2 * drag), (.ended, 0, 2, 2 * drag),
        ]
        for (state, touches, scale, moved) in steps {
            pinch.play(state, touches: touches, scale: scale, at: CGPoint(x: start.x + moved, y: start.y + moved))
        }
    }

    /// Without the pan a pinch goes about the middle of the map, with it about the fingers. One that went on after the
    /// change would move the map from the one to the other.
    @Test func givingThePanBackDuringAPinchDoesNotMoveTheMap() async throws {
        let (map, host) = try await shownMap { $0.gestures = [.zoom] }
        defer { host.close() }
        let pinch = try playedPinch(on: host)
        let fingers = CGPoint(x: 60, y: 100)
        pinch.play(.began, touches: 2, scale: 1, at: fingers)
        pinch.play(.changed, touches: 2, scale: 1, at: fingers)

        map.gestures = .all
        pinch.play(.changed, touches: 2, scale: 1, at: fingers)
        pinch.play(.ended, touches: 0, scale: 1, at: fingers)

        #expect(pinch.wasCancelled)
        try await waitForIdle(host)
        let center = host.mapView.centerCoordinate
        #expect(abs(center.latitude - TestRegion.center.latitude) < 1e-5, "centre \(center)")
        #expect(abs(center.longitude - TestRegion.center.longitude) < 1e-5, "centre \(center)")
        map.zoom(by: 1)
        try await waitForIdle(host)
        #expect(abs(map.camera.zoom - 14) < 0.01, "the camera is still reported: zoom \(map.camera.zoom)")
    }

    /// MapLibre drags the map along with a pinch, with two fingers and with the one left on the map after it.
    @Test(arguments: [true, false]) func aPinchDragsTheMapOnlyWithThePan(pans: Bool) async throws {
        let (map, host) = try await shownMap { $0.gestures = pans ? .all : [.zoom, .rotate, .tilt] }
        defer { host.close() }

        try pinch(host, drag: 60)

        try await waitForIdle(host)
        #expect(abs(map.camera.zoom - 14) < 0.01, "zoom \(map.camera.zoom)")
        let isStill = abs(map.camera.center.latitude - TestRegion.center.latitude) < 1e-5
            && abs(map.camera.center.longitude - TestRegion.center.longitude) < 1e-5
        #expect(isStill != pans, "centre \(map.camera.center)")
    }

    /// MapLibre turns a map within 7 degrees of north to north at the end of any gesture.
    @Test(arguments: [true, false]) func aPinchTurnsTheMapToNorthOnlyWithTheRotation(rotates: Bool) async throws {
        let (map, host) = try await shownMap { $0.gestures = rotates ? .all : [.pan, .zoom] }
        defer { host.close() }
        host.mapView.setDirection(5, animated: false)

        try pinch(host, drag: 0)

        try await waitForIdle(host)
        #expect(abs(signed(map.camera.heading) - (rotates ? 0 : 5)) < 0.01, "heading \(map.camera.heading)")
    }

    /// Any touch ends MapLibre's flight to the location and following with it, a tap too.
    @Test(arguments: [true, false]) func aTouchEndsTheFlightToTheLocationOnlyWithThePan(pans: Bool) async throws {
        let (map, host) = try await shownMap {
            $0.gestures = pans ? .all : [.zoom]
            $0.userLocation = .provided
        }
        defer { host.close() }
        let mapView = host.mapView
        let fix = offset(TestRegion.center, lat: 0.3)
        map.provide(location(fix))
        try await startMove(host) {
            map.follow(.none)
            map.follow(.position)
        } isUnderway: {
            mapView.zoomLevel < 12.5
        }

        mapView.touchesBegan([], with: nil)

        #expect(map.followMode == (pans ? .none : .position))
        try await waitForIdle(host)
        #expect((abs(map.camera.center.latitude - fix.latitude) < 1e-5) != pans, "centre \(map.camera.center)")
    }

    /// VoiceOver's swipes up and down on the user's location zoom the map as a pinch does.
    @Test func voiceOverZoomsOnlyWithTheZoom() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        let mapView = host.mapView
        map.provide(location(TestRegion.center))
        try await waitUntil { mapView.userLocation?.location != nil }
        try await waitForIdle(host)
        let spoken = try #require(mapView.userLocation.flatMap(mapView.view(for:))?.accessibilityLabel)
        func puck() throws -> NSObject {
            try #require(try AccessibilityTree.read {
                AccessibilityTree.elements(in: mapView).first { $0.accessibilityLabel == spoken }
            })
        }
        let zoom = mapView.zoomLevel

        map.gestures.remove(.zoom)

        let place = try puck()
        #expect(place.accessibilityTraits.contains(.button), "the map still takes taps, so it is not text")
        #expect(!place.accessibilityTraits.contains(.adjustable))
        place.accessibilityIncrement()
        place.accessibilityDecrement()
        place.accessibilityDecrement()
        #expect(mapView.zoomLevel == zoom)

        map.gestures = [.zoom]

        #expect(try puck().accessibilityTraits.contains([.button, .adjustable]))
    }
}

/// Records how it is switched on and off.
private final class SwitchedRecognizer: UIGestureRecognizer {
    var switches: [Bool] = []
    var onSwitchOff: () -> Void = {}

    override var isEnabled: Bool {
        didSet {
            switches.append(isEnabled)
            if !isEnabled { onSwitchOff() }
        }
    }
}

/// A pinch a test plays, step by step. Switched off under way, it is cancelled at once and plays no more, as UIKit's is.
private final class PlayedPinch: UIPinchGestureRecognizer {
    /// Hands MapLibre the step.
    var onStep: (PlayedPinch) -> Void = { _ in }
    private(set) var wasCancelled = false
    private var played: (state: UIGestureRecognizer.State, touches: Int, scale: CGFloat, location: CGPoint)
        = (.possible, 0, 1, .zero)

    func play(_ state: UIGestureRecognizer.State, touches: Int, scale: CGFloat, at location: CGPoint) {
        guard !wasCancelled else { return }
        played = (state, touches, scale, location)
        onStep(self)
    }

    override var isEnabled: Bool {
        didSet {
            guard !isEnabled, [.began, .changed].contains(played.state) else { return }
            play(.cancelled, touches: 0, scale: played.scale, at: played.location)
            wasCancelled = true
        }
    }

    override var state: UIGestureRecognizer.State {
        get { played.state }
        set {}
    }
    override var numberOfTouches: Int { played.touches }
    override var scale: CGFloat {
        get { played.scale }
        set {}
    }
    override var velocity: CGFloat { 0 }
    override func location(in view: UIView?) -> CGPoint { played.location }
}
#endif
