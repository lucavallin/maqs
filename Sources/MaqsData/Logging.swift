import os

/// The one logger of `MaqsData`. A file is named by its last path component, never its full path, which holds the
/// app's container. Queries are not logged (a lookahead runs every second), and neither are positions; a new log line
/// that carries a query point, cone origin or road position logs it with `privacy: .private`. So is a region or a file's
/// name, which holds the region's: it says where the user is or is going.
let logger = Logger(subsystem: "com.lucavallin.maqs", category: "data")

/// Intervals for Instruments' os_signpost instrument, on the logger's subsystem and category: `open` (a reader's
/// files), `cone` (the bearing-cone query of `Places`) and `lookahead` (``Roads/cornersAhead(from:distance:)``).
/// Their messages carry counts only, never a position, bearing or id.
let signposter = OSSignposter(logger: logger)
