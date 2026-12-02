import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

extension OpeningTests {
    // MARK: errors

    /// A rejected file under nested folders, as an app's container holds it.
    enum Rejection: String, CaseIterable, Sendable {
        case missing, otherLayer, versionTwo, noRTree, noise, duplicateRegion
    }

    // `unreadable` has no case: a folder or an unreadable file fails at open, as cannotOpen, and a file removed under an
    // open reader fails only once the system invalidates it (`changedFile`).
    @Test("the error names only the file", arguments: Rejection.allCases)
    func errorsNameOnlyTheFile(rejection: Rejection) throws {
        let directory = try TemporaryDirectory()
        let nested = directory.url.appending(path: "Application Support/maqs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let urls: [URL]
        let layer: Layer
        let expected: QueryError
        switch rejection {
        case .missing:
            urls = [nested.appending(path: "missing.sqlite")]
            layer = .trails
            expected = .cannotOpen(file: "missing.sqlite")
        case .otherLayer:
            urls = [try copy(.places, to: nested, as: "places.sqlite")]
            layer = .trails
            expected = .wrongLayer(file: "places.sqlite", expected: "trails", found: "places")
        case .versionTwo:
            urls = [nested.appending(path: "v2.sqlite")]
            layer = .places
            try write(.places, to: urls[0], schemaVersion: 2)
            expected = .unsupportedSchemaVersion(file: "v2.sqlite", version: 2)
        case .noRTree:
            urls = [nested.appending(path: "no-rtree.sqlite")]
            layer = .curvature
            try write(.curvature, to: urls[0], dropping: "segments_rtree")
            expected = .incompatibleFile(file: "no-rtree.sqlite", missing: "segments_rtree")
        case .noise:
            urls = [nested.appending(path: "noise.sqlite")]
            layer = .trails
            try Data(repeating: 0x5A, count: 4096).write(to: urls[0])
            expected = .corruptData(file: "noise.sqlite", detail: "SQLite result code 26")
        case .duplicateRegion:
            urls = [try copy(.places, to: nested, as: "one.sqlite"), try copy(.places, to: nested, as: "two.sqlite")]
            layer = .places
            expected = .duplicateRegion("test")
        }
        let error = #expect(throws: expected) { _ = try LayerFile.openAll(urls, as: layer) }
        #expect(error?.errorDescription?.contains(directory.url.path(percentEncoded: false)) == false)
    }

    @Test("the SQLite mapping", arguments: [
        (266, .unreadable(file: "f.sqlite")), (6922, .unreadable(file: "f.sqlite")), (3, .unreadable(file: "f.sqlite")),
        (14, .unreadable(file: "f.sqlite")), (522, .corruptData(file: "f.sqlite", detail: "SQLite result code 522")),
        (11, .corruptData(file: "f.sqlite", detail: "SQLite result code 11")),
        (26, .corruptData(file: "f.sqlite", detail: "SQLite result code 26")),
    ] as [(Int32, QueryError)])
    func sqliteMapping(code: Int32, expected: QueryError) {
        #expect(QueryError.sqlite(code, file: "f.sqlite") == expected)
    }

    // MARK: A file removed or replaced after opening

    /// How a file goes away under an open reader: `MaqsCore` removes a pack with `FileManager.removeItem` and installs
    /// an update with `rename(2)` over the old file.
    enum Change: String, CaseIterable, Sendable {
        case removed, replaced
    }

    /// Removes the file at `url`, or renames a synthetic curvature file of the same region over it.
    private func apply(
        _ change: Change, to url: URL, in directory: URL, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        switch change {
        case .removed:
            try FileManager.default.removeItem(at: url)
        case .replaced:
            let replacement = directory.appending(path: "replacement.sqlite")
            try write(.curvature, to: replacement, region: "test")
            #expect(rename(replacement.path(percentEncoded: false), url.path(percentEncoded: false)) == 0,
                    sourceLocation: sourceLocation)
        }
    }

    private func segmentName(_ id: Int64, in file: LayerFile) throws -> String? {
        let statement = try file.connection.prepare("SELECT name FROM segments WHERE id = ?1")
        defer { statement.reset() }
        try statement.bind(id, at: 1)
        guard try statement.step() else { return nil }
        return statement.text(at: 0)
    }

    // Apple's libsqlite3 invalidates a connection whose file is unlinked or renamed over, from a dispatch worker: a read
    // that misses the page cache afterwards fails with SQLITE_IOERR_VNODE. Whether a read comes before or after that is
    // not deterministic, so each read must give the old file's rows or `unreadable`, and nothing else.
    @Test("a removed or replaced file answers or throws unreadable", arguments: Change.allCases)
    func changedFile(change: Change) throws {
        let directory = try TemporaryDirectory()
        let original = try LayerFile.open(fixture(.curvature), as: .curvature)
        // Opening reads the schema and the metadata, so these four miss the page cache.
        var expected: [(table: String, rows: Int64)] = []
        for table in ["corners", "junctions", "corners_rtree", "segments_rtree"] {
            expected.append((table, try count(table, in: original)))
        }
        let url = try copy(.curvature, to: directory.url, as: "region-curvature.v1.sqlite")
        let file = try LayerFile.open(url, as: .curvature)
        try apply(change, to: url, in: directory.url)
        for (table, rows) in expected {
            do {
                #expect(try count(table, in: file) == rows, "\(table)")
            } catch let error as QueryError {
                #expect(error == .unreadable(file: "region-curvature.v1.sqlite"), "\(table)")
            } catch {
                Issue.record("\(table): unexpected \(error)")
            }
        }
    }

    @Test("setFiles with the replacement answers from the new file")
    func reopenedSet() throws {
        let directory = try TemporaryDirectory()
        let url = try copy(.curvature, to: directory.url, as: "test-curvature.v1.sqlite")
        let old = try LayerFile.openAll([url], as: .curvature)
        let oldName = try segmentName(1, in: old[0])
        try apply(.replaced, to: url, in: directory.url)
        // The old set stays open while the new one opens, as a reader's setFiles does.
        let new = try LayerFile.openAll([url], as: .curvature)
        #expect(new.map(\.region) == ["test"])
        #expect(try count("segments", in: new[0]) == Self.writtenRows(.curvature))
        #expect(try segmentName(1, in: new[0]) == "Via Nevegal")
        #expect(oldName != "Via Nevegal")
        #expect(try count("corners", in: new[0]) == 1)
        withExtendedLifetime(old) {}
    }
}
