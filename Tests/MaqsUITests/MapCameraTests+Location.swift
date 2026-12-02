#if canImport(MapLibre)
import CoreLocation
import MapLibre
import Testing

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
}

/// A location manager that counts what MapLibre asks of it, standing in for MapLibre's own manager. Its status starts
/// not determined, as before the app's prompt.
@MainActor private final class SpyLocationManager: NSObject, @preconcurrency MLNLocationManager {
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
