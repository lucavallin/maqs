#if canImport(MapLibre)
import CoreLocation
import MapLibre
import Testing
import UIKit

@testable import MaqsUI

extension SharedGatewaySuite.MapCameraTests {
    // MARK: Following

    @Test func eachFollowModeIsMapLibresTrackingMode() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        map.provide(location(TestRegion.center))
        let modes: [(FollowMode, MLNUserTrackingMode)] = [
            (.position, .follow), (.heading, .followWithHeading), (.course, .followWithCourse), (.none, .none),
        ]

        for (mode, tracking) in modes {
            map.follow(mode)

            #expect(host.mapView.userTrackingMode == tracking)
            #expect(map.followMode == mode)
        }
    }

    /// A user's pan drops MapLibre's tracking the way `setCenter` does: both set its mode to none, which the
    /// delegate reports.
    @Test func aPanDropsFollowingToNone() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        map.provide(location(TestRegion.center))
        map.follow(.heading)
        #expect(map.followMode == .heading)

        host.mapView.setCenter(offset(TestRegion.center, lat: 0.01), animated: false)

        #expect(host.mapView.userTrackingMode == .none)
        #expect(map.followMode == .none)
    }

    @Test func northUpWhileFollowingTheHeadingStillFollowsThePosition() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        map.provide(location(TestRegion.center))
        map.follow(.heading)

        map.resetNorth()

        #expect(map.followMode == .position)
        #expect(host.mapView.userTrackingMode == .follow)
    }

    @Test func aPitchChangeWhileFollowingSurvivesTheNextFix() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        try await followFromAFirstFix(map, host)

        map.setPitch(45)
        map.provide(location(offset(TestRegion.center, lat: -0.002, lon: 0.003)))

        try await waitForIdle(host)
        #expect(abs(host.mapView.camera.pitch - 45) < 0.01)
        #expect(map.followMode == .position)
    }

    @Test func northUpWhileFollowingSurvivesTheNextFix() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        host.mapView.setDirection(90, animated: false)
        try await followFromAFirstFix(map, host)
        #expect(abs(host.mapView.direction - 90) < 0.01)

        map.resetNorth()
        map.provide(location(offset(TestRegion.center, lat: -0.002, lon: 0.003)))

        try await waitForIdle(host)
        #expect(abs(signed(host.mapView.direction)) < 0.01)
        #expect(map.followMode == .position)
    }

    /// MapLibre would show the location itself to follow it, against the app's `.hidden`.
    @Test func followingNeedsTheLocationShown() async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }

        map.follow(.position)

        #expect(map.followMode == .none)
        #expect(host.mapView.userTrackingMode == .none)
        #expect(!host.mapView.showsUserLocation)
    }

    @Test func aFollowModeChosenBeforeTheViewShowsIsTheViews() async throws {
        let map = try newMap()
        map.userLocation = .provided
        map.follow(.course)
        #expect(map.followMode == .course)

        let host = try await MapHost.show(map)
        defer { host.close() }

        #expect(host.mapView.userTrackingMode == .followWithCourse)
        #expect(map.followMode == .course)
    }

    @Test func hidingTheLocationStopsFollowing() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        map.follow(.position)

        map.userLocation = .hidden

        #expect(map.followMode == .none)
        #expect(host.mapView.userTrackingMode == .none)
    }

    // MARK: The user's location

    @Test func providedLocationsMoveTheUsersLocationToTheLastFix() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        let manager = try #require(host.mapView.locationManager as? ProvidedLocationManager)
        #expect(manager.authorizationStatus == .authorizedWhenInUse)
        #expect(host.mapView.showsUserLocation)
        let second = offset(TestRegion.center, lat: 0.002, lon: 0.003)

        map.provide(location(TestRegion.center))
        map.provide(location(second))

        let shown = try #require(host.mapView.userLocation?.location)
        #expect(near(shown.coordinate, second))
    }

    /// The spy stands in for MapLibre's own manager before the app has asked: MapLibre asks it for permission only
    /// when `shouldRequestAuthorizationToUseLocationServices` is true and the status is not determined.
    @Test func theMapNeverAsksForLocationPermission() async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }
        #expect(!host.mapView.shouldRequestAuthorizationToUseLocationServices)
        let spy = SpyLocationManager()
        host.mapView.locationManager = spy

        map.userLocation = .system
        for mode in [FollowMode.position, .heading, .course, .none] { map.follow(mode) }
        for mode in [UserLocationMode.provided, .system, .hidden, .system] { map.userLocation = mode }

        #expect(host.mapView.showsUserLocation)
        #expect(host.mapView.locationManager === spy)
        #expect(spy.locationStarts > 0)
        #expect(spy.authorizationRequests == 0)
    }

    /// The manager of each mode is the one installed and running: MapLibre starts a manager only when the location
    /// turns on, and stops the one it replaces.
    @Test func locationModesSwitchInAnyOrder() async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }
        let system = SpyLocationManager()
        host.mapView.locationManager = system
        let order: [UserLocationMode] = [.provided, .system, .provided, .hidden, .system, .hidden, .provided, .hidden,
                                         .provided]

        for mode in order {
            map.userLocation = mode

            let provided = host.mapView.locationManager as? ProvidedLocationManager
            switch mode {
            case .hidden:
                #expect(!host.mapView.showsUserLocation)
            case .system:
                #expect(host.mapView.showsUserLocation)
                #expect(host.mapView.locationManager === system)
                #expect(system.isUpdatingLocation)
            case .provided:
                #expect(host.mapView.showsUserLocation)
                #expect(provided?.isUpdatingLocation == true)
                #expect(!system.isUpdatingLocation)
            }
        }
        let fix = offset(TestRegion.center, lat: 0.001)
        map.provide(location(fix))
        #expect(host.mapView.userLocation?.location.map { near($0.coordinate, fix) } == true)
    }

    @Test func switchingTheLocationSourceKeepsFollowing() async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }
        let system = SpyLocationManager()
        host.mapView.locationManager = system
        map.userLocation = .provided
        map.provide(location(TestRegion.center))
        map.follow(.position)

        map.userLocation = .system

        #expect(host.mapView.locationManager === system)
        #expect(map.followMode == .position)
        #expect(host.mapView.userTrackingMode == .follow)
    }

    /// MapLibre turns its location off when the system denies it, and does not turn it on again when the user
    /// allows it later; with `.system` the map does.
    @Test func aLocationAllowedAfterADenialComesBack() async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }
        let spy = SpyLocationManager()
        host.mapView.locationManager = spy
        map.userLocation = .system
        spy.deny()
        #expect(!host.mapView.showsUserLocation)

        spy.allow()

        #expect(host.mapView.showsUserLocation)
        #expect(host.mapView.locationManager === spy)
    }

    // MARK: The app's own image

    private static let red = Pixels.Color(red: 255, green: 0, blue: 0)
    private static let blue = Pixels.Color(red: 0, green: 0, blue: 255)

    private func picture(_ color: UIColor, _ width: CGFloat = 40, _ height: CGFloat = 60) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: width, height: height)).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    /// The view MapLibre shows the location with.
    private func locationView(_ host: MapHost) throws -> MLNUserLocationAnnotationView {
        let location = try #require(host.mapView.userLocation)
        return try #require(host.mapView.view(for: location) as? MLNUserLocationAnnotationView)
    }

    /// What `view` draws.
    private func pixels(_ view: UIView) throws -> Pixels {
        try Pixels(UIGraphicsImageRenderer(bounds: view.bounds).image { view.layer.render(in: $0.cgContext) })
    }

    /// Expects the location drawn as `color`, 40 by 60 points, with its middle on `coordinate`.
    private func expectLocation(_ host: MapHost, _ color: Pixels.Color, at coordinate: CLLocationCoordinate2D) throws {
        let view = try locationView(host)
        #expect(view is LocationImageView)
        #expect(try pixels(view).colors == [color])
        #expect(view.bounds.size == CGSize(width: 40, height: 60))
        #expect(view.superview != nil && !view.isHidden)
        let place = host.mapView.convert(coordinate, toPointTo: host.mapView)
        // MapLibre rounds the place to whole pixels.
        #expect(abs(view.frame.midX - place.x) < 0.5 && abs(view.frame.midY - place.y) < 0.5,
                "\(view.frame), not around \(place)")
    }

    @Test func theLocationIsDrawnWithTheAppsImage() async throws {
        let (map, host) = try await shownMap {
            $0.userLocation = .provided
            $0.userLocationImage = picture(.red)
        }
        defer { host.close() }
        let fix = offset(TestRegion.center, lat: 0.002, lon: 0.003)
        map.provide(location(fix))
        try await waitForIdle(host)
        try expectLocation(host, Self.red, at: fix)

        map.userLocationImage = nil

        #expect(!(try locationView(host) is LocationImageView))
        #expect(host.mapView.userLocation?.location.map { near($0.coordinate, fix) } == true)
        #expect(try locationView(host).superview != nil)

        map.userLocationImage = picture(.blue)

        try expectLocation(host, Self.blue, at: fix)
    }

    /// The red part of the image is its alignment rect, and its middle goes on the location, also after another image
    /// was there and before MapLibre draws again.
    @Test func theLocationImageStandsOnItsAlignmentRect() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        map.provide(location(TestRegion.center))
        for before in [nil, picture(.blue)] {
            map.userLocationImage = before
            try await waitForIdle(host)

            map.userLocationImage = ArtworkPlaces.image()

            let view = try locationView(host)
            let place = host.mapView.convert(TestRegion.center, toPointTo: view)
            #expect(abs(place.x - 50) < 0.5 && abs(place.y - 40) < 0.5, "\(place)")
            let drawn = try pixels(view)
            #expect(try drawn.color(at: CGPoint(x: 50, y: 22)) == Self.red)
            #expect(try drawn.color(at: CGPoint(x: 50, y: 18)) != Self.red)
        }
    }

    @Test func theLocationImageStaysUprightOnATurnedAndTiltedMap() async throws {
        let (map, host) = try await shownMap {
            $0.userLocation = .provided
            $0.userLocationImage = picture(.red)
        }
        defer { host.close() }
        map.provide(location(TestRegion.center))

        host.mapView.setDirection(90, animated: false)
        map.setPitch(60)
        try await waitForIdle(host)

        try #require(abs(map.camera.pitch - 60) < 0.01 && abs(map.camera.heading - 90) < 0.01)
        let view = try locationView(host)
        #expect(CATransform3DIsIdentity(view.layer.transform))
        #expect(CATransform3DIsIdentity(view.layer.sublayerTransform))
        #expect(view.frame.size == CGSize(width: 40, height: 60))
    }

    @Test func aHugeLocationImageIsScaledDownAndAnEmptyOneIsNone() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        map.provide(location(TestRegion.center))

        map.userLocationImage = picture(.red, 1000, 500)
        #expect(try locationView(host).bounds.size == CGSize(width: 256, height: 128))

        map.userLocationImage = UIImage()
        #expect(!(try locationView(host) is LocationImageView))
    }

    /// Another image goes into the view that is there, and the same one again is not even drawn again.
    @Test func anotherLocationImageKeepsTheView() async throws {
        let red = picture(.red)
        let (map, host) = try await shownMap {
            $0.userLocation = .provided
            $0.userLocationImage = red
        }
        defer { host.close() }
        map.provide(location(TestRegion.center))
        let view = try locationView(host)
        let drawn = view.layer.contents as AnyObject

        map.userLocationImage = red
        #expect(view.layer.contents as AnyObject === drawn)

        map.userLocationImage = picture(.blue)
        #expect(try locationView(host) === view)
        #expect(try pixels(view).colors == [Self.blue])
    }

    /// Below zoom 10.5, where a second flight to the location would zoom in: following goes on as it was, at the map's
    /// zoom, and with the next fix too.
    @Test(arguments: [FollowMode.position, .heading, .course])
    func aNewLocationImageKeepsFollowing(mode: FollowMode) async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        try await followFromAFirstFix(map, host, mode: mode)
        map.zoom(by: -5)
        try await waitForIdle(host)
        var fix = offset(TestRegion.center, lat: -0.004)

        for (image, color) in [(picture(.red), Self.red), (picture(.blue), Self.blue), (nil, nil)] {
            map.userLocationImage = image

            #expect(map.followMode == mode)
            #expect(host.mapView.showsUserLocation)
            if let color {
                try expectLocation(host, color, at: fix)
            } else {
                #expect(!(try locationView(host) is LocationImageView))
            }
            fix = offset(fix, lat: 0.02)
            map.provide(location(fix))
            try await waitForIdle(host)
            #expect(near(map.camera.center, fix), "centre \(map.camera.center), not \(fix)")
            #expect(abs(map.camera.zoom - 8) < 0.01, "zoom \(map.camera.zoom)")
            #expect(map.followMode == mode)
        }
    }

    /// A picture that comes while the map flies to the location, as one loaded from a file or the network may. A long flight
    /// zooms out on the way; the map lands where, and at the zoom, the flight would have.
    @Test(arguments: [FollowMode.position, .course])
    func aLocationImageSetDuringTheFlightLandsWhereItWould(mode: FollowMode) async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        let mapView = host.mapView
        let fix = offset(TestRegion.center, lat: 0.3)
        map.provide(location(fix, course: 90))
        try await startMove(host) {
            map.follow(.none)
            map.follow(mode)
        } isUnderway: {
            mapView.zoomLevel < 12.5
        }

        map.userLocationImage = picture(.red)

        try await waitForIdle(host)
        #expect(map.followMode == mode)
        #expect(abs(map.camera.center.latitude - fix.latitude) < 1e-5, "centre \(map.camera.center), not \(fix)")
        #expect(abs(map.camera.zoom - 13) < 0.01, "zoom \(map.camera.zoom)")
        #expect(abs(map.camera.heading - (mode == .course ? 90 : 0)) < 0.01, "heading \(map.camera.heading)")
        try expectLocation(host, Self.red, at: fix)
    }

    /// The first fix is still to come, and with it the flight, which zooms in to 14 from below 10.5.
    @Test func aLocationImageSetBeforeTheFirstFixLeavesTheFlight() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        host.mapView.setZoomLevel(8, animated: false)
        map.follow(.position)

        map.userLocationImage = picture(.red)
        #expect(map.followMode == .position)
        let fix = offset(TestRegion.center, lat: 0.01)
        map.provide(location(fix))

        try await waitForIdle(host)
        #expect(abs(map.camera.zoom - 14) < 0.01, "zoom \(map.camera.zoom)")
        try expectLocation(host, Self.red, at: fix)
    }

    /// Nor does it cut short a move the app started, which the map ends before it has a fix to go to.
    @Test func aLocationImageSetBeforeTheFirstFixLeavesARunningMove() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        let mapView = host.mapView
        try await startMove(host) {
            map.show(TestRegion.center, zoom: 16)
            map.follow(.position)
        } isUnderway: {
            mapView.zoomLevel > 13.2 && mapView.zoomLevel < 15
        }

        map.userLocationImage = picture(.red)

        #expect(mapView.zoomLevel < 15.5, "the map jumped to zoom \(mapView.zoomLevel)")
        #expect(map.followMode == .position)
        try await waitForIdle(host)
        #expect(abs(map.camera.zoom - 16) < 0.01, "zoom \(map.camera.zoom)")
    }

    /// A view without a size follows nothing yet; the mode waits for it, and the image does not lose it.
    @Test func aLocationImageSetBeforeTheViewHasASizeKeepsTheModeChosen() async throws {
        let map = try newMap()
        let host = try await MapHost.show(map, size: .zero)
        defer { host.close() }
        map.userLocation = .provided
        map.follow(.course)

        map.userLocationImage = picture(.red)
        #expect(map.followMode == .course)
        host.resize(to: CGSize(width: 390, height: 600))

        #expect(map.followMode == .course)
        #expect(host.mapView.userTrackingMode == .followWithCourse)
        #expect(try locationView(host) is LocationImageView)
    }

    /// The system's own manager is kept, and asked for nothing.
    @Test func theLocationImageGoesOnASystemLocation() async throws {
        let (map, host) = try await shownMap()
        defer { host.close() }
        let spy = SpyLocationManager()
        host.mapView.locationManager = spy
        map.userLocationImage = picture(.red)
        #expect(!host.mapView.showsUserLocation, "an image alone shows no location")
        map.userLocation = .system
        spy.delegate?.locationManager(spy, didUpdate: [location(TestRegion.center)])
        #expect(try locationView(host) is LocationImageView)

        map.userLocationImage = nil

        #expect(!(try locationView(host) is LocationImageView))
        #expect(host.mapView.locationManager === spy)
        #expect(spy.isUpdatingLocation)
        #expect(spy.authorizationRequests == 0)
        #expect(host.mapView.userLocation?.location.map { near($0.coordinate, TestRegion.center) } == true)
    }

    @Test func theLocationImageKeepsWhatVoiceOverReads() async throws {
        let (map, host) = try await shownMap { $0.userLocation = .provided }
        defer { host.close() }
        map.provide(location(TestRegion.center))
        try await waitForIdle(host)
        func read() throws -> [String?] {
            try AccessibilityTree.read {
                let element = try #require(AccessibilityTree.elements(in: host.mapView).first { $0 is MLNUserLocationAnnotationView })
                return [element.accessibilityLabel, element.accessibilityValue]
            }
        }
        let dot = try read()
        try #require(dot.allSatisfy { $0?.isEmpty == false })

        map.userLocationImage = picture(.red)

        try #require(try locationView(host) is LocationImageView)
        #expect(try read() == dot)
    }

    /// A picture that is red on a light map and blue on a dark one.
    private func adaptivePicture() -> UIImage {
        let (red, blue) = (picture(.red), picture(.blue))
        // Without a display scale UIKit takes a variant's pixels for points.
        let (light, dark) = (UITraitCollection { $0.userInterfaceStyle = .light; $0.displayScale = red.scale },
                             UITraitCollection { $0.userInterfaceStyle = .dark; $0.displayScale = blue.scale })
        let asset = UIImageAsset()
        asset.register(red, with: light)
        asset.register(blue, with: dark)
        return asset.image(with: light)
    }

    /// The first style comes once the map has read its packs; the image is there before it.
    @Test func theLocationImageOfADarkMapIsDarkBeforeAStyleHasLoaded() async throws {
        let map = try newMap()
        map.userLocation = .provided
        map.userLocationImage = adaptivePicture()
        map.provide(location(TestRegion.center))
        // Kept, because emptying the cache would give the map time to read its packs.
        let host = try await MapHost.show(map, interfaceStyle: .dark, keepsTileCache: true)
        defer { host.close() }
        try #require(host.coordinator.styleLoads == 0)

        #expect(try pixels(locationView(host)).colors == [Self.blue])
        try await host.waitUntilDrawn()
        #expect(host.coordinator.loadedStyle == map.styles?.dark)
        try expectLocation(host, Self.blue, at: TestRegion.center)
    }

    @Test func theLocationImageFollowsTheScheme() async throws {
        let (map, host) = try await shownMap {
            $0.userLocation = .provided
            $0.userLocationImage = adaptivePicture()
        }
        defer { host.close() }
        map.provide(location(TestRegion.center))
        try expectLocation(host, Self.red, at: TestRegion.center)
        let view = try locationView(host)
        let coordinator = host.coordinator

        for (style, color) in [(UIUserInterfaceStyle.dark, Self.blue), (.light, Self.red)] {
            let loads = coordinator.styleLoads
            host.setInterfaceStyle(style)
            try await waitUntil { coordinator.styleLoads > loads }

            try expectLocation(host, color, at: TestRegion.center)
            #expect(try locationView(host) === view)
        }
    }
}

/// A location manager that counts what MapLibre asks of it, standing in for MapLibre's own manager. Its status starts
/// not determined, as before the app's prompt.
@MainActor final class SpyLocationManager: NSObject, @preconcurrency MLNLocationManager {
    weak var delegate: (any MLNLocationManagerDelegate)?
    var headingOrientation: CLDeviceOrientation = .portrait
    private(set) var authorizationStatus = CLAuthorizationStatus.notDetermined
    private(set) var authorizationRequests = 0
    private(set) var locationStarts = 0
    private(set) var isUpdatingLocation = false

    /// Reports what Core Location reports to a running manager when the user denies the location.
    func deny() {
        authorizationStatus = .denied
        delegate?.locationManager(self, didFailWithError: CLError(.denied))
    }

    /// Reports what Core Location reports when the user allows the location later, in Settings.
    func allow() {
        authorizationStatus = .authorizedWhenInUse
        delegate?.locationManagerDidChangeAuthorization(self)
    }

    func requestAlwaysAuthorization() { authorizationRequests += 1 }

    func requestWhenInUseAuthorization() { authorizationRequests += 1 }

    func requestTemporaryFullAccuracyAuthorization(withPurposeKey purposeKey: String) { authorizationRequests += 1 }

    func startUpdatingLocation() {
        locationStarts += 1
        isUpdatingLocation = true
    }

    func stopUpdatingLocation() { isUpdatingLocation = false }

    func startUpdatingHeading() {}

    func stopUpdatingHeading() {}

    func dismissHeadingCalibrationDisplay() {}
}
#endif
