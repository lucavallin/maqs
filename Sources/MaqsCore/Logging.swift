import os

/// The one logger of `MaqsCore`. Never log a URL with a query string, a file's contents, or anything position-derived.
/// A pack id, and the name of a file or folder made from one, says where the user is or is going: log it only with
/// `privacy: .private`. So is the exact size of a pack or of one of its files, which the public catalog gives next to
/// the region's name. An error whose description can hold one is private as well.
let logger = Logger(subsystem: "com.lucavallin.maqs", category: "core")

/// Intervals for Instruments' os_signpost instrument, on the logger's subsystem and category: an install's `verify`
/// (the size and SHA-256 checks) and `move` (its files moved into place and `pack.json` written). Their messages carry
/// the file count and, private, the bytes.
let signposter = OSSignposter(logger: logger)
