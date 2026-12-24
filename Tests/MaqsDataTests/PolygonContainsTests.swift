import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

@Suite struct PolygonContainsTests {
    /// The point `x` east and `y` north of 12° E, 46° N, in millionths of a degree.
    private static func point(_ x: Int, _ y: Int) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: Double(46_000_000 + y) / 1e6, longitude: Double(12_000_000 + x) / 1e6)
    }

    /// The closed ring through `points`.
    private static func ring(_ points: [(Int, Int)]) -> [CLLocationCoordinate2D] {
        (points + points.prefix(1)).map { point($0.0, $0.1) }
    }

    /// Which of `areas`, each one ring, hold the point.
    private static func holders(
        _ x: Int, _ y: Int, of areas: [String: [CLLocationCoordinate2D]]
    ) -> [String] {
        areas.filter { PolygonContains.contains(point(x, y), in: [[$0.value]]) }.keys.sorted()
    }

    private static let squareRing = ring([(0, 0), (40, 0), (40, 40), (0, 40)])

    /// A square of 40 × 40 cut into four areas that meet at (20, 20). Their borders run west (east to west), north
    /// (south to north) and, slanted, east to (40, 10) and south to (10, 0). Two rings are drawn clockwise.
    private static let quarters: [String: [CLLocationCoordinate2D]] = [
        "northWest": ring([(0, 20), (20, 20), (20, 40), (0, 40)]),
        "northEast": ring([(20, 40), (40, 40), (40, 10), (20, 20)]),
        "southEast": ring([(20, 20), (10, 0), (40, 0), (40, 10)]),
        "southWest": ring([(0, 0), (0, 20), (20, 20), (10, 0)]),
    ]

    // MARK: One outline

    @Test func aPointIsInOrOut() {
        let square = [[Self.squareRing]]
        #expect(PolygonContains.contains(Self.point(20, 20), in: square))
        for (x, y) in [(-1, 20), (41, 20), (20, -1), (20, 41), (-1, -1), (41, 41)] {
            #expect(!PolygonContains.contains(Self.point(x, y), in: square), "\(x), \(y)")
        }
        #expect(!PolygonContains.contains(Self.point(20, 20), in: []))
        #expect(!PolygonContains.contains(Self.point(20, 20), in: [[[]]]))
    }

    @Test func theSouthAndWestSidesAreInAndTheNorthAndEastSidesAreOut() {
        let square = [[Self.squareRing]]
        for (x, y) in [(20, 0), (0, 20), (0, 0)] {
            #expect(PolygonContains.contains(Self.point(x, y), in: square), "\(x), \(y)")
        }
        for (x, y) in [(20, 40), (40, 20), (40, 40), (0, 40), (40, 0)] {
            #expect(!PolygonContains.contains(Self.point(x, y), in: square), "\(x), \(y)")
        }
    }

    @Test func aHoleIsOutAndAnIslandInItIsIn() {
        let hole = Self.ring([(10, 10), (30, 10), (30, 30), (10, 30)])
        let island = Self.ring([(15, 15), (25, 15), (25, 25), (15, 25)])
        let area = [[Self.squareRing, hole], [island]]
        #expect(PolygonContains.contains(Self.point(5, 20), in: area))
        #expect(!PolygonContains.contains(Self.point(12, 20), in: area))
        #expect(PolygonContains.contains(Self.point(20, 20), in: area))
    }

    @Test func aPositionBetweenTheSixDecimalsIsRoundedToThem() {
        let square = [[Self.squareRing]]
        let west = CLLocationCoordinate2D(latitude: 46.00002, longitude: 11.9999996)
        #expect(PolygonContains.contains(west, in: square))
        let further = CLLocationCoordinate2D(latitude: 46.00002, longitude: 11.9999994)
        #expect(!PolygonContains.contains(further, in: square))
    }

    // Rounding can make a ring touch itself at a tip, which a strict polygon may not do.
    @Test func aRingThatTouchesItselfStillAnswers() {
        let hourglass = [[Self.ring([(0, 0), (40, 0), (20, 20), (40, 40), (0, 40), (20, 20)])]]
        #expect(PolygonContains.contains(Self.point(20, 10), in: hourglass))
        #expect(PolygonContains.contains(Self.point(20, 30), in: hourglass))
        #expect(!PolygonContains.contains(Self.point(5, 20), in: hourglass))
        #expect(!PolygonContains.contains(Self.point(35, 20), in: hourglass))
    }

    // MARK: Neighbours

    @Test("a point on a border is in the area to its east or north", arguments: [
        (10, 20, "northWest"), (20, 30, "northEast"), (30, 15, "northEast"), (15, 10, "southEast"), (20, 20, "northEast"),
    ])
    func borderPoints(x: Int, y: Int, expected: String) {
        #expect(Self.holders(x, y, of: Self.quarters) == [expected])
    }

    @Test func everyPointOfAPartitionIsInExactlyOneArea() {
        for x in 0..<40 {
            for y in 0..<40 {
                let holders = Self.holders(x, y, of: Self.quarters)
                #expect(holders.count == 1, "\(x), \(y): \(holders)")
            }
        }
    }

    // Neighbours draw their common edge in opposite directions. These positions lie exactly on one, and the usual formula in
    // floating point rounds differently for the two directions: it puts each position in both areas or in none.
    @Test("a point on a slanted border is in exactly one area", arguments: [
        (-7_456, 7_578, 379, 358), (5_004, -3_706, -116, 149), (5_053, 7_404, -293, 447),
    ])
    func pointsOnASlantedBorder(x: Int, y: Int, east: Int, north: Int) {
        let south = (x, y)
        let end = (x + 2 * east, y + 2 * north)
        let areas = ["east": Self.ring([south, (x + 2_000, y + north), end]),
                     "west": Self.ring([end, (x - 2_000, y + north), south])]
        #expect(Self.holders(x + east, y + north, of: areas) == ["east"])
    }

    // Long edges at odd angles, whose crossings fall between the six decimals.
    @Test func pointsAroundACornerOfManyAreasAreInExactlyOne() {
        let rim = [(99_991, 7_919), (41_233, 99_989), (-35_317, 88_883), (-99_971, 13_331), (-71_993, -64_951),
                   (3_571, -99_961), (77_773, -55_553)]
        var areas: [String: [CLLocationCoordinate2D]] = [:]
        for (index, start) in rim.enumerated() {
            let end = rim[(index + 1) % rim.count]
            // Every other one clockwise.
            areas["\(index)"] = Self.ring(index % 2 == 0 ? [(0, 0), start, end] : [end, start, (0, 0)])
        }
        for x in -12...12 {
            for y in -12...12 {
                let holders = Self.holders(x, y, of: areas)
                #expect(holders.count == 1, "\(x), \(y): \(holders)")
            }
        }
        // And beside the borders on their way out.
        for (endX, endY) in rim {
            for step in 1..<20 {
                for offset in -1...1 {
                    let holders = Self.holders(endX * step / 20 + offset, endY * step / 20, of: areas)
                    #expect(holders.count == 1, "\(endX) × \(step) / 20 + \(offset): \(holders)")
                }
            }
        }
    }

    @Test func theFixturesSharedBordersBelongToOneMunicipalityEach() async throws {
        struct Edge: Hashable {
            let south: [Double], north: [Double]
            init(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) {
                let ends = [[a.latitude, a.longitude], [b.latitude, b.longitude]].sorted { $0.lexicographicallyPrecedes($1) }
                (south, north) = (ends[0], ends[1])
            }
        }
        let areas = try Areas(files: [Fixtures.url("test/test-boundaries.v1.sqlite")])
        var outlines: [[[[CLLocationCoordinate2D]]]] = []
        var uses: [Edge: Int] = [:]
        for id in [46_745, 46_834, 46_895] as [Area.ID] {
            let polygons = try #require(await areas.outline(of: id, simplified: false)).polygons
            outlines.append(polygons)
            for ring in polygons.joined() {
                for (a, b) in zip(ring, ring.dropFirst()) { uses[Edge(a, b), default: 0] += 1 }
            }
        }
        let shared = uses.filter { $0.value == 2 }.keys
        #expect(shared.count == 1_451)
        for edge in shared {
            let middle = CLLocationCoordinate2D(
                latitude: (edge.south[0] + edge.north[0]) / 2, longitude: (edge.south[1] + edge.north[1]) / 2)
            let holders = outlines.count(where: { PolygonContains.contains(middle, in: $0) })
            #expect(holders == 1)
        }
    }
}
