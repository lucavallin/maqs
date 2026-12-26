import CoreLocation
import Foundation
@testable import MaqsData

/// Lines of straights and arcs in metres on ``RoadNetwork``'s plane, for the tests of bends.
enum DrawnLine {
    /// The points of a line that starts at (`x`, `y`) in the direction `heading`, in degrees to the left of east.
    ///
    /// A piece is metres straight on and 0, or a radius and the degrees to turn on it, to the left when positive. An arc
    /// gets a point at least every `step` metres.
    static func points(
        x: Double = 0, y: Double = 0, heading: Double = 0, step: Double = 6, _ pieces: [(Double, Double)]
    ) -> [(x: Double, y: Double)] {
        var (x, y, heading) = (x, y, heading * .pi / 180)
        var points = [(x: x, y: y)]
        for (length, degrees) in pieces {
            guard degrees != 0 else {
                (x, y) = (x + length * cos(heading), y + length * sin(heading))
                points.append((x, y))
                continue
            }
            let steps = max(2, Int((abs(degrees) * .pi / 180 * length / step).rounded(.up)))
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

    static func coordinates(_ points: [(x: Double, y: Double)]) -> [CLLocationCoordinate2D] {
        points.map { RoadNetwork.coordinate(x: $0.x, y: $0.y) }
    }
}

extension RoadNetwork.Way {
    /// A way along `points` between the nodes `from` and `to`; the nodes between them are its own.
    init(
        _ id: Int64, _ points: [(x: Double, y: Double)], from: Int64, to: Int64, ref: String? = nil,
        junction: String? = nil
    ) {
        self.init(id, points.enumerated().map { index, point in
            (index == 0 ? from : index == points.count - 1 ? to : id * 1_000 + Int64(index), point.x, point.y)
        }, ref: ref, junction: junction)
    }
}
