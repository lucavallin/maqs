import Foundation

/// The entry point of `MaqsCore`: region discovery, downloads, installed packs, and the online sources.
///
/// Create one instance per process with a ``MaqsConfiguration``, and never two with the same
/// ``MaqsConfiguration/backgroundSessionIdentifier``: the system allows one background session per identifier. With a
/// background session, downloads go on while the app is suspended or not running, but after a relaunch a pack is
/// installed only when the app calls ``install(_:network:)`` again for it; the package does not remember which packs
/// the user asked for. Read ``state`` from SwiftUI, call ``refreshCatalog(policy:)`` to learn what the latest data
/// release offers, and ``install(_:network:)`` to download a pack. `MaqsTerrain` and `MaqsData` open the files that
/// ``installedPack(_:)`` returns.
///
/// Installs run one at a time, in call order. A pack waiting for its turn shows ``PackState/queued``, so the app can
/// offer to cancel it.
public actor Maqs {
    /// The configuration this instance was created with.
    public nonisolated let configuration: MaqsConfiguration
    /// Observable state for SwiftUI.
    @MainActor public let state: MaqsState

    private let store: PackStore
    private let manifestClient: ManifestClient
    private let sourcesClient: SourcesClient
    /// Internal so tests can stand in for a task restored after a relaunch.
    nonisolated let downloadSession: DownloadSession
    private let installer: Installer
    /// The manifest behind the catalog, and when it was fetched.
    private var manifest: (manifest: Manifest, fetchedAt: Date)?
    /// The latest ``refreshCatalog(policy:)``. Each refresh waits for the one before it, so two never write the cached
    /// manifest and its ETag at once: interleaved, they could leave an older manifest beside a newer ETag, which every
    /// later fetch would confirm with a 304.
    private var catalogRefresh: Task<Catalog, any Error>?
    /// The latest ``refreshOnlineSources(policy:)``, chained the same way over the cached `sources.json`.
    private var sourcesRefresh: Task<OnlineSources, any Error>?
    /// Base packs the app registered from its own bundle in this process.
    private var bundled: [PackID: InstalledPack] = [:]
    /// The newest install of every pack that is queued, running, or waiting for a cancelled install of the pack to
    /// end. A second ``install(_:network:)`` of the pack joins it unless it is cancelled.
    private var installs: [PackID: RegisteredInstall] = [:]
    /// Installs in call order: the first one runs, the others wait for their turn.
    private var line: [QueuedInstall] = []
    private var nextTicket = 0
    /// How many ``removeAll()`` calls run. While one does, no install is registered.
    private var removals = 0

    private struct RegisteredInstall {
        /// Its ticket in the line, which also tells an ending install whether it is still the registered one.
        let ticket: Int
        let task: Task<Void, any Error>
    }

    private struct QueuedInstall {
        let ticket: Int
        /// Set while the install waits; resumed when it reaches the front of the line.
        var turn: CheckedContinuation<Void, any Error>?
    }

    private enum InstallEvent: Sendable {
        case progress(DownloadProgress)
        case verifying
    }

    /// Creates the storage root (excluded from backup), sweeps files no record names, and restores the installed
    /// packs and the catalog of the cached manifest. No request is made.
    ///
    /// - Throws: ``MaqsError/invalidConfiguration(_:)`` when ``MaqsConfiguration/userAgent`` is empty or only
    ///   whitespace, before anything is created; ``MaqsError/storage(_:)`` when the storage root cannot be created.
    @MainActor public init(configuration: MaqsConfiguration) throws {
        // Free tile providers block generic agents, so a request without the app's name must never leave.
        guard !configuration.userAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MaqsError.invalidConfiguration("userAgent: must not be blank")
        }
        let store: PackStore
        do {
            store = try PackStore(root: configuration.storageDirectory ?? StorageLayout.defaultRoot())
        } catch let error as StorageError {
            throw MaqsError.storage(error)
        }
        let http = HTTPClient(session: URLSession(configuration: Self.copy(configuration.urlSessionConfiguration)),
                              userAgent: configuration.fullUserAgent)
        let manifestClient = ManifestClient(http: http, cache: store.layout.manifest, url: configuration.manifestURL,
                                            maxAge: configuration.catalogMaxAge, now: configuration.now)
        let downloadConfiguration: URLSessionConfiguration
        if let identifier = configuration.backgroundSessionIdentifier {
            downloadConfiguration = .background(withIdentifier: identifier)
            downloadConfiguration.sessionSendsLaunchEvents = true
            downloadConfiguration.isDiscretionary = false
        } else {
            downloadConfiguration = Self.copy(configuration.urlSessionConfiguration)
        }
        let downloadSession = DownloadSession(configuration: downloadConfiguration, userAgent: configuration.fullUserAgent,
                                              layout: store.layout)
        // The only all-packs sweep: nothing installs yet, so it cannot race an install.
        store.sweep()
        let installed = store.records().compactMapValues { store.installedPack(from: $0) }
        let cached = manifestClient.cached()
        let state = MaqsState()
        state.packs = installed.mapValues { .installed($0) }
        if let cached {
            state.catalog = CatalogBuilder.build(manifest: cached.manifest, fetchedAt: cached.fetchedAt,
                                                 layers: configuration.layers, installed: installed)
        }

        self.configuration = configuration
        self.store = store
        self.manifestClient = manifestClient
        sourcesClient = SourcesClient(http: http, cache: store.layout.sources, url: configuration.sourcesURL,
                                      bundled: SourcesClient.bundledURL, hosts: configuration.tileHosts,
                                      maxAge: configuration.catalogMaxAge, now: configuration.now)
        self.downloadSession = downloadSession
        installer = Installer(store: store, session: downloadSession)
        manifest = cached
        self.state = state
    }

    // MARK: Discovery

    /// Loads the latest manifest (per `policy`) and publishes its catalog in ``MaqsState/catalog``.
    ///
    /// After a successful refresh, and only while no install is queued or running, downloads that no entry of the
    /// manifest names are deleted with their resume data, and transfers of such files that were still running from
    /// before a relaunch are stopped.
    ///
    /// Refreshes run one at a time, in call order: a call made while another runs starts once that one has ended, so
    /// two answers never mix in the cache and the later call's answer is the one that stays.
    ///
    /// - Throws: ``MaqsError/manifest(_:)`` when the manifest cannot be fetched or is rejected, and
    ///   ``MaqsError/storage(_:)`` when it cannot be cached. The previous catalog stays, and the error is also set in
    ///   ``MaqsState/lastRefreshError``. A cancelled call throws `CancellationError` and changes nothing; it cancels
    ///   only its own refresh, and a call cancelled while it waits throws once the refresh before it has ended.
    @discardableResult
    public func refreshCatalog(policy: RefreshPolicy = .ifStale) async throws -> Catalog {
        let previous = catalogRefresh
        let refresh = Task {
            // Waits even when cancelled: a refresh that stopped waiting early would run beside the one before it.
            _ = await previous?.result
            try Task.checkCancellation()
            return try await self.runCatalogRefresh(policy: policy)
        }
        catalogRefresh = refresh
        return try await withTaskCancellationHandler { try await refresh.value } onCancel: { refresh.cancel() }
    }

    private func runCatalogRefresh(policy: RefreshPolicy) async throws -> Catalog {
        let loaded: (manifest: Manifest, fetchedAt: Date)
        do {
            loaded = try await manifestClient.load(policy: policy)
        } catch let error as CancellationError {
            throw error
        } catch {
            let failure = Self.typed(error, fallback: .manifest(.network(statusCode: nil)))
            await publish { $0.lastRefreshError = failure }
            throw failure
        }
        manifest = loaded
        await pruneDownloads(keeping: loaded.manifest)
        let catalog = catalog(from: loaded)
        await publish {
            $0.catalog = catalog
            $0.lastRefreshError = nil
        }
        return catalog
    }

    // MARK: Packs

    /// Downloads and installs `pack` over any network: ``install(_:network:)`` with ``DownloadNetwork/any``, which says
    /// how installs run and what they throw. A method of its own, so `Maqs` can conform to an app's own protocol that
    /// asks for `install(_:)`; a default value of `network` would not allow that.
    public func install(_ pack: PackID) async throws {
        try await install(pack, network: .any)
    }

    /// Downloads and installs every configured layer of `pack` that is missing or changed, then publishes
    /// ``PackState/installed(_:)`` and the updated catalog.
    ///
    /// Installs run one at a time, in call order; a pack waiting for its turn is ``PackState/queued``. A second call
    /// for a pack that is already queued or running joins that install: both return or throw together. A call after
    /// ``cancelInstall(_:)`` does not join the cancelled install: it starts a new one at once, which waits for the
    /// cancelled one to end before it takes its place in the line, and which ``cancelInstall(_:)`` and ``remove(_:)``
    /// reach meanwhile. Cancelling the calling task does not stop the install; call ``cancelInstall(_:)``. A pack
    /// registered with ``registerBundledBasePack(id:basemap:)`` is already installed: the call returns at once.
    ///
    /// After a relaunch, call this again for every pack the user had asked for that is not installed yet: nothing
    /// installs it otherwise. The call joins a transfer of the background session that is still running, or reuses a
    /// file it finished while the app was not running after a size and hash check, instead of downloading it again.
    ///
    /// `network` says which networks the files may be downloaded over: any, or only those the system does not call
    /// expensive (``DownloadNetwork/unmetered``). A call that joins an install keeps that install's choice; to change
    /// it, call ``cancelInstall(_:)`` and install again. A file that is only partly there when the choice changes is
    /// downloaded from its start; a complete one is used either way. The choice is not remembered: pass it again after
    /// a relaunch. A transfer still running from before may use any network until then: an unmetered call stops the
    /// pack's at once, also while the pack is queued, and the file starts over. A call for any network lets an
    /// unmetered one go on, and replaces it if it has not finished when the pack's turn comes. Both look only for the
    /// files the current catalog lists; one a newer catalog dropped is stopped by ``refreshCatalog(policy:)``.
    ///
    /// An unmetered install that waits for a network holds up every later one, also one for any network, because
    /// installs run one at a time. An app that does not want that keeps such a pack back until there is Wi-Fi, or
    /// cancels it.
    ///
    /// After an update the previous files of the changed layers are removed, so a URL from an earlier
    /// ``InstalledPack`` that was not opened yet may no longer exist: read ``installedPack(_:)`` again after this
    /// returns. A PMTiles archive that is already open stays readable until it is closed. A SQLite file that
    /// `MaqsData` has open does not: Apple's libsqlite3 fails reads on a file that was replaced or removed
    /// (`SQLITE_IOERR_VNODE`), so pass the new URLs to `setFiles(_:)` after every install, update or removal.
    ///
    /// - Throws: ``MaqsError/download(_:)``: `noCatalog` before any catalog is loaded; `notInCatalog` when the catalog
    ///   does not list the pack, the pack offers none of the configured layers, or its id is not valid (nothing is
    ///   written, the state is unchanged); `layerUnreadable`; a size, checksum or network failure (the pack becomes
    ///   ``PackState/failed(_:)``), the last also for a finished download that cannot be read yet, as under Complete
    ///   data protection while the phone is locked, which is kept for the next call (``remove(_:)`` deletes it, should
    ///   it never become readable); `cancelled` after
    ///   ``cancelInstall(_:)`` (the pack returns to installed if it was, else not installed), or while
    ///   ``removeAll()`` runs.
    ///   ``MaqsError/storage(_:)`` when a download cannot be written, as on a full disk, or the files cannot
    ///   be moved into place (the pack becomes ``PackState/failed(_:)``), or ``StorageError/corruptRecord(_:)``
    ///   when the pack's `pack.json` was written by a newer version of the package: nothing is downloaded, its files
    ///   stay, and ``remove(_:)`` deletes them. Whatever was installed before stays.
    public func install(_ pack: PackID, network: DownloadNetwork) async throws {
        try await startInstall(pack, network: network)?.value
    }

    /// The install ``install(_:network:)`` waits for: the pack's install to join, or a new one, registered before this
    /// returns; `nil` for a bundled pack. Synchronous, so no other call runs between the look at `installs` and the
    /// registration, and `installs[pack]` always names the newest install, the one ``cancelInstall(_:)`` and
    /// ``remove(_:)`` reach.
    func startInstall(_ pack: PackID, network: DownloadNetwork) throws -> Task<Void, any Error>? {
        // No manifest can list an invalid id, so this is the answer it would get anyway, before the id reaches a path.
        guard pack.isValid else { throw MaqsError.download(.notInCatalog(pack)) }
        // The app's own file is installed; there is nothing to download.
        if bundled[pack] != nil { return nil }
        guard removals == 0 else { throw MaqsError.download(.cancelled) }
        let current = installs[pack]?.task
        // A queued or running install is joined. A cancelled one is not: the new install waits for it to end.
        if let current, !current.isCancelled { return current }
        // Fails fast on a missing catalog, an unknown pack or an unreadable layer; planned again when its turn comes.
        _ = try makePlan(pack)
        let ticket = nextTicket
        nextTicket += 1
        // A place in the line in call order; after a cancelled install, once that one has ended.
        if current == nil { line.append(QueuedInstall(ticket: ticket)) }
        let task = Task { try await self.runInstall(pack, network: network, ticket: ticket, after: current) }
        installs[pack] = RegisteredInstall(ticket: ticket, task: task)
        return task
    }

    /// Cancels the install of `pack`, queued, running, or waiting for a cancelled one to end; its
    /// ``install(_:network:)`` throws `cancelled`. A transfer of the pack that was still running from before a relaunch
    /// is stopped as well, also when the install was still queued. Resume data is kept where the server allows it, so
    /// the next install continues where this one stopped. Does nothing when no install of `pack` is registered.
    public func cancelInstall(_ pack: PackID) {
        installs[pack]?.task.cancel()
    }

    /// Deletes a downloaded pack, or unregisters a bundled one without touching the app's file. An install of the
    /// pack that is queued, running or waiting for a cancelled one is cancelled first.
    ///
    /// For the files the current manifest lists for the pack in the configured layers, a transfer that was still
    /// running from before a relaunch is stopped, and partial and completed downloads are deleted with their resume
    /// data. ``refreshCatalog(policy:)`` does the same for files the manifest no longer lists.
    ///
    /// - Throws: ``MaqsError/storage(_:)``: ``StorageError/invalidPackID(_:)`` for an id that is not valid (nothing is
    ///   deleted); another storage error when the files cannot be deleted, and the state then shows what is left.
    public func remove(_ pack: PackID) async throws {
        guard pack.isValid else { throw MaqsError.storage(.invalidPackID(pack)) }
        // Before the loop, so nothing suspends between its end and the deletions below.
        let keys = unsharedDownloadKeys(of: pack)
        await downloadSession.stopRestoredTasks { key, _ in keys.contains(key) }
        // Wait for the cancelled install to stop, so it cannot write `pack.json` after the files are gone. The newest
        // install ends only after the one it waited for, and one registered meanwhile is cancelled on the next pass.
        while let running = installs[pack]?.task {
            running.cancel()
            _ = try? await running.value
        }
        deleteDownloads(of: pack)
        var failure: MaqsError?
        if bundled.removeValue(forKey: pack) == nil {
            do {
                try store.removePack(pack)
            } catch {
                failure = Self.typed(error, fallback: .storage(.writeFailed(pack.directoryName)))
            }
        }
        let settled = settledState(pack)
        let catalog = buildCatalog()
        await publish {
            $0.packs[pack] = settled
            $0.catalog = catalog
        }
        if let failure { throw failure }
    }

    /// Deletes every downloaded pack and everything in the downloads folder, for an app that lets its user erase all
    /// data. Unlike ``remove(_:)`` for each pack, it needs no manifest to name the files: it also deletes the partial
    /// downloads of an older release, and a pack whose record is unreadable or was written by a newer version of the
    /// package.
    ///
    /// Every install is cancelled first, running or queued: none starts, and an ``install(_:network:)`` called while
    /// this runs throws `cancelled`. Every transfer still running from before a relaunch is stopped, whatever its file.
    /// Once this has returned, nothing from before it writes a pack or a download any more, and a pack can be installed again.
    ///
    /// ``MaqsState/packs`` is then empty and the catalog lists every pack as not installed. That includes the bundled
    /// packs, whose files belong to the app and stay: call ``registerBundledBasePack(id:basemap:)`` again to go on
    /// using one. The cached manifest and `sources.json` stay; they say nothing about the user.
    ///
    /// - Throws: ``MaqsError/storage(_:)`` with ``StorageError/writeFailed(_:)`` when something cannot be deleted.
    ///   Everything else is deleted all the same, the state shows the packs that are left, and a second call tries the
    ///   rest again.
    public func removeAll() async throws {
        removals += 1
        defer { removals -= 1 }
        // All cancelled before any of them goes on, so a queued one does not start when the one before it ends. The
        // newest install of a pack ends only after the one it waited for, and no other is registered meanwhile.
        let running = installs.values.map(\.task)
        for task in running { task.cancel() }
        for task in running { _ = try? await task.value }
        // After the installs: a cancelled one keeps the resume data of its restored transfers, which is deleted below.
        await downloadSession.discardRestoredTasks()
        // Nothing suspends between the deletion and the new state.
        var failure: MaqsError?
        do {
            try store.removeEverything()
        } catch {
            failure = Self.typed(error, fallback: .storage(.writeFailed("packs")))
        }
        bundled = [:]
        let left = installedPacks().mapValues(PackState.installed)
        let catalog = buildCatalog()
        await publish {
            $0.packs = left
            $0.catalog = catalog
        }
        if let failure { throw failure }
        logger.info("removed every pack and download")
    }

    /// Registers a base pack the app ships in its own bundle (ADR 0007): it counts as installed, is never
    /// downloaded, and is never reported as having an update. The file is recorded as `layer_schema_version` 1 with
    /// no SHA-256. Not persisted: call it on every launch.
    ///
    /// - Throws: ``MaqsError/storage(_:)``: ``StorageError/invalidPackID(_:)`` when `id` is not lowercase kebab-case
    ///   of at most 64 characters, ``StorageError/fileNotFound(_:)`` when `url` is not a regular file.
    public func registerBundledBasePack(id: String, basemap url: URL) async throws {
        let pack = PackID.base(id)
        guard pack.isValid else { throw MaqsError.storage(.invalidPackID(pack)) }
        guard let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize
        else { throw MaqsError.storage(.fileNotFound(url.lastPathComponent)) }
        let file = InstalledFile(url: url, role: nil, schemaVersion: 1, sha256: nil, bytes: Int64(size), dataDate: nil)
        let installed = InstalledPack(id: pack, names: nil, bbox: nil, release: "bundled", files: [.basemap: [file]],
                                      bundled: true)
        bundled[pack] = installed
        let catalog = buildCatalog()
        await publish {
            $0.packs[pack] = .installed(installed)
            $0.catalog = catalog
        }
        logger.info("registered bundled base pack \(pack.directoryName, privacy: .private)")
    }

    /// The installed files of a pack, or `nil` when it is not installed, its record is unreadable, or its id is not
    /// valid.
    ///
    /// Only files on disk at the size their record gives are returned: a layer with a missing or wrong-size file, as a
    /// device restore can leave, is left out, and with no layer left the pack is not installed. ``install(_:network:)``
    /// downloads such a layer again.
    ///
    /// An update removes the files it replaces: read this again after ``install(_:network:)`` returns rather than
    /// keeping URLs from an earlier result that were not opened yet.
    public func installedPack(_ pack: PackID) -> InstalledPack? {
        guard pack.isValid else { return nil }
        if let bundled = bundled[pack] { return bundled }
        do {
            guard let record = try store.record(for: pack) else { return nil }
            return store.installedPack(from: record)
        } catch {
            logger.error("pack record unreadable: \(pack.directoryName, privacy: .private)")
            return nil
        }
    }

    /// Bytes on disk: installed files per downloaded pack, and pending downloads with their resume data.
    public func diskUsage() -> DiskUsage {
        let byPack = store.records().compactMapValues { store.installedPack(from: $0)?.bytes }
        let pending = (try? FileManager.default.contentsOfDirectory(at: store.layout.downloadsDirectory,
                                                                     includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let pendingBytes = pending.reduce(Int64(0)) { sum, url in
            sum + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return DiskUsage(bytesByPack: byPack, downloadsBytes: pendingBytes)
    }

    // MARK: Online sources

    /// The online providers: the cached `sources.json`, else the copy bundled with the package. `nil` when
    /// ``MaqsConfiguration/onlineTiles`` is `false`, or when no readable copy exists.
    public var onlineSources: OnlineSources? {
        configuration.onlineTiles ? sourcesClient.current() : nil
    }

    /// Refreshes `sources.json` from `main` (per `policy`) and returns the providers. Returns `nil` without any
    /// request when ``MaqsConfiguration/onlineTiles`` is `false`. Refreshes run one at a time, in call order, like
    /// those of ``refreshCatalog(policy:)``.
    ///
    /// - Throws: ``MaqsError/sources(_:)`` when the file cannot be fetched or is rejected, and ``MaqsError/storage(_:)``
    ///   when it cannot be cached; the last good copy stays in use. A cancelled call throws `CancellationError`; it
    ///   cancels only its own refresh, and a call cancelled while it waits throws once the refresh before it has ended.
    @discardableResult
    public func refreshOnlineSources(policy: RefreshPolicy = .ifStale) async throws -> OnlineSources? {
        guard configuration.onlineTiles else { return nil }
        let previous = sourcesRefresh
        let refresh = Task {
            // Waits even when cancelled, for the reason refreshCatalog(policy:) gives.
            _ = await previous?.result
            try Task.checkCancellation()
            return try await self.runSourcesRefresh(policy: policy)
        }
        sourcesRefresh = refresh
        return try await withTaskCancellationHandler { try await refresh.value } onCancel: { refresh.cancel() }
    }

    private func runSourcesRefresh(policy: RefreshPolicy) async throws -> OnlineSources {
        do {
            return try await sourcesClient.refresh(policy: policy)
        } catch let error as CancellationError {
            throw error
        } catch {
            throw Self.typed(error, fallback: .sources(.network(statusCode: nil)))
        }
    }

    #if os(iOS)
    /// Forward `application(_:handleEventsForBackgroundURLSession:completionHandler:)` here. When `identifier` is
    /// ``MaqsConfiguration/backgroundSessionIdentifier``, the handler runs on the main thread once the session has
    /// delivered every event; for any other identifier this does nothing and the app keeps the handler.
    ///
    /// The handler is taken as UIKit gives it to the app delegate, not `Sendable`, so an app passes it on as it is.
    @MainActor public func handleEventsForBackgroundURLSession(identifier: String,
                                                               completionHandler: @escaping () -> Void) {
        guard identifier == configuration.backgroundSessionIdentifier else { return }
        // The closure is of the main actor, so it can hold the handler, which never leaves that actor, and still go to
        // the session's own thread and back (SE-0434).
        downloadSession.setBackgroundCompletionHandler { completionHandler() }
    }
    #endif

    // MARK: Install queue

    /// One install, from its place in the line to its final state. Every state change of the pack happens here, in
    /// order, so the last thing published is the outcome. After `predecessor`, a cancelled install of the same pack,
    /// it takes its place in the line only once that one has ended, so their state changes never interleave.
    private func runInstall(_ pack: PackID, network: DownloadNetwork, ticket: Int,
                            after predecessor: Task<Void, any Error>?) async throws {
        defer {
            // A newer install registered after this one was cancelled stays registered.
            if installs[pack]?.ticket == ticket { installs[pack] = nil }
            leaveLine(ticket)
        }
        do {
            if let predecessor {
                _ = try? await predecessor.value
                try Task.checkCancellation()
                line.append(QueuedInstall(ticket: ticket))
            }
            if line.first?.ticket != ticket { await publish { $0.packs[pack] = .queued } }
            // Before the wait, which can be long: until its turn, nothing else stops a restored transfer of this pack
            // from going on over mobile data.
            await downloadSession.stopRestoredTasks(notAllowedBy: network, keys: downloadKeys(of: pack))
            try await waitForTurn(ticket)
            try Task.checkCancellation()
            // Registered as bundled while it waited: the app's own file is installed, there is nothing to download.
            if bundled[pack] != nil {
                let settled = settledState(pack)
                await publish { $0.packs[pack] = settled }
                return
            }
            // Planned again: a refresh may have replaced the manifest while this install waited.
            let plan = try makePlan(pack)
            await publish { $0.packs[pack] = .downloading(DownloadProgress(bytesReceived: 0, totalBytes: plan.totalBytes)) }
            try await download(plan, for: pack, network: network)
            let installed = bundled[pack] ?? store.installedPack(from: plan.record)
            let catalog = buildCatalog()
            await publish {
                $0.packs[pack] = installed.map(PackState.installed) ?? .notInstalled
                $0.catalog = catalog
            }
        } catch {
            let failure = error is CancellationError
                ? MaqsError.download(.cancelled)
                : Self.typed(error, fallback: .download(.network(statusCode: nil)))
            let cancelled = failure == .download(.cancelled)
            let settled = cancelled ? settledState(pack) : .failed(failure)
            await publish { $0.packs[pack] = settled }
            if cancelled {
                // A queued install has not joined them yet. Awaited, so a new install of the pack, which waits for this
                // one, finds their resume data.
                let keys = unsharedDownloadKeys(of: pack)
                await downloadSession.stopRestoredTasks(keepingResumeData: true) { key, _ in keys.contains(key) }
                logger.info("install of \(pack.directoryName, privacy: .private) cancelled")
            } else {
                logger.error("install of \(pack.directoryName, privacy: .private) failed: \(failure.caseDescription, privacy: .public)")
            }
            throw failure
        }
    }

    /// Runs `plan`, applying its progress to the state on the main actor. Returns once every event has been applied,
    /// so nothing from this install reaches the state after its outcome.
    private func download(_ plan: Installer.Plan, for pack: PackID, network: DownloadNetwork) async throws {
        // Progress is cumulative and `verifying` comes last, so when the main actor falls behind only the newest
        // events matter.
        let (events, sink) = AsyncStream.makeStream(of: InstallEvent.self, bufferingPolicy: .bufferingNewest(64))
        let state = state
        let applier = Task { @MainActor in
            var throttle = ProgressThrottle()
            for await event in events {
                // A pack that is no longer downloading (removed, or already verifying) keeps its state.
                guard case .downloading? = state.packs[pack] else { continue }
                switch event {
                case .progress(let progress):
                    if let accepted = throttle.accept(progress, at: .now) { state.packs[pack] = .downloading(accepted) }
                case .verifying:
                    state.packs[pack] = .verifying
                }
            }
        }
        do {
            try await installer.run(plan, network: network, progress: { sink.yield(.progress($0)) },
                                    onVerifying: { sink.yield(.verifying) })
        } catch {
            sink.finish()
            await applier.value
            throw error
        }
        sink.finish()
        await applier.value
    }

    /// Returns when `ticket` is at the front of the line. A cancelled waiter leaves the line at once and throws
    /// `CancellationError`; one whose turn has already come checks for cancellation itself.
    private func waitForTurn(_ ticket: Int) async throws {
        guard line.first?.ticket != ticket else { return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (turn: CheckedContinuation<Void, any Error>) in
                guard let index = line.firstIndex(where: { $0.ticket == ticket }) else {
                    turn.resume(throwing: CancellationError())
                    return
                }
                if index == 0 { turn.resume() } else { line[index].turn = turn }
            }
        } onCancel: {
            // `onCancel` is synchronous and nonisolated (it runs on the thread that cancels), so a task is the only way
            // back onto the actor; it needs no owner, because it only takes the waiter out of `line`. The order is
            // safe: when the task was cancelled before the wait, this hop queues behind the continuation body above,
            // which runs on the actor without suspending, so `cancelWaiting` finds the parked `turn`. A waiter that
            // reached the front first is left to the caller's `Task.checkCancellation()`.
            Task { await self.cancelWaiting(ticket) }
        }
    }

    private func cancelWaiting(_ ticket: Int) {
        guard let index = line.firstIndex(where: { $0.ticket == ticket }), index > 0, let turn = line[index].turn else { return }
        line.remove(at: index)
        turn.resume(throwing: CancellationError())
    }

    /// Takes `ticket` out of the line; when it was at the front, the next install's turn begins.
    private func leaveLine(_ ticket: Int) {
        guard let index = line.firstIndex(where: { $0.ticket == ticket }) else { return }
        line.remove(at: index)
        guard index == 0, let next = line.first?.turn else { return }
        line[0].turn = nil
        next.resume()
    }

    // MARK: Helpers

    /// The plan for `pack` against the current manifest and record. Throws before anything is written.
    private func makePlan(_ pack: PackID) throws -> Installer.Plan {
        guard let manifest else { throw MaqsError.download(.noCatalog) }
        guard let selections = CatalogBuilder.selections(manifest: manifest.manifest, pack: pack, layers: configuration.layers),
              !selections.isEmpty
        else { throw MaqsError.download(.notInCatalog(pack)) }
        let existing: PackRecord?
        do {
            // The layers whose files are on disk, as readers see them, so a layer that lost a file is downloaded again.
            existing = try store.record(for: pack).map(store.presentLayers(of:))
        } catch let error as UnsupportedFormatVersion {
            // A newer package wrote it. A full install would download every file again beside the ones it names and
            // replace it with an older shape, so its files stay, as the sweep keeps them (ADR 0029).
            logger.error("pack record in format version \(error.version, privacy: .public), not installing: \(pack.directoryName, privacy: .private)")
            throw MaqsError.storage(.corruptRecord(pack))
        } catch {
            // An unreadable record means a full install, which replaces it.
            logger.error("pack record unreadable, installing in full: \(pack.directoryName, privacy: .private)")
            existing = nil
        }
        do {
            return try Installer.plan(id: pack, release: manifest.manifest.release,
                                      region: manifest.manifest.regions.first { PackID.region($0.id) == pack },
                                      selections: selections, existing: existing)
        } catch {
            throw Self.typed(error, fallback: .download(.notInCatalog(pack)))
        }
    }

    /// Stops the transfers left from before a relaunch whose file no entry of `manifest` names, which no install would
    /// ever join, then deletes every such file in the downloads folder, resume data included. In that order, so a
    /// transfer that finishes meanwhile leaves nothing. Keys are `<sha256>-<file>`, so a file is kept when its name
    /// starts with a listed SHA-256 and a hyphen. Skipped while an install is queued or running: its plan can come from
    /// the previous manifest. One registered while the transfers are being stopped plans from `manifest`, so it wants
    /// none of these files.
    private func pruneDownloads(keeping manifest: Manifest) async {
        guard installs.isEmpty else { return }
        let layers = manifest.regions.map(\.layers) + manifest.base.map(\.layers)
        let listed = Set(layers.flatMap { $0.values.joined() }.map(\.sha256))
        let isListed: @Sendable (String) -> Bool = { name in
            let digest = name.prefix { $0 != "-" }
            return digest.count < name.count && listed.contains(String(digest))
        }
        await downloadSession.stopRestoredTasks { key, _ in !isListed(key) }
        deleteDownloads { !isListed($0) }
    }

    /// Deletes the files in the downloads folder whose names `isStale` picks.
    private func deleteDownloads(where isStale: (String) -> Bool) {
        let fileManager = FileManager.default
        let contents: [URL]
        do {
            contents = try fileManager.contentsOfDirectory(at: store.layout.downloadsDirectory, includingPropertiesForKeys: nil)
        } catch {
            logger.error("downloads folder unreadable")
            return
        }
        var deleted = 0
        for url in contents {
            let name = url.lastPathComponent
            guard isStale(name) else { continue }
            do {
                try fileManager.removeItem(at: url)
                deleted += 1
            } catch {
                logger.error("could not delete the stale download \(name, privacy: .private)")
            }
        }
        if deleted > 0 { logger.info("deleted \(deleted, privacy: .public) stale downloads") }
    }

    /// Deletes the downloads, and their resume data, of ``unsharedDownloadKeys(of:)``. A file that is not there is no
    /// error; one that cannot be deleted is logged and left for the next refresh's pruning.
    private func deleteDownloads(of pack: PackID) {
        let fileManager = FileManager.default
        for key in unsharedDownloadKeys(of: pack) {
            for url in [store.layout.downloadURL(fileName: key)] + store.layout.resumeDataURLs(fileName: key)
            where fileManager.fileExists(atPath: url.path(percentEncoded: false)) {
                do {
                    try fileManager.removeItem(at: url)
                } catch {
                    logger.error("could not delete the download \(url.lastPathComponent, privacy: .private)")
                }
            }
        }
    }

    /// The download keys of `pack`, except those a queued or running install of another pack still plans to use.
    private func unsharedDownloadKeys(of pack: PackID) -> Set<String> {
        let inUse = installs.keys.filter { $0 != pack }.reduce(into: Set<String>()) { $0.formUnion(downloadKeys(of: $1)) }
        return downloadKeys(of: pack).subtracting(inUse)
    }

    /// The download keys (`<sha256>-<file>`, as the installer names them) of every file an install of `pack` would
    /// fetch under the current manifest; empty without a manifest.
    private func downloadKeys(of pack: PackID) -> Set<String> {
        guard let manifest,
              let selections = CatalogBuilder.selections(manifest: manifest.manifest, pack: pack, layers: configuration.layers)
        else { return [] }
        var keys: Set<String> = []
        for (layer, selection) in selections {
            guard case .readable(_, let files) = selection else { continue }
            keys.formUnion(files.map { Installer.FileJob(layer: layer, entry: $0).key })
        }
        return keys
    }

    /// What a pack is when nothing runs for it: installed when a bundled file, or a record with a layer whose files are
    /// on disk, says so, else not installed.
    private func settledState(_ pack: PackID) -> PackState {
        installedPack(pack).map(PackState.installed) ?? .notInstalled
    }

    private func installedPacks() -> [PackID: InstalledPack] {
        var result = store.records().compactMapValues { store.installedPack(from: $0) }
        for (id, pack) in bundled { result[id] = pack }
        return result
    }

    private func catalog(from manifest: (manifest: Manifest, fetchedAt: Date)) -> Catalog {
        CatalogBuilder.build(manifest: manifest.manifest, fetchedAt: manifest.fetchedAt, layers: configuration.layers,
                             installed: installedPacks())
    }

    private func buildCatalog() -> Catalog? {
        manifest.map(catalog(from:))
    }

    private func publish(_ update: @MainActor @Sendable (MaqsState) -> Void) async {
        let state = state
        await MainActor.run { update(state) }
    }

    /// The ``MaqsError`` for an error thrown inside the package; `fallback` stands in for a type no callee documents.
    private static func typed(_ error: any Error, fallback: MaqsError) -> MaqsError {
        switch error {
        case let error as MaqsError: return error
        case let error as ManifestError: return .manifest(error)
        case let error as DownloadError: return .download(error)
        case let error as StorageError: return .storage(error)
        case let error as SourcesError: return .sources(error)
        default:
            logger.error("unexpected error type \(String(describing: type(of: error)), privacy: .public)")
            return fallback
        }
    }

    /// A configuration nothing else holds: `DownloadSession` mutates the one it is given.
    private static func copy(_ configuration: URLSessionConfiguration) -> URLSessionConfiguration {
        // `copy()` of a URLSessionConfiguration always returns one; the fallback exists only to satisfy the cast.
        configuration.copy() as? URLSessionConfiguration ?? .default
    }
}
