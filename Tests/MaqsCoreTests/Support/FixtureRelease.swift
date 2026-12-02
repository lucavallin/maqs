import Foundation
import Testing
@testable import MaqsCore
import MaqsTestSupport

// What the install suites share about the fixture release a suite's `StubServer` serves (`Fixtures.serveRelease`).

extension Manifest {
    /// The `test` region's entries for `layer`.
    func testEntries(_ layer: Layer, sourceLocation: SourceLocation = #_sourceLocation) throws -> [ManifestEntry] {
        let region = try #require(regions.first { $0.id == "test" }, sourceLocation: sourceLocation)
        return try #require(region.entries(for: layer), sourceLocation: sourceLocation)
    }

    /// The `test` region's entry for `layer` with `role`: nil for the layer's main file, `"overlay"` for its overlay.
    func testEntry(_ layer: Layer, role: String? = nil, sourceLocation: SourceLocation = #_sourceLocation) throws
        -> ManifestEntry {
        try #require(try testEntries(layer, sourceLocation: sourceLocation).first { $0.role == role },
                     sourceLocation: sourceLocation)
    }
}

/// Whether a file or directory exists at `url`.
func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

/// The committed file an entry of the fixture manifest names.
func fixture(_ entry: ManifestEntry) throws -> Data { try Data(contentsOf: try Fixtures.url("test/\(entry.file)")) }

/// Routes `entry` on `server` to `body` (default: zeros of its listed size), held until the test releases `gate`, and
/// returns a stream that yields each time a request for it reaches the stub.
func routeHeld(_ entry: ManifestEntry, on server: StubServer, gate: StubGate, body: Data? = nil) -> AsyncStream<Void> {
    let (reached, continuation) = AsyncStream<Void>.makeStream()
    let body = body ?? Data(repeating: 0, count: Int(entry.bytes))
    server.route(entry.url) { _ in
        continuation.yield()
        return StubResponse(status: 200, body: body, gate: gate)
    }
    return reached
}
