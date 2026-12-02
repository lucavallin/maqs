import os

/// The one logger of `MaqsData`. A file is named by its last path component, never its full path, which holds the
/// app's container. Query points, cone origins and road positions are logged only with `privacy: .private`, and
/// queries are not logged at info: a lookahead runs every second.
let logger = Logger(subsystem: "com.lucavallin.maqs", category: "data")

/// Intervals for Instruments' os_signpost instrument, on the logger's subsystem and category: `open` (a reader's
/// files), `cone` (the bearing-cone query of `Places`) and `lookahead` (``Roads/cornersAhead(from:distance:)``).
/// Their messages carry counts only, never a position, bearing or id.
let signposter = OSSignposter(logger: logger)
