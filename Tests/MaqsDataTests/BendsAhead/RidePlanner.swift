import CoreLocation
import SQLite3
@testable import MaqsData

/// Plans made-up trips over the roads of curvature files, for the bends-ahead prototype.
struct RidePlanner {
    struct Way {
        let id: RoadSegment.ID
        let weight: Double
    }

    let files: [LayerFile]
    private let ways: [Way]
    private let total: Double

    /// Trips start on a road picked by its curvature score, so they are mostly on roads with bends.
    init(urls: [URL]) throws {
        files = try LayerFile.openAll(urls, as: .curvature)
        var ways: [Way] = []
        for url in urls {
            var database: OpaquePointer?
            sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil)
            defer { sqlite3_close(database) }
            var statement: OpaquePointer?
            sqlite3_prepare_v2(database, """
                SELECT osm_way_id, score FROM segments
                WHERE score > 0 AND highway IN ('primary','secondary','tertiary','unclassified') AND junction IS NULL
                """, -1, &statement, nil)
            while sqlite3_step(statement) == SQLITE_ROW {
                ways.append(Way(id: sqlite3_column_int64(statement, 0), weight: sqlite3_column_double(statement, 1)))
            }
            sqlite3_finalize(statement)
        }
        self.ways = ways
        total = ways.reduce(0) { $0 + $1.weight }
    }

    struct Plan {
        var legs: [SimulatedRide.Leg] = []
        /// Metres along the trip of every junction with a choice, and of those where the driver left the likeliest way.
        var forks: [Double] = []
        var turnings: [Double] = []
        var length = 0.0
    }

    /// How a driver chooses at a junction: the way the lookahead calls likeliest except for a share of the junctions,
    /// or any way on with the same chance.
    enum Choice {
        case leaving(Double)
        case any
    }

    /// A trip of `length` metres, or at least a third of it when the roads end.
    func plan(length: Double, choice: Choice, random: inout SeededGenerator, in graph: inout RoadGraph) throws -> Plan {
        while true {
            let plan = try attempt(length: length, choice: choice, random: &random, in: &graph)
            if plan.length >= length / 3 { return plan }
        }
    }

    private func attempt(
        length: Double, choice: Choice, random: inout SeededGenerator, in graph: inout RoadGraph
    ) throws -> Plan {
        var pick = Double.random(in: 0..<total, using: &random)
        var id = ways[0].id
        for way in ways {
            pick -= way.weight
            if pick < 0 { id = way.id; break }
        }
        graph.startStep()
        guard var road = try graph.road(id) else { return Plan() }
        var direction = road.segment.oneway == .backward || (road.segment.oneway == .none && Bool.random(using: &random))
            ? TravelDirection.backward : .forward
        var along = direction == .forward ? 0 : road.segment.length
        var plan = Plan()
        while plan.length < length {
            graph.startStep()
            files.budget?.restart()
            let left = length - plan.length
            var walk = LookaheadWalk(files: files, distance: left, findsBends: false)
            let ahead = try walk.run(from: road.stored, direction: direction, along: along)
            let turning = ahead.forks.first { fork in
                switch choice {
                case .leaving(let share): Double.random(in: 0..<1, using: &random) < share
                case .any: Double.random(in: 0..<1, using: &random) * Double(fork.alternatives.count + 1) > 1
                }
            }
            let path = RoadHorizon.path(of: ahead, distance: left)
            let end = turning?.distance ?? path.length
            plan.forks += ahead.forks.filter { $0.distance <= end }.map { plan.length + $0.distance }
            var done = 0.0
            for leg in path.legs where done < end {
                let part = min(leg.length, end - done)
                done += leg.length
                guard part > 0 else { continue }
                plan.legs.append(SimulatedRide.Leg(
                    road: leg.road, from: leg.from, to: leg.from + (leg.direction == .forward ? part : -part)))
            }
            plan.length += min(done, end)
            guard let turning, let last = plan.legs.last, let on = try graph.road(last.road) else { return plan }
            guard let point = on.points.min(by: { abs($0.along - last.to) < abs($1.along - last.to) }),
                  let wanted = turning.alternatives.randomElement(using: &random),
                  let branch = try graph.branches(at: point).first(where: {
                      $0.road == wanted.segment && $0.direction == wanted.direction
                  }), let next = try graph.road(branch.road) else { return plan }
            plan.turnings.append(plan.length)
            (road, direction, along) = (next, branch.direction, branch.along)
        }
        return plan
    }
}
