#if canImport(MapLibre)
import CoreLocation
import MapLibre
import SwiftUI
import Testing

@testable import MaqsCore
@testable import MaqsUI

extension SharedGatewaySuite.MapCameraTests {
    // MARK: Zoom and pan without a finger

    /// The coordinate `offset` points from the camera's centre on the map as it is drawn now.
    private func coordinate(_ offset: CGSize, on host: MapHost) -> CLLocationCoordinate2D {
        let mapView = host.mapView
        let center = mapView.convert(mapView.centerCoordinate, toPointTo: mapView)
        return mapView.convert(CGPoint(x: center.x + offset.width, y: center.y + offset.height), toCoordinateFrom: mapView)
    }

    /// Within about a tenth of a point at zoom 13, what converting through the view's points gives.
    private func isAt(_ lhs: CLLocationCoordinate2D, _ rhs: CLLocationCoordinate2D) -> Bool {
        abs(lhs.latitude - rhs.latitude) < 1e-5 && abs(lhs.longitude - rhs.longitude) < 1e-5
    }

    /// Makes `start` start a move and returns while it runs, as `isUnderway` sees it. A stalled machine may draw no frame
    /// before the move ends, so a move that was missed starts again from where the camera was.
    private func startMove(_ host: MapHost, _ start: () -> Void, isUnderway: () -> Bool) async throws {
        let mapView = host.mapView, coordinator = host.coordinator
        let camera = mapView.camera
        while true {
            let idles = coordinator.idlesSinceStyleLoad
            start()
            mapView.triggerRepaint()
            while !isUnderway(), coordinator.idlesSinceStyleLoad == idles {
                try Task.checkCancellation()
                await Task.yield()
            }
            if isUnderway() { return }
            mapView.setCamera(camera, animated: false)
            try await waitForIdle(host)
        }
    }

    @Test func zoomingByOneAddsOneLevel() async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }

        map.zoom(by: 1)

        #expect(host.mapView.zoomLevel < 13.5, "it glides")
        try await waitForIdle(host)
        #expect(abs(map.camera.zoom - 14) < 0.01, "zoom \(map.camera.zoom)")
        #expect(near(map.camera.center, TestRegion.center))

        map.zoom(by: -1.5)

        try await waitForIdle(host)
        #expect(abs(map.camera.zoom - 12.5) < 0.01, "zoom \(map.camera.zoom)")
    }

    /// Past a limit nothing is left over: the next zoom back shows at once.
    @Test func zoomingStopsAtTheMapsLimits() async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }
        let closest = host.mapView.maximumZoomLevel

        map.zoom(by: 50)
        try await waitForIdle(host)
        #expect(abs(map.camera.zoom - closest) < 0.01, "zoom \(map.camera.zoom)")

        map.zoom(by: 50)
        map.zoom(by: -1)
        try await waitForIdle(host)
        #expect(abs(map.camera.zoom - (closest - 1)) < 0.01, "zoom \(map.camera.zoom)")

        map.zoom(by: -50)
        try await waitForIdle(host)
        #expect(map.camera.zoom < 0.5, "zoom \(map.camera.zoom)")
    }

    @Test(arguments: [FollowMode.position, .course]) func zoomingKeepsFollowing(mode: FollowMode) async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        try await followFromAFirstFix(map, host, mode: mode)
        map.setPitch(45)

        map.zoom(by: 1)

        #expect(abs(host.mapView.zoomLevel - 14) < 0.01, "at once, or the next fix would stop it partway")
        #expect(map.followMode == mode)

        let next = offset(TestRegion.center, lat: -0.002, lon: 0.003)
        map.provide(location(next, course: 90))

        try await waitForIdle(host)
        #expect(abs(host.mapView.zoomLevel - 14) < 0.01)
        #expect(isAt(host.mapView.centerCoordinate, next))
        #expect(abs(host.mapView.direction - (mode == .course ? 90 : 0)) < 0.01, "heading \(host.mapView.direction)")
        #expect(abs(host.mapView.camera.pitch - 45) < 0.01)
        #expect(map.followMode == mode)
    }

    @Test func panningMovesTheCentreAndStopsFollowing() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        try await followFromAFirstFix(map, host)
        let start = map.camera.center
        let expected = coordinate(CGSize(width: 100, height: 60), on: host)
        #expect(expected.longitude > start.longitude && expected.latitude < start.latitude)

        map.pan(by: CGSize(width: 100, height: 60))

        #expect(map.followMode == .none)
        try await waitForIdle(host)
        #expect(isAt(map.camera.center, expected), "centre \(map.camera.center), not \(expected)")
        #expect(abs(map.camera.zoom - 13) < 0.01)
    }

    @Test func aPanGoesByTheScreenOnATurnedMapWithAnInset() async throws {
        let (map, host) = try await shownMap {
            $0.contentInsets = EdgeInsets(top: 0, leading: 0, bottom: 200, trailing: 0)
        }
        defer { host.close() }
        host.mapView.setDirection(120, animated: false)
        let expected = coordinate(CGSize(width: -70, height: 90), on: host)

        map.pan(by: CGSize(width: -70, height: 90))

        try await waitForIdle(host)
        #expect(isAt(map.camera.center, expected), "centre \(map.camera.center), not \(expected)")
        #expect(abs(map.camera.heading - 120) < 0.01)
    }

    @Test func oppositePansOnATiltedMapEndWhereTheyStarted() async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }
        map.setPitch(60)
        try await waitForIdle(host)

        map.pan(by: CGSize(width: 0, height: -400))
        try await waitForIdle(host)
        #expect(map.camera.center.latitude > TestRegion.center.latitude + 0.001)
        map.pan(by: CGSize(width: 0, height: 400))
        try await waitForIdle(host)

        #expect(isAt(map.camera.center, TestRegion.center))
        #expect(abs(map.camera.pitch - 60) < 0.01)
    }

    // MARK: Quick calls

    @Test func quickCallsAddUp() async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }
        let expected = coordinate(CGSize(width: 160, height: -40), on: host)

        map.pan(by: CGSize(width: 80, height: -40))
        map.pan(by: CGSize(width: 80, height: 0))
        for _ in 0..<3 { map.zoom(by: 1) }

        try await waitForIdle(host)
        #expect(abs(map.camera.zoom - 16) < 0.01, "zoom \(map.camera.zoom)")
        #expect(isAt(map.camera.center, expected), "centre \(map.camera.center), not \(expected)")
    }

    /// MapLibre ignores a call to where the camera still is, and would let the first move run to its end.
    @Test func aCallBackInTheSameTurnTakesTheFirstOneBack() async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }

        map.zoom(by: 1)
        map.zoom(by: -1)

        try await waitForIdle(host)
        #expect(abs(map.camera.zoom - 13) < 0.01, "zoom \(map.camera.zoom)")

        map.pan(by: CGSize(width: 100, height: 0))
        map.pan(by: CGSize(width: -100, height: 0))

        try await waitForIdle(host)
        #expect(isAt(map.camera.center, TestRegion.center))
    }

    @Test func aCallDuringAMoveAddsToWhereItEnds() async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }
        try await startMove(host) {
            map.zoom(by: 1)
        } isUnderway: {
            host.mapView.zoomLevel > 13.05 && host.mapView.zoomLevel < 13.95
        }

        map.zoom(by: 1)

        try await waitForIdle(host)
        #expect(abs(map.camera.zoom - 15) < 0.01, "zoom \(map.camera.zoom)")
    }

    /// The sum counts only while its move runs: another camera call ends it.
    @Test func aZoomAfterAnotherCameraCallStartsThere() async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }
        let target = offset(TestRegion.center, lat: 0.01, lon: 0.01)

        map.pan(by: CGSize(width: 100, height: 0))
        map.zoom(by: 2)
        map.show(target, zoom: 12)
        try await waitForIdle(host)
        map.zoom(by: 1)
        try await waitForIdle(host)

        #expect(near(map.camera.center, target))
        #expect(abs(map.camera.zoom - 13) < 0.01, "zoom \(map.camera.zoom)")
    }

    /// A zoom that moves nothing, at the closest zoom, must not count when the map goes elsewhere.
    @Test func aZoomRightAfterAShowKeepsToThePlaceShown() async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }
        let closest = host.mapView.maximumZoomLevel
        host.mapView.setZoomLevel(closest, animated: false)
        let target = offset(TestRegion.center, lat: 0.001, lon: 0.001)

        map.zoom(by: 1)
        map.show(target, zoom: nil)
        map.zoom(by: -1)

        try await waitForIdle(host)
        #expect(isAt(map.camera.center, target), "centre \(map.camera.center), not \(target)")
        #expect(abs(map.camera.zoom - (closest - 1)) < 0.01, "zoom \(map.camera.zoom)")
    }

    /// Neither a zoom at the closest zoom nor one in and out in one turn moves the map, so nothing says when they end. A
    /// zoom during the next move starts from where the camera is then.
    @Test(arguments: [true, false])
    func aZoomThatMovedNothingIsForgotten(atTheClosestZoom: Bool) async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }
        let mapView = host.mapView
        if atTheClosestZoom { mapView.setZoomLevel(mapView.maximumZoomLevel, animated: false) }
        let start = mapView.centerCoordinate
        let end = offset(start, lat: 0.003, lon: 0.003)
        let box = BoundingBox(minLon: end.longitude - 1e-4, minLat: end.latitude - 1e-4,
                              maxLon: end.longitude + 1e-4, maxLat: end.latitude + 1e-4)
        try await startMove(host) {
            map.zoom(by: 1)
            if !atTheClosestZoom { map.zoom(by: -1) }
            map.show(box)
        } isUnderway: {
            let moved = mapView.centerCoordinate.latitude - start.latitude
            return moved > 0.0005 && moved < 0.0025
        }
        let here = mapView.centerCoordinate

        map.zoom(by: -1)

        try await waitForIdle(host)
        #expect(isAt(map.camera.center, here), "centre \(map.camera.center), not \(here)")
    }

    // MARK: Zooming on the way to the location

    /// MapLibre flies to the first fix, and a zoom alone would end the flight where it is.
    @Test(arguments: [FollowMode.position, .course])
    func aZoomRightAfterFollowingStillGoesToTheLocation(mode: FollowMode) async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        let fix = offset(TestRegion.center, lat: 0.01, lon: 0.01)

        map.follow(mode)
        map.provide(location(fix, course: 90))
        map.zoom(by: 1)

        try await waitForIdle(host)
        #expect(isAt(map.camera.center, fix), "centre \(map.camera.center), not \(fix)")
        #expect(abs(map.camera.zoom - 14) < 0.01, "zoom \(map.camera.zoom)")
        #expect(abs(map.camera.heading - (mode == .course ? 90 : 0)) < 0.01, "heading \(map.camera.heading)")
        #expect(map.followMode == mode)
    }

    /// A long flight zooms out on the way; the zoom adds to the one it lands with.
    @Test func aZoomDuringAFlightToTheLocationAddsToWhereItLands() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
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

        map.zoom(by: 1)

        try await waitForIdle(host)
        #expect(isAt(map.camera.center, fix), "centre \(map.camera.center), not \(fix)")
        #expect(abs(map.camera.zoom - 14) < 0.01, "zoom \(map.camera.zoom)")
        #expect(map.followMode == .position)
    }

    /// From below zoom 10.5 MapLibre's first flight zooms in to 14, and it flies again when following turns to the course.
    @Test(arguments: [FollowMode.none, .position])
    func aZoomDuringAFlightThatZoomsInAddsTo14(before mode: FollowMode) async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        var fix = offset(TestRegion.center, lat: 0.3)
        if mode == .none {
            host.mapView.setZoomLevel(8, animated: false)
            map.follow(.position)
            map.provide(location(fix))
        } else {
            try await followFromAFirstFix(map, host, mode: mode)
            map.zoom(by: -5)
            fix = offset(TestRegion.center, lat: -0.004)
            map.follow(.course)
        }

        map.zoom(by: 1)

        try await waitForIdle(host)
        #expect(isAt(map.camera.center, fix), "centre \(map.camera.center), not \(fix)")
        #expect(abs(map.camera.zoom - 15) < 0.01, "zoom \(map.camera.zoom)")
        #expect(map.followMode == (mode == .none ? .position : .course))
    }

    /// The map is at the location already, so nothing flies and the compass turns the map. The flight comes with a fix
    /// farther away, and zooms in.
    @Test func aTurnToTheHeadingIsNotTheFlight() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        let coordinator = host.coordinator, manager = coordinator.providedLocationManager
        host.mapView.setZoomLevel(8, animated: false)
        map.provide(location(TestRegion.center))
        map.follow(.heading)
        try #require(coordinator.cameraStep == nil, "nothing moves yet")
        manager.delegate?.locationManager(manager, didUpdate: EastHeading())
        while coordinator.cameraStep == nil {
            try Task.checkCancellation()
            await Task.yield()
        }

        map.zoom(by: 1)

        try await waitForIdle(host)
        #expect(abs(map.camera.zoom - 9) < 0.01, "zoom \(map.camera.zoom)")

        let next = offset(TestRegion.center, lat: 0.3)
        map.provide(location(next))
        map.zoom(by: 1)

        try await waitForIdle(host)
        #expect(isAt(map.camera.center, next), "centre \(map.camera.center), not \(next)")
        #expect(abs(map.camera.zoom - 15) < 0.01, "zoom \(map.camera.zoom)")
        #expect(map.followMode == .heading)
    }

    /// The map is at the location already and nothing flies. New insets move the location's place on screen, and MapLibre
    /// flies there.
    @Test func newInsetsOnAMapAtTheLocationStartTheFlight() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        let coordinator = host.coordinator
        host.mapView.setZoomLevel(8, animated: false)
        map.provide(location(TestRegion.center))
        map.follow(.position)
        try #require(coordinator.cameraStep == nil, "nothing moves yet")
        map.contentInsets = EdgeInsets(top: 0, leading: 0, bottom: 300, trailing: 0)
        while coordinator.cameraStep == nil {
            try Task.checkCancellation()
            await Task.yield()
        }

        map.zoom(by: 1)

        try await waitForIdle(host)
        #expect(abs(map.camera.zoom - 15) < 0.01, "zoom \(map.camera.zoom)")
        #expect(map.followMode == .position)
    }

    /// A pan stops following, and the next `follow` is a first move again.
    @Test func followingAgainAfterAPanFliesAgain() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        try await followFromAFirstFix(map, host)
        map.pan(by: CGSize(width: 200, height: 0))
        try await waitForIdle(host)
        map.zoom(by: -5)
        try await waitForIdle(host)
        map.follow(.position)
        try #require(host.coordinator.cameraStep != nil, "it flies")

        map.zoom(by: 1)

        try await waitForIdle(host)
        #expect(abs(map.camera.zoom - 15) < 0.01, "zoom \(map.camera.zoom)")
        #expect(map.followMode == .position)
    }

    /// Only the flight zooms in. The glide to a later fix, and turning from the position to the heading, keep the zoom.
    @Test(arguments: [FollowMode.position, .heading])
    func aZoomDuringAGlideToALaterFixAddsToTheMapsZoom(mode: FollowMode) async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        try await followFromAFirstFix(map, host)
        map.zoom(by: -5)
        map.follow(mode)
        let next = offset(TestRegion.center, lat: 0.05)
        map.provide(location(next))
        #expect(host.coordinator.cameraStep != nil, "it glides")

        map.zoom(by: 1)

        try await waitForIdle(host)
        #expect(isAt(map.camera.center, next), "centre \(map.camera.center), not \(next)")
        #expect(abs(map.camera.zoom - 9) < 0.01, "zoom \(map.camera.zoom)")
        #expect(map.followMode == mode)
    }

    /// Following starts to move the map with the first fix. Until then a zoom adds to the glide that runs.
    @Test func aZoomWhileFollowingWaitsForItsFirstFixEndsWhereTheGlideDoes() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        let target = offset(TestRegion.center, lat: 0.01, lon: 0.01)

        map.show(target, zoom: 12)
        map.follow(.position)
        map.zoom(by: 1)

        try await waitForIdle(host)
        #expect(isAt(map.camera.center, target), "centre \(map.camera.center), not \(target)")
        #expect(abs(map.camera.zoom - 13) < 0.01, "zoom \(map.camera.zoom)")
        #expect(map.followMode == .position)
    }

    // MARK: Turning and tilting on the way to the location

    enum Turn: CaseIterable { case north, tilt }

    /// A long flight dips its zoom on the way; the map lands at the zoom the flight would have ended with.
    @Test(arguments: Turn.allCases)
    func turningOrTiltingDuringAFlightToTheLocationStillGoesThere(_ turn: Turn) async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        let mapView = host.mapView
        mapView.setDirection(90, animated: false)
        let fix = offset(TestRegion.center, lat: 0.3)
        map.provide(location(fix))
        try await startMove(host) {
            map.follow(.none)
            map.follow(.position)
        } isUnderway: {
            mapView.zoomLevel < 12.5
        }

        switch turn {
        case .north: map.resetNorth()
        case .tilt: map.setPitch(45)
        }

        try await waitForIdle(host)
        #expect(isAt(map.camera.center, fix), "centre \(map.camera.center), not \(fix)")
        #expect(abs(map.camera.zoom - 13) < 0.01, "zoom \(map.camera.zoom)")
        #expect(abs(signed(map.camera.heading) - (turn == .north ? 0 : 90)) < 0.01, "heading \(map.camera.heading)")
        #expect(abs(map.camera.pitch - (turn == .north ? 0 : 45)) < 0.01, "pitch \(map.camera.pitch)")
        #expect(map.followMode == .position)
    }

    /// North up makes the mode the position's, which would start a flight of its own from where the map is.
    @Test(arguments: [FollowMode.heading, .course])
    func northUpOnTheWayToTheLocationStillGoesThere(from mode: FollowMode) async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        let mapView = host.mapView
        mapView.setDirection(90, animated: false)
        let fix = offset(TestRegion.center, lat: 0.3)
        map.provide(location(fix, course: 90))
        try await startMove(host) {
            map.follow(.none)
            map.follow(mode)
        } isUnderway: {
            mapView.zoomLevel < 12.5
        }

        map.resetNorth()

        try await waitForIdle(host)
        #expect(isAt(map.camera.center, fix), "centre \(map.camera.center), not \(fix)")
        #expect(abs(map.camera.zoom - 13) < 0.01, "zoom \(map.camera.zoom)")
        #expect(abs(signed(map.camera.heading)) < 0.01, "heading \(map.camera.heading)")
        #expect(map.followMode == .position)
    }

    /// MapLibre refuses to turn a map without an animation there.
    @Test func northUpBelowZoom3WhileFollowingTurnsTheMap() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        host.mapView.setDirection(90, animated: false)
        try await followFromAFirstFix(map, host)
        map.zoom(by: -11)
        try #require(abs(host.mapView.direction - 90) < 0.01)

        map.resetNorth()

        #expect(abs(signed(host.mapView.direction)) < 0.01, "heading \(host.mapView.direction)")
        #expect(abs(host.mapView.zoomLevel - 2) < 0.01, "zoom \(host.mapView.zoomLevel)")
        #expect(map.followMode == .position)
    }

    // MARK: Reduce Motion, other maps and bad input

    @Test func underReduceMotionTheMapJumps() async throws {
        let (map, host) = try await shownMap(reducesMotion: true)
        defer { host.close() }
        let expected = coordinate(CGSize(width: 100, height: 0), on: host)

        map.pan(by: CGSize(width: 100, height: 0))
        #expect(isAt(host.mapView.centerCoordinate, expected))
        map.zoom(by: 1)
        map.zoom(by: 1)

        #expect(abs(host.mapView.zoomLevel - 15) < 1e-6)
        #expect(isAt(map.camera.center, expected))
    }

    /// How far down the view the middle of the `test` region is drawn.
    private func heightOfTheCentre(on host: MapHost) -> CGFloat {
        host.mapView.convert(TestRegion.center, toPointTo: host.mapView).y
    }

    @Test func underReduceMotionNewInsetsMoveTheCentreAtOnce() async throws {
        let (map, host) = try await shownMap(reducesMotion: true)
        defer { host.close() }

        map.contentInsets = EdgeInsets(top: 0, leading: 0, bottom: 300, trailing: 0)

        #expect(abs(heightOfTheCentre(on: host) - (host.mapView.bounds.height - 300) / 2) < 1)
        #expect(host.coordinator.cameraStep == nil, "nothing glides")
    }

    /// New insets start MapLibre's one flight here, as without Reduce Motion, only as a jump. The next fix is a glide
    /// at the zoom the map has.
    @Test func underReduceMotionNewInsetsAtTheLocationAreTheFlight() async throws {
        let (map, host) = try await shownMap(reducesMotion: true) { $0.userLocation = .provided }
        defer { host.close() }
        host.mapView.setZoomLevel(8, animated: false)
        map.provide(location(TestRegion.center))
        map.follow(.position)
        try #require(host.coordinator.cameraStep == nil, "nothing moves yet")

        map.contentInsets = EdgeInsets(top: 0, leading: 0, bottom: 300, trailing: 0)

        #expect(host.coordinator.cameraStep == nil, "nothing glides")
        #expect(abs(host.mapView.zoomLevel - 14) < 0.01, "zoom \(host.mapView.zoomLevel)")
        #expect(abs(heightOfTheCentre(on: host) - (host.mapView.bounds.height - 300) / 2) < 1)
        try await waitForIdle(host)

        map.zoom(by: -5)
        let next = offset(TestRegion.center, lat: 0.3)
        map.provide(location(next))
        map.zoom(by: 1)

        try await waitForIdle(host)
        #expect(isAt(map.camera.center, next), "centre \(map.camera.center), not \(next)")
        #expect(abs(map.camera.zoom - 10) < 0.01, "zoom \(map.camera.zoom)")
        #expect(map.followMode == .position)
    }

    @Test func underReduceMotionShowJumps() async throws {
        let (map, host) = try await shownMap(reducesMotion: true)
        defer { host.close() }
        let target = offset(TestRegion.center, lat: 0.01, lon: 0.01)

        map.show(target, zoom: 15)

        #expect(isAt(host.mapView.centerCoordinate, target))
        #expect(abs(host.mapView.zoomLevel - 15) < 0.01)

        map.show(BoundingBox(minLon: 12.26, minLat: 46.11, maxLon: 12.32, maxLat: 46.15))

        let shown = host.mapView.visibleCoordinateBounds
        #expect(shown.sw.longitude <= 12.261 && shown.sw.latitude <= 46.111)
        #expect(shown.ne.longitude >= 12.319 && shown.ne.latitude >= 46.149)
    }

    @Test func underReduceMotionSetPitchJumps() async throws {
        let (map, host) = try await shownMap(reducesMotion: true)
        defer { host.close() }

        map.setPitch(45)

        #expect(abs(host.mapView.camera.pitch - 45) < 0.01)
        #expect(abs(host.mapView.zoomLevel - 13) < 0.01)
    }

    /// Below zoom 3 MapLibre refuses to turn a map without an animation.
    @Test(arguments: [13.0, 2]) func underReduceMotionResetNorthJumps(zoom: Double) async throws {
        let (map, host) = try await shownMap(reducesMotion: true)
        defer { host.close() }
        host.mapView.setDirection(90, animated: false)
        host.mapView.setZoomLevel(zoom, animated: false)
        try #require(abs(host.mapView.direction - 90) < 0.01)

        map.resetNorth()

        #expect(abs(signed(host.mapView.direction)) < 0.01, "heading \(host.mapView.direction)")
        #expect(abs(host.mapView.zoomLevel - zoom) < 0.01)
    }

    /// MapLibre cannot be told to jump to the location, but it does not move a map that is there already.
    @Test func underReduceMotionShowingTheLocationFirstAvoidsTheFlight() async throws {
        let (map, host) = try await shownMap(reducesMotion: true) { $0.userLocation = .provided }
        defer { host.close() }
        let fix = offset(TestRegion.center, lat: 0.3)
        map.provide(location(fix))

        map.follow(.position)
        #expect(host.coordinator.cameraStep != nil, "MapLibre's flight")

        map.show(fix, zoom: nil)
        map.follow(.position)
        #expect(host.coordinator.cameraStep == nil)
        #expect(isAt(host.mapView.centerCoordinate, fix))
        #expect(map.followMode == .position)
    }

    @Test func zoomAndPanMoveAMapThatIsNotInteractive() async throws {
        let (map, host) = try await shownMap { $0.isInteractive = false }
        defer { host.close() }
        let expected = coordinate(CGSize(width: 0, height: 100), on: host)

        map.pan(by: CGSize(width: 0, height: 100))
        map.zoom(by: 1)

        try await waitForIdle(host)
        #expect(isAt(map.camera.center, expected))
        #expect(abs(map.camera.zoom - 14) < 0.01)
        #expect(!host.mapView.isUserInteractionEnabled)
    }

    /// The bad calls come while a move runs: one that reached MapLibre would stop it.
    @Test func badInputIsIgnored() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        let expected = coordinate(CGSize(width: 100, height: 0), on: host)
        func sendBadInput() {
            for bad in [Double.nan, .infinity, -.infinity] {
                map.zoom(by: bad)
                map.pan(by: CGSize(width: bad, height: 0))
                map.pan(by: CGSize(width: 0, height: bad))
            }
            map.pan(by: .zero)
        }
        map.pan(by: CGSize(width: 100, height: 0))
        map.zoom(by: 1)

        sendBadInput()

        try await waitForIdle(host)
        #expect(isAt(map.camera.center, expected))
        #expect(abs(map.camera.zoom - 14) < 0.01)

        map.provide(location(TestRegion.center))
        map.follow(.position)
        sendBadInput()

        #expect(map.followMode == .position)
    }

    @Test func nothingMovesBeforeAViewWithASizeShowsTheMap() async throws {
        let map = try newMap()
        map.zoom(by: 3)
        map.pan(by: CGSize(width: 100, height: 0))
        let host = try await MapHost.show(map, size: .zero)
        defer { host.close() }
        let center = host.mapView.centerCoordinate, zoom = host.mapView.zoomLevel

        map.zoom(by: 3)
        map.pan(by: CGSize(width: 100, height: 0))

        #expect(host.mapView.zoomLevel == zoom)
        #expect(near(host.mapView.centerCoordinate, center))
    }
}

/// A compass that points east.
private final class EastHeading: CLHeading {
    override var trueHeading: CLLocationDirection { 90 }
    override var magneticHeading: CLLocationDirection { 90 }
    override var headingAccuracy: CLLocationDirection { 1 }
}
#endif
