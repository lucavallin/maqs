import Foundation

/// One installed file as `pack.json` records it. Paths are relative: the container moves between launches. Its keys
/// are the same in every format version of `pack.json`.
struct RecordFile: Codable, Sendable, Equatable {
    let fileName: String
    let role: String?
    let schemaVersion: Int
    let sha256: String
    let bytes: Int64
    let dataDate: Date

    /// The keys on disk, spelled out so that renaming a property cannot change the file.
    enum CodingKeys: String, CodingKey {
        case fileName = "fileName"
        case role = "role"
        case schemaVersion = "schemaVersion"
        case sha256 = "sha256"
        case bytes = "bytes"
        case dataDate = "dataDate"
    }
}

/// `pack.json`: what is installed for one pack. Readers trust only files this names, and only in layers whose files
/// are all on disk at their recorded size (`PackStore.presentLayers(of:)`).
///
/// Every format version a package has written stays readable (ADR 0029), each pinned by a golden in `PackRecordTests`:
/// - 0, before `format_version` existed: the id in the shape Swift synthesizes, `{"region":{"_0":"veneto"}}`.
/// - 1: `"format_version": 1`, and the id as ``PackID`` codes it, `{"kind":"region","id":"veneto"}`.
///
/// A version this package does not read, one a newer package wrote, throws `UnsupportedFormatVersion`.
struct PackRecord: Codable, Sendable, Equatable {
    /// The format version this package writes.
    static let formatVersion = 1

    let id: PackID
    var release: String
    var files: [Layer: [RecordFile]]

    /// The keys on disk, spelled out so that renaming a property cannot change the file.
    enum CodingKeys: String, CodingKey {
        case formatVersion = "format_version"
        case id = "id"
        case release = "release"
        case files = "files"
    }
}

// In an extension, so the memberwise initializer stays.
extension PackRecord {
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decodeIfPresent(Int.self, forKey: .formatVersion) ?? 0
        switch version {
        case 0: id = try container.decode(LegacyPackID.self, forKey: .id).id
        case 1: id = try container.decode(PackID.self, forKey: .id)
        default: throw UnsupportedFormatVersion(version: version)
        }
        release = try container.decode(String.self, forKey: .release)
        files = try container.decode([Layer: [RecordFile]].self, forKey: .files)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.formatVersion, forKey: .formatVersion)
        try container.encode(id, forKey: .id)
        try container.encode(release, forKey: .release)
        try container.encode(files, forKey: .files)
    }
}

/// The id as format version 0 of `pack.json` stores it, the shape Swift synthesizes for ``PackID``:
/// `{"region":{"_0":"veneto"}}` or `{"base":{"_0":"triveneto"}}`.
private struct LegacyPackID: Decodable {
    let id: PackID

    private enum Kind: String, CodingKey {
        case region = "region"
        case base = "base"
    }

    private enum Value: String, CodingKey {
        case id = "_0"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Kind.self)
        guard container.allKeys.count == 1, let kind = container.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: container.codingPath,
                                                    debugDescription: "expected exactly one of region and base"))
        }
        let value = try container.nestedContainer(keyedBy: Value.self, forKey: kind).decode(String.self, forKey: .id)
        switch kind {
        case .region: id = .region(value)
        case .base: id = .base(value)
        }
    }
}
