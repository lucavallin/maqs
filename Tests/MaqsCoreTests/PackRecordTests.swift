import Foundation
import Testing
@testable import MaqsCore
import MaqsTestSupport

/// `pack.json` in every shape a version of the package has written, as hand-built goldens (ADR 0029). A golden is never
/// edited: a new format version adds one, and every one keeps reading.
@Suite struct PackRecordTests {
    static let record = PackRecord(id: .region("test"), release: "data-ci", files: [
        .terrainHD: [RecordFile(fileName: "t.v1.pmtiles", role: nil, schemaVersion: 1, sha256: String(repeating: "a", count: 64),
                                bytes: 3, dataDate: Date(timeIntervalSince1970: 0))],
    ])

    /// Format version 0, every build before ADR 0029: no `format_version`, the id in the shape Swift synthesizes.
    static let version0 = #"{"files":{"terrain-hd":[{"bytes":3,"dataDate":"1970-01-01T00:00:00Z","fileName":"t.v1.pmtiles","schemaVersion":1,"sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}]},"id":{"region":{"_0":"test"}},"release":"data-ci"}"#

    /// Format version 1 (ADR 0029), the shape `StorageTests.goldenRecord` pins for writing.
    static let version1 = #"{"files":{"terrain-hd":[{"bytes":3,"dataDate":"1970-01-01T00:00:00Z","fileName":"t.v1.pmtiles","schemaVersion":1,"sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}]},"format_version":1,"id":{"id":"test","kind":"region"},"release":"data-ci"}"#

    /// Format version 1 with the region's names and box, optional fields added on 2026-12-26.
    static let version1Named = version1.replacingOccurrences(of: #"{"files""#, with: #"{"bbox":[1.5,2,3,4.25],"files""#)
        .replacingOccurrences(of: #""release""#, with: #""names":{"en":"Test valley","it":"Valle di prova"},"release""#)

    static var named: PackRecord {
        var named = record
        named.names = ["en": "Test valley", "it": "Valle di prova"]
        named.bbox = BoundingBox(minLon: 1.5, minLat: 2, maxLon: 3, maxLat: 4.25)
        return named
    }

    func decode(_ json: String) throws -> PackRecord {
        try PackStore.makeDecoder().decode(PackRecord.self, from: Data(json.utf8))
    }

    @Test("pack.json without format_version, as written before ADR 0029, reads as the same record")
    func readsVersion0() throws {
        #expect(try decode(Self.version0) == Self.record)
        #expect(try decode(#"{"files":{},"id":{"base":{"_0":"triveneto"}},"release":"data-ci"}"#)
            == PackRecord(id: .base("triveneto"), release: "data-ci", files: [:]))
    }

    @Test("pack.json in format version 1 reads as the same record")
    func readsVersion1() throws {
        #expect(try decode(Self.version1) == Self.record)
    }

    @Test("pack.json holds a region's names and box in format version 1, and reads back as the same record")
    func namesAndBox() throws {
        #expect(String(decoding: try PackStore.makeEncoder().encode(Self.named), as: UTF8.self) == Self.version1Named)
        #expect(try decode(Self.version1Named) == Self.named)
    }

    @Test("names that name nothing read as none, and the rest of the record stays", arguments: [
        "{}", #"{"en":""}"#, #"{"en":3}"#, #"["en"]"#, #""Test valley""#, "null",
    ])
    func badNames(_ names: String) throws {
        let json = Self.version1Named.replacingOccurrences(of: #"{"en":"Test valley","it":"Valle di prova"}"#, with: names)
        #expect(json != Self.version1Named)
        var expected = Self.named
        expected.names = nil
        #expect(try decode(json) == expected)
    }

    @Test("an empty name is left out, and the other languages stay")
    func emptyName() throws {
        let json = Self.version1Named.replacingOccurrences(of: "Valle di prova", with: "")
        #expect(try decode(json).names == ["en": "Test valley"])
    }

    @Test("a box the manifest would refuse reads as none, and the rest of the record stays", arguments: [
        "[]", "[1.5,2,3]", "[1.5,2,3,4.25,5]", "[3,2,1.5,4.25]", "[1.5,4.25,3,2]", "[1.5,2,1.5,4.25]", "[-181,2,3,4.25]",
        "[1.5,2,181,4.25]", "[1.5,-91,3,4.25]", "[1.5,2,3,91]", #"["1.5","2","3","4.25"]"#, #"{"minLon":1.5}"#, "null",
    ])
    func badBox(_ box: String) throws {
        let json = Self.version1Named.replacingOccurrences(of: "[1.5,2,3,4.25]", with: box)
        #expect(json != Self.version1Named)
        var expected = Self.named
        expected.bbox = nil
        #expect(try decode(json) == expected)
    }

    @Test("pack.json in a format version this package does not read is a typed error, not a corrupt record",
          arguments: [2, 99, -1])
    func unknownVersion(_ version: Int) throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url)
        let id = PackID.region("test")
        try FileManager.default.createDirectory(at: store.layout.packDirectory(id), withIntermediateDirectories: true)
        let json = Self.version1.replacingOccurrences(of: #""format_version":1"#, with: #""format_version":\#(version)"#)
        try Data(json.utf8).write(to: store.layout.recordURL(id))
        #expect(throws: UnsupportedFormatVersion(version: version)) { try store.record(for: id) }
        #expect(store.records().isEmpty)
    }

    @Test("a pack id codes as its kind and its id, and an unknown kind does not decode")
    func packIDShape() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        #expect(String(decoding: try encoder.encode(PackID.region("veneto")), as: UTF8.self) == #"{"id":"veneto","kind":"region"}"#)
        #expect(String(decoding: try encoder.encode(PackID.base("triveneto")), as: UTF8.self) == #"{"id":"triveneto","kind":"base"}"#)
        #expect(try JSONDecoder().decode(PackID.self, from: Data(#"{"kind":"base","id":"triveneto"}"#.utf8)) == .base("triveneto"))
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(PackID.self, from: Data(#"{"kind":"city","id":"belluno"}"#.utf8))
        }
    }

    @Test("a pack id an app saved in the shape Swift synthesized before still decodes")
    func packIDSynthesizedShape() throws {
        #expect(try JSONDecoder().decode(PackID.self, from: Data(#"{"region":{"_0":"veneto"}}"#.utf8)) == .region("veneto"))
        #expect(try JSONDecoder().decode(PackID.self, from: Data(#"{"base":{"_0":"triveneto"}}"#.utf8)) == .base("triveneto"))
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(PackID.self, from: Data(#"{"region":{"_0":"a"},"base":{"_0":"b"}}"#.utf8))
        }
    }
}
