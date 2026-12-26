/// An installed pack: the files per layer, as recorded in `pack.json` and found on disk at their recorded size, or as
/// registered by the app.
public struct InstalledPack: Sendable, Equatable {
    /// The pack this record belongs to.
    public let id: PackID
    /// Display names by language code, as the release the pack was installed from gave them; `nil` for a base pack, and
    /// for a region whose record has none.
    ///
    /// They are kept on the device with ``bbox``, so an app can still name a region the current catalog does not list:
    /// see ``MaqsState/packs``. While the catalog lists the region, use ``PackSummary/names``, which are the newer
    /// ones.
    public let names: [String: String]?
    /// The region's box, as the release the pack was installed from gave it; `nil` for a base pack, and for a region
    /// whose record has none.
    public let bbox: BoundingBox?
    /// The data release the files came from, or `"bundled"`.
    public let release: String
    /// The installed files per layer.
    public let files: [Layer: [InstalledFile]]
    /// `true` when the app registered the file from its own bundle (``Maqs/registerBundledBasePack(id:basemap:)``).
    public let bundled: Bool
    /// Bytes on disk, summed over every file.
    public var bytes: Int64 { files.values.flatMap { $0 }.reduce(0) { $0 + $1.bytes } }
}
