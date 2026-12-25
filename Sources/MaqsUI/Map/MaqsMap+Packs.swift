#if canImport(MapLibre)
import Foundation
import MaqsCore
internal import MaqsPMTiles
import Observation
import os

extension MaqsMap {
    // MARK: Packs

    /// Reads the packs and the catalog, and arms an observation that calls this again after their next change.
    func observePacks() {
        let state = maqs.state
        let (packs, catalog) = withObservationTracking {
            (state.packs, state.catalog)
        } onChange: { [weak self] in
            // A short hop, not kept: onChange runs inside the change's willSet, before the new value can be read, and
            // its closure is not isolated to the main actor, so the packs are read again, and the observation armed
            // again, on the main actor's next turn.
            Task { @MainActor [weak self] in self?.observePacks() }
        }
        updateOffer(catalog: catalog, packs: packs)
        let catalogChanged = catalog != catalogSeen
        catalogSeen = catalog
        let snapshot = packs.mapValues { state -> InstalledPack? in
            if case .installed(let pack) = state { return pack }
            return nil
        }
        if snapshot != packSnapshot {
            packSnapshot = snapshot
            readPacks(packs.keys.sorted { Self.describe($0) < Self.describe($1) })
        } else if catalogChanged && packsRead {
            refreshContent()
        }
        if catalogChanged { updateCredits() }
    }

    /// Reads every pack's installed files (a pack being updated keeps its old files until the update ends), the headers
    /// of archives not read before, and the online sources. A newer read supersedes this one: it cancels this read,
    /// which then skips the packs and archives it has not reached, and its result is never published.
    private func readPacks(_ ids: [PackID]) {
        readGeneration += 1
        let generation = readGeneration
        let maqs = maqs
        let known = archiveInfos
        readTask?.cancel()
        readTask = Task { [weak self] in
            let interval = signposter.beginInterval("pack read", id: signposter.makeSignpostID(), "\(ids.count) packs")
            let sources = await maqs.onlineSources
            var packs: [InstalledPack] = []
            for id in ids where !Task.isCancelled {
                if let pack = await maqs.installedPack(id) { packs.append(pack) }
            }
            let infos = await Self.readArchives(MapInputs.tileArchives(of: packs).filter { known[$0] == nil })
            signposter.endInterval("pack read", interval, "\(packs.count) installed, \(infos.count) archive headers read")
            guard let self, self.readGeneration == generation else { return }
            self.packsChanged(packs, sources: sources, infos: infos)
        }
    }

    private func packsChanged(_ packs: [InstalledPack], sources: OnlineSources?, infos: [URL: ArchiveInfo]) {
        let listed = Set(MapInputs.tileArchives(of: packs))
        archiveInfos = archiveInfos.merging(infos) { _, new in new }.filter { listed.contains($0.key) }
        let firstRead = !packsRead
        let rebuild = firstRead || sources != self.sources
        installedPacks = packs
        self.sources = sources
        packsRead = true
        refreshContent(rebuild: rebuild, logPacks: firstRead)
    }

    /// Works out the installed content from the last packs read and the current catalog, and rebuilds the style when
    /// it changed or `rebuild` asks for it. The pack ids are logged when the content changed, and on the first read
    /// (`logPacks`) even when nothing is installed.
    private func refreshContent(rebuild: Bool = false, logPacks: Bool = false) {
        let content = MapInputs.content(packs: installedPacks, layers: maqs.configuration.layers,
                                        catalog: maqs.state.catalog, archives: archiveInfos)
        guard rebuild || content != self.content else { return }
        if content != self.content || logPacks {
            let ids = installedPacks.map { Self.describe($0.id) }.joined(separator: ", ")
            logger.info("map packs: \(self.installedPacks.count, privacy: .public) installed, \(ids, privacy: .private)")
        }
        self.content = content
        if routingTable != content.table { routingTable = content.table }
        rebuildStyles()
    }

    /// The header of each archive, read off the main actor. An archive that cannot be opened is logged and left out:
    /// its region then answers that layer empty. A cancelled read stops before the next archive.
    @concurrent private nonisolated static func readArchives(_ urls: [URL]) async -> [URL: ArchiveInfo] {
        var infos: [URL: ArchiveInfo] = [:]
        for url in urls where !Task.isCancelled {
            do {
                let header = try PMTilesArchive(url: url).header
                infos[url] = ArchiveInfo(
                    minZoom: header.minZoom, maxZoom: header.maxZoom,
                    bounds: BoundingBox(minLon: header.bounds.west, minLat: header.bounds.south,
                                        maxLon: header.bounds.east, maxLat: header.bounds.north))
            } catch {
                logger.error("map archive \(url.lastPathComponent, privacy: .private) cannot be read (\(String(describing: error), privacy: .public)): its tiles are answered empty")
            }
        }
        return infos
    }

    func updateOffer(catalog: Catalog?, packs: [PackID: PackState]) {
        let offer = RegionOffer.region(at: camera.center, catalog: catalog, packs: packs)
        if offer != uninstalledRegion { uninstalledRegion = offer }
    }

    // MARK: Helpers

    private static func describe(_ pack: PackID) -> String {
        switch pack {
        case .region(let id): id
        case .base(let id): "base \(id)"
        }
    }
}
#endif
