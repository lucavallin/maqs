import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

extension BendsAheadMeasurement {
    /// Roads drawn for one difficulty each, and the way a trip takes over them.
    private struct Scene {
        let name: String
        let network: RoadNetwork
        /// The ways travelled, and for each whether in drawing direction.
        let way: [(id: Int64, forward: Bool)]
        /// Metres of the trip without a fix.
        var silent: ClosedRange<Double>?
        /// Seconds the answer is carried on in that stretch.
        var carriedOn = 0.0
        /// Metres after which the trip turns round on its first way.
        var turnsRoundAt: Double?
    }

    /// Points of a line of straights and arcs that starts at (`x`, `y`) heading east. A piece is metres straight on, or
    /// a radius and degrees to turn, to the left when positive.
    private static func line(x: Double = 0, y: Double = 0, heading: Double = 0, _ pieces: [(Double, Double)]) -> [(x: Double, y: Double)] {
        var (x, y, heading) = (x, y, heading * .pi / 180)
        var points = [(x: x, y: y)]
        for (length, degrees) in pieces {
            guard degrees != 0 else {
                (x, y) = (x + length * cos(heading), y + length * sin(heading))
                points.append((x, y))
                continue
            }
            let steps = max(2, Int((abs(degrees) * .pi / 180 * length / 6).rounded(.up)))
            let turn = degrees * .pi / 180 / Double(steps)
            for _ in 0..<steps {
                let chord = 2 * length * sin(abs(turn) / 2)
                heading += turn / 2
                (x, y) = (x + chord * cos(heading), y + chord * sin(heading))
                heading += turn / 2
                points.append((x, y))
            }
        }
        return points
    }

    private static func way(_ id: Int64, _ points: [(x: Double, y: Double)], from: Int64, to: Int64, ref: String? = nil) -> RoadNetwork.Way {
        RoadNetwork.Way(id, points.enumerated().map { index, point in
            (index == 0 ? from : index == points.count - 1 ? to : id * 1_000 + Int64(index), point.x, point.y)
        }, ref: ref)
    }

    private static func scenes() -> [Scene] {
        var pass: [(Double, Double)] = [(500, 0)]
        for index in 0..<8 { pass += [(12, index.isMultiple(of: 2) ? 180 : -180), (150, 0)] }
        pass.append((300, 0))
        let passLine = line(pass)

        // Two roads 20 m apart for a kilometre; the left one then turns back in a hairpin.
        let straight = line([(500, 0), (3_000, 0)])
        let left = line([(100, 25.84), (100, -25.84), (1_000, 0), (15, 150), (300, 0)])
        let shared = line(x: -600, [(600, 0)])
        let beside = RoadNetwork([
            way(1, shared, from: 1, to: 2, ref: "A"), way(2, straight, from: 2, to: 3, ref: "A"),
            way(3, left, from: 2, to: 4),
        ])

        // One hairpin 150 m after a stretch without fixes.
        let tunnel = RoadNetwork([way(1, line([(2_000, 0), (15, 160), (500, 0)]), from: 1, to: 2)])

        // A hairpin that two ways share, cut at its middle.
        let half = line([(800, 0), (15, 80)])
        let end = half[half.count - 1]
        let split = RoadNetwork([
            way(1, half, from: 1, to: 2), way(2, line(x: end.x, y: end.y, heading: 80, [(15, 80), (500, 0)]), from: 2, to: 3),
        ])

        // A hairpin behind the user after turning round.
        let back = RoadNetwork([way(1, line([(400, 0), (15, 160), (1_500, 0)]), from: 1, to: 2)])
        return [
            Scene(name: "hairpins of 12 m, 150 m apart", network: RoadNetwork([way(1, passLine, from: 1, to: 2)]), way: [(1, true)]),
            Scene(name: "20 m beside it, on the straight road", network: beside, way: [(1, true), (2, true)]),
            Scene(name: "20 m beside it, on the bending road", network: beside, way: [(1, true), (3, true)]),
            Scene(name: "no fix for 400 m", network: tunnel, way: [(1, true)], silent: 1_450...1_850),
            Scene(name: "no fix for 1,200 m", network: tunnel, way: [(1, true)], silent: 650...1_850),
            Scene(name: "the same, carried on for 30 s", network: tunnel, way: [(1, true)], silent: 1_450...1_850, carriedOn: 30),
            Scene(name: "no fix for 1,200 m, carried on for 30 s", network: tunnel, way: [(1, true)], silent: 650...1_850, carriedOn: 30),
            Scene(name: "hairpin across the end of a way", network: split, way: [(1, true), (2, true)]),
            Scene(name: "turning round 500 m after a hairpin", network: back, way: [(1, true)], turnsRoundAt: 942),
        ]
    }

    @Test("bends announced on drawn roads") func drawnRoads() async throws {
        for scene in Self.scenes() {
            let directory = try TemporaryDirectory()
            defer { withExtendedLifetime(directory) {} }
            let url = directory.url.appendingPathComponent("drawn-curvature.v1.sqlite")
            try scene.network.write(to: url, junctions: .derived)
            let files = try LayerFile.openAll([url], as: .curvature)
            var graph = RoadGraph(files: files)
            let roads = try Roads(files: [url])
            for error in [SimulatedRide.Error(metres: 5, drifts: true), .init(metres: 10, drifts: true)] {
                for cruise in [30.0, 60, 90] {
                    var trial = BendsAheadTrial()
                    trial.heldWithoutFixes = scene.carriedOn
                    for seed in 0..<40 {
                        var random = SeededGenerator(seed: UInt64(seed) &* 104_729 &+ 3)
                        var legs: [SimulatedRide.Leg] = []
                        var lines: [RoadSegment.ID: [CLLocationCoordinate2D]] = [:]
                        for (id, forward) in scene.way {
                            graph.startStep()
                            let segment = try #require(try graph.road(id)?.segment)
                            lines[id] = segment.geometry
                            if let round = scene.turnsRoundAt {
                                legs.append(SimulatedRide.Leg(road: id, from: 0, to: round))
                                legs.append(SimulatedRide.Leg(road: id, from: round, to: 0))
                            } else {
                                legs.append(SimulatedRide.Leg(
                                    road: id, from: forward ? 0 : segment.length, to: forward ? segment.length : 0))
                            }
                        }
                        let ride = SimulatedRide(legs: legs, turnings: [], cruise: cruise / 3.6) { lines[$0] ?? [] }
                        try await trial.run(
                            ride, forks: [], cruise: cruise / 3.6, error: error, roads: roads, graph: &graph,
                            horizon: RoadHorizon(files: files), silent: scene.silent, random: &random)
                    }
                    Self.report(Row(name: scene.name, cruise: cruise, error: error, choice: .any), trial)
                }
            }
        }
    }
}
