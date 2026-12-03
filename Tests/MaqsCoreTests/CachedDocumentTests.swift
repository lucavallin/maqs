import Foundation
import Testing
@testable import MaqsCore
import MaqsTestSupport

/// The `.meta.json` beside a cached document in every shape a version of the package has written, as hand-built goldens
/// (ADR 0029). A golden is never edited: a new format version adds one, and every one keeps reading.
@Suite struct CachedDocumentTests {
    let tmp: TemporaryDirectory
    var document: CachedDocument { StorageLayout(root: tmp.url).manifest }

    init() throws { tmp = try TemporaryDirectory() }

    /// Format version 0, every build before ADR 0029: no `format_version`, `fetchedAt` in seconds since 2001, here
    /// 1970-01-01T00:01:40Z. Without an ETag the key is left out.
    static let version0 = #"{"etag":"\"e\"","fetchedAt":-978307100}"#
    static let version0WithoutETag = #"{"fetchedAt":-978307100}"#
    /// Format version 1 (ADR 0029): `fetchedAt` in ISO 8601.
    static let version1 = #"{"etag":"\"e\"","fetchedAt":"1970-01-01T00:01:40Z","format_version":1}"#

    func plant(meta: String) throws {
        try Data("{}".utf8).write(to: document.dataURL)
        try Data(meta.utf8).write(to: document.metaURL)
    }

    @Test("a .meta.json is written in format version 1, with an ISO 8601 fetch date, by write and by touch")
    func writesVersion1() throws {
        try document.write(data: Data("{}".utf8), meta: .init(etag: "\"e\"", fetchedAt: Date(timeIntervalSince1970: 50)))
        try document.touch(fetchedAt: Date(timeIntervalSince1970: 100))
        #expect(try String(contentsOf: document.metaURL, encoding: .utf8) == Self.version1)
    }

    @Test("a .meta.json without format_version, as written before ADR 0029, still reads",
          arguments: [(version0, "\"e\""), (version0WithoutETag, nil)] as [(String, String?)])
    func readsVersion0(_ json: String, etag: String?) throws {
        try plant(meta: json)
        #expect(document.read()?.meta == CachedDocument.Meta(etag: etag, fetchedAt: Date(timeIntervalSince1970: 100)))
    }

    @Test("a .meta.json in format version 1 reads")
    func readsVersion1() throws {
        try plant(meta: Self.version1)
        #expect(document.read()?.meta == CachedDocument.Meta(etag: "\"e\"", fetchedAt: Date(timeIntervalSince1970: 100)))
    }

    @Test("a fetch date is stored to the second, truncated, so it is never later than the fetch")
    func truncatesFetchDate() throws {
        try document.write(data: Data("{}".utf8), meta: .init(etag: nil, fetchedAt: Date(timeIntervalSince1970: 100.9)))
        #expect(document.read()?.meta.fetchedAt == Date(timeIntervalSince1970: 100))
    }

    @Test("a .meta.json in a format version this package does not read is a typed error, and the document reads as not cached")
    func unknownVersion() throws {
        // Readable in every field but its version, which a newer package wrote.
        let json = #"{"etag":"\"e\"","fetchedAt":-978307100,"format_version":2}"#
        #expect(throws: UnsupportedFormatVersion(version: 2)) {
            try JSONDecoder().decode(CachedDocument.Meta.self, from: Data(json.utf8))
        }
        try plant(meta: json)
        #expect(document.read() == nil)
    }
}
