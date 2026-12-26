import Foundation
import Testing
@testable import MaqsCore
import MaqsTestSupport

/// What an app can still say about an installed region that the current release does not list.
extension MaqsTests {
    private var region: ManifestRegion {
        get throws { try #require(manifest.regions.first { $0.id == "test" }) }
    }

    private func installed(_ maqs: Maqs) throws -> InstalledPack {
        guard case .installed(let pack)? = maqs.state.packs[test] else {
            Issue.record("not installed: \(String(describing: maqs.state.packs[test]))")
            throw CancellationError()
        }
        return pack
    }

    /// Serves a release like the fixture one without its regions, and loads it.
    private func dropRegions(_ maqs: Maqs) async throws {
        try Fixtures.serveRelease(on: server, manifest: try Fixtures.manifestJSON { $0["regions"] = [Any]() }, etag: "\"dropped\"")
        _ = try await maqs.refreshCatalog(policy: .always)
        #expect(maqs.state.catalog?.pack(test) == nil)
    }

    /// Changes the installed pack's `pack.json` as something outside the package could.
    private func editRecord(_ change: (inout [String: Any]) -> Void) throws {
        let url = tmp.url.appending(path: "packs/region-test/pack.json")
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        change(&object)
        try JSONSerialization.data(withJSONObject: object).write(to: url)
    }

    @Test("a region a release drops keeps its names and box in the state, also offline after a relaunch, and can be removed")
    func droppedRegion() async throws {
        let first = try maqs()
        _ = try await first.refreshCatalog()
        try await first.install(test)
        let pack = try installed(first)
        #expect(try pack.names == region.name)
        #expect(try pack.bbox == BoundingBox(region.bbox))
        #expect(pack.bbox != nil)

        try await dropRegions(first)
        #expect(try installed(first) == pack)

        // Read from the state alone, as the relaunch left it: no request, and nothing asked of the actor.
        let before = server.requests.count
        let relaunched = try maqs()
        #expect(try installed(relaunched) == pack)
        #expect(relaunched.state.catalog != nil && relaunched.state.catalog?.pack(test) == nil)
        #expect(server.requests.count == before)

        try await relaunched.remove(test)
        #expect(relaunched.state.packs[test] == .notInstalled)
        #expect(!exists(tmp.url.appending(path: "packs/region-test")))
    }

    @Test("an update writes the names and the box of the release it installs")
    func updateRenames() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        try await maqs.install(test)

        let body = Data(repeating: 7, count: 1_234)
        let release = try Fixtures.manifestJSON { object in
            try editEntry(of: &object, "trails") { entry in
                entry["sha256"] = SHA256Hex.hex(of: body)
                entry["bytes"] = body.count
            }
            try editFirstPack(of: &object) { region in
                region["name"] = ["en": "Renamed valley", "it": "Valle rinominata"]
                region["bbox"] = [1, 2, 3, 4]
            }
        }
        try Fixtures.serveRelease(on: server, manifest: release, etag: "\"renamed\"")
        let entry = try Manifest.decode(release, manifestHost: "github.com").testEntry(.trails)
        server.route(entry.url, body: body)
        _ = try await maqs.refreshCatalog(policy: .always)
        try await maqs.install(test)

        let pack = try installed(maqs)
        #expect(pack.names == ["en": "Renamed valley", "it": "Valle rinominata"])
        #expect(pack.bbox == BoundingBox(minLon: 1, minLat: 2, maxLon: 3, maxLat: 4))
        #expect(await maqs.installedPack(test) == pack)
    }

    @Test("a region dropped after its update failed still has its names and box in installedPack")
    func droppedAfterFailedUpdate() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        try await maqs.install(test)
        let body = Data(repeating: 7, count: 1_234)
        let release = try mutatingEntry("trails") { entry in
            entry["sha256"] = SHA256Hex.hex(of: body)
            entry["bytes"] = body.count
        }
        try Fixtures.serveRelease(on: server, manifest: release, etag: "\"newer\"")
        let entry = try Manifest.decode(release, manifestHost: "github.com").testEntry(.trails)
        server.route(entry.url, body: Data(repeating: 0, count: body.count))
        _ = try await maqs.refreshCatalog(policy: .always)
        let failure = MaqsError.download(.checksumMismatch(file: entry.file))
        await #expect(throws: failure) { try await maqs.install(test) }

        try await dropRegions(maqs)
        #expect(maqs.state.packs[test] == .failed(failure))
        let pack = try #require(await maqs.installedPack(test))
        #expect(try pack.names == region.name)
        #expect(try pack.bbox == BoundingBox(region.bbox))
    }

    @Test("a pack whose names and box are missing or damaged stays installed and removable, and has none",
          arguments: [true, false])
    func recordWithoutThem(missing: Bool) async throws {
        let first = try maqs()
        _ = try await first.refreshCatalog()
        try await first.install(test)
        let files = try installed(first).files
        try editRecord { record in
            record["names"] = missing ? nil : [String: String]()
            record["bbox"] = missing ? nil : [3, 2, 1, 4]
        }

        let relaunched = try maqs()
        let pack = try installed(relaunched)
        #expect(pack.names == nil)
        #expect(pack.bbox == nil)
        #expect(pack.files == files)
        #expect(relaunched.state.catalog?.pack(test)?.status == .installed(release: "data-ci"))
        try await relaunched.remove(test)
        #expect(!exists(tmp.url.appending(path: "packs/region-test")))
    }
}
