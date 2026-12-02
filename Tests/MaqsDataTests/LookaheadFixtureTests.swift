import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

extension LookaheadTests {
    // MARK: Fixture

    @Test("on the fixture, the corners ahead of a segment from its start are its corners rows")
    func fixtureCorners() async throws {
        let roads = try Roads(files: [Fixtures.url("test/test-curvature.v1.sqlite")])
        var checked = 0
        for entry in try DataGolden.load().segments {
            let segment = try #require(await roads.segment(entry.osmWayId))
            guard segment.length > 0, segment.length <= 10_000 else { continue }
            let position = RoadPosition(segment: segment, direction: .forward, along: 0)
            let result = try await roads.cornersAhead(from: position, distance: segment.length)
            // Going straight on past a side road met mid-way is a fork, so the corners past it are afterFork.
            #expect(result.corners == segment.corners.map { corner in
                UpcomingCorner(
                    turn: corner.turn, minRadius: corner.minRadius, entry: corner.entry, apex: corner.apexDistance,
                    exit: corner.exit, apexCoordinate: corner.apex, segment: segment.id,
                    afterFork: result.forks.contains { $0.distance < corner.apexDistance })
            }, "way \(segment.id)")
            #expect(result.end == .reachedDistance, "way \(segment.id)")
            if !segment.corners.isEmpty { checked += 1 }
        }
        #expect(checked > 50)
    }

    @Test("on the fixture, a junction met mid-way is a fork at its distance ahead")
    func fixtureForks() async throws {
        let url = try Fixtures.url("test/test-curvature.v1.sqlite")
        // The junctions rows whose node another two-way road also has, so at least that road leads on.
        let file = try LayerFile.open(url, as: .curvature)
        let statement = try file.connection.prepare("""
            SELECT s.osm_way_id, j.along_m FROM junctions j JOIN segments s ON s.id = j.segment_id
            WHERE EXISTS (SELECT 1 FROM segments o WHERE o.id <> s.id AND o.oneway = 0
                AND coalesce(o.junction, '') <> 'roundabout' AND o.highway <> 'motorway'
                AND (o.start_node = j.node OR o.end_node = j.node
                     OR o.id IN (SELECT segment_id FROM junctions WHERE node = j.node)))
            ORDER BY s.id, j.along_m
            """)
        var rows: [(way: Int64, along: Double)] = []
        while try statement.step() { rows.append((statement.int64(at: 0), statement.double(at: 1))) }
        statement.reset()
        #expect(rows.count >= 10)

        let roads = try Roads(files: [url])
        for row in rows {
            let segment = try #require(await roads.segment(row.way))
            let start = max(0, row.along - 50)
            let result = try await roads.cornersAhead(
                from: RoadPosition(segment: segment, direction: .forward, along: start), distance: 1_000)
            #expect(result.forks.contains { abs($0.distance - (row.along - start)) < 1e-9 },
                    "way \(row.way) at \(row.along) m")
        }
    }

    // MARK: Test support

    @Test("the network's derived junctions follow the pipeline's rule")
    func derivedJunctions() throws {
        // A T-junction: the stem (200) ends at node 3 inside the through way (100). The merge drops node 3's vertex,
        // 2 m after node 6; nodes 2 and 6 are shared with nothing, and the stem has no interior node.
        let network = RoadNetwork([
            Way(100, [(1, 0, 0), (2, 50, 0), (6, 98, 0), (3, 100, 0), (4, 200, 0)]),
            Way(200, [(3, 100, 0), (5, 100, 100)]),
        ])
        let analyses = try network.ways.map { way in
            try Curvature.analyze(way.nodes.map { RoadNetwork.coordinate(x: $0.x, y: $0.y) })
        }
        #expect(analyses[0].merged.count == 4)
        let rows = RoadNetwork.junctionRows(network.ways, analyses)
        #expect(rows.count == 1)
        #expect(rows.first?.segmentID == 1)
        #expect(rows.first?.node == 3)
        let along = try #require(rows.first?.along)
        #expect(abs(along - 100) < 0.2)
    }
}
