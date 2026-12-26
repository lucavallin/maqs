/// One region or base pack as the catalog shows it to the app.
public struct PackSummary: Sendable, Equatable, Identifiable {
    /// The pack this summary describes.
    public let id: PackID
    /// Display names by language code (`"it"`, `"en"`, more when the manifest has them); empty for a base pack.
    public let names: [String: String]
    /// The region's bbox; `nil` for a base pack.
    public let bbox: BoundingBox?
    /// Only the configured layers the pack offers.
    public let layers: [Layer: LayerAvailability]
    /// Sum of the available layers' bytes.
    public let totalBytes: Int64
    /// Bytes the pack's installed files take on disk, every installed layer included; `nil` when nothing is installed.
    ///
    /// The number stays while an update downloads and after one that failed, when ``MaqsState/packs`` says
    /// ``PackState/downloading(_:)`` or ``PackState/failed(_:)`` and no longer holds the installed pack. For a pack the
    /// app bundles it is the size of the app's own file.
    public let installedBytes: Int64?
    /// How the installed files compare with the release.
    public let status: PackStatus
}
