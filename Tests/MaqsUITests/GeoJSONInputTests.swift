import CoreLocation
import Testing

@testable import MaqsUI

@Suite struct GeoJSONInputTests {
    static let onEarth: [(latitude: Double, longitude: Double)] = [
        (0, 0), (90, 180), (-90, -180), (90, -180), (-90, 180), (46.105, 12.25),
    ]

    static let offEarth: [(latitude: Double, longitude: Double)] = [
        (90.000_001, 0), (-90.000_001, 0), (0, 180.000_001), (0, -180.000_001),
        (.nan, 0), (0, .nan), (.infinity, 0), (0, -.infinity),
        (kCLLocationCoordinate2DInvalid.latitude, kCLLocationCoordinate2DInvalid.longitude),
    ]

    /// The one check behind lines, markers, the camera and the region offer: the ranges are inclusive, and NaN, an
    /// infinity or the no-fix value fails, because MapLibre crashes on NaN.
    @Test(arguments: onEarth.map { ($0, true) } + offEarth.map { ($0, false) })
    func onlyAFiniteCoordinateInsideTheRangesIsOnEarth(
        _ coordinate: (latitude: Double, longitude: Double), _ expected: Bool
    ) {
        let value = CLLocationCoordinate2D(latitude: coordinate.latitude, longitude: coordinate.longitude)
        #expect(value.isOnEarth == expected)
    }
}
