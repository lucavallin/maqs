import CoreLocation
import Foundation

/// Where a coordinate falls: the tile that serves it (nil when no provider does) and the pixel inside that tile.
struct SamplePoint: Sendable {
    let tile: SourceTile?
    let pixelX: Double
    let pixelY: Double
}

/// What one public call of a terrain may still do.
struct CallBudget {
    /// Online tile fetches left.
    var fetches: Int
    /// Whether the call may still keep the tiles it loads, on disk and in memory.
    let pass: CachePass
}

/// Empties a terrain's tile cache when the system reports memory pressure, for as long as the terrain lives.
///
/// The decoded tiles are the largest memory the package can re-create, up to `memoryCacheBytes` between calls, and a
/// `Terrain` usually lives as long as the app. A plain class owns the dispatch source so that its own deinit cancels
/// it: an actor's deinit cannot touch a property whose type is not `Sendable`, and not every SDK the package builds
/// with marks the dispatch source types `Sendable`.
private final class MemoryPressureWatch {
    /// Created by `start`, so a watch that is never started holds no inactive source: releasing one crashes.
    private var source: (any DispatchSourceMemoryPressure)?

    /// Creates the source, sets `handler` and activates it; called once.
    func start(_ handler: @escaping @Sendable () -> Void) {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler(handler: handler)
        source.activate()
        self.source = source
    }

    deinit {
        source?.cancel()
    }
}

/// Elevation lookups over installed archives and, where they have nothing, an online source.
///
/// Create one `Terrain` and share it across the app. The provider etiquette belongs to an instance: each has its own
/// 429 cool-down, its own limit of four requests at once and its own HTTP cache over the one cache directory, so a
/// second instance doubles the requests a free server sees and does not pause when the first one does.
public actor Terrain {
    /// Online tile fetches allowed per call.
    static let fetchCap = 128

    private var providers: [any TileProvider]
    private let cache: TileCache
    /// The cache bound; every call sizes its batches of tiles by it.
    private let memoryCacheBytes: Int
    /// Bumped by `setArchives`; a load that started under an older value does not cache its tiles, whose provider
    /// indexes are stale.
    private var generation = 0
    /// Gives each call its pass to keep tiles, which `clearTileCaches` ends.
    private let clears = CacheClears()
    /// Told of every archive that fails to open in `setArchives`; nil unless a test passes one.
    private let logSink: (@Sendable (TerrainLogEvent) -> Void)?
    /// Runs `dropCachedTiles()` on the system's memory-pressure events while this terrain lives.
    private let memoryPressure: MemoryPressureWatch
    /// The configuration's directory and size of the online tiles' disk cache, which `clearTileCaches` opens itself
    /// when no online provider holds it: a terrain made without an online source still clears what an earlier launch
    /// fetched. Nil only for a terrain a test makes from its own providers.
    private let diskCache: (directory: URL, bytes: Int)?

    /// Local providers come first, the one with the highest zoom first; online providers last.
    init(providers: [any TileProvider], memoryCacheBytes: Int, diskCache: (directory: URL, bytes: Int)? = nil,
         logSink: (@Sendable (TerrainLogEvent) -> Void)? = nil) {
        self.providers = Self.ordered(providers)
        self.cache = TileCache(byteLimit: memoryCacheBytes)
        self.memoryCacheBytes = memoryCacheBytes
        self.diskCache = diskCache
        self.logSink = logSink
        // Stored before the handler captures `self`: after that capture the init may not touch a stored property.
        let memoryPressure = MemoryPressureWatch()
        self.memoryPressure = memoryPressure
        // Weak, so the source does not keep alive a terrain the app has let go.
        memoryPressure.start { [weak self] in Task { [weak self] in await self?.dropCachedTiles() } }
    }

    /// Opens every archive and, when `online` is set, prepares the online source.
    ///
    /// An archive that fails to open is logged with its file name before the error is thrown.
    /// - Throws: ``TerrainError/invalidConfiguration(_:)`` when `online` is set and the User-Agent is blank,
    ///   ``TerrainError/notTerrain(_:)`` for an archive that holds something other than terrarium tiles, and
    ///   ``PMTilesError`` for one that cannot be read.
    public init(configuration: TerrainConfiguration) throws {
        try self.init(configuration: configuration, logSink: nil)
    }

    /// As ``init(configuration:)``, with `logSink` told of the archives that fail to open and of the online source's
    /// changes of state; tests pass one.
    init(configuration: TerrainConfiguration, logSink: (@Sendable (TerrainLogEvent) -> Void)?) throws {
        var providers: [any TileProvider] = try Self.localProviders(configuration.archives, logSink: logSink)
        if let source = configuration.online {
            guard !configuration.userAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw TerrainError.invalidConfiguration("an online source needs an app User-Agent")
            }
            providers.append(OnlineTileProvider(
                source: source, userAgent: configuration.fullUserAgent, sessionConfiguration: configuration.urlSessionConfiguration,
                cacheDirectory: configuration.cacheDirectory, diskCacheBytes: configuration.diskCacheBytes, now: configuration.now,
                logSink: logSink))
        }
        self.init(providers: providers, memoryCacheBytes: configuration.memoryCacheBytes,
                  diskCache: (configuration.cacheDirectory, configuration.diskCacheBytes), logSink: logSink)
    }

    /// Opens every archive. One that fails is logged with its file name and the error case, reported to `logSink`, and
    /// the error is thrown.
    private static func localProviders(_ urls: [URL], logSink: (@Sendable (TerrainLogEvent) -> Void)?) throws -> [any TileProvider] {
        try urls.map { url throws -> any TileProvider in
            do {
                return try LocalTileProvider(url: url)
            } catch {
                let (file, errorCase) = (url.lastPathComponent, Self.errorCase(error))
                logger.error("terrain archive \(file, privacy: .private) did not open: \(errorCase, privacy: .public)")
                logSink?(.archiveUnopened(file: file, error: errorCase))
                throw error
            }
        }
    }

    /// The error's case for the log, without the URL `notTerrain` carries: it holds the app's container path.
    private static func errorCase(_ error: any Error) -> String {
        if case TerrainError.notTerrain = error { return "notTerrain" }
        return String(describing: error)
    }

    private static func ordered(_ providers: [any TileProvider]) -> [any TileProvider] {
        providers.enumerated().sorted { lhs, rhs in
            if lhs.element.isOnline != rhs.element.isOnline { return !lhs.element.isOnline }
            if lhs.element.zoomRange.upperBound != rhs.element.zoomRange.upperBound {
                return lhs.element.zoomRange.upperBound > rhs.element.zoomRange.upperBound
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// Replaces the installed archives and keeps the online source. Clears the tile cache, whose keys carry provider indexes.
    ///
    /// Nothing changes when an archive fails to open.
    /// - Throws: the same errors as ``init(configuration:)`` for archives.
    public func setArchives(_ urls: [URL]) throws {
        let local = try Self.localProviders(urls, logSink: logSink)
        providers = Self.ordered(local + providers.filter(\.isOnline))
        generation += 1
        cache.removeAll()
    }

    /// The first provider, in order, that covers the coordinate at its best zoom not above `zoomLimit`.
    /// Only when none does, a provider whose minimum zoom is above the limit is tried at that minimum zoom, in the same order.
    func locate(_ coordinate: CLLocationCoordinate2D, zoomLimit: Int) throws -> SamplePoint {
        var tooFine: [(index: Int, provider: any TileProvider)] = []
        for (index, provider) in providers.enumerated() {
            let zoom = min(zoomLimit, provider.zoomRange.upperBound)
            guard zoom >= provider.zoomRange.lowerBound else {
                tooFine.append((index, provider))
                continue
            }
            if let point = try point(coordinate, zoom: zoom, provider: provider, index: index) { return point }
        }
        for (index, provider) in tooFine {
            if let point = try point(coordinate, zoom: provider.zoomRange.lowerBound, provider: provider, index: index) { return point }
        }
        return SamplePoint(tile: nil, pixelX: 0, pixelY: 0)
    }

    private func point(_ coordinate: CLLocationCoordinate2D, zoom: Int, provider: any TileProvider, index: Int) throws -> SamplePoint? {
        guard let position = WebMercator.position(
                longitude: coordinate.longitude, latitude: coordinate.latitude, zoom: zoom, tileSize: provider.tileSize),
            try provider.covers(position.key)
        else { return nil }
        return SamplePoint(tile: SourceTile(provider: index, key: position.key), pixelX: position.pixelX, pixelY: position.pixelY)
    }

    /// The budget of a call that begins now.
    func newBudget() -> CallBudget {
        CallBudget(fetches: Self.fetchCap, pass: clears.pass())
    }

    /// Loads each tile from the cache or its provider. An online fetch takes one from `budget`; at zero the tile is `.missing(.requestCap)`.
    /// Local read errors propagate. A cancelled caller throws `CancellationError`: before anything loads, from an online
    /// provider it waits on, or once the tiles have loaded, after they are cached, so a call cancelled during its last
    /// load returns no answer and the next call still finds the tiles. Once the call's pass has ended nothing is kept.
    func load(_ tiles: Set<SourceTile>, budget: inout CallBudget) async throws -> [SourceTile: TileLoad] {
        try Task.checkCancellation()
        let startedUnder = generation
        let pass = budget.pass
        var loaded: [SourceTile: TileLoad] = [:]
        var pending: [SourceTile] = []
        let interval = signposter.beginInterval(
            "terrain batch", id: signposter.makeSignpostID(), "\(tiles.count, privacy: .public) tiles")
        defer { signposter.endInterval("terrain batch", interval, "\(pending.count, privacy: .public) from providers") }
        let ordered = tiles.sorted { ($0.provider, $0.key.z, $0.key.x, $0.key.y) < ($1.provider, $1.key.z, $1.key.x, $1.key.y) }
        for source in ordered {
            if let tile = cache.tile(for: source) {
                loaded[source] = .tile(tile)
            } else if providers[source.provider].isOnline {
                if budget.fetches > 0 {
                    budget.fetches -= 1
                    pending.append(source)
                } else {
                    loaded[source] = .missing(.requestCap)
                }
            } else {
                pending.append(source)
            }
        }
        let fetched = try await withThrowingTaskGroup(of: (SourceTile, TileLoad).self) { group in
            for source in pending {
                let provider = providers[source.provider]
                group.addTask { (source, try await provider.load(source.key, pass: pass)) }
            }
            var results: [(SourceTile, TileLoad)] = []
            for try await result in group { results.append(result) }
            return results
        }
        let keeps = generation == startedUnder && pass.isValid
        for (source, result) in fetched {
            if case .tile(let tile) = result, keeps { cache.insert(tile, for: source) }
            loaded[source] = result
        }
        // Neither the cache nor a local provider checks for cancellation.
        try Task.checkCancellation()
        return loaded
    }

    /// Tiles one batch of a call loads at once: as many decoded tiles of the largest tile size as fit the cache bound, at
    /// least one. A call samples each batch before it loads the next, so it holds at most this many tiles beyond the cache,
    /// or one sight line's or one bearing's tiles when those are more: a look or a panorama never splits a line.
    var tilesPerBatch: Int {
        let side = providers.map(\.tileSize).max() ?? 512
        return max(1, memoryCacheBytes / (side * side * MemoryLayout<Float>.size))
    }

    /// One sample per coordinate, in input order. `zoomLimits[i]` bounds the zoom used for `coordinates[i]`.
    ///
    /// The points are grouped by tile and the tiles loaded in batches of `tilesPerBatch`, in the order the input first
    /// needs them, so neighbouring points of a route share a batch and each distinct tile is loaded once. Every batch
    /// draws on the one online budget of the call.
    ///
    /// Per point the call keeps its pixel position in two arrays sized once and its index in its tile's list, 24 bytes,
    /// and builds the `SamplePoint` again when it samples the point; a stored `SamplePoint` and index would take 64.
    func samples(at coordinates: [CLLocationCoordinate2D], zoomLimits: [Int]) async throws -> [ElevationSample] {
        guard coordinates.count == zoomLimits.count else {
            throw TerrainError.invalidInput("\(coordinates.count) coordinates with \(zoomLimits.count) zoom limits")
        }
        var results = [ElevationSample](repeating: .missing(.noData), count: coordinates.count)
        var pixelX = [Double](repeating: 0, count: coordinates.count)
        var pixelY = [Double](repeating: 0, count: coordinates.count)
        var budget = newBudget()
        var unsampled = Array(coordinates.indices)
        while !unsampled.isEmpty {
            let locatedUnder = generation
            var tiles: [SourceTile] = []
            var indexesByTile: [SourceTile: [Int]] = [:]
            for index in unsampled {
                let point = try locate(coordinates[index], zoomLimit: zoomLimits[index])
                // A point no provider covers keeps its `.noData`.
                guard let tile = point.tile else { continue }
                pixelX[index] = point.pixelX
                pixelY[index] = point.pixelY
                if indexesByTile[tile] == nil { tiles.append(tile) }
                indexesByTile[tile, default: []].append(index)
            }
            unsampled = []
            let batchSize = tilesPerBatch
            var next = 0
            while next < tiles.count {
                let batch = tiles[next..<min(next + batchSize, tiles.count)]
                let loaded = try await load(Set(batch), budget: &budget)
                for tile in batch {
                    for index in indexesByTile[tile] ?? [] {
                        let point = SamplePoint(tile: tile, pixelX: pixelX[index], pixelY: pixelY[index])
                        results[index] = Self.resolve(point, loaded)
                    }
                }
                next = batch.endIndex
                // setArchives may have run while the batch loaded; the points still to sample were located with the old
                // providers, whose indexes are stale, so they are located again.
                if generation != locatedUnder, next < tiles.count {
                    unsampled = tiles[next...].flatMap { indexesByTile[$0] ?? [] }.sorted()
                    break
                }
            }
        }
        return results
    }

    /// The sample at a located point, from the tiles a batch loaded.
    static func resolve(_ point: SamplePoint, _ loaded: [SourceTile: TileLoad]) -> ElevationSample {
        guard let source = point.tile, let result = loaded[source] else { return .missing(.noData) }
        switch result {
        case .tile(let tile): return .elevation(tile.elevation(pixelX: point.pixelX, pixelY: point.pixelY))
        case .missing(let reason): return .missing(reason)
        }
    }

    /// Empties the tile cache, whose tiles the providers can load again: what a memory-pressure event runs. A call that
    /// is running keeps the batch it holds and loads its later batches as usual.
    func dropCachedTiles() {
        let bytes = cache.byteCount
        cache.removeAll()
        logger.debug("tile cache emptied on memory pressure, \(bytes, privacy: .public) bytes")
    }

    /// Erases the tiles this terrain keeps for the app: the online tiles in its HTTP cache on disk, which show roughly
    /// where online calls looked, and the decoded tiles in memory. The archives it reads stay as they are; deleting an
    /// installed region is the job of whatever installed it.
    ///
    /// The disk cache is emptied by `URLSession.reset`, through this terrain's online session or, without an online
    /// source, a session opened on the same cache directory, so tiles an earlier launch fetched go too. When the call
    /// returns, the cache answers no request and its database names no tile; URLSession has moved the tiles' bodies
    /// aside and deletes them on its own thread a moment later, or, while every thread of Swift's cooperative pool is
    /// busy, once one is free (seen on the iOS Simulator). The call cannot fail and can be repeated. Afterwards
    /// the online source fetches tiles again as calls need them, and the caches fill as before.
    ///
    /// Call it on the one `Terrain` the app shares, at any time. A call of this terrain that began before the clear
    /// returned still answers, and once the clear has returned it writes nothing to either cache: not the tiles that were
    /// on their way, nor those it asks for afterwards. It holds the tiles it works on until it ends. Another `Terrain`
    /// over the same directory is not covered.
    public func clearTileCaches() async {
        await clears.begin()
        if let online = providers.lazy.compactMap({ $0 as? OnlineTileProvider }).first {
            await online.clearCache()
        } else if let diskCache {
            await OnlineTileProvider.clearCache(at: diskCache.directory, diskCacheBytes: diskCache.bytes)
        }
        clears.end()
        cache.removeAll()
        logger.info("terrain tile caches cleared")
    }

    /// Bytes held by the tile cache, for tests.
    var cachedBytes: Int { cache.byteCount }
}

extension Terrain {
    /// Whether `coordinate` is a finite latitude within 90 degrees and a finite longitude.
    static func isCoordinate(_ coordinate: CLLocationCoordinate2D) -> Bool {
        coordinate.latitude.isFinite && coordinate.longitude.isFinite && abs(coordinate.latitude) <= 90
    }

    /// The observer's coordinate, or `invalidInput` when it is not one.
    static func origin(of observer: Observer) throws -> CLLocationCoordinate2D {
        guard isCoordinate(observer.coordinate) else {
            throw TerrainError.invalidInput("the observer must be a finite latitude within 90 degrees and a finite longitude")
        }
        return observer.coordinate
    }

    /// The elevation of the observer's eye: an `.absolute` height as given, an `.aboveGround` one added to the ground at
    /// the observer, read at the zoom `bands` gives for distance 0 (an online fetch takes one from `budget`). Missing
    /// when that ground is.
    func eyeElevation(of observer: Observer, bands: ZoomBands, budget: inout CallBudget) async throws -> ElevationSample {
        switch observer.height {
        case .absolute(let metres):
            return .elevation(metres)
        case .aboveGround(let metres):
            let point = try locate(observer.coordinate, zoomLimit: bands.zoom(atDistance: 0))
            let loaded = try await load(Set([point.tile].compactMap { $0 }), budget: &budget)
            switch Self.resolve(point, loaded) {
            case .elevation(let ground): return .elevation(ground + metres)
            case .missing(let reason): return .missing(reason)
            }
        }
    }
}

extension Terrain {
    /// Grid sizes are bounded so one call cannot ask for an unbounded number of samples.
    private static let gridSides = 1...1024
    private static let metresPerDegree = 2 * Double.pi * 6_378_137 / 360

    /// The elevation at one position, from the best installed archive, or online where none has a tile.
    ///
    /// A position with no data, or whose online tile could not be fetched, is a ``ElevationSample/missing(_:)`` value, not an error.
    /// - Throws: `CancellationError` when the calling task is cancelled; ``PMTilesError`` for an archive that turns out to be
    ///   damaged, or ``TerrainError/undecodableTile`` for a tile in an installed archive that cannot be decoded. An online
    ///   tile that cannot be decoded is ``MissingReason/networkFailure``, not an error.
    public func elevation(at coordinate: CLLocationCoordinate2D) async throws -> ElevationSample {
        try await elevations(at: [coordinate])[0]
    }

    /// The elevations along a route, in the order given. Each distinct tile is read once; at most 128 online tiles are fetched per call,
    /// and positions beyond that come back as ``MissingReason/requestCap``.
    ///
    /// Tiles are decoded in batches that fit ``TerrainConfiguration/memoryCacheBytes``, and each batch is sampled before the
    /// next is read, so a long list of scattered positions holds at most one batch of tiles beyond the cache. Besides
    /// the tiles and the input, a call holds about 64 bytes per position while it runs (the result, a zoom limit, the
    /// pixel position and the index lists), so a million positions take about 64 MB more; their number is not capped.
    /// - Throws: as ``elevation(at:)``.
    public func elevations(at coordinates: [CLLocationCoordinate2D]) async throws -> [ElevationSample] {
        try await samples(at: coordinates, zoomLimits: coordinates.map { _ in Int.max })
    }

    /// Samples the centres of a `columns` by `rows` grid over `area`.
    ///
    /// The zoom is the coarsest whose pixel is at most half a cell, so a large area costs few tiles. Besides the tiles,
    /// the call holds about 80 bytes per cell while it runs (the cell's centre and the bookkeeping of
    /// ``elevations(at:)``), so the largest grid, 1,024 by 1,024 cells, takes about 85 MB.
    /// - Throws: ``TerrainError/invalidInput(_:)`` when `columns` or `rows` is outside 1...1024, otherwise as ``elevation(at:)``.
    public func grid(_ area: TerrainArea, columns: Int, rows: Int) async throws -> ElevationGrid {
        guard Self.gridSides.contains(columns), Self.gridSides.contains(rows) else {
            throw TerrainError.invalidInput("a grid has 1 to 1024 columns and rows, not \(columns) by \(rows)")
        }
        let latitudeSpan = area.northEast.latitude - area.southWest.latitude
        let longitudeSpan = area.northEast.longitude - area.southWest.longitude
        let centreLatitude = (area.northEast.latitude + area.southWest.latitude) / 2
        let spacing = min(
            longitudeSpan / Double(columns) * Self.metresPerDegree * cos(centreLatitude * .pi / 180),
            latitudeSpan / Double(rows) * Self.metresPerDegree)
        let zoom = (0...22).first { WebMercator.pixelSize(zoom: $0, tileSize: 512, latitude: centreLatitude) <= spacing / 2 } ?? 22
        var coordinates: [CLLocationCoordinate2D] = []
        coordinates.reserveCapacity(columns * rows)
        for row in 0..<rows {
            let latitude = area.northEast.latitude - (Double(row) + 0.5) / Double(rows) * latitudeSpan
            for column in 0..<columns {
                let longitude = area.southWest.longitude + (Double(column) + 0.5) / Double(columns) * longitudeSpan
                coordinates.append(CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
            }
        }
        let samples = try await samples(at: coordinates, zoomLimits: coordinates.map { _ in zoom })
        return ElevationGrid(area: area, columns: columns, rows: rows, samples: samples)
    }

    /// A profile is bounded so one call cannot ask for an unbounded number of samples.
    private static let maxProfilePoints = 100_000

    /// Samples the terrain along the great circle from `from` to `to`.
    ///
    /// Samples start at distance 0 and are `options.step` apart (by default one tile pixel of the zoom used at that distance) up to and including the end.
    /// Tiles are read at the zoom `options.bands` gives for the distance, so far samples use coarser tiles.
    /// - Throws: ``TerrainError/invalidInput(_:)`` for an endpoint that is not finite or whose latitude is beyond 90°, a `step`
    ///   under 1 m, an ``EarthModel`` whose radius is not above 0 or whose refraction is not finite, or a profile of more
    ///   than 100,000 points, otherwise as ``elevation(at:)``.
    public func profile(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, options: ProfileOptions = ProfileOptions()) async throws -> ElevationProfile {
        guard Self.isCoordinate(from), Self.isCoordinate(to) else {
            throw TerrainError.invalidInput("profile endpoints must be finite latitudes within 90 degrees")
        }
        if let step = options.step, !(step >= 1) {
            throw TerrainError.invalidInput("a profile step is at least 1 metre, not \(step)")
        }
        try options.earth.validate()
        let total = Geodesy.distance(from, to)
        var distances: [Double] = [0]
        var distance = 0.0
        while true {
            let zoom = options.bands.zoom(atDistance: distance)
            distance += options.step ?? WebMercator.pixelSize(zoom: zoom, tileSize: 512, latitude: from.latitude)
            guard distance < total else { break }
            guard distances.count < Self.maxProfilePoints else {
                throw TerrainError.invalidInput("a profile has at most \(Self.maxProfilePoints) points; use a larger step or a shorter line")
            }
            distances.append(distance)
        }
        if total > 0 { distances.append(total) }
        let coordinates = distances.map { total > 0 ? Geodesy.intermediate(from: from, to: to, fraction: $0 / total) : from }
        let samples = try await samples(at: coordinates, zoomLimits: distances.map { options.bands.zoom(atDistance: $0) })
        var points: [ProfilePoint] = []
        points.reserveCapacity(distances.count)
        for index in distances.indices {
            let apparent: Double?
            if case .elevation(let metres) = samples[index] {
                apparent = metres - options.earth.drop(atDistance: distances[index])
            } else {
                apparent = nil
            }
            points.append(ProfilePoint(distance: distances[index], coordinate: coordinates[index], ground: samples[index], apparentElevation: apparent))
        }
        return ElevationProfile(points: points)
    }
}
