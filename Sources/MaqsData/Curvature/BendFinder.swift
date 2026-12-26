import CoreLocation
import Foundation

/// One bend of a line, as ``BendFinder`` finds it.
struct Bend {
    let turn: Turn
    /// Degrees turned from the start of the bend to its end.
    let angle: Double
    /// Metres: the radius of the tightest stretch that turns ``BendFinder/sustained`` degrees, or of the whole bend
    /// when it turns less.
    let radius: Double
    /// Metres along the line.
    let entry: Double
    let tightest: Double
    let exit: Double
    /// How many vertices of the line draw the bend.
    let vertexCount: Int
    /// Where the vertex that turns most lies, in metres along the line, and its share of the whole turn.
    let peak: (at: Double, share: Double)
    let coordinate: CLLocationCoordinate2D
}

/// Finds the bends of a line by its turn per metre.
///
/// The published corner formula (``Curvature``) takes the vertices before and after a bend for its ends, however far
/// down the straights they lie. Here a vertex speaks only for the road close to it: half the way to its neighbours, and
/// no further than a curve drawn to within ``tolerance`` metres can reach. Where a bend meets a straight the line turns
/// little, so that reach would be long: the first and the last vertex of a bend speak for no more road outside it than
/// inside.
enum BendFinder {
    /// How far a drawn line may lie from the road, in metres.
    static let tolerance = 1.5
    /// Metres of radius from which a vertex is no part of a bend, as in the published formula.
    static let widest = 500.0
    /// Two bends the same way with less straight road between them than this, in metres, are one.
    static let joined = 20.0
    /// Degrees of turn the other way that don't end a bend.
    static let wobble = 10.0
    /// Degrees of turn the radius is measured over.
    static let sustained = 45.0
    /// Vertices closer than this, in metres, are one, as in the published formula.
    static let merge = 5.0

    private struct Vertex {
        /// Radians, positive to the left.
        let turn: Double
        /// Metres along the line to the vertex, and to where its part of the road starts and ends.
        let at: Double
        var from: Double
        var to: Double

        /// How far it speaks on both sides, which is how far it does outside a bend that it starts or ends.
        var reach: Double { min(at - from, to - at) }

        /// Whether so little road lies between this vertex and `next` that both draw one bend.
        func isJoined(to next: Vertex) -> Bool {
            (turn > 0) == (next.turn > 0) && (next.at - next.reach) - (at + reach) < BendFinder.joined
        }
    }

    /// Vertices that turn the same way, close to each other.
    private struct Run {
        var vertices: [Vertex]
        /// Radians from the first vertex to the last, less what the wobbles between them turn back.
        var turn: Double
    }

    /// The bends of `line`, in its order. A line of one place, or of two, has none.
    static func bends(on line: [CLLocationCoordinate2D]) -> [Bend] {
        var offsets = [0.0]
        for (a, b) in zip(line, line.dropFirst()) {
            offsets.append(offsets[offsets.count - 1] + Geodesy.distance(a, b))
        }
        // The merge of the published formula, which keeps both ends.
        var kept: [Int] = []
        for index in line.indices where kept.isEmpty || offsets[index] - offsets[kept[kept.count - 1]] >= merge {
            kept.append(index)
        }
        if let last = line.indices.last, kept.last != last {
            if kept.count > 1 { kept.removeLast() }
            kept.append(last)
        }
        guard kept.count > 2 else { return [] }
        let points = kept.map { line[$0] }
        let along = kept.map { offsets[$0] }

        var runs: [Run] = []
        for index in 1..<(points.count - 1) {
            let vertex = vertex(index, points, along)
            let half = abs(vertex.turn) / 2
            let radius = (vertex.to - vertex.from) / 2 / max(1e-9, sin(half))
            // A line that doubles back is a trip that turned round, not a road that bends.
            guard half > 1e-4, half < 85 * .pi / 180, radius < widest else { continue }
            if let last = runs.last?.vertices.last, last.isJoined(to: vertex) {
                runs[runs.count - 1].vertices.append(vertex)
                runs[runs.count - 1].turn += abs(vertex.turn)
            } else {
                runs.append(Run(vertices: [vertex], turn: abs(vertex.turn)))
            }
        }
        return joinedAcrossWobbles(runs).map { bend($0, points, along) }
    }

    /// The runs without the small turns the other way that a badly placed vertex draws inside a bend. Such a turn is
    /// smaller than the bend on either side of it, or a straight drawn with a jitter would be one long bend.
    private static func joinedAcrossWobbles(_ runs: [Run]) -> [Run] {
        var result: [Run] = []
        var index = 0
        while index < runs.count {
            let run = runs[index]
            if index + 1 < runs.count, let before = result.last, let last = before.vertices.last,
               let next = runs[index + 1].vertices.first, last.isJoined(to: next),
               run.turn < min(wobble * .pi / 180, before.turn, runs[index + 1].turn) {
                result[result.count - 1].vertices += runs[index + 1].vertices
                result[result.count - 1].turn += runs[index + 1].turn - run.turn
                index += 2
            } else {
                result.append(run)
                index += 1
            }
        }
        return result
    }

    /// `b` in metres on the plane at `a`; the remainder carries it across ±180°.
    private static func offset(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> (x: Double, y: Double) {
        let scale = Geodesy.metresPerDegreeLongitudeAtEquator * cos(a.latitude * .pi / 180)
        return ((b.longitude - a.longitude).remainder(dividingBy: 360) * scale,
                (b.latitude - a.latitude) * Geodesy.metresPerDegreeLatitude)
    }

    private static func vertex(_ index: Int, _ points: [CLLocationCoordinate2D], _ along: [Double]) -> Vertex {
        let (p, q, r) = (points[index - 1], points[index], points[index + 1])
        let (a, b) = (offset(p, q), offset(q, r))
        let turn = atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y)
        // A chord of length d on a circle of radius R lies d² / 8R off it, and d = 2R sin(turn / 2) at such a vertex.
        let reach = 4 * tolerance / max(1e-9, sin(abs(turn) / 2))
        let before = min(along[index] - along[index - 1], reach) / 2
        let after = min(along[index + 1] - along[index], reach) / 2
        return Vertex(turn: turn, at: along[index], from: along[index] - before, to: along[index] + after)
    }

    private static func bend(_ bend: Run, _ points: [CLLocationCoordinate2D], _ along: [Double]) -> Bend {
        var run = bend.vertices
        // One vertex alone has no inside, and a bend drawn with it is as long as it can reach.
        if run.count > 1 {
            run[0].from = run[0].at - run[0].reach
            run[run.count - 1].to = run[run.count - 1].at + run[run.count - 1].reach
        }
        let total = run.reduce(0) { $0 + abs($1.turn) }
        let wanted = min(total, sustained * .pi / 180)
        // The shortest stretch that turns `wanted` starts or ends where a vertex's part does.
        var best = (length: Double.infinity, middle: 0.0)
        for (start, first) in run.enumerated() {
            var turned = 0.0
            for vertex in run[start...] {
                let turn = abs(vertex.turn)
                if turned + turn >= wanted - 1e-9 {
                    let end = vertex.from + (wanted - turned) / turn * (vertex.to - vertex.from)
                    if end - first.from < best.length { best = (end - first.from, (end + first.from) / 2) }
                    break
                }
                turned += turn
            }
        }
        for (end, last) in run.enumerated() {
            var turned = 0.0
            for vertex in run[...end].reversed() {
                let turn = abs(vertex.turn)
                if turned + turn >= wanted - 1e-9 {
                    let start = vertex.to - (wanted - turned) / turn * (vertex.to - vertex.from)
                    if last.to - start < best.length { best = (last.to - start, (last.to + start) / 2) }
                    break
                }
                turned += turn
            }
        }
        let sharpest = run.max { abs($0.turn) < abs($1.turn) } ?? run[0]
        return Bend(
            turn: run[0].turn > 0 ? .left : .right, angle: bend.turn * 180 / .pi, radius: best.length / wanted,
            entry: run[0].from, tightest: best.middle, exit: run[run.count - 1].to, vertexCount: run.count,
            peak: (sharpest.at, abs(sharpest.turn) / total),
            coordinate: at(best.middle, points, along))
    }

    /// The point `metres` along the line.
    private static func at(
        _ metres: Double, _ points: [CLLocationCoordinate2D], _ along: [Double]
    ) -> CLLocationCoordinate2D {
        guard let next = along.firstIndex(where: { $0 >= metres }), next > 0 else {
            return points[metres <= 0 ? 0 : points.count - 1]
        }
        let share = (metres - along[next - 1]) / max(1e-9, along[next] - along[next - 1])
        return Geodesy.point(between: points[next - 1], and: points[next], at: share)
    }
}
