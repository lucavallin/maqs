import CoreLocation
@testable import MaqsData

/// One bend of a line, as the bends-ahead prototype describes it (`docs/superpowers/specs/2026-12-26-bends-ahead-design.md`).
struct Bend {
    let turn: Turn
    /// Degrees turned from the start of the bend to its end.
    let angle: Double
    /// Metres: the radius of the tightest stretch that turns ``BendFinder/sustained`` degrees, or of the whole bend
    /// when it turns less.
    let radius: Double
    /// The radius the published corner formula gives the same bend: the circle through the vertex before it, its
    /// tightest vertex and the vertex after it.
    let publishedRadius: Double
    /// Metres along the line.
    let entry: Double
    let tightest: Double
    let exit: Double
    /// How many vertices of the line draw the bend.
    let vertices: Int
    /// Where the vertex that turns most lies, in metres along the line, and its share of the whole turn.
    let peak: (at: Double, share: Double)
    let coordinate: CLLocationCoordinate2D
}

/// Finds the bends of a road line by its turn per metre, for the prototype.
///
/// The published formula takes the vertices before and after a bend for its ends, however far down the straights they
/// lie. Here a vertex speaks only for the road close to it: half the way to its neighbours, and no further than a
/// curve drawn to within ``tolerance`` metres can reach.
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
        let index: Int
        /// Radians, positive to the left.
        let turn: Double
        /// Metres along the line where the vertex's part of the road starts and ends.
        let from: Double
        let to: Double
        /// The published formula's radius at the vertex.
        let circle: Double
    }

    static func bends(on line: [CLLocationCoordinate2D]) -> [Bend] {
        var offsets = [0.0]
        for (a, b) in zip(line, line.dropFirst()) { offsets.append(offsets[offsets.count - 1] + Geodesy.distance(a, b)) }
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

        var runs: [[Vertex]] = []
        for index in 1..<(points.count - 1) {
            let vertex = vertex(index, points, along)
            let half = abs(vertex.turn) / 2
            let radius = (vertex.to - vertex.from) / 2 / max(1e-9, sin(half))
            // A line that doubles back is a trip that turned round, not a road that bends.
            guard half > 1e-4, half < 85 * .pi / 180, radius < widest else { continue }
            if let last = runs.last?.last, (last.turn > 0) == (vertex.turn > 0), vertex.from - last.to < joined {
                runs[runs.count - 1].append(vertex)
            } else {
                runs.append([vertex])
            }
        }
        return joinedAcrossWobbles(runs).map { bend($0, points, along) }
    }

    /// The runs without the small turns the other way that a badly placed vertex draws inside a bend.
    private static func joinedAcrossWobbles(_ runs: [[Vertex]]) -> [[Vertex]] {
        func turned(_ run: [Vertex]) -> Double { run.reduce(0) { $0 + $1.turn } }
        var result: [[Vertex]] = []
        var index = 0
        while index < runs.count {
            if index + 1 < runs.count, let before = result.last, let last = before.last,
               abs(turned(runs[index])) < wobble * .pi / 180, let next = runs[index + 1].first,
               (turned(before) > 0) == (next.turn > 0), next.from - last.to < joined {
                result[result.count - 1] += runs[index + 1]
                index += 2
            } else {
                result.append(runs[index])
                index += 1
            }
        }
        return result
    }

    private static func offset(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> (x: Double, y: Double) {
        let scale = Geodesy.metresPerDegreeLongitudeAtEquator * cos(a.latitude * .pi / 180)
        return ((b.longitude - a.longitude) * scale, (b.latitude - a.latitude) * Geodesy.metresPerDegreeLatitude)
    }

    private static func vertex(_ index: Int, _ points: [CLLocationCoordinate2D], _ along: [Double]) -> Vertex {
        let (p, q, r) = (points[index - 1], points[index], points[index + 1])
        let (a, b) = (offset(p, q), offset(q, r))
        let turn = atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y)
        // A chord of length d on a circle of radius R lies d² / 8R off it, and d = 2R sin(turn / 2) at such a vertex.
        let reach = 4 * tolerance / max(1e-9, sin(abs(turn) / 2))
        let before = min(along[index] - along[index - 1], reach) / 2
        let after = min(along[index + 1] - along[index], reach) / 2
        return Vertex(
            index: index, turn: turn, from: along[index] - before, to: along[index] + after,
            circle: circle(p, q, r))
    }

    /// The radius of the circle through three points.
    private static func circle(
        _ p: CLLocationCoordinate2D, _ q: CLLocationCoordinate2D, _ r: CLLocationCoordinate2D
    ) -> Double {
        let (a, c) = (offset(q, p), offset(q, r))
        let cross = abs(a.x * c.y - a.y * c.x)
        guard cross > 1e-9 else { return .infinity }
        return hypot(a.x, a.y) * hypot(c.x, c.y) * hypot(c.x - a.x, c.y - a.y) / (2 * cross)
    }

    private static func bend(_ run: [Vertex], _ points: [CLLocationCoordinate2D], _ along: [Double]) -> Bend {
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
        let apex = run.min { $0.circle < $1.circle } ?? run[0]
        let sharpest = run.max { abs($0.turn) < abs($1.turn) } ?? run[0]
        let ends = (points[run[0].index - 1], points[run[run.count - 1].index + 1])
        let published = circle(ends.0, points[apex.index], ends.1)
        return Bend(
            turn: run[0].turn > 0 ? .left : .right, angle: total * 180 / .pi, radius: best.length / wanted,
            publishedRadius: published.isInfinite ? apex.circle : published,
            entry: run[0].from, tightest: best.middle, exit: run[run.count - 1].to, vertices: run.count,
            peak: (along[sharpest.index], abs(sharpest.turn) / total),
            coordinate: at(best.middle, points, along))
    }

    /// The point `metres` along the line.
    static func at(_ metres: Double, _ points: [CLLocationCoordinate2D], _ along: [Double]) -> CLLocationCoordinate2D {
        guard let next = along.firstIndex(where: { $0 >= metres }), next > 0 else { return points[metres <= 0 ? 0 : points.count - 1] }
        let share = (metres - along[next - 1]) / max(1e-9, along[next] - along[next - 1])
        let (a, b) = (points[next - 1], points[next])
        return CLLocationCoordinate2D(
            latitude: a.latitude + share * (b.latitude - a.latitude),
            longitude: a.longitude + share * (b.longitude - a.longitude))
    }
}
