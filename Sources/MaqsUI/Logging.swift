import os

/// The one logger of `MaqsUI`. Never log full URLs with query strings or a position; anything position-derived
/// is logged with `privacy: .private`, and so are pack ids and the names of installed archives, which say where the user
/// is or is going.
let logger = Logger(subsystem: "com.lucavallin.maqs", category: "ui")

/// The intervals of `MaqsUI`'s long operations, on the logger's subsystem and category, for Instruments' os_signpost
/// instrument. Their messages carry counts only, under the same rules as log lines.
let signposter = OSSignposter(logger: logger)
