import CoreLocation
import Foundation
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

    /// To a quarter, and to a third for the shortest: hardly more than the 45° the radius is measured over.
    @Test(arguments: [(12.0, 180.0, 4.0), (20, 60, 3), (20, 90, 4), (64, 120, 4), (100, 60, 4)])
    func theRadiusIsTheArcs(radius: Double, angle: Double, part: Double) throws {
        for step in [6, sparse(radius)] {
            for side in [1.0, -1] {
                let found = bends(step: step, [(150, 0), (radius, side * angle), (150, 0)])
                #expect(found.count == 1)
                let bend = try #require(found.first)
                #expect(abs(bend.radius - radius) < radius / part, "a point every \(step) m")
                #expect(abs(bend.angle - angle) < 5)
                #expect(bend.turn == (side > 0 ? .left : .right))
                // Where the arc meets a straight, its last point speaks for no more road than half the way to the next.
                let end = 150 + radius * angle * .pi / 180
                #expect(abs(bend.entry - 150) < step / 2 + 0.5)
                #expect(abs(bend.exit - end) < step / 2 + 0.5)
                #expect(bend.tightest > 150 - step && bend.tightest < end + step)
            }
        }
    }

    /// Under 45° the radius is measured over the whole bend, so a piece of the straight in it would widen it most.
    @Test(arguments: [30.0, 40, 50]) func aShortTightBendIsNotAWideOne(angle: Double) throws {
        let found = bends([(150, 0), (20, angle), (150, 0)])
        #expect(found.count == 1)
        let bend = try #require(found.first)
        #expect(bend.radius > 18 && bend.radius < 31)
        #expect(abs(bend.angle - angle) < 1)
        let end = 150 + 20 * angle * .pi / 180
        #expect(abs(bend.entry - 150) < 6 && abs(bend.exit - end) < 6)
        #expect(bend.tightest > 147 && bend.tightest < end + 3)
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

    /// A finely drawn arc meets a straight at a point that turns little, which must not reach over the straight.
    @Test(arguments: [40.0, 70, 120]) func aStraightBetweenTwoFineArcsKeepsThemApart(metres: Double) {
        let found = bends([(100, 0), (20, 90), (metres, 0), (20, 90), (100, 0)])
        #expect(found.map { $0.angle.rounded() } == [90, 90])
        #expect(bends([(100, 0), (20, 90), (15, 0), (20, 90), (100, 0)]).count == 1)
    }

    @Test func aSmallTurnTheOtherWayDoesNotSplitABend() {
        let wobble = bends([(100, 0), (30, 60), (60, -8), (30, 60), (100, 0)])
        #expect(wobble.map(\.turn) == [.left])
        #expect(bends([(100, 0), (30, 60), (60, -30), (30, 60), (100, 0)]).map(\.turn) == [.left, .right, .left])
    }

    @Test func theAngleIsFromTheStartOfTheBendToItsEnd() {
        // 40° left, 8° right and 40° left, 15 m apart.
        func point(_ from: (x: Double, y: Double), _ metres: Double, _ degrees: Double) -> (x: Double, y: Double) {
            (from.x + metres * cos(degrees * .pi / 180), from.y + metres * sin(degrees * .pi / 180))
        }
        let a = (x: 100.0, y: 0.0), b = point(a, 15, 40), c = point(b, 15, 32), d = point(c, 100, 72)
        let found = BendFinder.bends(on: DrawnLine.coordinates([(0, 0), a, b, c, d]))
        #expect(found.map(\.turn) == [.left])
        #expect(found.allSatisfy { abs($0.angle - 72) < 1 })
    }

    @Test func aStraightDrawnWithAJitterIsNoLongBend() {
        // 0.2 m to either side every 10 m: 4.6° left, 4.6° right, and so on.
        let jitter = (0...40).map { (x: 10 * Double($0), y: $0.isMultiple(of: 2) ? 0.2 : -0.2) }
        let found = BendFinder.bends(on: DrawnLine.coordinates(jitter))
        #expect(found.allSatisfy { $0.angle > 0 && $0.angle < 10 })
        // Where rounding makes one turn a hair smaller than its neighbours, two or three of them become one: 30 or 50 m.
        #expect(found.allSatisfy { $0.exit - $0.entry < 60 })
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
