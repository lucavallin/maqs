import Foundation
import Testing
@testable import MaqsCore
import MaqsTestSupport

/// What an app can still say about an installed pack when its update is under way or has failed.
extension MaqsTests {
    /// The fixture manifest with another trails file, and that file's entry and bytes.
    private func newerRelease() throws -> (manifest: Data, trails: ManifestEntry, body: Data) {
        let body = Data(repeating: 7, count: 1_234)
        let data = try mutatingEntry("trails") { entry in
            entry["sha256"] = SHA256Hex.hex(of: body)
            entry["bytes"] = body.count
        }
        return (data, try Manifest.decode(data, manifestHost: "github.com").testEntry(.trails), body)
    }

    private func installedBytes(_ maqs: Maqs) -> Int64? { maqs.state.catalog?.pack(test)?.installedBytes }

    @Test("the installed bytes follow installs, a new catalog, an update and a removal, and outlast a failed update")
    func installedBytesOverAPacksLife() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        #expect(installedBytes(maqs) == nil)
        try await maqs.install(test)
        let first = try #require(await maqs.installedPack(test)).bytes
        #expect(installedBytes(maqs) == first)

        let release = try newerRelease()
        try Fixtures.serveRelease(on: server, manifest: release.manifest, etag: "\"newer\"")
        _ = try await maqs.refreshCatalog(policy: .always)
        #expect(maqs.state.catalog?.pack(test)?.status == .updateAvailable(
            release: "data-ci", bytes: try manifest.testEntry(.trails, role: "overlay").bytes + release.trails.bytes))
        #expect(installedBytes(maqs) == first)

        server.route(release.trails.url, body: Data(repeating: 0, count: release.body.count))
        let failure = MaqsError.download(.checksumMismatch(file: release.trails.file))
        await #expect(throws: failure) { try await maqs.install(test) }
        #expect(maqs.state.packs[test] == .failed(failure))
        #expect(installedBytes(maqs) == first)

        server.route(release.trails.url, body: release.body)
        try await maqs.install(test)
        let second = try #require(await maqs.installedPack(test)).bytes
        #expect(second != first)
        #expect(installedBytes(maqs) == second)

        try await maqs.remove(test)
        #expect(installedBytes(maqs) == nil)
    }

    @Test("an update the disk has no room for leaves the pack failed with a storage error, never a network one")
    func updateOnAFullDisk() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        let entry = try manifest.testEntry(.trails)
        server.route(entry.url) { _ in StubResponse(transportError: .cannotWriteToFile) }
        let failure = MaqsError.storage(.writeFailed(entry.file))
        await #expect(throws: failure) { try await maqs.install(test) }
        #expect(maqs.state.packs[test] == .failed(failure))
    }
}
