import CoreLocation
import Foundation
@testable import MaqsData

/// Fixes along a line drawn in metres on ``RoadNetwork``'s plane, one a second at a constant speed, with a seeded
/// error. Every trace is made up: the line, the error and the time.
struct SyntheticTrace {
    /// The corners of the line, in metres east and north of ``RoadNetwork/origin``.
    var line: [(x: Double, y: Double)]
    /// Metres per second.
    var speed = 15.0
    /// The standard deviation of the error on each axis, in metres. It is also the accuracy the fixes state, which is
    /// 5 m when there is no error.
    var noise = 0.0
    /// The standard deviation of the course's error, in degrees.
    var courseNoise = 0.0
    /// Metres the whole trace lies to the right of its line.
    var offset = 0.0
    var seed: UInt64 = 1
    /// Whether the fixes carry a course.
    var hasCourse = true
    var start = Date(timeIntervalSinceReferenceDate: 0)

    var length: Double {
        zip(line, line.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }

    /// The fixes from the line's start to its end.
    func fixes() -> [PositionFix] {
        var random = SeededGenerator(seed: seed)
        return (0...Int(length / speed)).map { second in
            fix(at: Double(second) * speed, after: Double(second), speed: speed, random: &random)
        }
    }

    /// `count` fixes without a course at one place, `travelled` metres along the line, the first `seconds` after the
    /// start.
    func standing(at travelled: Double, from seconds: Double, count: Int) -> [PositionFix] {
        var random = SeededGenerator(seed: seed &+ 1)
        return (0..<count).map { fix(at: travelled, after: seconds + Double($0), speed: 0, random: &random) }
    }

    /// The fix `travelled` metres along the line without any error.
    func exact(at travelled: Double, after seconds: Double) -> PositionFix {
        var copy = self
        (copy.noise, copy.courseNoise) = (0, 0)
        var random = SeededGenerator(seed: seed)
        return copy.fix(at: travelled, after: seconds, speed: speed, random: &random)
    }

    private func fix(
        at travelled: Double, after seconds: Double, speed: Double, random: inout SeededGenerator
    ) -> PositionFix {
        var left = travelled
        var index = 0
        while index < line.count - 2, left > pair(index).length {
            left -= pair(index).length
            index += 1
        }
        let (east, north, _) = pair(index)
        let x = line[index].x + left * east + offset * north + noise * random.normal()
        let y = line[index].y + left * north - offset * east + noise * random.normal()
        let course = atan2(east, north) * 180 / .pi + courseNoise * random.normal()
        return PositionFix(
            coordinate: RoadNetwork.coordinate(x: x, y: y), accuracy: noise > 0 ? noise : 5,
            time: start.addingTimeInterval(seconds),
            course: hasCourse && speed > 1 ? (course + 720).truncatingRemainder(dividingBy: 360) : nil, speed: speed)
    }

    /// The direction east and north of the pair that starts at corner `index`, and its length.
    private func pair(_ index: Int) -> (east: Double, north: Double, length: Double) {
        let (a, b) = (line[index], line[index + 1])
        let length = hypot(b.x - a.x, b.y - a.y)
        return ((b.x - a.x) / length, (b.y - a.y) / length, length)
    }
}

/// SplitMix64: the same numbers for the same seed on every platform.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// A normally distributed number of mean 0 and standard deviation 1 (Box-Muller).
    mutating func normal() -> Double {
        let radius = (-2 * log(Double.random(in: Double.leastNormalMagnitude..<1, using: &self))).squareRoot()
        return radius * cos(2 * .pi * Double.random(in: 0..<1, using: &self))
    }
}
