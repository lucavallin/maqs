import Foundation

/// One file of an installed pack, ready for `MaqsTerrain` and `MaqsData` to open.
public struct InstalledFile: Sendable, Equatable {
    /// The file on disk.
    public let url: URL
    /// `nil` for the main file, `"overlay"` for the tile file of trails and places, `"detail"` for a second terrain file
    /// that holds a finer zoom for a part of the region.
    public let role: String?
    /// The `layer_schema_version` the file was written with.
    public let schemaVersion: Int
    /// The manifest's SHA-256, verified at install; `nil` for a file the app bundled itself.
    public let sha256: String?
    /// The file size in bytes.
    public let bytes: Int64
    /// The `data_date` of the entry; `nil` for a bundled file.
    public let dataDate: Date?
}
