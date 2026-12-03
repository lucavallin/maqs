/// `pack.json` or a `.meta.json` carries a `format_version` this package does not read: a newer version of the package
/// wrote it (ADR 0029). Internal: the sweep and `Maqs` keep such a file and its pack's files, and `Maqs` reports it
/// through an existing public case.
struct UnsupportedFormatVersion: Error, Equatable {
    let version: Int
}
