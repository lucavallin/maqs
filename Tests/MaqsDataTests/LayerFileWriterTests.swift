import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

/// Most suites read files `LayerFileWriter` builds from its copy of the pipeline's DDL. A schema change in
/// `pipeline/src/maqs/sqlite_out.py` reaches the committed fixtures through `scripts/update-fixtures.sh`, and these
/// tests then fail until the copy follows, so no suite keeps testing a schema no release has.
@Suite struct LayerFileWriterTests {
    /// The schema rows of `url` other than SQLite's own, by name: type, name and the statement as stored, which is the
    /// DDL's text as written.
    private func schema(of url: URL, as layer: Layer) throws -> [[String?]] {
        let file = try LayerFile.open(url, as: layer)
        let statement = try file.connection.prepare(
            "SELECT type, name, sql FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY name")
        defer { statement.reset() }
        var rows: [[String?]] = []
        while try statement.step() {
            rows.append([statement.text(at: 0), statement.text(at: 1), statement.text(at: 2)])
        }
        return rows
    }

    @Test("a synthetic file has the schema of the test region's file", arguments: [Layer.trails, .places, .curvature])
    func schemaMatchesFixture(layer: Layer) throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "synthetic.sqlite")
        let released = try Fixtures.url("test/test-\(layer.rawValue).v1.sqlite")
        switch layer {
        case .trails: try LayerFileWriter.trails([], to: url)
        case .places:
            // The fixture has `name_fr` only once it is built again, and is a valid file either way.
            let hasFrenchNames = try LayerFile.open(released, as: .places).hasFrenchNames
            try LayerFileWriter.places([], frenchNames: hasFrenchNames, to: url)
        case .curvature: try LayerFileWriter.curvature(segments: [], to: url)
        }
        let fixture = try schema(of: released, as: layer)
        #expect(!fixture.isEmpty)
        #expect(try schema(of: url, as: layer) == fixture)
    }
}
