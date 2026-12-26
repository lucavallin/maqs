import Observation

/// The observable face of ``Maqs`` for SwiftUI. Only the package writes it, always on the main actor.
@MainActor @Observable public final class MaqsState {
    /// The latest catalog, or `nil` before the first successful refresh when no manifest is cached.
    public internal(set) var catalog: Catalog?
    /// Every pack the package knows about: installed, queued, in flight, or failed. Absent means not installed.
    ///
    /// Also an installed region that ``catalog`` does not list, because a later release dropped it or because no
    /// manifest is cached. To list it, take the region ids here that `catalog` has no ``PackSummary`` for:
    /// ``PackState/installed(_:)`` holds an ``InstalledPack`` with its ``InstalledPack/names``, ``InstalledPack/bbox``
    /// and ``InstalledPack/bytes``, from launch on, offline too, without reading a file. While an update of the pack
    /// runs, or after one that failed, ask ``Maqs/installedPack(_:)`` instead; it returns `nil` when the install that
    /// failed was the first one, so there is nothing to list. ``Maqs/remove(_:)`` deletes the region like any other
    /// pack.
    public internal(set) var packs: [PackID: PackState] = [:]
    /// The error of the last ``Maqs/refreshCatalog(policy:)`` that failed; `nil` after a success.
    public internal(set) var lastRefreshError: MaqsError?

    init() {}
}
