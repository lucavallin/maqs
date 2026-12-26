import CoreLocation
import Foundation
import MaqsTestSupport
import SQLite3
import Testing
@testable import MaqsData

/// The prototype behind `docs/superpowers/specs/2026-12-26-bends-ahead-design.md`: made-up trips over published road
/// geometry and over drawn roads, and how many of their bends would have been announced in time.
///
/// It runs only when asked, because it measures and asserts little:
///
/// ```sh
/// MAQS_BENDS=1 MAQS_BENDS_FILES=/path/a-curvature.v1.sqlite:/path/b-curvature.v1.sqlite \
///   swift test -c release -Xswiftc -enable-testing --filter BendsAheadMeasurement
/// ```
///
/// Without `MAQS_BENDS_FILES` it reads the committed `test` region. `MAQS_BENDS_TRIPS` is the trips in each row.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["MAQS_BENDS"] != nil))
struct BendsAheadMeasurement {
    private static let environment = ProcessInfo.processInfo.environment
    private static let speeds = [30.0, 60, 90]

    static var files: [URL] {
        get throws {
            try environment["MAQS_BENDS_FILES"]?.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
                ?? [Fixtures.url("test/test-curvature.v1.sqlite")]
        }
    }

    static var trips: Int { environment["MAQS_BENDS_TRIPS"].flatMap(Int.init) ?? 20 }

    static func percentile(_ values: [Double], _ share: Double) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? .nan : sorted[min(sorted.count - 1, Int(share * Double(sorted.count)))]
    }

    static func share(_ part: Int, _ whole: Int) -> String {
        whole == 0 ? "-" : String(format: "%.1f %%", 100 * Double(part) / Double(whole))
    }

    // MARK: Real roads

    struct Row {
        var name: String
        var cruise: Double
        var error: SimulatedRide.Error
        var choice: RidePlanner.Choice
        var held = 3.0
    }

    /// - Parameters:
    ///   - urls: The files the trips are planned on, all of them by default.
    ///   - matching: The files the matcher reads, `urls` by default.
    static func trial(
        _ row: Row, seed: UInt64, on urls: [URL]? = nil, matching: [URL]? = nil, hidden: Set<RoadSegment.ID> = []
    ) async throws -> BendsAheadTrial {
        let urls = try urls ?? files
        let planner = try RidePlanner(urls: urls)
        var graph = RoadGraph(files: planner.files)
        let matchFiles = try LayerFile.openAll(matching ?? urls, as: .curvature)
        var matchGraph = RoadGraph(files: matchFiles)
        let roads = try Roads(files: matching ?? urls)
        var trial = BendsAheadTrial()
        trial.held = row.held
        for trip in 0..<trips {
            var random = SeededGenerator(seed: seed &+ UInt64(trip) &* 7_919)
            let plan = try planner.plan(length: 10_000, choice: row.choice, random: &random, in: &graph)
            var lines: [RoadSegment.ID: [CLLocationCoordinate2D]] = [:]
            for leg in plan.legs where lines[leg.road] == nil {
                graph.startStep()
                guard let road = try graph.road(leg.road) else { continue }
                lines[leg.road] = road.segment.geometry
                if ["roundabout", "circular"].contains(road.segment.junction) { trial.roundabouts.insert(leg.road) }
            }
            let ride = SimulatedRide(legs: plan.legs, turnings: plan.turnings, cruise: row.cruise / 3.6) { lines[$0] ?? [] }
            try await trial.run(
                ride, forks: plan.forks, cruise: row.cruise / 3.6, error: row.error, roads: roads, graph: &matchGraph,
                horizon: RoadHorizon(files: matchFiles), hidden: hidden, random: &random)
        }
        return trial
    }

    /// The process's memory in use, in MB.
    static var footprint: Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1e6 : .nan
    }

    static func report(_ row: Row, _ trial: BendsAheadTrial) {
        let known = trial.fixes - trial.hiddenFixes
        print("ROAD | \(row.name) | \(Int(row.cruise)) | \(row.error.name) | \(Int(trial.metres / 1_000)) km"
            + " | right \(share(trial.right, known)) | wrong \(share(trial.wrong, known))"
            + " | unsure \(share(trial.unsure, known)) | off \(share(trial.off, known))")
        for way in BendsAheadTrial.Source.allCases {
            guard let count = trial.counts[way] else { continue }
            let per = 100_000 / trial.metres
            print("BENDS | \(row.name) | \(Int(row.cruise)) | \(row.error.name) | \(way) | \(count.bends)"
                + " | in time \(share(count.inTime, count.bends)) | late \(share(count.late, count.bends))"
                + " | missed \(share(count.missed, count.bends))"
                + String(format: " | false/100 km: fork %.1f, match %.1f",
                         Double(count.falseAtFork) * per, Double(count.falseByMatch) * per)
                + String(format: ", needless %.1f, again %.1f", Double(count.needless) * per, Double(count.again) * per))
        }
        print(String(format: "MORE | %@ | %d | distance off p50 %.0f p90 %.0f p99 %.0f m | late by p50 %.1f p90 %.1f s | notice p10 %.1f p50 %.1f p90 %.1f s",
                     row.name, Int(row.cruise), percentile(trial.distanceErrors, 0.5), percentile(trial.distanceErrors, 0.9),
                     percentile(trial.distanceErrors, 0.99), percentile(trial.lateBy, 0.5), percentile(trial.lateBy, 0.9),
                     percentile(trial.notice, 0.1), percentile(trial.notice, 0.5), percentile(trial.notice, 0.9)))
        print(String(format: "MEMORY | %.0f MB in use by the whole test process", footprint))
        func times(_ values: [Double]) -> String {
            String(format: "%.3f/%.3f/%.2f", values.reduce(0, +) / Double(max(1, values.count)),
                   percentile(values, 0.99), values.max() ?? .nan)
        }
        print("TIME ms mean/p99/max | \(row.name) | \(Int(row.cruise)) | match \(times(trial.matchTimes))"
            + " | likeliest \(times(trial.aheadTimes)) | all ways \(times(trial.allWaysTimes))")
    }

    @Test("bends announced on real roads") func realRoads() async throws {
        let errors = [SimulatedRide.Error(metres: 5, drifts: false), .init(metres: 5, drifts: true), .init(metres: 10, drifts: true)]
        for (name, choice) in [("stays", RidePlanner.Choice.leaving(0.1)), ("any way", .any)] {
            for error in errors {
                for cruise in Self.speeds {
                    let row = Row(name: name, cruise: cruise, error: error, choice: choice)
                    Self.report(row, try await Self.trial(row, seed: 1_000))
                }
            }
        }
    }

    /// On the first of the files only: the trips have to be on the roads that are hidden.
    @Test("a street the files leave out, and an answer that is not carried on") func hiddenStreets() async throws {
        let directory = try TemporaryDirectory()
        defer { withExtendedLifetime(directory) {} }
        let copy = directory.url.appendingPathComponent("hidden-curvature.v1.sqlite")
        let region = try #require(Self.files.first)
        try FileManager.default.copyItem(at: region, to: copy)
        let hidden = try Self.hide(in: copy)
        let drifting = SimulatedRide.Error(metres: 5, drifts: true)
        for cruise in Self.speeds {
            let row = Row(name: "streets", cruise: cruise, error: drifting, choice: .any)
            let trial = try await Self.trial(row, seed: 5_000, on: [region], matching: [copy], hidden: hidden)
            Self.report(row, trial)
            print("HIDDEN | \(Int(cruise)) | \(Int(trial.hiddenMetres / 1_000)) km | a road named"
                + " \(Self.share(trial.hiddenNamed, trial.hiddenFixes)) of the fixes | false bends \(trial.hiddenFalse)")
        }
        for (name, held) in [("carried on for 3 s", 3.0), ("not carried on", 0)] {
            let row = Row(name: name, cruise: 60, error: .init(metres: 10, drifts: true), choice: .leaving(0.1), held: held)
            Self.report(row, try await Self.trial(row, seed: 1_000, on: [region]))
        }
    }

    /// Takes every fifth minor road out of the file, to stand for the streets the layer leaves out.
    private static func hide(in url: URL) throws -> Set<RoadSegment.ID> {
        var database: OpaquePointer?
        try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        var hidden: Set<RoadSegment.ID> = []
        var statement: OpaquePointer?
        let which = "highway IN ('tertiary', 'unclassified') AND osm_way_id % 5 = 0"
        sqlite3_prepare_v2(database, "SELECT osm_way_id FROM segments WHERE \(which)", -1, &statement, nil)
        while sqlite3_step(statement) == SQLITE_ROW { hidden.insert(sqlite3_column_int64(statement, 0)) }
        sqlite3_finalize(statement)
        let script = """
            CREATE TEMP TABLE gone AS SELECT id FROM segments WHERE \(which);
            DELETE FROM corners_rtree WHERE id IN (SELECT id FROM corners WHERE segment_id IN gone);
            DELETE FROM corners WHERE segment_id IN gone;
            DELETE FROM junctions WHERE segment_id IN gone;
            DELETE FROM segments_rtree WHERE id IN gone;
            DELETE FROM segments WHERE id IN gone;
            """
        try #require(sqlite3_exec(database, script, nil, nil, nil) == SQLITE_OK)
        return hidden
    }

    // MARK: What a bend is

    @Test("the radius of drawn arcs") func radii() throws {
        for tolerance in [0.5, 1.5, 3] {
            for (radius, angle) in [(12.0, 180.0), (20, 180), (20, 90), (30, 90), (64, 120), (100, 60), (150, 45)] {
                var random = SeededGenerator(seed: 1)
                var published: [Double] = [], measured: [Double] = [], whole: [Double] = [], turned: [Double] = []
                var none = 0
                for _ in 0..<300 {
                    let line = Self.drawn(radius: radius, angle: angle, leg: 150, tolerance: tolerance, random: &random)
                    guard let bend = BendFinder.bends(on: line).max(by: { $0.angle < $1.angle }) else { none += 1; continue }
                    published.append(Self.publishedRadius(of: bend, on: line))
                    measured.append(bend.radius)
                    whole.append((bend.exit - bend.entry) / (bend.angle * .pi / 180))
                    turned.append(bend.angle)
                }
                func spread(_ values: [Double]) -> String {
                    String(format: "%.0f (%.0f-%.0f)", Self.percentile(values, 0.5), Self.percentile(values, 0.1), Self.percentile(values, 0.9))
                }
                print("RADIUS | \(Int(radius)) m, \(Int(angle))° | drawn to \(tolerance) m | published \(spread(published))"
                    + " | tightest 45° \(spread(measured)) | whole bend \(spread(whole)) | angle \(spread(turned)) | none \(none)")
            }
        }
    }

    /// The radius the published corner formula gives `bend`: the circle through the vertex before it, its tightest vertex
    /// and the vertex after it.
    private static func publishedRadius(of bend: Bend, on line: [CLLocationCoordinate2D]) -> Double {
        var points: [CLLocationCoordinate2D] = [], along: [Double] = []
        var length = 0.0
        for (index, point) in line.enumerated() {
            if index > 0 { length += Geodesy.distance(line[index - 1], point) }
            if let last = along.last, length - last < BendFinder.merge {
                guard index == line.count - 1, along.count > 1 else { continue }
                (points, along) = (points.dropLast(), along.dropLast())
            }
            points.append(point)
            along.append(length)
        }
        let run = along.indices.filter { along[$0] >= bend.entry && along[$0] <= bend.exit }
        guard let first = run.first, let last = run.last, first > 0, last + 1 < points.count else { return .nan }
        func circle(_ a: Int, _ b: Int, _ c: Int) -> Double {
            let (one, two) = (offset(from: points[b], to: points[a]), offset(from: points[b], to: points[c]))
            let cross = abs(one.x * two.y - one.y * two.x)
            guard cross > 1e-9 else { return .infinity }
            return hypot(one.x, one.y) * hypot(two.x, two.y) * hypot(two.x - one.x, two.y - one.y) / (2 * cross)
        }
        let apex = run.min { circle($0 - 1, $0, $0 + 1) < circle($1 - 1, $1, $1 + 1) } ?? first
        let radius = circle(first - 1, apex, last + 1)
        return radius.isInfinite ? circle(apex - 1, apex, apex + 1) : radius
    }

    private static func offset(
        from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D
    ) -> (x: Double, y: Double) {
        let scale = Geodesy.metresPerDegreeLongitudeAtEquator * cos(a.latitude * .pi / 180)
        return ((b.longitude - a.longitude) * scale, (b.latitude - a.latitude) * Geodesy.metresPerDegreeLatitude)
    }

    /// Two straights and an arc between them as somebody would draw them: points of the road up to 0.3 of `tolerance`
    /// off it, and only as many as keep the line within `tolerance`.
    private static func drawn(
        radius: Double, angle: Double, leg: Double, tolerance: Double, random: inout SeededGenerator
    ) -> [CLLocationCoordinate2D] {
        var points: [(x: Double, y: Double)] = []
        let step = Double.random(in: 2...6, using: &random)
        var metres = Double.random(in: 0..<step, using: &random)
        let arc = radius * angle * .pi / 180
        while metres < 2 * leg + arc {
            let place: (x: Double, y: Double)
            if metres < leg {
                place = (metres - leg, 0)
            } else if metres < leg + arc {
                let turned = (metres - leg) / radius
                place = (radius * sin(turned), radius * (1 - cos(turned)))
            } else {
                let (turned, on) = (arc / radius, metres - leg - arc)
                place = (radius * sin(turned) + on * cos(turned), radius * (1 - cos(turned)) + on * sin(turned))
            }
            points.append((place.x + 0.3 * tolerance * random.normal(), place.y + 0.3 * tolerance * random.normal()))
            metres += step
        }
        return simplified(points, tolerance: tolerance).map { RoadNetwork.coordinate(x: $0.x, y: $0.y) }
    }

    /// Douglas and Peucker's line simplification.
    private static func simplified(_ points: [(x: Double, y: Double)], tolerance: Double) -> [(x: Double, y: Double)] {
        guard points.count > 2, let a = points.first, let b = points.last else { return points }
        let length = max(1e-9, hypot(b.x - a.x, b.y - a.y))
        var worst = (distance: 0.0, index: 0)
        for index in 1..<(points.count - 1) {
            let p = points[index]
            let distance = abs((b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)) / length
            if distance > worst.distance { worst = (distance, index) }
        }
        guard worst.distance > tolerance else { return [a, b] }
        return simplified(Array(points[...worst.index]), tolerance: tolerance).dropLast()
            + simplified(Array(points[worst.index...]), tolerance: tolerance)
    }

    @Test("the published radius on real roads") func publishedRadii() throws {
        let planner = try RidePlanner(urls: Self.files)
        var graph = RoadGraph(files: planner.files)
        var ratios: [Double] = []
        var count = 0, absent = 0, across = 0, wide = 0, single = 0
        for trip in 0..<Self.trips {
            var random = SeededGenerator(seed: 9_000 &+ UInt64(trip) &* 7_919)
            let plan = try planner.plan(length: 10_000, choice: .leaving(0.1), random: &random, in: &graph)
            var roads: [RoadSegment.ID: RoadSegment] = [:]
            graph.startStep()
            for leg in plan.legs where roads[leg.road] == nil { roads[leg.road] = try graph.road(leg.road)?.segment }
            let ride = SimulatedRide(legs: plan.legs, turnings: plan.turnings, cruise: 20) { roads[$0]?.geometry ?? [] }
            for bend in ride.bends where bend.radius < 60 && bend.angle >= 45 && !RoadHorizon.isTurning(bend, at: plan.forks) {
                let leg = ride.legs[ride.place(at: bend.tightest).leg]
                guard roads[leg.road]?.junction == nil else { continue }
                count += 1
                if bend.vertexCount == 1 { single += 1 }
                if ride.starts.contains(where: { $0 > bend.entry && $0 < bend.exit }) { across += 1 }
                let stored = roads[leg.road]?.corners.filter {
                    Geodesy.distance($0.apex, bend.coordinate) < 25
                }.min { Geodesy.distance($0.apex, bend.coordinate) < Geodesy.distance($1.apex, bend.coordinate) }
                guard let stored else { absent += 1; continue }
                ratios.append(stored.minRadius / bend.radius)
                if stored.minRadius > 100 { wide += 1 }
            }
        }
        print("PUBLISHED | \(count) bends under 60 m and over 45° | no corner stored \(Self.share(absent, count))"
            + " | across the end of a way \(Self.share(across, count)) | drawn with one vertex \(Self.share(single, count))"
            + " | stored over 100 m \(Self.share(wide, count))"
            + String(format: " | stored / measured p10 %.2f p50 %.2f p90 %.2f p99 %.1f", Self.percentile(ratios, 0.1),
                     Self.percentile(ratios, 0.5), Self.percentile(ratios, 0.9), Self.percentile(ratios, 0.99))
            + " | over twice \(Self.share(ratios.filter { $0 > 2 }.count, count))")
    }
}
