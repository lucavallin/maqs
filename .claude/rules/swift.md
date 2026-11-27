---
paths:
  - "**/*.swift"
  - "Package.swift"
---

# Swift

Conventions and traps for every Swift file and the package manifest.

## Rules

- Swift API Design Guidelines; one primary type per file, filename = type name; `public` surface explicit and DocC-documented; everything else `internal` (`package` for `MaqsPMTiles`).
- Swift 6 strict concurrency: value types `Sendable`, readers are actors or `Sendable` structs over a connection, `@MainActor` only on SwiftUI-facing observable state. Shared mutable state has one owner and one synchronisation mechanism.
- No `try!` [ENFORCED: guard-edit.py S07], no force unwrap outside tests, no `fatalError` on a recoverable path, no `@unchecked Sendable` without a written justification.
- Errors: typed `Error` enums per module (for example `ManifestError`, `DownloadError`, `PMTilesError`, `QueryError`, `MaqsError`, `TerrainError`, `MapError`) with `LocalizedError` descriptions that say what to do.
- Logging: `os.Logger`, subsystem `com.lucavallin.maqs`, one category per module (`core`, `data`, `terrain`, `ui`).
- `Package.swift` sets no warning flag (ADR 0018), no language-mode downgrade and no `unsafeFlags` [ENFORCED: guard-edit.py S08]; MapLibre is the one remote package, as a range `"6.31.0"..<"7.0.0"` with `condition: .when(platforms: [.iOS])`.
- A term with a precise meaning gets its own type. Inject dependencies only at boundaries (vendors, clocks, I/O); do not abstract pure domain code that has one implementation. Anything that implements a protocol honours its whole contract, error behaviour included.
- A Swift file over 400 non-comment, non-blank lines is split along its responsibilities (an extension per concern in `Type+Concern.swift`, a large nested type in `Outer+Inner.swift`) or the commit body gives a one-line reason; over 1,000 is blocked [ENFORCED: guard-edit.py S18]. Section headings are `// MARK: Title` or `// MARK: - Title`. There is no Swift formatter or linter configuration yet: the compiler with warnings as errors is the lint. For Apple frameworks (URLSession background sessions, Compression, CryptoKit, SQLite3 on Apple platforms, NWPathMonitor, SwiftUI) read Context7 first and check availability per platform; the maintainer's user-level skills (`swift-concurrency`, `swift-testing`, `swift-architecture`, `swift-api-design-guidelines`, `ios-networking`, `background-processing`, `swift-security`) help where installed.

## Traps

- **CI's Xcode can be older than the one on your Mac.** On 2026-10-27 `macos-latest` ran Xcode 26.6 (Swift 6.3.3), whose SDK declares `Data.withUnsafeBytes` with an untyped `rethrows`: a `throws(E)` closure passed to it compiles with Xcode 27 and fails on CI ("thrown expression type 'any Error' cannot be converted"). Catch inside the closure with `do throws(E)`, as `Gzip.swift` does.
- **Xcode 26.6 cannot build the package as a dependency while `Package.swift` sets a warning flag.** It adds `-suppress-warnings` to a package an app depends on, the demo's local one included, keeps the manifest's `.treatAllWarnings(as: .error)` beside it and fails with "Conflicting options '-warnings-as-errors' and '-suppress-warnings'" (CI, 2026-10-30); Xcode 27 passes only the manifest's flag. So the manifest sets none, and warnings are errors only where a command asks: `-Xswiftc -warnings-as-errors` for `swift build` and `swift test`, `SWIFT_TREAT_WARNINGS_AS_ERRORS=YES` for `xcodebuild` (ADR 0018). A plain `swift build` or a build in Xcode only warns.
- **`URL.path()` percent-encodes**, so `Application Support` becomes `Application%20Support` and a FileManager or POSIX call given it misses the real file. Use `path(percentEncoded: false)` or the URL-based APIs.
- **Temporary paths are symlinked on macOS** (`/var` is `/private/var`). Resolve symlinks on both sides before comparing two paths.
- **`MaqsTerrain` and `MaqsCore` each carry the package version** (`TerrainVersion.string`, `MaqsVersion.string`), because `MaqsTerrain` never imports `MaqsCore`. Bump both; the `guards` job of `swift.yml` fails when they differ.
- **SwiftPM refuses two files with the same name in one target** ("filename ... used twice"), even in different folders. The lookahead walk is `Roads/LookaheadWalk.swift` and the public type `Public/Lookahead.swift`.
