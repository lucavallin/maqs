import CoreLocation
import Testing

@testable import MaqsUI

/// Where a pan ends. At zoom 2 the world is 2,048 points wide, so 512 points are a quarter of it.
@Suite struct CameraTargetTests {
    /// The latitude three quarters down Web Mercator's square.
    private static let threeQuartersDown = -66.513_260_44

    private func target(lat: Double = 0, lon: Double = 0, zoom: Double = 2) -> CameraTarget {
        CameraTarget(center: CLLocationCoordinate2D(latitude: lat, longitude: lon), zoom: zoom)
    }

    private func isAt(_ target: CameraTarget, lat: Double, lon: Double) -> Bool {
        abs(target.center.latitude - lat) < 1e-6 && abs(target.center.longitude - lon) < 1e-6
    }

    @Test func aPanGoesRightAndDownOnTheMapsProjection() {
        #expect(isAt(target().panned(by: CGSize(width: 512, height: 0), heading: 0), lat: 0, lon: 90))
        #expect(isAt(target().panned(by: CGSize(width: 0, height: 512), heading: 0), lat: Self.threeQuartersDown, lon: 0))
        #expect(target().panned(by: CGSize(width: 512, height: 0), heading: 0).zoom == 2)
    }

    @Test func aLevelCloserAPanCoversHalfTheGround() {
        #expect(isAt(target(zoom: 3).panned(by: CGSize(width: 512, height: 0), heading: 0), lat: 0, lon: 45))
    }

    /// Facing east, right is south and down is west.
    @Test func aPanTurnsWithTheMap() {
        #expect(isAt(target().panned(by: CGSize(width: 512, height: 0), heading: 90), lat: Self.threeQuartersDown, lon: 0))
        #expect(isAt(target().panned(by: CGSize(width: 0, height: 512), heading: 90), lat: 0, lon: -90))
    }

    @Test func oppositePansCancelOut() {
        let there = target(lat: 46.1, lon: 12.25, zoom: 13).panned(by: CGSize(width: 130, height: -240), heading: 33)
        #expect(!isAt(there, lat: 46.1, lon: 12.25))
        #expect(isAt(there.panned(by: CGSize(width: -130, height: 240), heading: 33), lat: 46.1, lon: 12.25))
    }

    @Test func aPanGoesRoundAtTheAntimeridian() {
        #expect(isAt(target(lon: 170).panned(by: CGSize(width: 512, height: 0), heading: 0), lat: 0, lon: -100))
        #expect(isAt(target(lon: -170).panned(by: CGSize(width: -512, height: 0), heading: 0), lat: 0, lon: 100))
    }

    @Test func aPanStopsAtTheEndsOfTheWorld() {
        #expect(isAt(target(lat: 80).panned(by: CGSize(width: 0, height: -5_000), heading: 0), lat: 85.051_128_78, lon: 0))
        #expect(isAt(target(lat: 80).panned(by: CGSize(width: 0, height: 9_000), heading: 0), lat: -85.051_128_78, lon: 0))
        let huge = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        #expect(target().panned(by: huge, heading: 45).center.isOnEarth)
        #expect(target(lat: 90).panned(by: CGSize(width: 1, height: 1), heading: 0).center.isOnEarth)
    }
}
