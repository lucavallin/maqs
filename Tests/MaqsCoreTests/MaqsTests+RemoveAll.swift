import Foundation
import Testing
@testable import MaqsCore
import MaqsTestSupport

/// `removeAll()`, for an app that promises to delete everything: what `remove(_:)` cannot name goes too.
extension MaqsTests {
    private var packs: URL { tmp.url.appending(path: "packs", directoryHint: .isDirectory) }

    /// The names in the folders of packs and downloads.
    private func left() throws -> [String] {
        try [packs, downloads].flatMap { try FileManager.default.contentsOfDirectory(atPath: $0.path(percentEncoded: false)) }
    }

    /// The fixture release with another trails file under the same name, as a later one has it.
    private func newerRelease() throws -> Data {
        try mutatingEntry("trails") { entry in
            entry["sha256"] = String(repeating: "7", count: 64)
            entry["bytes"] = 7
        }
    }

    @Test("removeAll deletes every pack and download, and publishes that nothing is installed")
    func removeAll() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        try await maqs.install(test)
        let bundled = PackID.base("bundled")
        try await maqs.registerBundledBasePack(id: "bundled", basemap: Fixtures.url("test/test-basemap.v1.pmtiles"))
        #expect(try left() == ["region-test"])

        try await maqs.removeAll()
        #expect(try left().isEmpty)
        #expect(maqs.state.packs.isEmpty)
        #expect(await maqs.installedPack(test) == nil)
        #expect(await maqs.installedPack(bundled) == nil)
        #expect(maqs.state.catalog?.pack(test)?.status == .notInstalled)
        #expect(maqs.state.catalog?.pack(test)?.installedBytes == nil)
        #expect(exists(try Fixtures.url("test/test-basemap.v1.pmtiles")))

        // It can be installed again.
        try await maqs.install(test)
        #expect(await maqs.installedPack(test) != nil)
    }

    @Test("removeAll after a relaunch deletes the partial files of an older release, which remove cannot name")
    func removeAllOlderRelease() async throws {
        let first = try maqs()
        _ = try await first.refreshCatalog()
        let old = try manifest.testEntry(.trails)
        let key = "\(old.sha256)-\(old.file)"
        let partial = [key, key + ".resume", key + ".unmetered.resume"]
        // The newer list is cached with no refresh in this process, which would have deleted them.
        try newerRelease().write(to: tmp.url.appending(path: "manifest.json"))
        for name in partial { try Data("partial".utf8).write(to: downloads.appending(path: name)) }

        let relaunched = try maqs()
        #expect(relaunched.state.catalog?.pack(test) != nil)
        try await relaunched.remove(test)
        #expect(try Set(left()) == Set(partial))

        try await relaunched.removeAll()
        #expect(try left().isEmpty)
    }

    @Test("removeAll deletes a pack whose record cannot be read, with no list loaded", arguments: [
        "{", #"{"files":{},"format_version":99,"id":{"id":"test","kind":"region"},"release":"data-ci"}"#,
    ])
    func removeAllUnreadableRecord(record: String) async throws {
        let directory = packs.appending(path: "region-test", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(record.utf8).write(to: directory.appending(path: "pack.json"))
        try Data("x".utf8).write(to: directory.appending(path: "file.bin"))
        let maqs = try maqs()
        #expect(maqs.state.catalog == nil && maqs.state.packs.isEmpty)
        #expect(exists(directory))

        try await maqs.removeAll()
        #expect(try left().isEmpty)
    }

    @Test("removeAll cancels the running install and the queued one, which never starts")
    func removeAllCancelsInstalls() async throws {
        let maqs = try maqs(layers: [.basemap, .trails])
        _ = try await maqs.refreshCatalog()
        let base = PackID.base("triveneto")
        let baseEntry = try #require(manifest.base[0].entries(for: .basemap)?.first)
        let gate = StubGate()
        defer { gate.release() }
        // The base pack's one file runs; the region waits for its turn.
        let reached = routeHeld(baseEntry, on: server, gate: gate)
        let running = Task { try await maqs.install(base) }
        await waitForRequests([reached])
        let queued = Task { try await maqs.install(test) }
        try await waitUntil { maqs.state.packs[test] == .queued }
        let before = server.requests.count

        try await maqs.removeAll()
        // Both have ended by now; released, so that a regression fails here instead of waiting for the answer.
        gate.release()
        await #expect(throws: MaqsError.download(.cancelled)) { try await running.value }
        await #expect(throws: MaqsError.download(.cancelled)) { try await queued.value }
        #expect(server.requests.count == before)
        #expect(maqs.state.packs.isEmpty)
        #expect(try left().isEmpty)
    }

    @Test("an install called while removeAll runs is cancelled, and one called after it installs")
    func installDuringRemoveAll() async throws {
        let maqs = try maqs(layers: [.trails])
        _ = try await maqs.refreshCatalog()
        let gate = StubGate()
        defer { gate.release() }
        let reached = try manifest.testEntries(.trails).map { routeHeld($0, on: server, gate: gate, body: try fixture($0)) }
        let running = Task { try await maqs.install(test) }
        await waitForRequests(reached)

        #expect(try await maqs.removeAll(whileInstalling: test) == .download(.cancelled))
        gate.release()
        await #expect(throws: MaqsError.download(.cancelled)) { try await running.value }
        #expect(try left().isEmpty)

        try await maqs.install(test)
        #expect(await maqs.installedPack(test) != nil)
    }

    @Test("removeAll stops a transfer restored after a relaunch, whatever release it is from")
    func removeAllStopsRestoredTransfers() async throws {
        let maqs = try maqs()
        let gate = StubGate()
        defer { gate.release() }
        let entry = try manifest.testEntry(.trails)
        let reached = routeHeld(entry, on: server, gate: gate)
        let restored = maqs.downloadSession.urlSession.downloadTask(with: entry.url)
        restored.taskDescription = String(repeating: "0", count: 64) + "-\(entry.file)"
        restored.resume()
        await waitForRequests([reached])
        try await maqs.removeAll()
        #expect(restored.state != .running)
        #expect(try left().isEmpty)
    }

    @Test("removeAll that cannot delete a file throws, deletes the rest, and a second call finishes")
    func removeAllFails() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        try await maqs.install(test)
        try Data("partial".utf8).write(to: downloads.appending(path: "partial"))
        let trails = packs.appending(path: "region-test/trails").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: trails)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: trails) }

        await #expect(throws: MaqsError.storage(.writeFailed("region-test"))) { try await maqs.removeAll() }
        // Its record goes first, so a pack that is half deleted reads as not installed.
        #expect(try left() == ["region-test"])
        #expect(!exists(packs.appending(path: "region-test/pack.json")))
        #expect(maqs.state.packs.isEmpty)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: trails)
        try await maqs.removeAll()
        #expect(try left().isEmpty)
    }

    @Test("removeAll that cannot delete a download throws")
    func removeAllFailsInDownloads() async throws {
        let maqs = try maqs()
        try Data("partial".utf8).write(to: downloads.appending(path: "partial"))
        let folder = downloads.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        await #expect(throws: MaqsError.storage(.writeFailed("partial"))) { try await maqs.removeAll() }
    }
}

private extension Maqs {
    /// `removeAll()` with an install of `pack` called while it waits for the running one to end: queued on the actor
    /// first, the call runs as soon as the removal suspends. Returns what the call threw.
    func removeAll(whileInstalling pack: PackID) async throws -> MaqsError? {
        let late = Task { try self.startInstall(pack, network: .any) }
        try await removeAll()
        guard case .failure(let error) = await late.result else { return nil }
        return error as? MaqsError
    }
}
