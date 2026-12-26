import CoreLocation
import Foundation
@testable import MaqsData

/// A made-up trip over the roads of a file, for the bends-ahead prototype: the true way, the speed along it, and the
/// fixes a receiver would give.
struct SimulatedRide {
    /// A piece of one road, travelled from `from` to `to` metres along it.
    struct Leg {
        let road: RoadSegment.ID
        let from: Double
        let to: Double
        var direction: TravelDirection { to >= from ? .forward : .backward }
        var length: Double { abs(to - from) }
    }

    /// What a driver needs, in the simulation only: nothing here is a rule of the package.
    enum Driver {
        /// Metres per second squared: across in a bend, slowing down, and speeding up.
        static let across = 3.0
        static let braking = 3.0
        static let pulling = 2.0
        /// Seconds between the warning and the brakes.
        static let reaction = 2.5
        /// Degrees a bend has to turn to matter.
        static let leastAngle = 30.0
        static func speed(in bend: Bend) -> Double { (across * bend.radius).squareRoot() }
    }

    let legs: [Leg]
    let line: [CLLocationCoordinate2D]
    /// Metres along ``line`` to each vertex, and to the start of each leg.
    let offsets: [Double]
    let starts: [Double]
    let bends: [Bend]
    /// Where the trip left the road it was on for another, in metres.
    let turnings: [Double]
    /// Metres per second at every metre.
    private(set) var speeds: [Double] = []
    /// Seconds from the start at every metre.
    private(set) var times: [Double] = []

    var length: Double { offsets[offsets.count - 1] }

    init(legs: [Leg], turnings: [Double], cruise: Double, geometry: (RoadSegment.ID) -> [CLLocationCoordinate2D]) {
        self.legs = legs
        self.turnings = turnings
        var line: [CLLocationCoordinate2D] = []
        var starts: [Double] = []
        var length = 0.0
        var offsets: [Double] = []
        for leg in legs {
            starts.append(length)
            for point in Self.piece(of: geometry(leg.road), from: leg.from, to: leg.to) {
                if let last = line.last {
                    let step = Geodesy.distance(last, point)
                    if step < 0.05 { continue }
                    length += step
                }
                line.append(point)
                offsets.append(length)
            }
        }
        (self.line, self.offsets, self.starts) = (line, offsets, starts)
        bends = BendFinder.bends(on: line)
        plan(cruise: cruise)
    }

    /// The part of `line` between two distances along it, in the order travelled.
    static func piece(of line: [CLLocationCoordinate2D], from: Double, to: Double) -> [CLLocationCoordinate2D] {
        let (low, high) = (min(from, to), max(from, to))
        var result = [Geodesy.point(on: line, at: low)]
        var along = 0.0
        for (a, b) in zip(line, line.dropFirst()) {
            along += Geodesy.distance(a, b)
            if along > low + 0.05, along < high - 0.05 { result.append(b) }
        }
        result.append(Geodesy.point(on: line, at: high))
        return to >= from ? result : result.reversed()
    }

    private mutating func plan(cruise: Double) {
        let count = Int(length) + 1
        var speeds = [Double](repeating: cruise, count: count)
        for bend in bends where bend.angle >= Driver.leastAngle {
            let limit = max(2, Driver.speed(in: bend))
            for metre in max(0, Int(bend.entry))...max(0, min(count - 1, Int(bend.exit))) {
                speeds[metre] = min(speeds[metre], limit)
            }
        }
        for metre in speeds.indices.dropLast().reversed() {
            speeds[metre] = min(speeds[metre], (speeds[metre + 1] * speeds[metre + 1] + 2 * Driver.braking).squareRoot())
        }
        for metre in speeds.indices.dropFirst() {
            speeds[metre] = min(speeds[metre], (speeds[metre - 1] * speeds[metre - 1] + 2 * Driver.pulling).squareRoot())
        }
        var times = [0.0]
        for metre in speeds.indices.dropFirst() {
            times.append(times[metre - 1] + 2 / (speeds[metre] + speeds[metre - 1]))
        }
        (self.speeds, self.times) = (speeds, times)
    }

    /// How far `coordinate` lies from the line between two distances along it, looked at every two metres.
    func distance(to coordinate: CLLocationCoordinate2D, from: Double, to: Double) -> Double {
        stride(from: max(0, from), through: min(length, to), by: 2).map {
            Geodesy.distance(Geodesy.point(on: line, at: $0), coordinate)
        }.min() ?? .infinity
    }

    /// Seconds from the start at `metres`.
    func time(at metres: Double) -> Double { times[max(0, min(times.count - 1, Int(metres)))] }

    /// The latest moment a warning of `bend` still leaves the driver ``Driver/reaction`` seconds before the brakes.
    func deadline(for bend: Bend) -> Double {
        var metre = max(0, min(speeds.count - 1, Int(bend.entry)))
        while metre > 0, speeds[metre - 1] > speeds[metre] + 1e-6 { metre -= 1 }
        return times[metre] - Driver.reaction
    }

    /// The true road at `metres`: the leg, and metres along its road.
    func place(at metres: Double) -> (leg: Int, along: Double) {
        let leg = max(0, (starts.firstIndex { $0 > metres } ?? starts.count) - 1)
        let ahead = min(metres - starts[leg], legs[leg].length)
        return (leg, legs[leg].from + (legs[leg].direction == .forward ? ahead : -ahead))
    }

    /// The error of a receiver on each axis: its size in metres, and whether it drifts over about 20 s, as real ones
    /// do, or is new every second.
    struct Error {
        let metres: Double
        let drifts: Bool
        var name: String { "\(Int(metres)) m\(drifts ? " drifting" : "")" }
    }

    /// A fix a second, with where the driver really was. The course is the way travelled in the last second, so it lags
    /// in bends, with an error of 4°.
    func fixes(_ error: Error, random: inout SeededGenerator) -> [(fix: PositionFix, metres: Double)] {
        var result: [(PositionFix, Double)] = []
        var metre = 0
        var drift = (x: error.metres * random.normal(), y: error.metres * random.normal())
        let kept = error.drifts ? exp(-1.0 / 20) : 0
        let fresh = (1 - kept * kept).squareRoot()
        for second in 0...Int(times[times.count - 1]) {
            while metre + 1 < times.count, times[metre + 1] <= Double(second) { metre += 1 }
            let speed = speeds[metre]
            let metres = min(length, Double(metre) + (Double(second) - times[metre]) * speed)
            let point = Geodesy.point(on: line, at: metres)
            let before = Geodesy.point(on: line, at: max(0, metres - max(3, speed)))
            drift = (kept * drift.x + fresh * error.metres * random.normal(),
                     kept * drift.y + fresh * error.metres * random.normal())
            let scale = Geodesy.metresPerDegreeLongitudeAtEquator * cos(point.latitude * .pi / 180)
            let course = Geodesy.initialBearing(from: before, to: point) + 4 * random.normal()
            result.append((
                PositionFix(
                    coordinate: CLLocationCoordinate2D(
                        latitude: point.latitude + drift.y / Geodesy.metresPerDegreeLatitude,
                        longitude: point.longitude + drift.x / scale),
                    accuracy: max(5, error.metres), time: Date(timeIntervalSinceReferenceDate: Double(second)),
                    course: metres < 3 ? nil : (course + 720).truncatingRemainder(dividingBy: 360), speed: speed),
                metres))
        }
        return result
    }
}
