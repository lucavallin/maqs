import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

extension OpeningTests {
    // MARK: Damaged and missing files

    @Test("random bytes are corrupt")
    func randomBytes() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "noise.sqlite")
        try Data((0..<8192).map { UInt8(truncatingIfNeeded: ($0 &* 2_654_435_761) >> 13) }).write(to: url)
        let error = #expect(throws: QueryError.self) { _ = try LayerFile.open(url, as: .trails) }
        guard case .corruptData(let file, _)? = error else {
            Issue.record("expected corruptData, got \(String(describing: error))")
            return
        }
        #expect(file == "noise.sqlite")
    }

    @Test("a truncated file is corrupt")
    func truncatedFile() throws {
        let directory = try TemporaryDirectory()
        let data = try Data(contentsOf: fixture(.curvature))
        let url = directory.url.appending(path: "cut.sqlite")
        try data.prefix(data.count / 2).write(to: url)
        let error = #expect(throws: QueryError.self) {
            let file = try LayerFile.open(url, as: .curvature)
            _ = try count("corners", in: file)
        }
        guard case .corruptData(let file, _)? = error else {
            Issue.record("expected corruptData, got \(String(describing: error))")
            return
        }
        #expect(file == "cut.sqlite")
    }

    @Test("a missing file cannot be opened")
    func missingFile() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "missing.sqlite")
        #expect(throws: QueryError.cannotOpen(file: "missing.sqlite")) { _ = try LayerFile.open(url, as: .trails) }
        #expect(try listing(directory.url).isEmpty)
    }

    @Test("a URL that is not a local file cannot be opened")
    func remoteURL() throws {
        let url = try #require(URL(string: "https://github.com/lucavallin/maqs/releases/latest/download/test-trails.v1.sqlite"))
        #expect(throws: QueryError.cannotOpen(file: "test-trails.v1.sqlite")) { _ = try LayerFile.open(url, as: .trails) }
    }

    @Test("paths with a space, #, ? and % open")
    func awkwardPaths() throws {
        let directory = try TemporaryDirectory()
        let subdirectory = directory.url.appending(path: "x y", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: true)
        let url = try copy(.trails, to: subdirectory, as: "a b#c?d%e.sqlite")
        #expect(try listing(subdirectory) == ["a b#c?d%e.sqlite"])
        let file = try LayerFile.open(url, as: .trails)
        #expect(file.fileName == "a b#c?d%e.sqlite")
        #expect(file.region == "test")
        #expect(try count("trails", in: file) == 10)
        #expect(try listing(directory.url) == ["x y"])
        #expect(try listing(subdirectory) == ["a b#c?d%e.sqlite"])
    }

    @Test("opening and querying leaves no -wal, -shm or -journal file")
    func noSideFiles() throws {
        let directory = try TemporaryDirectory()
        let names = Set(Self.layers.map { "region-\($0.rawValue).v1.sqlite" })
        do {
            let trails = try LayerFile.open(copy(.trails, to: directory.url, as: "region-trails.v1.sqlite"), as: .trails)
            let places = try LayerFile.open(copy(.places, to: directory.url, as: "region-places.v1.sqlite"), as: .places)
            let roads = try LayerFile.open(copy(.curvature, to: directory.url, as: "region-curvature.v1.sqlite"), as: .curvature)
            let areas = try LayerFile.open(
                copy(.boundaries, to: directory.url, as: "region-boundaries.v1.sqlite"), as: .boundaries)
            let search = try trails.connection.prepare("SELECT rowid FROM trails_fts WHERE trails_fts MATCH ?1")
            try search.bind("dolo*", at: 1)
            while try search.step() {}
            let area = try places.connection.prepare(
                "SELECT id FROM places_rtree WHERE max_lon >= ?1 AND min_lon <= ?2 AND max_lat >= ?3 AND min_lat <= ?4")
            for (index, bound) in [12.0, 12.5, 46.0, 46.2].enumerated() {
                try area.bind(bound, at: Int32(index + 1))
            }
            while try area.step() {}
            #expect(try count("corners", in: roads) > 0)
            #expect(try count("junctions", in: roads) > 0)
            #expect(try count("road_pieces", in: areas) > 0)
            #expect(try listing(directory.url) == names)
        }
        #expect(try listing(directory.url) == names)
    }

    // MARK: Several files

    @Test("duplicate regions are rejected")
    func duplicateRegions() throws {
        let directory = try TemporaryDirectory()
        let first = try copy(.places, to: directory.url, as: "one.sqlite")
        let second = try copy(.places, to: directory.url, as: "two.sqlite")
        #expect(throws: QueryError.duplicateRegion("test")) { _ = try LayerFile.openAll([first, second], as: .places) }
    }

    @Test("openAll opens all or none")
    func openAllOrNone() throws {
        let directory = try TemporaryDirectory()
        let first = directory.url.appending(path: "a-trails.v1.sqlite")
        let second = directory.url.appending(path: "b-trails.v1.sqlite")
        let bad = directory.url.appending(path: "c-places.v1.sqlite")
        try write(.trails, to: first, region: "a")
        try write(.trails, to: second, region: "b")
        try write(.places, to: bad, region: "c")
        let files = try LayerFile.openAll([first, second], as: .trails)
        #expect(files.map(\.fileName) == ["a-trails.v1.sqlite", "b-trails.v1.sqlite"])
        #expect(files.map(\.region) == ["a", "b"])
        #expect(throws: QueryError.wrongLayer(file: "c-places.v1.sqlite", expected: "trails", found: "places")) {
            _ = try LayerFile.openAll([first, bad, second], as: .trails)
        }
        #expect(try LayerFile.openAll([], as: .trails).isEmpty)
    }
}
