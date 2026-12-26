import CoreLocation
import Testing
@testable import MaqsData

/// The bends of a line, on lines drawn as somebody would: a point at least every 6 m of an arc, or as few as keep the
/// line within 1.5 m of it.
@Suite struct BendFinderTests {
    private func bends(step: Double = 6, _ pieces: [(Double, Double)]) -> [Bend] {
        BendFinder.bends(on: DrawnLine.coordinates(DrawnLine.points(step: step, pieces)))
    }

    /// The longest chord that lies within ``BendFinder/tolerance`` of an arc.
    private func sparse(_ radius: Double) -> Double { (8 * BendFinder.tolerance * radius).squareRoot() }

    @Test(arguments: [(12.0, 180.0), (20, 90), (64, 120), (100, 60)])
    func theRadiusIsTheArcs(radius: Double, angle: Double) throws {
        for step in [6, sparse(radius)] {
            for side in [1.0, -1] {
                let found = bends(step: step, [(150, 0), (radius, side * angle), (150, 0)])
                #expect(found.count == 1)
                let bend = try #require(found.first)
                #expect(abs(bend.radius - radius) < radius / 4, "a point every \(step) m")
                #expect(abs(bend.angle - angle) < 5)
                #expect(bend.turn == (side > 0 ? .left : .right))
                // The arc is all in the bend, with up to 55 m of each straight: where it meets one, the line turns so
                // little that the point there can speak for that much road.
                let end = 150 + radius * angle * .pi / 180
                #expect(bend.entry > 95 && bend.entry < 150 + step)
                #expect(bend.exit > end - step && bend.exit < end + 55)
                #expect(bend.tightest > 150 - step && bend.tightest < end + step)
            }
        }
    }

    @Test func straightsBesideAHairpinDoNotWidenIt() throws {
        let short = try #require(bends([(20, 0), (12, 180), (20, 0)]).first)
        let long = try #require(bends([(1_000, 0), (12, 180), (1_000, 0)]).first)
        #expect(abs(short.radius - long.radius) < 0.05 * short.radius)
        #expect(long.radius < 15)
    }

    @Test func aBendThatTightensIsAsTightAsItsTightPart() throws {
        let bend = try #require(bends([(150, 0), (100, 60), (20, 60), (150, 0)]).first)
        #expect(abs(bend.radius - 20) < 5)
        #expect(abs(bend.angle - 120) < 5)
        // Past the wide part, which is 105 m long.
        #expect(bend.tightest > 250)
    }

    @Test func oneVertexIsABend() throws {
        let found = BendFinder.bends(on: DrawnLine.coordinates([(0, 0), (100, 0), (100, 100)]))
        #expect(found.count == 1)
        let bend = try #require(found.first)
        #expect(bend.vertexCount == 1)
        #expect(abs(bend.angle - 90) < 0.1)
        #expect(bend.radius < 10)
        #expect(bend.peak.share == 1)
        #expect(abs(bend.peak.at - 100) < 0.1)
        // 45° of the 90, so one half of the vertex's 8 m of road.
        #expect(Geodesy.distance(bend.coordinate, RoadNetwork.coordinate(x: 100, y: 0)) < 3)
    }

    @Test func anSBendIsTwo() {
        #expect(bends([(100, 0), (30, 90), (30, -90), (100, 0)]).map(\.turn) == [.left, .right])
    }

    @Test func twoBendsOneWayWithTwentyMetresBetweenAreTwo() {
        // Two vertices of 60°, which speak for 6 m of road on each side.
        func bends(apart metres: Double) -> [Bend] {
            BendFinder.bends(on: DrawnLine.coordinates([
                (0, 0), (100, 0), (100 + metres / 2, metres * 3.0.squareRoot() / 2),
                (50 + metres / 2, (metres + 100) * 3.0.squareRoot() / 2),
            ]))
        }
        #expect(bends(apart: 33).map { $0.angle.rounded() } == [60, 60])
        #expect(bends(apart: 31).map { $0.angle.rounded() } == [120])
    }

    @Test func aSmallTurnTheOtherWayDoesNotSplitABend() {
        let wobble = bends([(100, 0), (30, 60), (60, -8), (30, 60), (100, 0)])
        #expect(wobble.map(\.turn) == [.left])
        #expect(bends([(100, 0), (30, 60), (60, -30), (30, 60), (100, 0)]).map(\.turn) == [.left, .right, .left])
    }

    @Test func aGentleCurveIsNoBend() {
        // With a point every 6 m the rounding of a coordinate, 0.1 m, would bend it more than the curve does.
        #expect(bends(step: 20, [(100, 0), (600, 40), (100, 0)]).isEmpty)
        #expect(bends([(500, 0), (500, 0)]).isEmpty)
    }

    @Test func theOtherWayRoundIsTheSameBend() throws {
        // One part is the tightest, so both ways find the same one.
        let line = DrawnLine.coordinates(DrawnLine.points([(150, 0), (40, 50), (15, 60), (60, 40), (80, 0)]))
        let there = try #require(BendFinder.bends(on: line).first)
        let back = try #require(BendFinder.bends(on: line.reversed()).first)
        let length = zip(line, line.dropFirst()).reduce(0) { $0 + Geodesy.distance($1.0, $1.1) }
        #expect(there.turn == .left && back.turn == .right)
        #expect(there.vertexCount == back.vertexCount)
        #expect(abs(there.radius - back.radius) < 0.01 && abs(there.angle - back.angle) < 0.01)
        #expect(abs(there.entry - (length - back.exit)) < 0.01)
        #expect(abs(there.tightest - (length - back.tightest)) < 0.01)
        #expect(abs(there.exit - (length - back.entry)) < 0.01)
    }

    @Test func aLineThatDoublesBackIsNoBend() {
        #expect(BendFinder.bends(on: DrawnLine.coordinates([(0, 0), (100, 0), (20, 0.5)])).isEmpty)
        #expect(BendFinder.bends(on: DrawnLine.coordinates([(0, 0), (100, 0), (0, 0), (100, 0)])).isEmpty)
    }

    @Test(arguments: [0, 1, 2, 3, 50]) func onePlaceIsNoLine(count: Int) {
        #expect(BendFinder.bends(on: Array(repeating: RoadNetwork.origin, count: count)).isEmpty)
    }

    @Test func aLineAcrossTheDateLine() throws {
        let points = DrawnLine.points([(150, 0), (20, 90), (150, 0)])
        func bend(at longitude: Double) throws -> Bend {
            let line = points.map {
                CLLocationCoordinate2D(
                    latitude: $0.y / Geodesy.metresPerDegreeLatitude,
                    longitude: (longitude + $0.x / Geodesy.metresPerDegreeLongitudeAtEquator)
                        .remainder(dividingBy: 360))
            }
            let found = BendFinder.bends(on: line)
            #expect(found.count == 1)
            return try #require(found.first)
        }
        let here = try bend(at: 11)
        // ±180° lies in the arc.
        let there = try bend(at: 180 - 160 / Geodesy.metresPerDegreeLongitudeAtEquator)
        #expect(here.turn == there.turn)
        #expect(abs(here.radius - there.radius) < 0.01 && abs(here.angle - there.angle) < 0.01)
        #expect(abs(here.entry - there.entry) < 0.01 && abs(here.tightest - there.tightest) < 0.01)
        #expect(Geodesy.isValid(there.coordinate))
        #expect(abs(there.coordinate.longitude) > 179)
    }
}
