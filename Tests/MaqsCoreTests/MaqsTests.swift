import Foundation
import Testing
@testable import MaqsCore
import MaqsTestSupport

/// A protocol as an app writes one for its own tests. That `Maqs` conforms is checked by the compiler: it does not when
/// `install(_:)` is only `install(_:network:)` with a default value.
private protocol PackInstalling: Sendable {
    func install(_ pack: PackID) async throws
}

extension Maqs: PackInstalling {}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct MaqsTests {
    let server = StubServer()
    let tmp: TemporaryDirectory
    let manifest: Manifest
    let test = PackID.region("test")

    init() throws {
        tmp = try TemporaryDirectory()
        try Fixtures.serveRelease(on: server)
        manifest = try Manifest.decode(try Fixtures.manifestData(), manifestHost: "github.com")
    }

    func maqs(layers: Set<Layer> = [.trails, .places], onlineTiles: Bool = true, root: URL? = nil,
              userAgent: String = "Test/1") throws -> Maqs {
        var configuration = MaqsConfiguration(layers: layers, userAgent: userAgent)
        configuration.storageDirectory = root ?? tmp.url
        configuration.urlSessionConfiguration = server.configuration
        configuration.onlineTiles = onlineTiles
        return try Maqs(configuration: configuration)
    }

    var downloads: URL { tmp.url.appending(path: "downloads", directoryHint: .isDirectory) }

    // MARK: Configuration

    @Test("a blank userAgent is refused before anything is written", arguments: ["", "   "])
    func blankUserAgent(_ userAgent: String) {
        let root = tmp.url.appending(path: "root", directoryHint: .isDirectory)
        #expect(throws: MaqsError.invalidConfiguration("userAgent: must not be blank")) {
            _ = try maqs(root: root, userAgent: userAgent)
        }
        #expect(!exists(root))
    }

    // MARK: Discovery

    @Test("refreshCatalog publishes the catalog and clears the last error")
    func refresh() async throws {
        let maqs = try maqs()
        let catalog = try await maqs.refreshCatalog(policy: .always)
        #expect(catalog.release == "data-ci")
        #expect(maqs.state.catalog == catalog)
        #expect(maqs.state.lastRefreshError == nil)
        #expect(maqs.state.packs[test] == nil || maqs.state.packs[test] == .notInstalled)
    }

    @Test("a failed refresh is a typed error, recorded in state, and the previous catalog stays")
    func refreshFails() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog(policy: .always)
        server.route(Fixtures.manifestURL, status: 429, body: Data())
        await #expect(throws: MaqsError.manifest(.rateLimited)) { _ = try await maqs.refreshCatalog(policy: .always) }
        #expect(maqs.state.lastRefreshError == .manifest(.rateLimited))
        #expect(maqs.state.catalog?.release == "data-ci")
    }

    @Test("a cancelled refresh rethrows CancellationError and leaves lastRefreshError as it was")
    func refreshCancelled() async throws {
        let maqs = try maqs()
        server.route(Fixtures.manifestURL, status: 429, body: Data())
        await #expect(throws: MaqsError.manifest(.rateLimited)) { _ = try await maqs.refreshCatalog(policy: .always) }
        let gate = StubGate()
        defer { gate.release() }
        let (reached, signal) = AsyncStream<Void>.makeStream()
        server.route(Fixtures.manifestURL) { _ in
            signal.yield()
            return StubResponse(status: 200, body: Data(), gate: gate)
        }
        let task = Task { try await maqs.refreshCatalog(policy: .always) }
        await waitForRequests([reached])
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(maqs.state.lastRefreshError == .manifest(.rateLimited))
        #expect(maqs.state.catalog == nil)
    }

    /// Routes the manifest to the fixture with `etag`, held until the test releases `gate`, and returns a stream that
    /// yields each time a request for it reaches the stub.
    func routeManifestHeld(gate: StubGate, etag: String? = nil) throws -> AsyncStream<Void> {
        let (reached, signal) = AsyncStream<Void>.makeStream()
        let body = try Fixtures.manifestData()
        let headers = etag.map { ["ETag": $0] } ?? [:]
        server.route(Fixtures.manifestURL) { _ in
            signal.yield()
            return StubResponse(status: 200, headers: headers, body: body, gate: gate)
        }
        return reached
    }

    @Test("a refresh called while another runs starts once it has ended, so the newest manifest stays with its own etag")
    func overlappingRefreshes() async throws {
        let maqs = try maqs()
        let gate = StubGate()
        defer { gate.release() }
        let reached = try routeManifestHeld(gate: gate, etag: "\"older\"")
        let first = Task { try await maqs.refreshCatalog(policy: .always) }
        await waitForRequests([reached])
        // A data release is published while the first answer is held.
        let newer = try Fixtures.manifestJSON { $0["created_at"] = "2099-01-01T00:00:00Z" }
        server.route(Fixtures.manifestURL, headers: ["ETag": "\"newer\""], body: newer)
        let second = Task { try await maqs.refreshCatalog(policy: .always) }
        gate.release()
        _ = try await first.value
        let catalog = try await second.value
        let cached = try #require(StorageLayout(root: tmp.url).manifest.read())
        #expect(cached.data == newer)
        #expect(cached.meta.etag == "\"newer\"")
        #expect(catalog.createdAt == (try Manifest.decode(newer, manifestHost: "github.com")).createdAt)
        #expect(maqs.state.catalog == catalog)
        // The second asked only once the first had cached its answer.
        #expect(server.requests.map { $0.value(forHTTPHeaderField: "If-None-Match") } == [nil, "\"older\""])
    }

    @Test("cancelling the running refresh does not cancel the one called after it")
    func cancelledRefreshSparesTheNext() async throws {
        let maqs = try maqs()
        let gate = StubGate()
        defer { gate.release() }
        let reached = try routeManifestHeld(gate: gate)
        let first = Task { try await maqs.refreshCatalog(policy: .always) }
        await waitForRequests([reached])
        try Fixtures.serveRelease(on: server)
        let second = Task { try await maqs.refreshCatalog(policy: .always) }
        first.cancel()
        await #expect(throws: CancellationError.self) { _ = try await first.value }
        let catalog = try await second.value
        #expect(catalog.release == "data-ci")
        #expect(maqs.state.catalog == catalog)
        #expect(server.requests.count == 2)
    }

    @Test("cancelling a refresh that waits for another does not cancel the running one")
    func cancelledWaitingRefreshSparesTheRunning() async throws {
        let maqs = try maqs()
        let gate = StubGate()
        defer { gate.release() }
        let reached = try routeManifestHeld(gate: gate)
        let first = Task { try await maqs.refreshCatalog(policy: .always) }
        await waitForRequests([reached])
        let second = Task { try await maqs.refreshCatalog(policy: .always) }
        second.cancel()
        gate.release()
        let catalog = try await first.value
        await #expect(throws: CancellationError.self) { _ = try await second.value }
        #expect(maqs.state.catalog == catalog)
        #expect(server.requests.count == 1)
    }

    @Test("a refresh deletes downloads no entry of the new manifest names, with their resume data, and keeps the rest")
    func prunesDownloads() async throws {
        let maqs = try maqs()
        let staleKey = String(repeating: "0", count: 64) + "-old.v1.sqlite"
        let entry = try manifest.testEntry(.trails)
        let currentKey = "\(entry.sha256)-\(entry.file)"
        let stale = [downloads.appending(path: staleKey), downloads.appending(path: staleKey + ".resume")]
        let current = [downloads.appending(path: currentKey), downloads.appending(path: currentKey + ".resume")]
        for url in stale + current { try Data("x".utf8).write(to: url) }
        _ = try await maqs.refreshCatalog(policy: .always)
        for url in stale { #expect(!exists(url)) }
        for url in current { #expect(exists(url)) }
    }

    @Test("a refresh while an install runs leaves downloads alone")
    func keepsDownloadsDuringInstall() async throws {
        let maqs = try maqs(layers: [.trails])
        _ = try await maqs.refreshCatalog()
        let gate = StubGate()
        defer { gate.release() }
        let reached = try manifest.testEntries(.trails).map { routeHeld($0, on: server, gate: gate) }
        let task = Task { try await maqs.install(test) }
        await waitForRequests(reached)
        let stale = downloads.appending(path: String(repeating: "0", count: 64) + "-old.v1.sqlite")
        try Data("x".utf8).write(to: stale)
        _ = try await maqs.refreshCatalog(policy: .always)
        #expect(exists(stale))
        await maqs.cancelInstall(test)
        await #expect(throws: MaqsError.download(.cancelled)) { try await task.value }
    }

    @Test("a refresh stops a restored transfer of a file the new manifest does not list, and leaves a listed one running",
          arguments: [DownloadNetwork.any, .unmetered])
    func refreshStopsUnlistedTransfers(network: DownloadNetwork) async throws {
        let maqs = try maqs()
        let gate = StubGate()
        defer { gate.release() }
        let entry = try manifest.testEntry(.trails)
        // The same file under another digest, as an older release listed it.
        let keys = [String(repeating: "0", count: 64) + "-\(entry.file)", "\(entry.sha256)-\(entry.file)"]
        let reached = routeHeld(entry, on: server, gate: gate)
        let restored = keys.map { key in
            var request = URLRequest(url: entry.url)
            request.allowsExpensiveNetworkAccess = network == .any
            let task = maqs.downloadSession.urlSession.downloadTask(with: request)
            task.taskDescription = key
            task.resume()
            return task
        }
        await waitForRequests([reached, reached])
        _ = try await maqs.refreshCatalog()
        // Both answers are still held, so only a cancellation can have stopped one.
        #expect(restored.map { $0.state == .running } == [false, true])
    }

    // MARK: Metered networks

    /// Whether each request for a file of the `test` region's trails could use an expensive network, in order.
    func expensiveAllowed() throws -> [Bool] {
        let urls = Set(try manifest.testEntries(.trails).map(\.url))
        return server.requests.filter { $0.url.map(urls.contains) == true }.map(\.allowsExpensiveNetworkAccess)
    }

    @Test("an install that joins a running one keeps the networks of the first call")
    func joiningKeepsTheFirstNetwork() async throws {
        let maqs = try maqs(layers: [.trails])
        _ = try await maqs.refreshCatalog()
        let gate = StubGate()
        defer { gate.release() }
        let reached = try manifest.testEntries(.trails).map { routeHeld($0, on: server, gate: gate, body: try fixture($0)) }
        let first = Task { try await maqs.install(test, network: .unmetered) }
        await waitForRequests(reached)
        let second = try #require(try await maqs.startInstall(test, network: .any))
        gate.release()
        try await first.value
        try await second.value
        #expect(try expensiveAllowed() == [false, false])
        #expect(await maqs.installedPack(test) != nil)
    }

    @Test("an install called after cancelInstall goes over the networks of the new call, and starts afresh")
    func cancelThenInstallChangesIt() async throws {
        let maqs = try maqs(layers: [.trails])
        _ = try await maqs.refreshCatalog()
        let gate = StubGate()
        defer { gate.release() }
        let first = try await startHeldInstall(maqs, gate: gate)
        await maqs.cancelInstall(test)
        try await maqs.install(test, network: .unmetered)
        await #expect(throws: MaqsError.download(.cancelled)) { try await first.value }
        #expect(try expensiveAllowed() == [true, true, false, false])
        #expect(await maqs.installedPack(test) != nil)
    }

    @Test("remove, and a refresh whose manifest no longer names the file, delete the resume data of either choice",
          arguments: [DownloadNetwork.any, .unmetered])
    func removeDeletesBothKindsOfResumeData(network: DownloadNetwork) async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        let layout = StorageLayout(root: tmp.url)
        let entry = try manifest.testEntry(.trails)
        let own = layout.resumeDataURL(fileName: "\(entry.sha256)-\(entry.file)", network: network)
        let stale = layout.resumeDataURL(fileName: String(repeating: "0", count: 64) + "-old.v1.sqlite", network: network)
        for url in [own, stale] { try Data("x".utf8).write(to: url) }
        _ = try await maqs.refreshCatalog(policy: .always)
        #expect(exists(own))
        #expect(!exists(stale))
        try await maqs.remove(test)
        #expect(!exists(own))
    }

    // MARK: Install

    /// Ids that break the manifest's rule (lowercase kebab-case, at most 64 characters), path traversals first.
    nonisolated static let invalidIDs = ["triveneto/../../victim", "triveneto/../../../victim", "../victim", "", "Triveneto", "a b",
                             "-a", "a-", "a--b", "é", String(repeating: "a", count: 65)]

    @Test("remove refuses an invalid pack id and deletes nothing outside the packs folder", arguments: invalidIDs)
    func removeInvalidID(_ id: String) async throws {
        let root = tmp.url.appending(path: "root", directoryHint: .isDirectory)
        let maqs = try maqs(root: root)
        // The folder a traversal starts from exists, as it does once the base pack is installed.
        try FileManager.default.createDirectory(at: root.appending(path: "packs/base-triveneto"), withIntermediateDirectories: true)
        let victims = [tmp.url.appending(path: "victim"), root.appending(path: "victim")]
        for victim in victims {
            try FileManager.default.createDirectory(at: victim, withIntermediateDirectories: true)
            try Data("keep".utf8).write(to: victim.appending(path: "pack.json"))
        }
        await #expect(throws: MaqsError.storage(.invalidPackID(.base(id)))) { try await maqs.remove(.base(id)) }
        for victim in victims { #expect(exists(victim.appending(path: "pack.json"))) }
        #expect(maqs.state.packs[.base(id)] == nil)
    }

    @Test("install, registerBundledBasePack and installedPack refuse an invalid pack id", arguments: invalidIDs)
    func invalidIDElsewhere(_ id: String) async throws {
        // A pack folder sits three levels below the temporary directory, as deep as the longest traversal in
        // `invalidIDs` climbs, so no path this test computes leaves it.
        let root = tmp.url.appending(path: "root", directoryHint: .isDirectory)
        let maqs = try maqs(root: root)
        _ = try await maqs.refreshCatalog()
        await #expect(throws: MaqsError.download(.notInCatalog(.base(id)))) { try await maqs.install(.base(id)) }
        await #expect(throws: MaqsError.download(.notInCatalog(.region(id)))) { try await maqs.install(.region(id)) }
        let file = try Fixtures.url("test/test-basemap.v1.pmtiles")
        await #expect(throws: MaqsError.storage(.invalidPackID(.base(id)))) {
            try await maqs.registerBundledBasePack(id: id, basemap: file)
        }
        // A record planted at the id's path is not read. `try?`, because the iOS Simulator cannot create
        // `base-Triveneto` beside `base-triveneto` (Foundation error 512, Xcode 27.2): for that id only the macOS run
        // plants a record.
        try FileManager.default.createDirectory(at: root.appending(path: "packs/base-triveneto"), withIntermediateDirectories: true)
        try? PackStore(root: root).write(PackRecord(id: .base(id), release: "planted", files: [:]))
        #expect(await maqs.installedPack(.base(id)) == nil)
        #expect(maqs.state.packs[.base(id)] == nil)
        #expect(maqs.state.packs[.region(id)] == nil)
        #expect(server.requests.count == 1)
    }

    @Test("install before any catalog is noCatalog; an unknown pack is notInCatalog")
    func installPreconditions() async throws {
        let maqs = try maqs()
        await #expect(throws: MaqsError.download(.noCatalog)) { try await maqs.install(test) }
        _ = try await maqs.refreshCatalog()
        await #expect(throws: MaqsError.download(.notInCatalog(.region("atlantis")))) { try await maqs.install(.region("atlantis")) }
        #expect(maqs.state.packs[.region("atlantis")] == nil)
    }

    @Test("a pack that offers none of the configured layers is notInCatalog and nothing is written")
    func noConfiguredLayer() async throws {
        let maqs = try maqs(layers: [.trails])
        _ = try await maqs.refreshCatalog()
        let base = PackID.base("triveneto")
        await #expect(throws: MaqsError.download(.notInCatalog(base))) { try await maqs.install(base) }
        #expect(!exists(tmp.url.appending(path: "packs/base-triveneto")))
        #expect(maqs.state.packs[base] == nil)
        #expect(server.requests.count == 1)
    }

    @Test("install ends installed with every file on disk, and the catalog and disk usage show the pack")
    func install() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        try await maqs.install(test)
        guard case .installed(let pack)? = maqs.state.packs[test] else {
            Issue.record("not installed: \(String(describing: maqs.state.packs[test]))")
            return
        }
        #expect(pack.files[.trails]?.count == 2)
        #expect(pack.files[.places]?.count == 2)
        #expect(pack.files.values.flatMap { $0 }.allSatisfy { exists($0.url) })
        #expect(await maqs.installedPack(test) == pack)
        #expect(maqs.state.catalog?.pack(test)?.status == .installed(release: "data-ci"))
        let usage = await maqs.diskUsage()
        #expect(usage.bytesByPack[test] == pack.bytes)
        #expect(usage.downloadsBytes == 0)
        #expect(usage.total == pack.bytes)
    }

    @Test("concurrent installs of one pack are one install")
    func concurrentInstalls() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        let before = server.requests.count
        async let first: Void = maqs.install(test)
        async let second: Void = maqs.install(test)
        _ = try await (first, second)
        #expect(server.requests.count - before == 4)
        #expect(await maqs.installedPack(test) != nil)
    }

    @Test("a second install of a running pack joins it: one download, the same outcome for both calls")
    func joinsRunningInstall() async throws {
        let maqs = try maqs(layers: [.trails])
        _ = try await maqs.refreshCatalog()
        let main = try manifest.testEntry(.trails)
        let gate = StubGate()
        defer { gate.release() }
        // A same-size body with other bytes: the install fails at the checksum, after the request.
        let reached = routeHeld(main, on: server, gate: gate)
        let first = Task { try await maqs.install(test) }
        await waitForRequests([reached])
        // What install(_:network:) waits for, registered while the answer is held, so it can only join the running install.
        let second = try #require(try await maqs.startInstall(test, network: .any))
        gate.release()
        let failure = MaqsError.download(.checksumMismatch(file: main.file))
        await #expect(throws: failure) { try await first.value }
        await #expect(throws: failure) { try await second.value }
        #expect(server.requests.filter { $0.url == main.url }.count == 1)
        #expect(maqs.state.packs[test] == .failed(failure))
    }

    @Test("a checksum failure leaves the pack failed with the typed error and nothing installed")
    func failedInstall() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        let main = try manifest.testEntry(.trails)
        server.route(main.url, body: Data(repeating: 0, count: Int(main.bytes)))
        await #expect(throws: MaqsError.download(.checksumMismatch(file: main.file))) { try await maqs.install(test) }
        #expect(maqs.state.packs[test] == .failed(.download(.checksumMismatch(file: main.file))))
        #expect(await maqs.installedPack(test) == nil)
    }

    @Test("cancelInstall returns the pack to notInstalled and the call throws cancelled")
    func cancel() async throws {
        let maqs = try maqs(layers: [.trails])
        _ = try await maqs.refreshCatalog()
        let gate = StubGate()
        defer { gate.release() }
        let reached = try manifest.testEntries(.trails).map { routeHeld($0, on: server, gate: gate) }
        let task = Task { try await maqs.install(test) }
        await waitForRequests(reached)
        await maqs.cancelInstall(test)
        await #expect(throws: MaqsError.download(.cancelled)) { try await task.value }
        #expect(maqs.state.packs[test] == .notInstalled)
        #expect(await maqs.installedPack(test) == nil)
    }

    @Test("cancelling an update leaves the installed pack installed")
    func cancelUpdate() async throws {
        let maqs = try maqs(layers: [.places])
        _ = try await maqs.refreshCatalog()
        try await maqs.install(test)
        let installed = try #require(await maqs.installedPack(test))
        let grown = try self.maqs(layers: [.places, .trails])
        _ = try await grown.refreshCatalog()
        let gate = StubGate()
        defer { gate.release() }
        let reached = try manifest.testEntries(.trails).map { routeHeld($0, on: server, gate: gate) }
        let task = Task { try await grown.install(test) }
        await waitForRequests(reached)
        await grown.cancelInstall(test)
        await #expect(throws: MaqsError.download(.cancelled)) { try await task.value }
        #expect(grown.state.packs[test] == .installed(installed))
    }

    @Test("an install called after cancelInstall, before the cancelled one has ended, starts afresh instead of joining it")
    func retryAfterCancel() async throws {
        let maqs = try maqs(layers: [.trails])
        _ = try await maqs.refreshCatalog()
        let gate = StubGate()
        defer { gate.release() }
        let entries = try manifest.testEntries(.trails)
        let reached = entries.map { routeHeld($0, on: server, gate: gate) }
        let first = Task { try await maqs.install(test) }
        await waitForRequests(reached)
        // New requests get the real files; the held ones stay held until they are cancelled.
        for entry in entries { server.route(entry.url, body: try fixture(entry)) }
        await maqs.cancelInstall(test)
        try await maqs.install(test)
        await #expect(throws: MaqsError.download(.cancelled)) { try await first.value }
        let pack = try #require(await maqs.installedPack(test))
        #expect(maqs.state.packs[test] == .installed(pack))
    }

    /// Starts an install of the `test` region whose requests are held until the test releases `gate`, waits until they
    /// reach the stub, and routes the real files for every later request, so an install that is not stopped installs
    /// the pack.
    func startHeldInstall(_ maqs: Maqs, gate: StubGate) async throws -> Task<Void, any Error> {
        let entries = try manifest.testEntries(.trails)
        let reached = entries.map { routeHeld($0, on: server, gate: gate) }
        let first = Task { try await maqs.install(test) }
        await waitForRequests(reached)
        for entry in entries { server.route(entry.url, body: try fixture(entry)) }
        return first
    }

    @Test("a retry cancelled while the cancelled install before it is still settling throws cancelled and fetches nothing")
    func cancelRetryWhileSettling() async throws {
        let maqs = try maqs(layers: [.trails])
        _ = try await maqs.refreshCatalog()
        let gate = StubGate()
        defer { gate.release() }
        let first = try await startHeldInstall(maqs, gate: gate)
        let requests = server.requests.count
        let pack = test
        let retry = try await retryWhileSettling(pack, on: maqs) { $0.cancelInstall(pack) }
        await #expect(throws: MaqsError.download(.cancelled)) { try await retry.value }
        await #expect(throws: MaqsError.download(.cancelled)) { try await first.value }
        #expect(server.requests.count == requests)
        #expect(await maqs.installedPack(test) == nil)
        #expect(maqs.state.packs[test] == .notInstalled)
    }

    @Test("remove after cancelInstall and a retry, while the cancelled install is settling, leaves nothing installed")
    func removeRetryWhileSettling() async throws {
        let maqs = try maqs(layers: [.trails])
        _ = try await maqs.refreshCatalog()
        let gate = StubGate()
        defer { gate.release() }
        let first = try await startHeldInstall(maqs, gate: gate)
        let retry = try await retryWhileSettling(test, on: maqs)
        try await maqs.remove(test)
        let directory = tmp.url.appending(path: "packs/region-test")
        #expect(!exists(directory))
        _ = try? await retry.value
        await #expect(throws: MaqsError.download(.cancelled)) { try await first.value }
        #expect(!exists(directory))
        #expect(await maqs.installedPack(test) == nil)
        #expect(maqs.state.packs[test] == .notInstalled)
    }

    @Test("remove during an install cancels it and leaves no pack.json and no pack files")
    func removeDuringInstall() async throws {
        let maqs = try maqs(layers: [.trails])
        _ = try await maqs.refreshCatalog()
        // The real files, held until the test ends, so the install is still running when remove is called.
        let gate = StubGate()
        defer { gate.release() }
        let reached = try manifest.testEntries(.trails).map { routeHeld($0, on: server, gate: gate, body: try fixture($0)) }
        let task = Task { try await maqs.install(test) }
        await waitForRequests(reached)
        try await maqs.remove(test)
        await #expect(throws: MaqsError.download(.cancelled)) { try await task.value }
        #expect(!exists(tmp.url.appending(path: "packs/region-test")))
        #expect(await maqs.installedPack(test) == nil)
        #expect(maqs.state.packs[test] == .notInstalled)
    }

    @Test("remove deletes the pack's downloads and their resume data, and keeps other files in downloads")
    func removeDeletesDownloads() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        let entry = try manifest.testEntry(.trails)
        let key = "\(entry.sha256)-\(entry.file)"
        let own = [downloads.appending(path: key), downloads.appending(path: key + ".resume")]
        let baseEntry = try #require(manifest.base[0].entries(for: .basemap)?.first)
        let other = downloads.appending(path: "\(baseEntry.sha256)-\(baseEntry.file)")
        for url in own + [other] { try Data(repeating: 1, count: 1_000).write(to: url) }
        let before = await maqs.diskUsage().downloadsBytes
        try await maqs.remove(test)
        for url in own { #expect(!exists(url)) }
        #expect(exists(other))
        #expect(await maqs.diskUsage().downloadsBytes == before - 2_000)
    }

    @Test("remove deletes the pack and updates state and catalog")
    func remove() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        try await maqs.install(test)
        try await maqs.remove(test)
        #expect(maqs.state.packs[test] == .notInstalled)
        #expect(await maqs.installedPack(test) == nil)
        #expect(maqs.state.catalog?.pack(test)?.status == .notInstalled)
        #expect(!exists(tmp.url.appending(path: "packs/region-test")))
    }

    @Test("a remove that cannot delete every file throws writeFailed, and the state shows the pack no longer installed")
    func removeFails() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        try await maqs.install(test)
        let directory = tmp.url.appending(path: "packs/region-test", directoryHint: .isDirectory)
        // A read-only layer directory refuses to give up its files' folders; pack.json, outside it, goes first.
        let trails = directory.appending(path: "trails").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: trails)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: trails) }
        await #expect(throws: MaqsError.storage(.writeFailed("region-test"))) { try await maqs.remove(test) }
        #expect(!exists(directory.appending(path: "pack.json")))
        #expect(exists(directory.appending(path: "trails")))
        #expect(maqs.state.packs[test] == .notInstalled)
        #expect(await maqs.installedPack(test) == nil)
        #expect(maqs.state.catalog?.pack(test)?.status == .notInstalled)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: trails)
        try await maqs.remove(test)
        #expect(!exists(directory))
    }

    @Test("a new instance over the same directory starts from the installed packs and the cached catalog")
    func persistence() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        try await maqs.install(test)
        let again = try self.maqs()
        #expect(again.state.catalog?.release == "data-ci")
        guard case .installed(let pack)? = again.state.packs[test] else {
            Issue.record("not restored")
            return
        }
        #expect(pack.files[.trails]?.count == 2)
        #expect(again.state.catalog?.pack(test)?.status == .installed(release: "data-ci"))
    }

    @Test("a restored pack.json whose layer lost a file reads that layer as missing, and install downloads it again")
    func missingFileReinstalls() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        try await maqs.install(test)
        let installed = try #require(await maqs.installedPack(test))
        let lost = try #require(installed.files[.trails]?.first { $0.role == nil })
        try FileManager.default.removeItem(at: lost.url)

        let again = try self.maqs()
        guard case .installed(let pack)? = again.state.packs[test] else {
            Issue.record("not restored: \(String(describing: again.state.packs[test]))")
            return
        }
        #expect(pack.files[.trails] == nil)
        #expect(pack.files[.places] == installed.files[.places])
        #expect(await again.installedPack(test) == pack)
        #expect(again.state.catalog?.pack(test)?.status == .partiallyInstalled(missing: [.trails]))
        #expect(await again.diskUsage().bytesByPack[test] == pack.bytes)

        let before = server.requests.count
        try await again.install(test)
        let trails = try manifest.testEntries(.trails)
        #expect(server.requests.dropFirst(before).compactMap(\.url).sorted { $0.absoluteString < $1.absoluteString }
            == trails.map(\.url).sorted { $0.absoluteString < $1.absoluteString })
        let repaired = try #require(await again.installedPack(test))
        #expect(repaired.files[.trails]?.count == 2)
        #expect(repaired.files.values.flatMap { $0 }.allSatisfy { exists($0.url) })
        #expect(again.state.catalog?.pack(test)?.status == .installed(release: "data-ci"))
    }

    @Test("a restored pack.json whose files are all gone reads as not installed")
    func allFilesGone() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        try await maqs.install(test)
        for layer in [Layer.trails, .places] {
            try FileManager.default.removeItem(at: tmp.url.appending(path: "packs/region-test/\(layer.rawValue)"))
        }
        #expect(exists(tmp.url.appending(path: "packs/region-test/pack.json")))

        let again = try self.maqs()
        #expect(again.state.packs[test] == nil)
        #expect(await again.installedPack(test) == nil)
        #expect(again.state.catalog?.pack(test)?.status == .notInstalled)
        #expect(await again.diskUsage().bytesByPack[test] == nil)
    }

    @Test("an unreadable pack.json reads as not installed, and install replaces it with a full install")
    func corruptRecordReinstalls() async throws {
        let directory = tmp.url.appending(path: "packs/region-test", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: directory.appending(path: "pack.json"))
        let dummy = directory.appending(path: "dummy.bin")
        try Data("x".utf8).write(to: dummy)

        let maqs = try maqs()
        #expect(maqs.state.packs[test] == nil)
        #expect(await maqs.installedPack(test) == nil)
        _ = try await maqs.refreshCatalog()
        #expect(maqs.state.catalog?.pack(test)?.status == .notInstalled)
        // The launch sweep keeps a pack whose record it cannot read.
        #expect(exists(dummy))

        let before = server.requests.count
        try await maqs.install(test)
        #expect(server.requests.count - before == 4)
        let record = try #require(try PackStore(root: tmp.url).record(for: test))
        #expect(Set(record.files.keys) == [.trails, .places])
        let pack = try #require(await maqs.installedPack(test))
        #expect(maqs.state.packs[test] == .installed(pack))
        #expect(!exists(dummy))
    }

    @Test("a pack.json in a format version this package does not read keeps its files, and install refuses without a request")
    func unknownRecordFormatKeepsPack() async throws {
        let directory = tmp.url.appending(path: "packs/region-test", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Readable in every field but its version: a newer package wrote it.
        let record = Data(#"{"files":{},"format_version":2,"id":{"region":{"_0":"test"}},"release":"data-ci"}"#.utf8)
        try record.write(to: directory.appending(path: "pack.json"))
        let file = directory.appending(path: "trails/newer.bin")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)

        let maqs = try maqs()
        // The launch sweep keeps the pack's files.
        #expect(exists(file))
        #expect(maqs.state.packs[test] == nil)
        _ = try await maqs.refreshCatalog()
        let before = server.requests.count
        // Installing in full would download every file again and replace the record with an older shape.
        await #expect(throws: MaqsError.storage(.corruptRecord(test))) { try await maqs.install(test) }
        #expect(server.requests.count == before)
        #expect(try Data(contentsOf: directory.appending(path: "pack.json")) == record)
        #expect(exists(file))
        #expect(maqs.state.packs[test] == nil)
        // The way out the error documents.
        try await maqs.remove(test)
        #expect(!exists(directory))
    }

    // MARK: Progress

    @Test("progress keeps the maximum, publishes at most every 256 KiB and every 100 ms, and always the final value")
    func progressThrottle() {
        let start = ContinuousClock.now
        var throttle = Maqs.ProgressThrottle()
        func accept(_ bytes: Int64, at milliseconds: Int) -> Int64? {
            throttle.accept(DownloadProgress(bytesReceived: bytes, totalBytes: 2_000_000),
                            at: start.advanced(by: .milliseconds(milliseconds)))?.bytesReceived
        }
        #expect(accept(100, at: 0) == nil)                    // under 256 KiB
        #expect(accept(300_000, at: 10) == 300_000)
        #expect(accept(700_000, at: 50) == nil)               // 400 KB more, but only 40 ms later
        #expect(accept(650_000, at: 200) == nil)              // enough bytes and time, but below the 700 KB seen
        #expect(accept(750_000, at: 300) == 750_000)
        #expect(accept(800_000, at: 500) == nil)              // 200 ms later, but only 50 KB more
        #expect(accept(1_900_000, at: 600) == 1_900_000)
        #expect(accept(2_000_000, at: 610) == 2_000_000)      // the final value: 10 ms and 100 KB after the last
        #expect(accept(2_000_000, at: 900) == nil)
        #expect(accept(1_500_000, at: 950) == nil)
    }

    // MARK: Online sources

    @Test("onlineTiles false hides the sources and refreshOnlineSources makes no request")
    func optOut() async throws {
        let maqs = try maqs(onlineTiles: false)
        #expect(await maqs.onlineSources == nil)
        #expect(try await maqs.refreshOnlineSources(policy: .always) == nil)
        #expect(server.requests.isEmpty)
        let online = try self.maqs(onlineTiles: true)
        #expect(await online.onlineSources?.basemap.first?.id == "versatiles-osm")
    }

    /// The bundled `sources.json` with `original` replaced by `replacement`.
    func bundledSources(replacing original: String, with replacement: String) throws -> Data {
        let text = String(decoding: try Data(contentsOf: SourcesClient.bundledURL), as: UTF8.self)
        try #require(text.contains(original))
        return Data(text.replacingOccurrences(of: original, with: replacement).utf8)
    }

    @Test("refreshOnlineSources fetches, caches and returns the sources, and onlineSources serves them")
    func refreshSources() async throws {
        let maqs = try maqs()
        let next = try bundledSources(replacing: "\"versatiles-osm\"", with: "\"versatiles-osm-next\"")
        server.route(maqs.configuration.sourcesURL, headers: ["ETag": "\"s1\""], body: next)
        let sources = try await maqs.refreshOnlineSources(policy: .always)
        #expect(sources?.basemap.first?.id == "versatiles-osm-next")
        #expect(await maqs.onlineSources == sources)
        let cached = try #require(StorageLayout(root: tmp.url).sources.read())
        #expect(cached.data == next)
        #expect(cached.meta.etag == "\"s1\"")
    }

    @Test("sources.json may name only the hosts of the configuration", arguments: [true, false])
    func tileHosts(_ listed: Bool) async throws {
        var configuration = try maqs().configuration
        if listed { configuration.tileHosts.insert("tiles.mine.example") }
        let maqs = try Maqs(configuration: configuration)
        server.route(configuration.sourcesURL, body: try bundledSources(replacing: "tiles.versatiles.org", with: "tiles.mine.example"))
        if listed {
            _ = try await maqs.refreshOnlineSources(policy: .always)
        } else {
            await #expect(throws: MaqsError.sources(.invalid("basemap.[0].tiles: host not allowed"))) {
                _ = try await maqs.refreshOnlineSources(policy: .always)
            }
        }
        let host = listed ? "tiles.mine.example" : "tiles.versatiles.org"
        #expect(await maqs.onlineSources?.terrain.first?.tiles == "https://\(host)/tiles/elevation/{z}/{x}/{y}")
    }

    @Test("a failed sources refresh is a typed error that leaves the catalog, lastRefreshError and the sources in use")
    func refreshSourcesFails() async throws {
        let maqs = try maqs()
        let catalog = try await maqs.refreshCatalog(policy: .always)
        server.route(Fixtures.manifestURL, status: 429, body: Data())
        await #expect(throws: MaqsError.manifest(.rateLimited)) { _ = try await maqs.refreshCatalog(policy: .always) }
        let url = maqs.configuration.sourcesURL

        server.route(url, status: 500, body: Data())
        await #expect(throws: MaqsError.sources(.network(statusCode: 500))) {
            _ = try await maqs.refreshOnlineSources(policy: .always)
        }
        #expect(maqs.state.lastRefreshError == .manifest(.rateLimited))
        #expect(maqs.state.catalog == catalog)
        #expect(await maqs.onlineSources?.basemap.first?.id == "versatiles-osm")

        server.route(url, body: try bundledSources(replacing: "\"max_zoom\": 14", with: "\"max_zoom\": 23"))
        await #expect(throws: MaqsError.sources(.invalid("basemap.[0].max_zoom: must be between 0 and max_zoom, at most 22"))) {
            _ = try await maqs.refreshOnlineSources(policy: .always)
        }
        #expect(StorageLayout(root: tmp.url).sources.read() == nil)
        #expect(maqs.state.lastRefreshError == .manifest(.rateLimited))
    }

    @Test("a cancelled sources refresh throws CancellationError")
    func refreshSourcesCancelled() async throws {
        let maqs = try maqs()
        server.route(maqs.configuration.sourcesURL) { _ in StubResponse(transportError: .cancelled) }
        await #expect(throws: CancellationError.self) { _ = try await maqs.refreshOnlineSources(policy: .always) }
        #expect(StorageLayout(root: tmp.url).sources.read() == nil)
    }

    @Test("a sources refresh called while another runs starts once it has ended, so the newest copy stays with its own etag")
    func overlappingSourcesRefreshes() async throws {
        let maqs = try maqs()
        let url = maqs.configuration.sourcesURL
        let older = try Data(contentsOf: SourcesClient.bundledURL)
        let newer = Data(String(decoding: older, as: UTF8.self)
            .replacingOccurrences(of: "\"versatiles-osm\"", with: "\"versatiles-osm-next\"").utf8)
        let gate = StubGate()
        defer { gate.release() }
        let (reached, signal) = AsyncStream<Void>.makeStream()
        server.route(url) { _ in
            signal.yield()
            return StubResponse(status: 200, headers: ["ETag": "\"older\""], body: older, gate: gate)
        }
        let first = Task { try await maqs.refreshOnlineSources(policy: .always) }
        await waitForRequests([reached])
        // `main` changes while the first answer is held.
        server.route(url, headers: ["ETag": "\"newer\""], body: newer)
        let second = Task { try await maqs.refreshOnlineSources(policy: .always) }
        gate.release()
        _ = try await first.value
        let sources = try await second.value
        let cached = try #require(StorageLayout(root: tmp.url).sources.read())
        #expect(cached.data == newer)
        #expect(cached.meta.etag == "\"newer\"")
        #expect(sources?.basemap.first?.id == "versatiles-osm-next")
        #expect(await maqs.onlineSources?.basemap.first?.id == "versatiles-osm-next")
        // The second asked only once the first had cached its answer.
        #expect(server.requests.map { $0.value(forHTTPHeaderField: "If-None-Match") } == [nil, "\"older\""])
    }

    @Test("the User-Agent on every request is the app string plus the package token")
    func userAgent() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog(policy: .always)
        try await maqs.install(test)
        #expect(!server.requests.isEmpty)
        #expect(server.requests.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent") == "Test/1 Maqs/\(MaqsVersion.string)" })
    }

    #if os(iOS)
    // MARK: Background downloads

    /// The handler is typed as UIKit types it, so this compiles only while an app delegate can pass its own on.
    @Test("the handler of another background session is left to the app")
    func anotherSessionsHandler() throws {
        let maqs = try maqs()
        var calls = 0
        let handler: () -> Void = { calls += 1 }
        maqs.handleEventsForBackgroundURLSession(identifier: "another", completionHandler: handler)
        #expect(calls == 0)
        handler()
        #expect(calls == 1)
    }
    #endif
}

/// Cancels the install of `pack`, calls `install` again and runs `then`, all in one turn of the actor: the cancelled
/// install needs the actor to end, so it is still settling throughout. Returns the new install.
private func retryWhileSettling(_ pack: PackID, on maqs: isolated Maqs,
                                then: @Sendable (isolated Maqs) async throws -> Void = { _ in }) async throws
    -> Task<Void, any Error> {
    maqs.cancelInstall(pack)
    let retry = try #require(try maqs.startInstall(pack, network: .any))
    try await then(maqs)
    return retry
}
