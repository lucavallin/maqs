import CoreLocation
import Foundation
import MaqsCore
import MaqsData
import MaqsTerrain
import MaqsUI
import Observation
import os
import SwiftUI

/// The demo's state: one `Maqs`, one map, the `MaqsData` and `MaqsTerrain` readers over the installed files, and the
/// sheet on screen.
@MainActor @Observable
final class DemoModel {
    /// Where the map opens: the box of `friuli-venezia-giulia` in `data-2026-10`, the region the README's walk installs.
    static let startArea = BoundingBox(minLon: 12.3214, minLat: 45.5809, maxLon: 13.9187, maxLat: 46.648)

    /// The overlays the map shows outside the sight line: every trail and every place of the installed regions.
    private static let overlays = MapOverlays(trails: true, places: nil)

    let maqs: Maqs
    let map: MaqsMap
    /// Draws the pictures to share, with the same packs and look as the map.
    private let snapshotter: MapSnapshotter
    /// Whether a picture to share is being drawn.
    private(set) var isDrawingPicture = false
    /// The synthetic recording the map can show.
    let growingTrack: GrowingTrack
    private let location: LocationPermission
    /// Trail search and records over the installed trails files.
    private let trails: Trails
    /// Places along a bearing and place records over the installed places files.
    private let places: Places
    /// The municipalities of the installed boundaries files.
    private let areas: Areas
    /// Whether an installed region has areas, so the map can fill them.
    private(set) var hasAreas = false
    /// The municipalities the map fills, or none.
    private(set) var areaFill: AreaFill?
    /// The reads of the municipalities to fill.
    private(set) var areaReads = AreaFill.Reads()
    /// Elevations from the installed terrain files and, elsewhere, online; `nil` until ``start()`` made it.
    private var terrain: Terrain?
    /// The sight line the map shows, with its profile and places; `nil` when none is shown.
    private(set) var sightLine: SightLine?
    /// Why the sight-line sheet shows no line: elevations are not ready yet, or the line could not be computed; `nil`
    /// while one is computed or shown.
    private(set) var sightLineProblem: String?
    /// The sheet on screen, if any.
    var sheet: DemoSheet?
    /// The last problem that is not a pack's own state, or what a tapped area is, for the banner and for the regions
    /// sheet that covers it.
    var message: String?
    @ObservationIgnored private var started = false
    /// The latest reload of the readers' files; the next one waits for it.
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    /// The record lookup of the latest tap on the map, cancelled by the next tap.
    @ObservationIgnored private var openTask: Task<Void, Never>?
    /// The installs started of each pack, so only the newest drops its pack from ``RequestedPacks``.
    @ObservationIgnored private var installs = RequestedPacks.Installs()
    /// The origin the map was last fitted around for the sight line; `nil` when no sight line is shown.
    @ObservationIgnored private var framedOrigin: CLLocationCoordinate2D?

    /// Whether `Terrain` exists yet, so the sight-line sheet asks again once ``start()`` has made it.
    var hasTerrain: Bool { terrain != nil }

    /// Makes the map over `maqs`, before any map view exists.
    init(maqs: Maqs) throws {
        self.maqs = maqs
        map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(accent: .orange))
        snapshotter = try MapSnapshotter(maqs: maqs, configuration: MapConfiguration(accent: .orange))
        growingTrack = GrowingTrack(map: map)
        location = LocationPermission(manager: CLLocationManager())
        trails = try Trails(files: [])
        places = try Places(files: [])
        areas = try Areas(files: [])
        map.overlays = Self.overlays
        map.onTap = { [weak self] tap in self?.handle(tap) }
    }

    // MARK: Start

    /// Makes `Terrain` from the cached or bundled `sources.json` and opens the readers over the installed files, then
    /// refreshes the online sources and the catalog, so the installed regions answer without waiting on the network,
    /// and last installs again the packs whose install had not ended when the app stopped. `Terrain` takes its online
    /// source only when it is made, so a refreshed `sources.json` reaches it at the next launch. A start cancelled
    /// during a refresh runs again with the next scene.
    func start() async {
        guard !started else { return }
        started = true
        // A cancelled start has made it already, and the package asks for one `Terrain` per app: each instance has its
        // own request limit and 429 cool-down.
        if terrain == nil { terrain = await makeTerrain() }
        await reloadFiles()
        do {
            try await maqs.refreshOnlineSources()
        } catch is CancellationError {
            started = false
            return
        } catch {
            // The cached or bundled copy stays in use.
            logger.error("sources.json not refreshed: \(error.localizedDescription, privacy: .private)")
        }
        await refreshCatalog(policy: .ifStale)
        if Task.isCancelled {
            started = false
            return
        }
        // The package does not remember the packs asked for (ADR 0033). Each install joins a download still running or
        // reuses a finished one after its size and hash check. After the refresh, so it plans against the newest
        // manifest: before it, an install would fetch the cached release's files and then offer an update.
        let requested = RequestedPacks.load()
        if !requested.isEmpty {
            logger.info("installing \(requested.count, privacy: .public) requested packs again")
        }
        for pack in requested { install(pack) }
    }

    /// `Terrain` with no archives yet, which ``reloadFiles()`` hands it, and the online source of the cached or bundled
    /// `sources.json`; `nil` when it cannot be made.
    private func makeTerrain() async -> Terrain? {
        var online: OnlineTerrainSource?
        do {
            online = try await maqs.onlineSources?.terrain.first.map { source in
                try OnlineTerrainSource(tiles: source.tiles, format: source.format, tileSize: source.tileSize ?? 512,
                                        minZoom: source.minZoom, maxZoom: source.maxZoom)
            }
        } catch {
            // The installed archives still give elevations; only the rest of the world has none.
            report("Online elevations are not available", error)
        }
        do {
            return try Terrain(configuration: TerrainConfiguration(archives: [], online: online, userAgent: Demo.userAgent))
        } catch {
            report("Elevations are not available", error)
            return nil
        }
    }

    /// Loads the catalog; a failure shows in the regions sheet through `MaqsState.lastRefreshError`. A cancelled
    /// refresh changes nothing and is no failure.
    func refreshCatalog(policy: RefreshPolicy) async {
        do {
            try await maqs.refreshCatalog(policy: policy)
        } catch is CancellationError {
            // The scene or the pull-to-refresh that asked has gone; the previous catalog stays.
            return
        } catch {
            logger.error("catalog not refreshed: \(error.localizedDescription, privacy: .private)")
        }
    }

    // MARK: Packs

    /// The packs downloading now, with their display names and progress, by name. `Maqs` runs one install at a time,
    /// so there is at most one; a pack waiting its turn is queued, not downloading.
    var downloads: [(id: PackID, name: String, fraction: Double)] {
        maqs.state.packs.compactMap { id, state in
            guard case .downloading(let progress) = state else { return nil }
            return (id, maqs.state.catalog?.pack(id)?.displayName ?? String(describing: id), progress.fraction)
        }
        .sorted { $0.name < $1.name }
    }

    /// Downloads `pack`, then hands the readers the new files. The pack's state shows the progress and the failure of
    /// a download that started; an install refused before it starts leaves the state as it was and shows in `message`.
    /// The pack stays in ``RequestedPacks`` until its newest install ends, so ``start()`` asks for it again after a
    /// relaunch.
    func install(_ pack: PackID) {
        RequestedPacks.add(pack)
        let number = installs.start(pack)
        // Not stored: the model lives as long as the app, and `cancelInstall` stops the transfer through `Maqs`.
        Task {
            do {
                try await maqs.install(pack)
            } catch MaqsError.download(.cancelled) {
                // The user cancelled it; what was installed before stays.
                logger.info("install of \(String(describing: pack), privacy: .private) cancelled")
            } catch {
                switch error {
                case MaqsError.download(.noCatalog), MaqsError.download(.notInCatalog), MaqsError.download(.layerUnreadable):
                    // `Maqs` throws these before it registers the install and leaves the pack's state as it was, so
                    // nothing else says why the tap did nothing. A pack the catalog dropped while it waited in line
                    // also fails its state; both then say so.
                    report("The region could not be downloaded", error)
                default:
                    logger.error("install of \(String(describing: pack), privacy: .private) ended: \(error.localizedDescription, privacy: .private)")
                }
            }
            // Installed, failed, refused or cancelled: none of them is asked for again at the next launch. If the user
            // tapped Download again meanwhile, the newer install drops the pack when it ends.
            if installs.isNewest(number, of: pack) { RequestedPacks.remove(pack) }
            await reloadFiles()
        }
    }

    /// Stops the download of `pack`; what was installed before stays.
    func cancelInstall(_ pack: PackID) {
        // A short hop into `Maqs`, which owns the transfer it cancels.
        Task { await maqs.cancelInstall(pack) }
    }

    /// Deletes `pack`, then hands the readers the files that are left. The pack leaves ``RequestedPacks`` first, so a
    /// relaunch never installs again what the user removed.
    func remove(_ pack: PackID) {
        RequestedPacks.remove(pack)
        // Not stored: the model lives as long as the app, and a removal runs to its end.
        Task {
            do {
                try await maqs.remove(pack)
            } catch {
                report("The region could not be removed", error)
            }
            await reloadFiles()
        }
    }

    /// Hands every reader the files of the installed packs. Called at start and after every install or removal,
    /// because SQLite cannot read a file that was replaced or deleted while open. Reloads run one after another, so a
    /// list of files read before a newer one never lands after it.
    private func reloadFiles() async {
        let previous = reloadTask
        let reload = Task {
            await previous?.value
            await openInstalledFiles()
        }
        reloadTask = reload
        await reload.value
    }

    private func openInstalledFiles() async {
        var trailFiles: [URL] = []
        var placeFiles: [URL] = []
        // Launched with `-boundaries <path>`, the demo also opens that file, for a region whose release has none yet.
        var areaFiles = UserDefaults.standard.string(forKey: "boundaries").map { [URL(filePath: $0)] } ?? []
        var archives: [URL] = []
        for id in maqs.state.packs.keys.sorted(by: { String(describing: $0) < String(describing: $1) }) {
            guard let pack = await maqs.installedPack(id) else { continue }
            // The SQLite files; trails and places also list their map overlay, with the role "overlay".
            trailFiles += (pack.files[.trails] ?? []).filter { $0.role == nil }.map(\.url)
            placeFiles += (pack.files[.places] ?? []).filter { $0.role == nil }.map(\.url)
            areaFiles += (pack.files[.boundaries] ?? []).map(\.url)
            archives += [Layer.terrain, .terrainHD].flatMap { pack.files[$0] ?? [] }.map(\.url)
        }
        // Each reader keeps its previous files when the new ones fail to open, so one failure leaves the others current.
        do {
            try await trails.setFiles(trailFiles)
        } catch {
            report("The trails files could not be opened", error)
        }
        do {
            try await places.setFiles(placeFiles)
        } catch {
            report("The places files could not be opened", error)
        }
        do {
            try await areas.setFiles(areaFiles)
            hasAreas = !areaFiles.isEmpty
        } catch {
            report("The boundaries files could not be opened", error)
        }
        // The regions may be others now; the button fills theirs.
        clearAreas()
        do {
            try await terrain?.setArchives(archives)
        } catch {
            report("The terrain files could not be opened", error)
        }
        logger.info("readers: \(trailFiles.count, privacy: .public) trails, \(placeFiles.count, privacy: .public) places, \(areaFiles.count, privacy: .public) boundaries, \(archives.count, privacy: .public) terrain files")
    }

    // MARK: Areas

    /// Fills every municipality of the installed regions by the length of its roads and shows them all, or takes the
    /// fill off the map.
    func toggleAreaFill() async {
        guard areaFill == nil else {
            clearAreas()
            return
        }
        guard let number = areaReads.start() else { return }
        do {
            let clock = ContinuousClock()
            let start = clock.now
            let fill = try await AreaFill.read(from: areas)
            let read = clock.now - start
            guard areaReads.end(number) else { return }
            areaFill = fill
            map.areas = fill.areas
            logger.info("areas: \(fill.areas.count, privacy: .public) read in \(read, privacy: .public), handed to the map in \(clock.now - start - read, privacy: .public)")
            if let bounds = fill.bounds { map.show(bounds) }
        } catch {
            // Files closed under a read that was given up are no problem to show.
            if areaReads.end(number) { report("The municipalities could not be read", error) }
        }
    }

    /// Takes the fill off the map, also the one a running read would put there.
    private func clearAreas() {
        areaReads.drop()
        areaFill = nil
        map.areas = []
    }

    // MARK: Pictures

    /// Draws what the middle of the map shows as a still picture and opens it in a sheet with a share button.
    func sharePicture(dark: Bool) async {
        guard !isDrawingPicture else { return }
        isDrawingPicture = true
        defer { isDrawingPicture = false }
        let request = SharePicture.request(camera: map.camera, areas: map.areas, lines: map.lines, tracks: map.tracks,
                                           markers: map.markers, accent: .orange, dark: dark)
        do {
            let snapshot = try await snapshotter.snapshot(request)
            logger.info("picture drawn, \(snapshot.isComplete ? "complete" : "with tiles missing", privacy: .public)")
            sheet = .picture(SharePicture(snapshot: snapshot))
        } catch {
            report("The picture could not be drawn", error)
        }
    }

    // MARK: Location

    /// The location button: asks for permission the first time, then shows the location and steps through
    /// following the position, following the heading, and not following.
    func locationButtonTapped() {
        switch location.status {
        case .notDetermined:
            location.request { [weak self] granted in
                if granted {
                    self?.showLocation()
                } else {
                    self?.message = Self.locationOff
                }
            }
        case .authorizedWhenInUse, .authorizedAlways:
            let button = locationButton
            guard button != .hidden else {
                showLocation()
                return
            }
            map.follow(button.next)
        default:
            message = Self.locationOff
        }
    }

    /// The location button's state, from the map's location and follow mode.
    var locationButton: LocationButton {
        LocationButton(userLocation: map.userLocation, followMode: map.followMode)
    }

    private static let locationOff = "Location is off for Maqs Demo. Allow it in Settings to see where you are."

    private func showLocation() {
        map.userLocation = .system
        map.follow(.position)
    }

    // MARK: Trails and places

    /// Trails matching `text`, nearest to the map's centre first; empty when nothing matches.
    ///
    /// - Throws: the reader's error, logged here and shown by the search sheet, which covers the banner.
    func searchTrails(_ text: String) async throws(QueryError) -> [TrailSummary] {
        do throws(QueryError) {
            return try await trails.search(text, near: map.camera.center, limit: 50)
        } catch {
            logger.error("trail search failed: \(error.localizedDescription, privacy: .private)")
            throw error
        }
    }

    /// Draws `trail` in the accent and shows all of it.
    func select(_ trail: TrailSummary) {
        map.selectedOverlayFeature = OverlayFeature(region: trail.region, featureID: trail.featureID)
        if let area = trail.area {
            // `show` fits the box edge to edge; a margin keeps the trail's ends off the edges of the view.
            let margin = 0.15
            let width = (area.maxLongitude - area.minLongitude) * margin
            let height = (area.maxLatitude - area.minLatitude) * margin
            map.show(BoundingBox(minLon: area.minLongitude - width, minLat: area.minLatitude - height,
                                 maxLon: area.maxLongitude + width, maxLat: area.maxLatitude + height))
        }
        sheet = nil
    }

    /// What a tap on the map does: in the sight line it selects a marker or a line; elsewhere it opens the record of
    /// the trail or place under it, or names the filled area there. A tap on nothing clears the selection.
    private func handle(_ tap: MapTap) {
        logger.info("tap: \(tap.hits.count, privacy: .public) hits")
        // The two readers are separate actors, so an earlier lookup could finish last: this tap replaces it.
        openTask?.cancel()
        if case .sightLine? = sheet {
            // Markers and lines lie above the overlays, so the first of them is the one the finger was on.
            switch tap.hits.first(where: { Self.overlayFeature($0) == nil }) {
            case .marker(let id)?: map.selectedMarkerID = id
            case .line(let id)?: map.activeLineID = id
            default:
                map.selectedMarkerID = nil
                map.activeLineID = nil
            }
            return
        }
        guard let feature = tap.hits.lazy.compactMap(Self.overlayFeature).first else {
            map.selectedOverlayFeature = nil
            if case .area(let id)? = tap.hits.last { message = areaFill?.descriptions[id] }
            return
        }
        openTask = Task { await open(feature) }
    }

    private static func overlayFeature(_ hit: MapHit) -> (feature: OverlayFeature, isTrail: Bool)? {
        switch hit {
        case .trail(let feature): (feature, true)
        case .place(let feature): (feature, false)
        // Anything else has no record to open, and neither has a kind of hit a later version adds.
        default: nil
        }
    }

    private func open(_ hit: (feature: OverlayFeature, isTrail: Bool)) async {
        do {
            let record: DemoSheet?
            if hit.isTrail {
                map.selectedOverlayFeature = hit.feature
                record = try await trails.trail(region: hit.feature.region, featureID: hit.feature.featureID).map(DemoSheet.trail)
            } else {
                record = try await places.place(region: hit.feature.region, featureID: hit.feature.featureID).map(DemoSheet.place)
            }
            // A newer tap cancelled this lookup; the record it opens is the one to show.
            guard !Task.isCancelled, let record else { return }
            sheet = record
        } catch {
            report("The record could not be read", error)
        }
    }

    // MARK: Sight line

    /// Computes the sight line from `origin` along `bearing` and draws it: the stretches in sight solid, those out of
    /// sight dashed, none where elevations are missing, and the places near the line as markers, muted unless they are
    /// in sight. When there is no line to draw, the previous one leaves the map and ``sightLineProblem`` says why, in
    /// the sheet that covers the map's banner. A new origin fits the map around it first, even before `Terrain`
    /// exists; a new bearing from the same origin leaves the camera where the user put it.
    func showSightLine(from origin: CLLocationCoordinate2D, bearing: Double) async {
        sightLineProblem = nil
        // `CLLocationCoordinate2D` is not `Equatable`, so latitude and longitude are compared.
        if framedOrigin?.latitude != origin.latitude || framedOrigin?.longitude != origin.longitude {
            framedOrigin = origin
            frameSightLine(around: origin)
        }
        guard let terrain else {
            // `start()` makes it first thing; the sheet asks again once it exists.
            failSightLine("Elevations are not available yet.")
            return
        }
        do {
            let line = try await SightLine.compute(from: origin, bearing: bearing, terrain: terrain, places: places)
            // A sheet closed while the line was computed has cleared the map; this result must not come back.
            try Task.checkCancellation()
            sightLine = line
            sightLineProblem = nil
            // The line and its places replace the overlays, whose grey trails would hide the line's solid stretches.
            map.overlays = MapOverlays(trails: false, places: [])
            map.selectedMarkerID = nil
            map.activeLineID = nil
            map.lines = line.mapLines
            map.markers = line.mapMarkers
            let seen = line.samples.filter { $0.seen == .inSight }.count
            let placesSeen = line.sights.filter { $0.seen == .inSight }.count
            let placesUnknown = line.sights.filter { $0.seen == .unknown }.count
            let missing = line.missing.map { String(describing: $0) } ?? "none"
            logger.info("sight line: \(line.mapLines.count, privacy: .public) stretches drawn, \(seen, privacy: .public) of \(line.samples.count, privacy: .public) samples in sight, \(placesSeen, privacy: .public) of \(line.sights.count, privacy: .public) places in sight and \(placesUnknown, privacy: .public) unknown, missing elevations: \(missing, privacy: .public)")
        } catch is CancellationError {
            // A newer bearing replaced this one; its result is the one to draw.
            return
        } catch {
            logger.error("sight line not computed: \(error.localizedDescription, privacy: .private)")
            // Cancelled while it failed: a newer bearing or a closed sheet owns the map and the sheet now.
            guard !Task.isCancelled else { return }
            failSightLine("The sight line could not be computed: \(error.localizedDescription)")
        }
    }

    /// Takes the previous line and its places off the map and says why no line is shown. The overlays stay as they
    /// are, so the map does not bring every trail back between two bearings.
    private func failSightLine(_ problem: String) {
        sightLineProblem = problem
        sightLine = nil
        map.lines = []
        map.markers = []
        map.activeLineID = nil
        map.selectedMarkerID = nil
    }

    /// Fits the circle the sight line can reach around `origin`, so every bearing stays in view: the box through the
    /// line's ends due north, east, south and west, on the same sphere as the line.
    private func frameSightLine(around origin: CLLocationCoordinate2D) {
        let north = SightLine.destination(from: origin, bearing: 0, distance: SightLine.length)
        let east = SightLine.destination(from: origin, bearing: 90, distance: SightLine.length)
        let south = SightLine.destination(from: origin, bearing: 180, distance: SightLine.length)
        let west = SightLine.destination(from: origin, bearing: 270, distance: SightLine.length)
        map.show(BoundingBox(minLon: west.longitude, minLat: south.latitude, maxLon: east.longitude, maxLat: north.latitude))
    }

    /// Takes the sight line off the map and forgets why there was none and where the map was fitted.
    func clearSightLine() {
        sightLine = nil
        sightLineProblem = nil
        framedOrigin = nil
        map.overlays = Self.overlays
        map.lines = []
        map.markers = []
        map.activeLineID = nil
        map.selectedMarkerID = nil
    }

    // MARK: Messages

    private func report(_ summary: String, _ error: any Error) {
        logger.error("\(summary, privacy: .public): \(error.localizedDescription, privacy: .private)")
        message = "\(summary): \(error.localizedDescription)"
    }
}
