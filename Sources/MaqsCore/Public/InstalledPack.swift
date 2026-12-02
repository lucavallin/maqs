/// An installed pack: the files per layer, as recorded in `pack.json` and found on disk at their recorded size, or as
/// registered by the app.
public struct InstalledPack: Sendable, Equatable {
    /// The pack this record belongs to.
    public let id: PackID
    /// The data release the files came from, or `"bundled"`.
    public let release: String
    /// The installed files per layer.
    public let files: [Layer: [InstalledFile]]
    /// `true` when the app registered the file from its own bundle (``Maqs/registerBundledBasePack(id:basemap:)``).
    public let bundled: Bool
    /// Bytes on disk, summed over every file.
    public var bytes: Int64 { files.values.flatMap { $0 }.reduce(0) { $0 + $1.bytes } }
}
