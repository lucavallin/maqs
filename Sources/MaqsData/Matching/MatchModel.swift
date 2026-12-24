import Foundation

/// The formulas and weights of map matching, shared by the live matcher and the matching of a recorded track.
///
/// They are costs, the negative natural logarithm of a likelihood: 0 is a perfect fit, and costs of independent
/// evidence add up. A road is judged by its distance from the fix, its heading against the course, and how well the way
/// along the roads from the previous fix agrees with the straight line. Being on no known road costs a constant, so it
/// wins once the roads near fit worse than that. The weights were tuned on made-up trips over real road geometry
/// (ADR 0041).
enum MatchModel {
    // MARK: What is looked at

    /// The most places on roads one fix is compared with, before each is split into its directions.
    static let maximumPlaces = 8
    /// The worst accuracy a fix can have and still count, in metres. Roads are looked for within 100 m at most, which
    /// is twice this: of a fix vaguer than that, the road it was taken on is too often not even looked at, and finding
    /// none would then pass for being on none.
    static let coarsestAccuracy = 50.0
    /// Seconds after which the earlier fixes no longer count.
    static let maximumGap = 30.0
    /// Metres per second above which the earlier fixes no longer count.
    static let maximumSpeed = 100.0
    /// The longest way along the roads that is looked for between two fixes, in metres.
    static let maximumRoute = 1_500.0
    /// A place that costs this much more than the best one is dropped: its likelihood is one in 160,000.
    static let negligible = 12.0

    /// Whether `fix` is too vague to say anything: it must not change what the other fixes say
    /// (``coarsestAccuracy``).
    static func isTooCoarse(_ fix: PositionFix) -> Bool {
        fix.accuracy > coarsestAccuracy
    }

    /// How far around a fix roads are looked for, in metres.
    static func reach(accuracy: Double) -> Double {
        min(100, max(30, 2 * accuracy))
    }

    /// The same for a road the user was just on. One fix further off than ``reach(accuracy:)``, as one in twenty is
    /// at an accuracy of 15 m or more, must not lose the road.
    static func heldReach(accuracy: Double) -> Double {
        max(reach(accuracy: accuracy), min(100, 4 * deviation(accuracy: accuracy)))
    }

    /// The standard deviation of a fix's error across a road, in metres.
    static func deviation(accuracy: Double) -> Double {
        max(5, accuracy)
    }

    // MARK: One fix

    /// Metres per second above which the course says something about the road.
    static let courseSpeed = 3.0
    /// The standard deviation between the course and the road's heading, in degrees: the receiver's error, and its lag
    /// in a bend.
    private static let courseDeviation = 20.0
    /// The most a course can count against a road.
    private static let maximumCourseCost = 6.0
    /// The cost of being on no known road, for the position and for the course.
    private static let offRoadPosition = 1.2
    private static let offRoadCourse = 1.0
    /// The most a road costs for the fix being inaccurate, reached at about 33 m: by then the position alone fits a road
    /// no better than being on none.
    private static let maximumVagueness = 1.2

    /// The course of `fix` when it is known and the user is fast enough for it to count.
    static func course(of fix: PositionFix) -> Double? {
        guard let course = fix.course, course.isFinite, course >= 0, let speed = fix.speed, speed > courseSpeed
        else { return nil }
        return course
    }

    /// How badly a road fits `fix` that passes it at `distance` metres and is travelled there towards `heading`.
    static func roadCost(distance: Double, heading: Double, fix: PositionFix) -> Double {
        let deviation = deviation(accuracy: fix.accuracy)
        var cost = distance * distance / (2 * deviation * deviation)
        cost += min(maximumVagueness, max(0, log(deviation / 10)))
        if let course = course(of: fix) {
            let difference = (course - heading).remainder(dividingBy: 360)
            cost += min(maximumCourseCost, difference * difference / (2 * courseDeviation * courseDeviation))
        }
        return cost
    }

    /// The cost of being on no known road at `fix`.
    static func offRoadCost(_ fix: PositionFix) -> Double {
        offRoadPosition + (course(of: fix) == nil ? 0 : offRoadCourse)
    }

    // MARK: From one fix to the next

    /// The cost of leaving the known roads, of coming back onto one, and of turning round on a road.
    static let leaving = 8.0
    static let joining = 9.0
    static let turningRound = 3.0
    /// Metres of difference between the way along the roads and the straight line that cost 1, at a deviation of 1 m.
    private static let stepTolerance = 3.2

    /// The cost of having travelled `route` metres along the roads between two fixes `straight` metres apart.
    static func stepCost(route: Double, straight: Double, deviation: Double) -> Double {
        abs(route - straight) / (stepTolerance * deviation)
    }

    /// The longest way along the roads worth looking for: a longer one costs more than leaving the roads and coming
    /// back, which is always possible.
    static func longestRoute(straight: Double, deviation: Double) -> Double {
        min(maximumRoute, straight + (leaving + joining) * stepTolerance * deviation)
    }

    // MARK: Which fixes connect

    /// Whether `next` can continue from `fix`: later, by at most ``maximumGap``, and no further away than
    /// ``maximumSpeed`` allows once both fixes' accuracies are taken off.
    static func leads(from fix: PositionFix, to next: PositionFix) -> Bool {
        let seconds = next.time.timeIntervalSince(fix.time)
        let distance = Geodesy.distance(fix.coordinate, next.coordinate) - fix.accuracy - next.accuracy
        return seconds > 0 && seconds <= maximumGap && distance <= maximumSpeed * seconds
    }

    /// Whether `next` repeats `fix`, the last one that counted, because the rider stands still there.
    static func isStanding(_ next: PositionFix, since fix: PositionFix) -> Bool {
        guard let speed = next.speed, speed >= 0, speed < standingSpeed, next.accuracy >= fix.accuracy else {
            return false
        }
        return Geodesy.distance(fix.coordinate, next.coordinate) <= standingReach(accuracy: next.accuracy)
            && leads(from: fix, to: next)
    }

    // MARK: The length of a track off the roads

    /// How far apart two fixes have to be, in metres, before the line between them measures the way and not the errors:
    /// 2.5 times their accuracies together. Closer, noise makes a track longer; further, bends are cut off.
    static func apart(_ a: PositionFix, _ b: PositionFix) -> Double {
        2.5 * (a.accuracy + b.accuracy)
    }

    // MARK: A short way at a junction

    /// Metres on one road, between two others, below which a track has to need it (``needed``).
    static let shortVisit = 100.0
    /// How many fixes on such a stretch are enough to need it, whatever the way without it costs. It bounds the work,
    /// too: a rider in a queue gives a fix a second.
    static let enoughFixes = 30
    /// How much more the likeliest way without a short stretch must cost before the stretch counts.
    static let needed = 3.0
    /// How many fixes before and after a short stretch the way without it can differ.
    static let visitReach = 2

    // MARK: A gap in a recorded track

    /// How much longer than the straight line the way along the roads can be and still be the plain connection.
    static let plainDetour = 1.2
    /// Metres per second along the roads above which nobody travelled them.
    static let plainSpeed = 70.0
    /// The longest gap a road can bridge, in metres in a straight line: a little more than the longest road tunnel,
    /// 24.5 km. It bounds the search, which grows with the square of the distance.
    static let longestPlainGap = 25_000.0

    // MARK: Standing still

    /// Metres per second below which the user stands still.
    static let standingSpeed = 1.0

    /// How far a fix of a user who stands still can be from the last one used, in metres: a fix further away counts,
    /// whatever speed it states.
    static func standingReach(accuracy: Double) -> Double {
        4 * deviation(accuracy: accuracy)
    }

    // MARK: The answer

    /// How much better the best answer must be than the next, about 9 to 2.
    static let margin = 1.5
    /// Two places this many metres of road apart, one ahead of the other, are one answer: where one way of a road ends
    /// and the next begins, both fit.
    static let samePlace = 20.0

    /// The cost of any of `costs` being true.
    static func total(_ costs: [Double]) -> Double {
        guard let least = costs.min(), least.isFinite else { return .infinity }
        return least - log(costs.reduce(0) { $0 + exp(least - $1) })
    }
}
