import CoreLocation
import Foundation
import MaqsPMTiles
import MaqsTestSupport
import Synchronization
import Testing
@testable import MaqsTerrain

/// Serves the fixture tile for any key and decodes it on every call, so each cache miss costs a real ImageIO decode.
private final class DecodingProvider: TileProvider {
    let zoomRange = 0...12
    let tileSize = 512
    let isOnline = false
    private let data: Data
    private let decoded: AsyncStream<Void>.Continuation
    private let decodeCount = Mutex(0)
    private let decodeTime = Mutex(Duration.zero)

    /// `decoded` receives a value after each decode.
    init(tile: Data, decoded: AsyncStream<Void>.Continuation) {
        data = tile
        self.decoded = decoded
    }

    var decodes: Int { decodeCount.withLock { $0 } }
    /// Decode time summed over all calls, so it exceeds the wall-clock time when decodes overlap.
    var decodeSeconds: Duration { decodeTime.withLock { $0 } }

    func covers(_ key: TileKey) throws -> Bool { zoomRange.contains(key.z) }

    func load(_ key: TileKey) async throws -> TileLoad {
        let start = ContinuousClock.now
        let tile = try TerrariumDecoder.decode(data, expectedSize: tileSize)
        decodeCount.withLock { $0 += 1 }
        decodeTime.withLock { $0 += ContinuousClock.now - start }
        decoded.yield()
        return .tile(tile)
    }
}

/// Prints how long a full look takes; the spec target (about 200 targets out to 100 km under 2 s on local data) is
/// recorded in ADR 0015, not asserted, because CI runners vary. The time limit only ends a look that hangs.
@Suite(.timeLimit(.minutes(1))) struct FullLookMeasurement {
    @Test("a full look is measured")
    func aFullLookIsMeasured() async throws {
        let archive = try PMTilesArchive(url: Fixtures.url("test/test-terrain.v1.pmtiles"))
        let tile = try #require(try archive.tile(z: 12, x: 2187, y: 1455))
        let (decoded, onDecode) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let provider = DecodingProvider(tile: tile, decoded: onDecode)
        let terrain = Terrain(providers: [provider], memoryCacheBytes: 64 << 20)

        let origin = CLLocationCoordinate2D(latitude: 46.10, longitude: 12.25)
        let targets = (0..<200).map { index in
            let distance = 10_000 + Double(index) * 90_000 / 199
            return SightTarget(coordinate: Geodesy.destination(from: origin, bearing: Double(index) * 1.8, distance: distance))
        }

        // The cache grows only with decoded tiles, so its size is read once per decode, and once more at the end; a
        // loop reading it without pause would compete with the look for the actor it measures.
        let peak = Mutex(0)
        let sampler = Task {
            for await _ in decoded {
                let bytes = await terrain.cachedBytes
                peak.withLock { $0 = max($0, bytes) }
            }
        }
        let clock = ContinuousClock()
        let start = clock.now
        let results = try await terrain.visibility(of: targets, from: Observer(coordinate: origin))
        let elapsed = clock.now - start
        onDecode.finish()
        await sampler.value
        let finalBytes = await terrain.cachedBytes
        peak.withLock { $0 = max($0, finalBytes) }

        print("full look: \(results.count) targets in \(elapsed), \(provider.decodes) decodes (\(provider.decodeSeconds) summed), peak cache \(peak.withLock { $0 }) bytes")
        #expect(results.count == targets.count)
    }
}
