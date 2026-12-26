import CoreLocation
// Not `@testable`: an app has to reach all of this.
import MaqsData
import Testing

/// The box around a circle. The other initialiser's checks are in `TrailTests`.
@Suite struct QueryAreaTests {
    /// The mean radius of the Earth the module measures with, in metres.
    private static let earth = 6_371_008.8

    private static func coordinate(_ latitude: Double, _ longitude: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// 360 points `distance` metres from `centre`, one per degree of bearing.
    private static func circle(around centre: CLLocationCoordinate2D, _ distance: Double) -> [CLLocationCoordinate2D] {
        let (latitude, angular) = (centre.latitude * .pi / 180, distance / earth)
        return (0..<360).map { degree in
            let bearing = Double(degree) * .pi / 180
            let sine = sin(latitude) * cos(angular) + cos(latitude) * sin(angular) * cos(bearing)
            let east = atan2(sin(bearing) * sin(angular) * cos(latitude), cos(angular) - sin(latitude) * sine)
            let longitude = centre.longitude + east * 180 / .pi
            return coordinate(asin(min(max(sine, -1), 1)) * 180 / .pi, longitude - 360 * (longitude / 360).rounded())
        }
    }

    private static func holds(_ area: QueryArea, _ point: CLLocationCoordinate2D) -> Bool {
        (area.minLatitude...area.maxLatitude).contains(point.latitude)
            && (area.minLongitude...area.maxLongitude).contains(point.longitude)
    }

    @Test(arguments: [
        (46.1, 12.25, 25_000), (0, 0, 500_000), (-33.9, 151.2, 1), (70, -20, 2_000_000), (89.9, 10, 100), (89.9, 10, 50_000),
        (-88, 0, 300_000), (10, 179.99, 5_000), (10, -179.99, 5_000), (46, 12, 9_990_000), (46, 12, 12_000_000),
        (5, 100, 19_500_000),
    ] as [(Double, Double, Double)])
    func theBoxHoldsTheWholeCircle(latitude: Double, longitude: Double, radius: Double) throws {
        let centre = Self.coordinate(latitude, longitude)
        let area = try QueryArea(around: centre, reaching: radius)
        #expect(Self.holds(area, centre))
        for distance in [radius, radius / 2] {
            let outside = Self.circle(around: centre, distance).filter { !Self.holds(area, $0) }
            #expect(outside.isEmpty, "\(outside.count) points at \(distance) m")
        }
    }

    @Test func theBoxIsNoLargerThanTheCircleNeeds() throws {
        let area = try QueryArea(around: Self.coordinate(46.1, 12.25), reaching: 25_000)
        let points = Self.circle(around: Self.coordinate(46.1, 12.25), 25_000)
        let (latitudes, longitudes) = (points.map(\.latitude), points.map(\.longitude))
        // About a metre of margin, and the widest point can lie between two of the 360.
        #expect(try abs(area.minLatitude - #require(latitudes.min())) < 1e-4)
        #expect(try abs(area.maxLatitude - #require(latitudes.max())) < 1e-4)
        #expect(try abs(area.minLongitude - #require(longitudes.min())) < 1e-4)
        #expect(try abs(area.maxLongitude - #require(longitudes.max())) < 1e-4)
    }

    @Test(arguments: [(90, 0, 10), (89.99, 20, 5_000), (-89.99, 20, 5_000), (10, 179.99, 5_000), (10, -179.99, 5_000)]
        as [(Double, Double, Double)])
    func atAPoleAndAcrossTheAntimeridianTheBoxHasEveryLongitude(latitude: Double, longitude: Double, radius: Double) throws {
        let area = try QueryArea(around: Self.coordinate(latitude, longitude), reaching: radius)
        #expect(area.minLongitude == -180 && area.maxLongitude == 180)
        #expect(area.minLatitude >= -90 && area.maxLatitude <= 90)
        #expect(area.maxLatitude - area.minLatitude < 0.2)
    }

    @Test func aRadiusOfZeroIsABoxAroundThePoint() throws {
        let area = try QueryArea(around: Self.coordinate(46.1, 12.25), reaching: 0)
        #expect(area.minLatitude < 46.1 && area.maxLatitude > 46.1)
        #expect(area.minLongitude < 12.25 && area.maxLongitude > 12.25)
    }

    @Test(arguments: [(.nan, 0), (0, .infinity), (91, 0), (0, 181), (-180, -180)] as [(Double, Double)])
    func aCentreThatIsNoRealPositionIsRejected(latitude: Double, longitude: Double) {
        #expect(throws: QueryError.invalidInput("centre must be a real coordinate")) {
            try QueryArea(around: Self.coordinate(latitude, longitude), reaching: 100)
        }
    }

    @Test(arguments: [-1, .nan, .infinity] as [Double])
    func aRadiusThatIsNegativeOrNotFiniteIsRejected(radius: Double) {
        #expect(throws: QueryError.invalidInput("radius must be finite and at least 0")) {
            try QueryArea(around: Self.coordinate(46.1, 12.25), reaching: radius)
        }
    }
}
