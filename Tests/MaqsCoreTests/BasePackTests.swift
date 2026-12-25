import Foundation
import Synchronization
import Testing
@testable import MaqsCore
import MaqsTestSupport

@MainActor
@Suite(.timeLimit(.minutes(1))) struct BasePackTests {
    let server = StubServer()
    let tmp: TemporaryDirectory
    let manifest: Manifest
    let base = PackID.base("triveneto")
    let region = PackID.region("test")

    init() throws {
        tmp = try TemporaryDirectory()
        // The real base pack is not committed: point its manifest entry at the test basemap's bytes.
        let digest = try Fixtures.digest("test/test-basemap.v1.pmtiles")
        let data = try mutatingEntry("basemap", in: "base") { entry in
            entry["sha256"] = digest.sha256
            entry["bytes"] = digest.bytes
        }
        try Fixtures.serveRelease(on: server, manifest: data)
        manifest = try Manifest.decode(data, manifestHost: "github.com")
    }

    func maqs() throws -> Maqs {
        var configuration = MaqsConfiguration(layers: [.basemap], userAgent: "Test/1")
        configuration.storageDirectory = tmp.url
        configuration.urlSessionConfiguration = server.configuration
        return try Maqs(configuration: configuration)
    }

    @Test("a base pack downloads like a region")
    func download() async throws {
        let maqs = try maqs()
        let catalog = try await maqs.refreshCatalog()
        #expect(catalog.basePacks.map(\.id) == [base])
        try await maqs.install(base)
        let pack = try #require(await maqs.installedPack(base))
        #expect(pack.files[.basemap]?.count == 1)
        #expect(pack.bundled == false)
        #expect(maqs.state.catalog?.pack(base)?.status == .installed(release: "data-ci"))
    }

    @Test("a bundled base pack is installed without a download and remove only unregisters it")
    func bundled() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        let file = try Fixtures.url("test/test-basemap.v1.pmtiles")
        try await maqs.registerBundledBasePack(id: "triveneto", basemap: file)
        let pack = try #require(await maqs.installedPack(base))
        #expect(pack.bundled && pack.release == "bundled")
        #expect(pack.files[.basemap]?.first?.url == file)
        #expect(pack.files[.basemap]?.first?.sha256 == nil)
        #expect(maqs.state.packs[base] == .installed(pack))
        #expect(maqs.state.catalog?.pack(base)?.status == .installed(release: "bundled"))
        #expect(await maqs.diskUsage().bytesByPack[base] == nil)
        #expect(!server.requests.contains { $0.url?.lastPathComponent.hasPrefix("base-") == true })
        try await maqs.remove(base)
        #expect(await maqs.installedPack(base) == nil)
        #expect(maqs.state.packs[base] == .notInstalled)
        #expect(maqs.state.catalog?.pack(base)?.status == .notInstalled)
        #expect(exists(file))
    }

    @Test("install of a pack registered as bundled returns at once: no request, no record, state unchanged")
    func installBundled() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        try await maqs.registerBundledBasePack(id: "triveneto", basemap: try Fixtures.url("test/test-basemap.v1.pmtiles"))
        let before = maqs.state.packs[base]
        try await maqs.install(base)
        #expect(!server.requests.contains { $0.url?.lastPathComponent.hasPrefix("base-") == true })
        #expect(!exists(tmp.url.appending(path: "packs/base-triveneto/pack.json")))
        #expect(maqs.state.packs[base] == before)
    }

    @Test("an install queued before a refresh uses the refreshed manifest's entries when its turn comes")
    func replansAtTurn() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        let regionEntry = try #require(manifest.regions[0].entries(for: .basemap)?.first)
        let oldBase = try #require(manifest.base[0].entries(for: .basemap)?.first)
        let gate = StubGate()
        defer { gate.release() }
        let (reached, signal) = AsyncStream<Void>.makeStream()
        server.route(regionEntry.url) { _ in
            signal.yield()
            return StubResponse(status: 200, body: Data(repeating: 0, count: Int(regionEntry.bytes)), gate: gate)
        }
        let first = Task { try await maqs.install(region) }
        var iterator = reached.makeAsyncIterator()
        _ = await iterator.next()
        let queued = Task { try await maqs.install(base) }
        try await waitUntil { maqs.state.packs[base] == .queued }

        // The next release renames the base file; the queued install must fetch the new one.
        let digest = try Fixtures.digest("test/test-basemap.v1.pmtiles")
        let newFile = "base-triveneto-next.v1.pmtiles"
        let next = try Fixtures.manifestJSON { object in
            object["release"] = "data-next"
            try editEntry(of: &object, "basemap", in: "base") { entry in
                entry["sha256"] = digest.sha256
                entry["bytes"] = digest.bytes
                entry["file"] = newFile
                entry["url"] = "https://github.com/lucavallin/maqs/releases/download/data-next/\(newFile)"
            }
        }
        try Fixtures.serveRelease(on: server, manifest: next, etag: "\"next\"")
        #expect(try await maqs.refreshCatalog(policy: .always).release == "data-next")
        await maqs.cancelInstall(region)
        await #expect(throws: MaqsError.download(.cancelled)) { try await first.value }
        try await queued.value

        let pack = try #require(await maqs.installedPack(base))
        #expect(pack.release == "data-next")
        #expect(pack.files[.basemap]?.first?.url.lastPathComponent == newFile)
        #expect(server.requests.contains { $0.url?.lastPathComponent == newFile })
        #expect(!server.requests.contains { $0.url == oldBase.url })
    }

    @Test("registering a missing file is a typed storage error")
    func missingFile() async throws {
        let maqs = try maqs()
        await #expect(throws: MaqsError.storage(.fileNotFound("nope.pmtiles"))) {
            try await maqs.registerBundledBasePack(id: "x", basemap: tmp.url.appending(path: "nope.pmtiles"))
        }
        #expect(await maqs.installedPack(.base("x")) == nil)
    }

    @Test("installs run one at a time: the second pack's download starts only after the first pack's install ends")
    func oneAtATime() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        let regionEntry = try #require(manifest.regions.first?.entries(for: .basemap)?.first)
        let baseEntry = try #require(manifest.base.first?.entries(for: .basemap)?.first)
        let body = try Data(contentsOf: try Fixtures.url("test/test-basemap.v1.pmtiles"))
        let regionRecord = tmp.url.appending(path: "packs/region-test/pack.json")
        let gate = StubGate()
        // Only a safety net: the test releases the gate itself, because awaiting the installs with it held never ends.
        defer { gate.release() }
        let events = Mutex<[String]>([])
        let (reached, signal) = AsyncStream<Void>.makeStream()
        server.route(regionEntry.url) { _ in
            signal.yield()
            return StubResponse(status: 200, body: body, gate: gate)
        }
        server.route(baseEntry.url) { _ in
            // An install ends by writing its pack.json, so a base download that did not wait for the region finds none.
            events.withLock { $0.append(exists(regionRecord) ? "base" : "base before the region's install ended") }
            return StubResponse(status: 200, body: body)
        }
        let first = Task { try await maqs.install(region) }
        await waitForRequests([reached])
        let second = Task { try await maqs.install(base) }
        try await waitUntil { maqs.state.packs[base] == .queued }
        #expect(!server.requests.contains { $0.url == baseEntry.url })
        events.withLock { $0.append("released") }
        gate.release()
        try await first.value
        try await second.value
        #expect(events.withLock { $0 } == ["released", "base"])
        #expect(await maqs.installedPack(region) != nil)
        #expect(await maqs.installedPack(base) != nil)
    }

    // MARK: Metered networks

    /// The `DownloadSession` key of the base pack's one file.
    func baseKey() throws -> String {
        Installer.FileJob(layer: .basemap, entry: try #require(manifest.base[0].entries(for: .basemap)?.first)).key
    }

    /// Waits until the finished download of `key` is in the downloads folder, looking again after each change to it.
    func waitForDownload(_ key: String) async throws {
        let layout = StorageLayout(root: tmp.url)
        let folder = open(layout.downloadsDirectory.path(percentEncoded: false), O_EVTONLY)
        try #require(folder >= 0)
        let (changes, signal) = AsyncStream<Void>.makeStream()
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: folder, eventMask: .write)
        // `@Sendable`, or the handlers belong to the main actor and trap on the source's queue.
        source.setEventHandler { @Sendable in signal.yield() }
        source.setCancelHandler { @Sendable in close(folder) }
        source.activate()
        defer { source.cancel() }
        var iterator = changes.makeAsyncIterator()
        while !exists(layout.downloadURL(fileName: key)) { try #require(await iterator.next() != nil) }
    }

    /// Starts a task for the base pack's one file that no install waits for, as after a relaunch.
    func startRestoredBase(_ maqs: Maqs, network: DownloadNetwork) throws -> URLSessionDownloadTask {
        let entry = try #require(manifest.base[0].entries(for: .basemap)?.first)
        var request = URLRequest(url: entry.url)
        request.allowsExpensiveNetworkAccess = network == .any
        let task = maqs.downloadSession.urlSession.downloadTask(with: request)
        task.taskDescription = try baseKey()
        task.resume()
        return task
    }

    /// Yields once `task` no longer runs.
    func ended(_ task: URLSessionTask) -> (stream: AsyncStream<Void>, observation: NSKeyValueObservation) {
        let (stream, signal) = AsyncStream<Void>.makeStream()
        return (stream, task.observe(\.state, options: [.initial]) { task, _ in
            if task.state != .running { signal.yield() }
        })
    }

    @Test("an unmetered install stops a restored transfer over any network while it is still queued behind another pack")
    func queuedUnmeteredStopsRestored() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        let regionEntry = try #require(manifest.regions[0].entries(for: .basemap)?.first)
        let baseEntry = try #require(manifest.base[0].entries(for: .basemap)?.first)
        let body = try Data(contentsOf: try Fixtures.url("test/test-basemap.v1.pmtiles"))
        let gate = StubGate()
        defer { gate.release() }
        let reached = [regionEntry, baseEntry].map { routeHeld($0, on: server, gate: gate, body: body) }
        let restored = try startRestoredBase(maqs, network: .any)
        let first = Task { try await maqs.install(region) }
        await waitForRequests(reached)
        let (ended, observation) = ended(restored)
        defer { observation.invalidate() }

        let second = Task { try await maqs.install(base, network: .unmetered) }
        await waitForRequests([ended])
        // Both answers are still held, so only a cancellation can have stopped it, and the base pack has not had its turn.
        #expect(restored.state != .running)
        #expect(maqs.state.packs[base] == .queued)
        #expect(server.requests.count { $0.url == baseEntry.url } == 1)

        gate.release()
        try await first.value
        try await second.value
        #expect(server.requests.filter { $0.url == baseEntry.url }.map(\.allowsExpensiveNetworkAccess) == [true, false])
        #expect(await maqs.installedPack(base) != nil)
    }

    @Test("a queued install over any network leaves a restored unmetered transfer running, and uses the file it finishes")
    func queuedAnyKeepsRestoredUnmetered() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        let regionEntry = try #require(manifest.regions[0].entries(for: .basemap)?.first)
        let baseEntry = try #require(manifest.base[0].entries(for: .basemap)?.first)
        let body = try Data(contentsOf: try Fixtures.url("test/test-basemap.v1.pmtiles"))
        let (regionGate, baseGate) = (StubGate(), StubGate())
        defer { regionGate.release(); baseGate.release() }
        let reached = [routeHeld(regionEntry, on: server, gate: regionGate, body: body),
                       routeHeld(baseEntry, on: server, gate: baseGate, body: body)]
        let restored = try startRestoredBase(maqs, network: .unmetered)
        let first = Task { try await maqs.install(region) }
        await waitForRequests(reached)
        let second = Task { try await maqs.install(base, network: .any) }
        try await waitUntil { maqs.state.packs[base] == .queued }
        #expect(restored.state == .running)
        baseGate.release()
        try await waitForDownload(try baseKey())
        #expect(maqs.state.packs[base] == .queued)

        regionGate.release()
        try await first.value
        try await second.value
        // One request: the file the restored transfer finished was used, over the networks it began with.
        #expect(server.requests.filter { $0.url == baseEntry.url }.map(\.allowsExpensiveNetworkAccess) == [false])
        #expect(await maqs.installedPack(base) != nil)
    }

    @Test("cancelling a queued install stops a restored transfer of the pack and leaves the running install alone",
          arguments: [DownloadNetwork.any, .unmetered])
    func cancelQueuedStopsRestored(network: DownloadNetwork) async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        let regionEntry = try #require(manifest.regions[0].entries(for: .basemap)?.first)
        let baseEntry = try #require(manifest.base[0].entries(for: .basemap)?.first)
        let body = try Data(contentsOf: try Fixtures.url("test/test-basemap.v1.pmtiles"))
        let gate = StubGate()
        defer { gate.release() }
        let reached = [regionEntry, baseEntry].map { routeHeld($0, on: server, gate: gate, body: body) }
        let restored = try startRestoredBase(maqs, network: network)
        let first = Task { try await maqs.install(region) }
        await waitForRequests(reached)
        let queued = Task { try await maqs.install(base, network: .any) }
        try await waitUntil { maqs.state.packs[base] == .queued }
        #expect(restored.state == .running)

        await maqs.cancelInstall(base)
        await #expect(throws: MaqsError.download(.cancelled)) { try await queued.value }
        // Its answer is still held, so only a cancellation can have stopped it.
        #expect(restored.state != .running)
        gate.release()
        try await first.value
        #expect(await maqs.installedPack(region) != nil)
        #expect(!exists(StorageLayout(root: tmp.url).downloadURL(fileName: try baseKey())))
    }

    @Test("remove stops a restored transfer of the pack that no install waits for, and leaves one of another pack running",
          arguments: [DownloadNetwork.any, .unmetered])
    func removeStopsRestored(network: DownloadNetwork) async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        let entry = try #require(manifest.base[0].entries(for: .basemap)?.first)
        let gate = StubGate()
        defer { gate.release() }
        let reached = routeHeld(entry, on: server, gate: gate)
        let restored = try startRestoredBase(maqs, network: network)
        await waitForRequests([reached])

        try await maqs.remove(region)
        #expect(restored.state == .running)
        try await maqs.remove(base)
        #expect(restored.state != .running)
        #expect(maqs.state.packs[base] == .notInstalled)
    }

    @Test("a queued install cancelled ends at once while the running one goes on; the next queued one runs after it")
    func cancelQueued() async throws {
        let maqs = try maqs()
        _ = try await maqs.refreshCatalog()
        let regionEntry = try #require(manifest.regions[0].entries(for: .basemap)?.first)
        let baseEntry = try #require(manifest.base[0].entries(for: .basemap)?.first)
        let gate = StubGate()
        defer { gate.release() }
        let (reached, signal) = AsyncStream<Void>.makeStream()
        server.route(regionEntry.url) { _ in
            signal.yield()
            return StubResponse(status: 200, body: Data(repeating: 0, count: Int(regionEntry.bytes)), gate: gate)
        }
        let isDownloading: @MainActor (PackID) -> Bool = { id in
            if case .downloading? = maqs.state.packs[id] { true } else { false }
        }
        let first = Task { try await maqs.install(region) }
        var iterator = reached.makeAsyncIterator()
        _ = await iterator.next()

        // Queued behind the running install: no request, and a cancel ends it without waiting for the first.
        let queued = Task { try await maqs.install(base) }
        try await waitUntil { maqs.state.packs[base] == .queued }
        await maqs.cancelInstall(base)
        await #expect(throws: MaqsError.download(.cancelled)) { try await queued.value }
        #expect(maqs.state.packs[base] == .notInstalled)
        #expect(isDownloading(region))
        #expect(!server.requests.contains { $0.url == baseEntry.url })

        // Queued again; it runs once the first install ends.
        let next = Task { try await maqs.install(base) }
        try await waitUntil { maqs.state.packs[base] == .queued }
        #expect(!server.requests.contains { $0.url == baseEntry.url })
        await maqs.cancelInstall(region)
        await #expect(throws: MaqsError.download(.cancelled)) { try await first.value }
        try await next.value
        #expect(await maqs.installedPack(base) != nil)
        #expect(await maqs.installedPack(region) == nil)
        #expect(maqs.state.packs[region] == .notInstalled)
    }
}
