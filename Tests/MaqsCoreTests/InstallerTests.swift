import Foundation
import Synchronization
import Testing
@testable import MaqsCore
import MaqsTestSupport

@Suite(.timeLimit(.minutes(1))) struct InstallerTests {
    let server = StubServer()
    let tmp: TemporaryDirectory
    let store: PackStore
    let installer: Installer
    let manifest: Manifest
    let id = PackID.region("test")

    init() throws {
        tmp = try TemporaryDirectory()
        store = try PackStore(root: tmp.url)
        let session = DownloadSession(configuration: server.configuration, userAgent: "T Maqs/0", layout: store.layout)
        installer = Installer(store: store, session: session)
        manifest = try Manifest.decode(try Fixtures.manifestData(), manifestHost: "github.com")
        try Fixtures.serveRelease(on: server)
    }

    struct Observed {
        let progress: [DownloadProgress]
        let verifying: Int
    }

    func plan(_ layers: Set<Layer>, manifest: Manifest? = nil, existing: PackRecord? = nil) throws -> Installer.Plan {
        let manifest = manifest ?? self.manifest
        let selections = try #require(CatalogBuilder.selections(manifest: manifest, pack: id, layers: layers))
        return try Installer.plan(id: id, release: manifest.release, region: manifest.regions.first { PackID.region($0.id) == id },
                                  selections: selections, existing: existing)
    }

    @discardableResult
    func run(_ plan: Installer.Plan, network: DownloadNetwork = .any) async throws -> Observed {
        let progress = Mutex<[DownloadProgress]>([])
        let verifying = Mutex(0)
        try await installer.run(plan, network: network, progress: { p in progress.withLock { $0.append(p) } }, onVerifying: {
            verifying.withLock { $0 += 1 }
        })
        return Observed(progress: progress.withLock { $0 }, verifying: verifying.withLock { $0 })
    }

    func key(_ entry: ManifestEntry) -> String { "\(entry.sha256)-\(entry.file)" }
    func downloadURL(_ entry: ManifestEntry) -> URL { store.layout.downloadURL(fileName: key(entry)) }
    func installedURL(_ layer: Layer, _ entry: ManifestEntry) -> URL {
        store.layout.fileURL(id, layer: layer, sha256: entry.sha256, fileName: entry.file)
    }

    /// Every file and directory under `directory`, as paths relative to it, sorted.
    func paths(under directory: URL) -> [String] {
        (FileManager.default.enumerator(atPath: directory.path(percentEncoded: false))?.allObjects as? [String] ?? []).sorted()
    }

    /// A first install that failed must leave no record and no pack directory.
    func expectNothingInstalled(sourceLocation: SourceLocation = #_sourceLocation) throws {
        #expect(try store.record(for: id) == nil, sourceLocation: sourceLocation)
        #expect(!exists(store.layout.packDirectory(id)), sourceLocation: sourceLocation)
    }

    // MARK: Install

    @Test("every file of the chosen entries is installed under its SHA-256, the record is written, downloads are cleared")
    func installs() async throws {
        let plan = try plan([.trails, .places])
        #expect(plan.jobs.count == 4)
        let observed = try await run(plan)
        for job in plan.jobs {
            #expect(try FileHash.sha256(of: installedURL(job.layer, job.entry)) == job.entry.sha256)
            #expect(!exists(downloadURL(job.entry)))
        }
        #expect(try store.record(for: id) == plan.record)
        #expect(Set(plan.record.files.keys) == [.trails, .places])
        #expect(observed.progress.last == DownloadProgress(bytesReceived: plan.totalBytes, totalBytes: plan.totalBytes))
        #expect(observed.verifying == 1)
    }

    @Test("files larger than one hash chunk install against the SHA-256 the pipeline computed")
    func installsMultiChunkFiles() async throws {
        let plan = try plan([.basemap, .terrain])
        // FileHash reads 1 MiB at a time; the test region's basemap and terrain span two and three chunks.
        #expect(plan.jobs.count == 2)
        #expect(plan.jobs.allSatisfy { $0.entry.bytes > 1 << 20 })
        try await run(plan)
        for job in plan.jobs {
            #expect(try FileHash.sha256(of: installedURL(job.layer, job.entry)) == job.entry.sha256)
        }
        #expect(try store.record(for: id) == plan.record)
    }

    @Test("boundaries are downloaded only once the app asks for them, and then alone")
    func boundariesOnlyWhenAsked() async throws {
        let boundaries = try manifest.testEntry(.boundaries)
        let without = try plan([.curvature])
        #expect(without.totalBytes == (try manifest.testEntry(.curvature).bytes))
        try await run(without)
        #expect(!server.requests.contains { $0.url == boundaries.url })
        #expect(try store.record(for: id).map { Set($0.files.keys) } == [.curvature])

        let with = try plan([.curvature, .boundaries], existing: without.record)
        #expect(with.jobs.map(\.entry) == [boundaries])
        try await run(with)
        #expect(try FileHash.sha256(of: installedURL(.boundaries, boundaries)) == boundaries.sha256)
        #expect(try store.record(for: id).map { Set($0.files.keys) } == [.curvature, .boundaries])
    }

    @Test("a release without boundaries installs the other layers of an app that asks for them")
    func releaseWithoutBoundaries() async throws {
        let older = try Manifest.decode(try manifestWithoutBoundaries(), manifestHost: "github.com")
        try await run(try plan([.curvature, .boundaries], manifest: older))
        #expect(try store.record(for: id).map { Set($0.files.keys) } == [.curvature])
    }

    @Test("at most two downloads run at once")
    func boundedConcurrency() async throws {
        let plan = try plan([.trails, .places])
        #expect(plan.jobs.count == 4)
        let gate = StubGate()
        // Only a safety net: the test releases the gate itself, because awaiting the install with it held never ends.
        defer { gate.release() }
        let held = try plan.jobs.prefix(2).map { routeHeld($0.entry, on: server, gate: gate, body: try fixture($0.entry)) }
        // For each later download, whether the gate holding the first two had been released when it reached the stub.
        let arrivals = Mutex<[Int: Bool]>([:])
        for (index, job) in plan.jobs.enumerated().dropFirst(2) {
            let body = try fixture(job.entry)
            server.route(job.entry.url) { _ in
                arrivals.withLock { $0[index] = gate.isReleased }
                return StubResponse(status: 200, body: body)
            }
        }
        let task = Task { try await run(plan) }
        await waitForRequests(held)
        // Both downloads are in flight and held: a third that does not wait for one of them reaches the stub now.
        #expect(arrivals.withLock { $0.isEmpty })
        gate.release()
        _ = try await task.value
        #expect(arrivals.withLock { $0 } == [2: true, 3: true])
    }

    // MARK: Metered networks

    @Test("an unmetered install asks for every file over unmetered networks only")
    func anUnmeteredInstallMarksEveryRequest() async throws {
        let plan = try plan([.trails, .places])
        try await run(plan, network: .unmetered)
        #expect(server.requests.count == plan.jobs.count)
        #expect(server.requests.allSatisfy { !$0.allowsExpensiveNetworkAccess })
    }

    @Test("a plain install lets every file use any network")
    func aPlainInstallMarksNone() async throws {
        let plan = try plan([.trails, .places])
        try await run(plan)
        #expect(server.requests.count == plan.jobs.count)
        #expect(server.requests.allSatisfy { $0.allowsExpensiveNetworkAccess })
    }

    @Test("a file an install over any network completed is reused by an unmetered one")
    func completedFileIsReusedOverAnotherNetwork() async throws {
        let entries = try manifest.testEntries(.trails)
        try FileManager.default.copyItem(at: try Fixtures.url("test/\(entries[0].file)"), to: downloadURL(entries[0]))
        try await run(try plan([.trails]), network: .unmetered)
        #expect(server.requests.map(\.url) == [entries[1].url])
        #expect(server.requests.map(\.allowsExpensiveNetworkAccess) == [false])
    }

    // MARK: Verification

    @Test("a checksum mismatch installs nothing and discards the download")
    func checksum() async throws {
        let bad = try manifest.testEntry(.trails)
        server.route(bad.url, body: Data(repeating: 0, count: Int(bad.bytes)))
        let plan = try plan([.trails])
        await #expect(throws: DownloadError.checksumMismatch(file: bad.file)) { try await run(plan) }
        try expectNothingInstalled()
        #expect(!exists(downloadURL(bad)))
    }

    @Test("a size mismatch is reported before the hash, installs nothing and discards the download")
    func size() async throws {
        let bad = try manifest.testEntry(.trails)
        server.route(bad.url, body: Data("tampered".utf8))
        let plan = try plan([.trails])
        await #expect(throws: DownloadError.sizeMismatch(file: bad.file)) { try await run(plan) }
        try expectNothingInstalled()
        #expect(!exists(downloadURL(bad)))
    }

    @Test("a file whose hash matches but whose size differs from the manifest is refused")
    func listedSize() async throws {
        let data = try mutatingEntry("places") { entry in
            entry["bytes"] = try #require(entry["bytes"] as? Int) + 1
        }
        let altered = try Manifest.decode(data, manifestHost: "github.com")
        let plan = try plan([.places], manifest: altered)
        let file = try #require(altered.testEntries(.places).first).file
        await #expect(throws: DownloadError.sizeMismatch(file: file)) { try await run(plan) }
        try expectNothingInstalled()
    }

    // MARK: Transfer failures

    @Test("a 404 is a network error with the status and cancels the other running download")
    func notFound() async throws {
        let gate = StubGate()
        defer { gate.release() }
        let held = try manifest.testEntry(.places)
        _ = routeHeld(held, on: server, gate: gate)
        server.route(try manifest.testEntry(.places, role: "overlay").url, status: 404, body: Data())
        await #expect(throws: DownloadError.network(statusCode: 404)) { try await run(try plan([.places])) }
        try expectNothingInstalled()
        // Not cancelled, the held download would finish when the gate opens and leave its file here.
        #expect(!exists(downloadURL(held)))
    }

    @Test("a transport failure is a network error without a status")
    func transport() async throws {
        server.route(try manifest.testEntry(.places, role: "overlay").url) { _ in
            StubResponse(transportError: .networkConnectionLost)
        }
        await #expect(throws: DownloadError.network(statusCode: nil)) { try await run(try plan([.places])) }
        try expectNothingInstalled()
    }

    @Test("a file the disk has no room for is a storage error that names it, and the installed pack stays")
    func diskFull() async throws {
        let installed = try plan([.trails])
        try await run(installed)
        let entry = try manifest.testEntry(.places)
        server.route(entry.url) { _ in StubResponse(transportError: .cannotWriteToFile) }
        await #expect(throws: StorageError.writeFailed(entry.file)) {
            try await run(try plan([.trails, .places], existing: installed.record))
        }
        #expect(try store.record(for: id) == installed.record)
        #expect(!exists(store.layout.layerDirectory(id, layer: .places)))
    }

    @Test("a finished download that cannot be moved into the downloads folder is a storage error, not a network one")
    func downloadsFolderRefusesTheFile() async throws {
        let main = try manifest.testEntry(.curvature)
        let folder = store.layout.downloadsDirectory.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        await #expect(throws: StorageError.writeFailed(main.file)) { try await run(try plan([.curvature])) }
        try expectNothingInstalled()
    }

    // MARK: Leftovers

    @Test("a corrupt leftover download of the right size is replaced")
    func corruptLeftover() async throws {
        let entry = try manifest.testEntry(.trails)
        try Data(repeating: 0, count: Int(entry.bytes)).write(to: downloadURL(entry))
        try await run(try plan([.trails]))
        #expect(try FileHash.sha256(of: installedURL(.trails, entry)) == entry.sha256)
        #expect(server.requests.contains { $0.url == entry.url })
    }

    @Test("a valid leftover download is reused without a request")
    func validLeftover() async throws {
        for entry in try manifest.testEntries(.trails) {
            try FileManager.default.copyItem(at: try Fixtures.url("test/\(entry.file)"), to: downloadURL(entry))
            server.route(entry.url, status: 500, body: Data())
        }
        try await run(try plan([.trails]))
        #expect(try store.record(for: id)?.files[.trails]?.count == 2)
        for entry in try manifest.testEntries(.trails) {
            #expect(try FileHash.sha256(of: installedURL(.trails, entry)) == entry.sha256)
        }
        #expect(!server.requests.contains { $0.url?.lastPathComponent.hasPrefix("test-trails") == true })
    }

    /// Makes a file unreadable, as Complete data protection does while the phone is locked: its size still reads.
    func setReadable(_ readable: Bool, _ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: readable ? 0o644 : 0o000], ofItemAtPath: url.path(percentEncoded: false))
    }

    @Test("a leftover download that cannot be read is kept and fails the install without a request; the next install reuses it")
    func unreadableLeftover() async throws {
        let entries = try manifest.testEntries(.trails)
        for entry in entries {
            try FileManager.default.copyItem(at: try Fixtures.url("test/\(entry.file)"), to: downloadURL(entry))
            server.route(entry.url, status: 500, body: Data())
        }
        let locked = downloadURL(entries[0])
        try setReadable(false, locked)
        defer { try? setReadable(true, locked) }
        await #expect(throws: DownloadError.network(statusCode: nil)) { try await run(try plan([.trails])) }
        #expect(exists(locked))
        #expect(!server.requests.contains { $0.url == entries[0].url })
        try expectNothingInstalled()

        try setReadable(true, locked)
        try await run(try plan([.trails]))
        #expect(try store.record(for: id)?.files[.trails]?.count == 2)
        #expect(server.requests.isEmpty)
    }

    @Test("a download that cannot be read when it is verified is kept and fails the install; the next install uses it")
    func unreadableDownload() async throws {
        let plan = try plan([.trails])
        let urls = plan.jobs.map { downloadURL($0.entry) }
        defer { for url in urls { try? setReadable(true, url) } }
        await #expect(throws: DownloadError.network(statusCode: nil)) {
            try await installer.run(plan, network: .any, progress: { _ in }, onVerifying: { for url in urls { try? setReadable(false, url) } })
        }
        for url in urls { #expect(exists(url)) }
        try expectNothingInstalled()

        let requests = server.requests.count
        for url in urls { try setReadable(true, url) }
        try await run(plan)
        #expect(try store.record(for: id) == plan.record)
        #expect(server.requests.count == requests)
    }

    // MARK: Updates

    @Test("an update downloads only the changed layer, puts it beside the old file, and sweeps the old file")
    func update() async throws {
        try await run(try plan([.places]))
        var existing = try #require(try store.record(for: id))
        let oldSHA = String(repeating: "0", count: 64)
        let name = try manifest.testEntry(.trails).file   // same file name, other bytes: the new file must not overwrite the old one
        existing.files[.trails] = [RecordFile(fileName: name, role: nil, schemaVersion: 1, sha256: oldSHA, bytes: 3,
                                              dataDate: Date(timeIntervalSince1970: 0))]
        try store.write(existing)
        let oldURL = store.layout.fileURL(id, layer: .trails, sha256: oldSHA, fileName: name)
        try FileManager.default.createDirectory(at: oldURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: oldURL)
        let requestsBefore = server.requests.count

        let plan = try plan([.trails, .places], existing: existing)
        #expect(plan.jobs.map(\.layer) == [.trails, .trails])
        try await run(plan)
        #expect(try store.record(for: id) == plan.record)
        #expect(!exists(oldURL))
        for job in plan.jobs {
            #expect(try FileHash.sha256(of: installedURL(job.layer, job.entry)) == job.entry.sha256)
        }
        #expect(server.requests.count - requestsBefore == 2)
    }

    @Test("an update whose second file fails its hash leaves the old record and files untouched and adds no directory")
    func updateFailsOnSecondFile() async throws {
        try await run(try plan([.places]))
        var existing = try #require(try store.record(for: id))
        let oldSHA = String(repeating: "0", count: 64)
        let name = try manifest.testEntry(.trails).file
        existing.files[.trails] = [RecordFile(fileName: name, role: nil, schemaVersion: 1, sha256: oldSHA, bytes: 3,
                                              dataDate: Date(timeIntervalSince1970: 0))]
        try store.write(existing)
        let oldURL = store.layout.fileURL(id, layer: .trails, sha256: oldSHA, fileName: name)
        try FileManager.default.createDirectory(at: oldURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: oldURL)
        let before = paths(under: store.layout.packDirectory(id))

        let main = try manifest.testEntry(.trails)
        let bad = try manifest.testEntry(.trails, role: "overlay")
        server.route(bad.url, body: Data(repeating: 0, count: Int(bad.bytes)))
        let plan = try plan([.trails, .places], existing: existing)
        #expect(plan.jobs.map(\.entry) == [main, bad])
        await #expect(throws: DownloadError.checksumMismatch(file: bad.file)) { try await run(plan) }
        #expect(try store.record(for: id) == existing)
        #expect(paths(under: store.layout.packDirectory(id)) == before)
        #expect(try String(contentsOf: oldURL, encoding: .utf8) == "old")
        for file in try #require(existing.files[.places]) {
            let url = store.layout.fileURL(id, layer: .places, sha256: file.sha256, fileName: file.fileName)
            #expect(try FileHash.sha256(of: url) == file.sha256)
        }
    }

    @Test("an update that keeps a layer unchanged leaves that layer's files in place and named by the record")
    func keepsUnchangedLayer() async throws {
        try await run(try plan([.places]))
        let installed = try #require(try store.record(for: id))
        let kept = try #require(installed.files[.places])
        let requestsBefore = server.requests.count

        let plan = try plan([.places, .trails], existing: installed)
        #expect(plan.jobs.allSatisfy { $0.layer == .trails })
        try await run(plan)
        #expect(try store.record(for: id)?.files[.places] == kept)
        for file in kept {
            let url = store.layout.fileURL(id, layer: .places, sha256: file.sha256, fileName: file.fileName)
            #expect(try FileHash.sha256(of: url) == file.sha256)
        }
        #expect(!server.requests.dropFirst(requestsBefore).contains { $0.url?.lastPathComponent.hasPrefix("test-places") == true })
    }

    // MARK: Storage failures

    /// Puts a directory where `entry`'s installed file goes, so moving the download there fails (`rename` gives EISDIR).
    func blockDestination(of entry: ManifestEntry, layer: Layer) throws {
        try FileManager.default.createDirectory(at: installedURL(layer, entry), withIntermediateDirectories: true)
    }

    @Test("an update whose second file cannot be moved into place keeps the old record and files and sweeps what it moved")
    func updateFailsToMove() async throws {
        try await run(try plan([.places]))
        var existing = try #require(try store.record(for: id))
        let oldSHA = String(repeating: "0", count: 64)
        let name = try manifest.testEntry(.trails).file
        existing.files[.trails] = [RecordFile(fileName: name, role: nil, schemaVersion: 1, sha256: oldSHA, bytes: 3,
                                              dataDate: Date(timeIntervalSince1970: 0))]
        try store.write(existing)
        let oldURL = store.layout.fileURL(id, layer: .trails, sha256: oldSHA, fileName: name)
        try FileManager.default.createDirectory(at: oldURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: oldURL)
        let before = paths(under: store.layout.packDirectory(id))

        let main = try manifest.testEntry(.trails)
        let blocked = try manifest.testEntry(.trails, role: "overlay")
        let plan = try plan([.trails, .places], existing: existing)
        #expect(plan.jobs.map(\.entry) == [main, blocked])
        try blockDestination(of: blocked, layer: .trails)
        await #expect(throws: StorageError.writeFailed(blocked.file)) { try await run(plan) }
        #expect(try store.record(for: id) == existing)
        #expect(try String(contentsOf: oldURL, encoding: .utf8) == "old")
        for file in try #require(existing.files[.places]) {
            let url = store.layout.fileURL(id, layer: .places, sha256: file.sha256, fileName: file.fileName)
            #expect(try FileHash.sha256(of: url) == file.sha256)
        }
        // The first file was moved before the failure; the sweep removed it, the planted directory and their parents.
        #expect(!exists(installedURL(.trails, main)))
        #expect(paths(under: store.layout.packDirectory(id)) == before)
    }

    @Test("a first install whose file cannot be moved into place leaves no record and no pack directory")
    func firstInstallFailsToMove() async throws {
        let plan = try plan([.trails])
        let blocked = try manifest.testEntry(.trails, role: "overlay")
        #expect(plan.jobs.last?.entry == blocked)
        try blockDestination(of: blocked, layer: .trails)
        await #expect(throws: StorageError.writeFailed(blocked.file)) { try await run(plan) }
        try expectNothingInstalled()
    }

    // MARK: Refusals and cancellation

    @Test("an unreadable layer refuses before any request")
    func unreadable() throws {
        let data = try Fixtures.manifestJSON { object in
            try editLayers(of: &object) { layers in
                layers["curvature"] = try #require(layers["curvature"]).map { var e = $0; e["layer_schema_version"] = 9; return e }
            }
        }
        let altered = try Manifest.decode(data, manifestHost: "github.com")
        #expect(throws: DownloadError.layerUnreadable(.curvature)) { _ = try plan([.curvature, .trails], manifest: altered) }
        #expect(server.requests.isEmpty)
    }

    @Test("cancelling the install cancels every running download and leaves no record, no pack file and no download")
    func cancel() async throws {
        let plan = try plan([.trails])
        let gate = StubGate()
        defer { gate.release() }
        let streams = plan.jobs.map { routeHeld($0.entry, on: server, gate: gate) }
        let task = Task { try await run(plan) }
        for stream in streams {
            var iterator = stream.makeAsyncIterator()
            _ = await iterator.next()
        }
        task.cancel()
        await #expect(throws: DownloadError.cancelled) { _ = try await task.value }
        try expectNothingInstalled()
        // Not cancelled, a download would finish when the gate opens and leave its file here.
        for job in plan.jobs { #expect(!exists(downloadURL(job.entry))) }
    }
}
