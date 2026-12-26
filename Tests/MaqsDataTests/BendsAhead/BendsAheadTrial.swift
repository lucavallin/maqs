import CoreLocation
import Foundation
import Testing
@testable import MaqsData

/// One set of trips through the bends-ahead prototype: every fix goes to ``RoadMatcher``, every answer to the road
/// ahead, and what would have been announced is compared with the bends the trip really had.
struct BendsAheadTrial {
    /// Which bends count: those of the likeliest way on, only as far as the first fork, or those of every way on.
    /// `published` is the likeliest way with the corners and radii the files hold, as `cornersAhead` gives them.
    enum Source: CaseIterable {
        case published, untilAFork, likeliest, everyWay
    }

    struct Counts {
        var inTime = 0, late = 0, missed = 0
        /// Announced and not on the trip: named beyond a junction the driver took another way at, or from a road the
        /// driver wasn't on.
        var falseAtFork = 0, falseByMatch = 0
        /// Announced, on the trip, and no bend the driver had to know of: too wide or too short a turn.
        var needless = 0
        /// Announced, though the same bend of the trip had been already.
        var again = 0
        var bends: Int { inTime + late + missed }
    }

    var counts: [Source: Counts] = [:]
    var metres = 0.0
    var fixes = 0, right = 0, wrong = 0, unsure = 0, off = 0
    /// Fixes on a road the matcher's files don't hold, and those of them for which a road was named.
    var hiddenFixes = 0, hiddenNamed = 0
    var hiddenFalse = 0
    var hiddenMetres = 0.0
    /// How far the distance to a bend was off when it was announced, in metres.
    var distanceErrors: [Double] = []
    /// By how many seconds the late ones were late (likeliest way).
    var lateBy: [Double] = []
    /// The trip's roundabouts, whose bends don't count.
    var roundabouts: Set<RoadSegment.ID> = []
    /// Seconds from the announcement to the start of the bend.
    var notice: [Double] = []
    var matchTimes: [Double] = []
    var aheadTimes: [Double] = []
    var allWaysTimes: [Double] = []

    /// How many seconds an answer is carried on, along the likeliest way at the last speed, once the matcher is unsure.
    var held = 3.0
    /// The same while no fix comes at all.
    var heldWithoutFixes = 0.0

    /// How far ahead a bend is spoken of: from the speed the driver can have reached when the brakes are due, not the
    /// one of the last fix, as somebody who leaves one hairpin speeds up towards the next. The 4.5 s are the driver's
    /// 2.5 and two for the fix's age and the wait for the next one.
    static func reach(speed: Double, bend: Double) -> Double {
        let speed = speed + SimulatedRide.Driver.pulling * SimulatedRide.Driver.reaction
        return speed * 4.5 + max(0, speed * speed - bend * bend) / (2 * SimulatedRide.Driver.braking)
    }

    init() {
        for way in Source.allCases { counts[way] = Counts() }
    }

    private struct Said {
        let turn: Turn
        let coordinate: CLLocationCoordinate2D
        let second: Double
        /// Whether the matcher had the true road.
        let wasRight: Bool
        let onHidden: Bool
        let toEntry: Double
        let toExit: Double
        let metres: Double
    }

    /// Whether an announced place lies on `bend` of the trip. Its own tightest part may be another one of the same bend,
    /// as it was found on less of the road.
    private static func isPlace(_ said: Said, on bend: Bend, of ride: SimulatedRide, within metres: Double) -> Bool {
        guard said.turn == bend.turn, said.metres < bend.exit, said.metres > bend.entry - 1_500 else { return false }
        return Geodesy.distance(said.coordinate, bend.coordinate) < metres
            || ride.distance(to: said.coordinate, from: bend.entry - 10, to: bend.exit + 10) < 10
    }

    /// Runs one trip. `hidden` are the ways `roads` doesn't hold.
    mutating func run(
        _ ride: SimulatedRide, forks: [Double], cruise: Double, error: SimulatedRide.Error,
        roads: Roads, graph: inout RoadGraph, horizon: RoadHorizon, hidden: Set<RoadSegment.ID> = [],
        silent: ClosedRange<Double>? = nil, random: inout SeededGenerator
    ) async throws {
        let clock = ContinuousClock()
        func milliseconds(_ duration: Duration) -> Double {
            Double(duration.components.attoseconds) / 1e15 + Double(duration.components.seconds) * 1e3
        }
        let matcher = RoadMatcher(roads: roads)
        var said: [Source: [Said]] = [:]
        var last: (position: RoadPosition, second: Double, wasRight: Bool)?
        var lastSpeed = 0.0
        let trip = ride.fixes(error, random: &random)
        for (fix, metres) in trip {
            let second = fix.time.timeIntervalSinceReferenceDate
            let isSilent = silent?.contains(metres) ?? false
            if isSilent, heldWithoutFixes == 0 { continue }
            var match = RoadMatch.unsure
            if !isSilent {
                matchTimes.append(milliseconds(try await clock.measure { match = try await matcher.update(fix) }))
                lastSpeed = fix.speed ?? 0
            }
            let truth = ride.place(at: metres)
            let isHidden = hidden.contains(ride.legs[truth.leg].road)
            var position: RoadPosition?
            var wasRight = false
            var moved = 0.0
            if !isSilent { fixes += 1 }
            if isHidden { hiddenFixes += 1 }
            switch match {
            case .road(let road):
                position = road
                wasRight = ride.legs.indices.contains { index in
                    let leg = ride.legs[index]
                    return leg.road == road.segment.id && leg.direction == road.direction
                        && ride.starts[index] < metres + 30 && ride.starts[index] + leg.length > metres - 30
                }
                last = (road, second, wasRight)
                if isHidden { hiddenNamed += 1 } else if wasRight { right += 1 } else { wrong += 1 }
            case .unsure:
                if !isHidden, !isSilent { unsure += 1 }
                if let last, second - last.second <= (isSilent ? heldWithoutFixes : held) {
                    (position, wasRight) = (last.position, last.wasRight)
                    moved = (second - last.second) * lastSpeed
                }
            case .offKnownRoads:
                if !isHidden { off += 1 }
                last = nil
            }
            guard let position else { continue }

            // What an app might do with the answer: speak of a bend the driver can't take at the pace they like, early
            // enough to brake to a stop.
            let asked = Self.reach(speed: lastSpeed, bend: 0) + moved
            // The package walks on past the distance by itself; the other two sources don't.
            let distance = asked + LookaheadWalk.beyond
            graph.startStep()
            guard let road = try graph.road(position.segment.id) else { continue }
            var likeliest: [RoadHorizon.Ahead] = []
            aheadTimes.append(milliseconds(try clock.measure {
                likeliest = try horizon.likeliest(
                    from: road, position.direction, at: position.along, distance: asked)
            }))
            let published = try horizon.published(
                from: road, position.direction, at: position.along, distance: distance, in: &graph)
            var any: [RoadHorizon.Ahead] = []
            allWaysTimes.append(milliseconds(try clock.measure {
                for path in try horizon.all(
                    from: road, position.direction, at: position.along, distance: distance, in: &graph) {
                    any += try horizon.bends(on: path, in: &graph)
                }
            }))
            for way in Source.allCases {
                let ahead = switch way {
                case .published: published
                case .untilAFork: likeliest.filter { !$0.afterFork }
                case .likeliest: likeliest
                case .everyWay: any
                }
                for item in ahead where item.setting == .road
                    && item.entry - moved > item.bend.entry - item.bend.exit
                    && item.entry - moved <= Self.reach(speed: lastSpeed, bend: SimulatedRide.Driver.speed(in: item.bend))
                    && Self.matters(item.bend, cruise: cruise) {
                    let length = item.bend.exit - item.bend.entry
                    let toExit = item.entry - moved + length
                    let known = said[way, default: []].contains {
                        // The same bend is found again a little further on and a little different.
                        $0.turn == item.bend.turn && metres - $0.metres < 1_500
                            && (Geodesy.distance($0.coordinate, item.bend.coordinate) < 25
                                || min($0.metres + $0.toExit, metres + toExit)
                                    - max($0.metres + $0.toEntry, metres + toExit - length) > length / 2)
                    }
                    if known { continue }
                    said[way, default: []].append(Said(
                        turn: item.bend.turn, coordinate: item.bend.coordinate, second: second, wasRight: wasRight,
                        onHidden: isHidden, toEntry: item.entry - moved, toExit: toExit, metres: metres))
                }
            }
        }
        metres += ride.length
        for leg in ride.legs where hidden.contains(leg.road) { hiddenMetres += leg.length }
        judge(ride, forks: forks, cruise: cruise, said: said, hidden: hidden)
    }

    static func matters(_ bend: Bend, cruise: Double) -> Bool {
        bend.angle >= SimulatedRide.Driver.leastAngle && SimulatedRide.Driver.speed(in: bend) < 0.9 * cruise
    }

    private mutating func judge(
        _ ride: SimulatedRide, forks: [Double], cruise: Double, said: [Source: [Said]], hidden: Set<RoadSegment.ID>
    ) {
        for way in Source.allCases {
            var used: Set<Int> = []
            var needed: Set<Int> = []
            let all = said[way] ?? []
            for bend in ride.bends {
                let matching = all.indices.filter { index in
                    // The published apex is a vertex, which can lie some way from the tightest part.
                    Self.isPlace(all[index], on: bend, of: ride, within: way == .published ? 60 : 25)
                }
                counts[way]?.again += matching.filter { !used.contains($0) }.dropFirst().count
                used.formUnion(matching)
                if Self.matters(bend, cruise: cruise) { needed.formUnion(matching) }
                let leg = ride.legs[ride.place(at: bend.tightest).leg]
                // The first 15 s belong to the matcher, and a turning at a junction or a bend of a road outside the
                // files can't be known.
                guard Self.matters(bend, cruise: cruise), ride.deadline(for: bend) > 15, !hidden.contains(leg.road),
                      !RoadHorizon.isTurning(bend, at: forks), !isRoundabout(leg.road),
                      ride.length - bend.exit > 50 else { continue }
                let first = matching.map { all[$0] }.min { $0.second < $1.second }
                guard let first, first.metres < bend.tightest else {
                    counts[way]?.missed += 1
                    continue
                }
                let late = first.second - ride.deadline(for: bend)
                if late <= 0 { counts[way]?.inTime += 1 } else { counts[way]?.late += 1 }
                if way == .likeliest {
                    if late > 0 { lateBy.append(late) }
                    notice.append(ride.time(at: bend.entry) - first.second)
                    distanceErrors.append(abs(first.toEntry - (bend.entry - first.metres)))
                }
            }
            counts[way]?.needless += used.subtracting(needed).count
            for index in all.indices where !used.contains(index) {
                if all[index].wasRight { counts[way]?.falseAtFork += 1 } else { counts[way]?.falseByMatch += 1 }
                if way == .likeliest, all[index].onHidden { hiddenFalse += 1 }
            }
        }
    }

    private func isRoundabout(_ road: RoadSegment.ID) -> Bool { roundabouts.contains(road) }
}
