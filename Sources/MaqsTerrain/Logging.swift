import os

/// The one logger of `MaqsTerrain`. Coordinates, tile coordinates, tile URLs and the names of archives, which
/// hold a region's, are logged only with `privacy: .private`; never tile contents.
let logger = Logger(subsystem: "com.lucavallin.maqs", category: "terrain")

/// Intervals for Instruments' os_signpost instrument, on the logger's subsystem and category: `terrain batch`, one
/// batch of tiles a call loads (`Terrain.load`). Its messages carry counts only, never a coordinate, a tile id or a URL.
let signposter = OSSignposter(logger: logger)

/// A line `MaqsTerrain` persists (`notice` or `error`) about an archive or the online source's state, reported next to
/// the `os.Logger` call to the internal sink a test passes to `Terrain` or `OnlineTileProvider`, so tests check what is
/// logged without reading the log store, which lags on the simulator.
enum TerrainLogEvent: Sendable, Equatable {
    /// An archive did not open: its file name and the error case, without the URL a `notTerrain` error carries.
    case archiveUnopened(file: String, error: String)
    /// A cool-down began, with its length.
    case coolDownStarted(seconds: Int64)
    /// A cool-down was seen over.
    case coolDownEnded
    /// A transport error, the first since an answer arrived or since the provider started: the `URLError` code, nil
    /// for an error of another kind. Further transport errors are not persisted until an answer arrives.
    case transportFailing(code: Int?)
}
