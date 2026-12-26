#if canImport(MapLibre)
import CoreLocation
import Foundation
import MapLibre
import MaqsTestSupport
import SQLite3
import Testing

@testable import MaqsCore
@testable import MaqsUI

extension SharedGatewaySuite {
    /// `MaqsMap.clearTileCache()` empties MapLibre's real ambient cache, can be called again, and turns a failure
    /// MapLibre reports into ``MapError/tileCacheNotCleared``.
    @MainActor @Suite(.timeLimit(.minutes(1))) struct MapTileCacheTests {
        private let server = StubServer()
        private let directory: TemporaryDirectory

        init() throws {
            directory = try TemporaryDirectory()
            GatewayState.shared.resetForTesting()
            NetworkTripwire.reset()
        }

        /// A map whose gateway talks to the stub server and whose device is online; MapLibre's network is prepared
        /// once it exists, so its storage may be touched.
        private func map(clearTileCache: (@MainActor () async -> (any Error)?)? = nil) throws -> MaqsMap {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            var seams = MapSeams(gatewaySession: server.configuration, connectivity: { AsyncStream { $0.yield(.online) } })
            if let clearTileCache { seams.clearTileCache = clearTileCache }
            return try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams)
        }

        /// A resource only this test asks for.
        private func resourceURL() throws -> URL {
            try #require(URL(string: "https://tiles.example.org/maqs-tests/\(UUID().uuidString).json"))
        }

        /// Puts `url` in MapLibre's ambient cache, as if MapLibre had fetched it, and returns once it is stored. MapLibre
        /// hands the completion to the run loop of the thread that asks, so the call is made on the main thread, whose
        /// run loop runs; from a thread of the cooperative pool the completion never comes.
        private func preload(_ url: URL, _ data: Data = Data(repeating: 1, count: 4_096)) async throws {
            let error: (any Error)? = try await waitForCallback { done in
                #expect(Thread.isMainThread, "preload's completion would go to a run loop that never runs")
                MLNOfflineStorage.shared.preload(data, for: url, modificationDate: nil,
                                                 expirationDate: nil, eTag: nil, mustRevalidate: false) { _, error in
                    done(error)
                }
            }
            if let error { throw error }
        }

        /// How many rows MapLibre's cache database holds for `url`, read as MapLibre 7.1.0 lays it out: a resource that
        /// is not a tile is a row of `resources` keyed by its URL.
        private func cachedRows(for url: URL) throws -> Int {
            var handle: OpaquePointer?
            defer { sqlite3_close(handle) }
            try #require(sqlite3_open_v2(MLNOfflineStorage.shared.databasePath, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
            sqlite3_busy_timeout(handle, 5_000)
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            try #require(sqlite3_prepare_v2(handle, "SELECT count(*) FROM resources WHERE url = ?1", -1, &statement, nil) == SQLITE_OK)
            // SQLITE_TRANSIENT, which Swift does not import: SQLite copies the text before the call returns.
            try #require(sqlite3_bind_text(statement, 1, url.absoluteString, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK)
            try #require(sqlite3_step(statement) == SQLITE_ROW)
            return Int(sqlite3_column_int64(statement, 0))
        }

        /// How many tiles MapLibre's cache database holds.
        private func cachedTiles() throws -> Int {
            var handle: OpaquePointer?
            defer { sqlite3_close(handle) }
            try #require(sqlite3_open_v2(MLNOfflineStorage.shared.databasePath, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
            sqlite3_busy_timeout(handle, 5_000)
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            try #require(sqlite3_prepare_v2(handle, "SELECT count(*) FROM tiles", -1, &statement, nil) == SQLITE_OK)
            try #require(sqlite3_step(statement) == SQLITE_ROW)
            return Int(sqlite3_column_int64(statement, 0))
        }

        /// Waits for what URLSession's and MapLibre's threads do and nothing observable tells, asleep between looks.
        private func waitAsleep(until condition: () throws -> Bool) async throws {
            while try !condition() { try await Task.sleep(for: .milliseconds(10)) }
        }

        /// Changes MapLibre's cache database behind its back.
        private func execute(_ sql: String) throws {
            var handle: OpaquePointer?
            defer { sqlite3_close(handle) }
            try #require(sqlite3_open_v2(MLNOfflineStorage.shared.databasePath, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
            sqlite3_busy_timeout(handle, 5_000)
            try #require(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
        }

        @Test func clearingEmptiesMapLibresTileCache() async throws {
            let map = try map()
            let url = try resourceURL()
            try await preload(url)
            #expect(try cachedRows(for: url) == 1)

            try await map.clearTileCache()

            #expect(try cachedRows(for: url) == 0)
        }

        @Test func clearingTwiceIsFineAndTheCacheFillsAgain() async throws {
            let map = try map()
            try await map.clearTileCache()
            try await map.clearTileCache()

            let url = try resourceURL()
            try await preload(url)
            #expect(try cachedRows(for: url) == 1)
            try await map.clearTileCache()
            #expect(try cachedRows(for: url) == 0)
        }

        /// MapLibre's own clear leaves its count of the bytes it keeps as it was, so a full cache would stay "full" and
        /// take nothing more until the app starts again. The 40 MB here are most of the 50 MiB a cache has by default.
        @Test func aFullCacheIsUsedAgainAfterItIsCleared() async throws {
            let map = try map()
            try await map.clearTileCache()
            // Bytes MapLibre cannot compress.
            var random = SystemRandomNumberGenerator()
            let data = Data((0..<10_000).flatMap { _ in withUnsafeBytes(of: random.next()) { Array($0) } })
            for _ in 0..<2 {
                let urls = try (0..<500).map { _ in try resourceURL() }
                for url in urls { try await preload(url, data) }
                // Each used at another time: MapLibre deletes the oldest fifty at once, and all of the same second.
                try execute("UPDATE resources SET accessed = id")
                #expect(try urls.allSatisfy { try cachedRows(for: $0) == 1 })
                try await map.clearTileCache()
                #expect(try urls.allSatisfy { try cachedRows(for: $0) == 0 })
            }
        }

        /// The view is large enough for more tiles than the 20 MapLibre asks for at a time. So when the cache is cleared
        /// some requests are out, held by the server, and others still wait in MapLibre's queue.
        @Test func tilesOnTheirWayWhenTheCacheIsClearedAreDrawnAndNotKept() async throws {
            let gate = StubGate()
            defer { gate.release() }
            let provider = AnyTileServer.configuration(gate: gate) { _, _, _, _ in (200, [:], vectorTile(from: "provider")) }
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: MapSeams(
                gatewaySession: provider, connectivity: { AsyncStream { $0.yield(.online) } }))
            let host = try await MapHost.show(map, size: CGSize(width: 1_600, height: 2_600))
            defer { host.close() }
            host.mapView.setCenter(TestRegion.center, zoomLevel: 13, animated: false)
            try await waitAsleep { GatewayState.shared.loads.underWay == 20 }
            let asked = AnyTileServer.asked

            try await map.clearTileCache()

            #expect(try cachedTiles() == 0)
            #expect(GatewayState.shared.loads.underWay == 20, "the call does not wait for them")
            gate.release()
            try await host.waitUntilDrawn()
            #expect(AnyTileServer.asked > asked, "no tile was waiting for its turn")
            #expect(!host.mapView.visibleFeatures(in: host.mapView.bounds).isEmpty)
            await MapNetwork.reopening?.value
            #expect(try cachedTiles() == 0)

            // Later ones are kept.
            host.mapView.setCenter(CLLocationCoordinate2D(latitude: 47, longitude: 14), zoomLevel: 13, animated: false)
            try await waitAsleep { try cachedTiles() > 0 }
        }

        @Test func aFailureMapLibreReportsIsTileCacheNotCleared() async throws {
            let failure = NSError(domain: "MLNErrorDomain", code: 4, userInfo: [NSLocalizedDescriptionKey: "disk I/O error"])
            let map = try map(clearTileCache: { failure })

            await #expect(throws: MapError.tileCacheNotCleared) {
                try await map.clearTileCache()
            }
        }
    }
}
#endif
