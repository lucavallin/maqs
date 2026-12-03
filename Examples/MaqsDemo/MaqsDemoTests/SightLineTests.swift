import CoreLocation
import Testing
@testable import MaqsDemo

/// The sight line's own maths: which ground the observer sees, how the drawn line splits, where a bearing leads.
/// The observer's eye is 1.7 m above the ground at the first point, and `MaqsTerrain`'s line of sight uses a 10 m
/// margin.
@Suite struct SightLineTests {
    typealias Point = (distance: Double, apparent: Double?)

    @Test("flat ground ahead of the observer is in sight")
    func flatGroundIsInSight() {
        let seen = SightLine.seen(observerGround: 1000, points: [(0, 1000), (100, 1000), (200, 1000)], margin: 10)
        #expect(seen == [.inSight, .inSight, .inSight])
    }

    @Test("ground behind a ridge is out of sight")
    func aRidgeHidesTheGroundBehindIt() {
        let seen = SightLine.seen(observerGround: 1000, points: [(0, 1000), (1000, 1200), (2000, 1100)], margin: 10)
        #expect(seen == [.inSight, .inSight, .outOfSight])
    }

    @Test("a bump next to the eye lower than the margin hides nothing, and with no margin it would",
          arguments: [(10.0, SightLine.Seen.inSight), (0.0, SightLine.Seen.outOfSight)])
    func theMarginKeepsNoiseNearTheEyeFromHidingTheView(margin: Double, far: SightLine.Seen) {
        let points: [Point] = [(0, 1000), (10, 1003), (1000, 1010)]
        let seen = SightLine.seen(observerGround: 1000, points: points, margin: margin)
        #expect(seen == [.inSight, .inSight, far])
    }

    @Test("ground beyond a missing elevation is unknown, unless known ground hides it")
    func knownGroundThatHidesWinsOverMissingGround() {
        let points: [Point] = [(0, 1000), (100, nil), (200, 1000), (1000, 2000), (2000, 1500)]
        let seen = SightLine.seen(observerGround: 1000, points: points, margin: 10)
        #expect(seen == [.inSight, .unknown, .unknown, .unknown, .outOfSight])
    }

    @Test("without the observer's own ground the whole line is unknown")
    func noObserverGroundMakesEverythingUnknown() {
        let seen = SightLine.seen(observerGround: nil, points: [(0, nil), (100, 1000), (200, 900)], margin: 10)
        #expect(seen == [.unknown, .unknown, .unknown])
    }

    @Test("stretches join end to end, except across an unknown one, which is not drawn")
    func stretchesJoinExceptAcrossUnknownGround() {
        let coordinates = (0..<5).map { CLLocationCoordinate2D(latitude: 46 + Double($0) / 100, longitude: 12) }
        let split = SightLine.stretches(coordinates, seen: [.inSight, .inSight, .outOfSight, .unknown, .inSight])
        #expect(split.stretches.map(\.seen) == [.inSight, .outOfSight, .unknown, .inSight])
        #expect(split.stretches.map { $0.coordinates.map(\.latitude) } == [
            [46.00, 46.01],
            [46.01, 46.02], // starts where the last one ends
            [46.02, 46.03],
            [46.04], // the unknown stretch before it is not drawn, so the line breaks
        ])
        #expect(split.stretchOf == [0, 0, 1, 2, 3])
    }

    @Test("a bearing leads along the great circle, across the antimeridian too",
          arguments: [
            (46.0, 12.0, 0.0, 47.0, 12.0),
            (0.0, 0.0, 90.0, 0.0, 1.0),
            (0.0, 179.5, 90.0, 0.0, -179.5),
          ])
    func destinationFollowsTheBearing(latitude: Double, longitude: Double, bearing: Double,
                                      endLatitude: Double, endLongitude: Double) {
        // One degree of arc on the sphere `destination` uses.
        let degree = 6_371_008.8 * .pi / 180
        let end = SightLine.destination(from: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                                        bearing: bearing, distance: degree)
        #expect(abs(end.latitude - endLatitude) < 1e-9)
        #expect(abs(end.longitude - endLongitude) < 1e-9)
    }

    @Test("a line that starts at the pole still has a destination")
    func destinationAtThePoleIsFinite() {
        let end = SightLine.destination(from: CLLocationCoordinate2D(latitude: 90, longitude: 0), bearing: 0,
                                        distance: SightLine.length)
        #expect(end.latitude.isFinite && end.longitude.isFinite)
    }
}
