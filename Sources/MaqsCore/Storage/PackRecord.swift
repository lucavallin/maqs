import Foundation

/// One installed file as `pack.json` records it. Paths are relative: the container moves between launches.
struct RecordFile: Codable, Sendable, Equatable {
    let fileName: String
    let role: String?
    let schemaVersion: Int
    let sha256: String
    let bytes: Int64
    let dataDate: Date
}

/// `pack.json`: what is installed for one pack. Readers trust only files this names, and only in layers whose files
/// are all on disk at their recorded size (`PackStore.presentLayers(of:)`).
struct PackRecord: Codable, Sendable, Equatable {
    let id: PackID
    var release: String
    var files: [Layer: [RecordFile]]
}
