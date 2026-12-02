import CoreLocation
import Testing
@testable import MaqsTerrain

@Suite(.timeLimit(.minutes(1))) struct PanoramaTests {
    private static let origin = CLLocationCoordinate2D(latitude: 46, longitude: 12)
    private static let ground = 500.0
    /// Three ridges around the origin, at 5, 15 and 25 km, each a band of its own below.
    private static let ridges: [(centre: Double, height: Double)] = [(5_000, 300), (15_000, 900), (25_000, 1_400)]
    private static let bands = [0.0, 10_000, 20_000, 30_000]

    private static func elevation(_ lon: Double, _ lat: Double) -> Double {
        let distance = Geodesy.distance(origin, CLLocationCoordinate2D(latitude: lat, longitude: lon))
        return ridges.reduce(ground) { sum, ridge in
            sum + ridge.height * exp(-pow((distance - ridge.centre) / 800, 2))
        }
    }

    private func terrain(gap: @escaping @Sendable (TileKey) -> Bool = { _ in false }) -> Terrain {
        let provider = SyntheticTerrain(tileSize: 512, zoomRange: 0...12, elevation: Self.elevation, gap: gap)
        return Terrain(providers: [provider], memoryCacheBytes: 64 << 20)
    }

    private func bearings(_ centre: Double, _ halfWidth: Double, _ step: Double) throws -> PanoramaBearings {
        try PanoramaBearings(centre: centre, halfWidth: halfWidth, step: step)
    }

    @Test func eachBandsRidgeIsItsHighestAngle() async throws {
        let options = ProfileOptions(step: 50)
        let panorama = try await terrain().panorama(
            from: Observer(coordinate: Self.origin), bearings: bearings(12, 0, 1), bands: Self.bands, options: options)
        let column = try #require(panorama.columns.first)
        #expect(panorama.columns.count == 1)
        #expect(column.ridges.count == 3)
        let eye = Self.ground + 1.7
        for (band, ridge) in Self.ridges.enumerated() {
            let found = try #require(column.ridges[band])
            #expect(abs(found.distance - ridge.centre) < 400)
            let expected = atan2(Self.ground + ridge.height - options.earth.drop(atDistance: ridge.centre) - eye, ridge.centre)
            #expect(abs(found.angle - expected) < 0.002)
        }
    }

    @Test func aBandWithNoGroundIsNil() async throws {
        let bands = [0.0, 10_000, 50_000, 60_000]
        let panorama = try await terrain(gap: { $0.z == 9 }).panorama(
            from: Observer(coordinate: Self.origin), bearings: bearings(0, 0, 1), bands: bands, options: ProfileOptions(step: 200))
        let ridges = try #require(panorama.columns.first?.ridges)
        #expect(ridges[0] != nil)
        #expect(ridges[1] != nil)
        #expect(ridges[2] == nil)
    }

    @Test func noGroundAtTheObserverGivesNoRidges() async throws {
        let panorama = try await terrain(gap: { _ in true }).panorama(
            from: Observer(coordinate: Self.origin), bearings: bearings(0, 2, 1), bands: Self.bands, options: ProfileOptions(step: 500))
        #expect(panorama.columns.count == 5)
        #expect(panorama.columns.allSatisfy { $0.ridges == [nil, nil, nil] })
    }

    @Test func theSkylineAgreesWithTheProfile() async throws {
        let terrain = terrain()
        let options = ProfileOptions(step: 100)
        let reach = try #require(Self.bands.last)
        let panorama = try await terrain.panorama(
            from: Observer(coordinate: Self.origin), bearings: bearings(30, 0, 1), bands: Self.bands, options: options)
        let skyline = try #require(panorama.columns.first?.ridges.compactMap { $0 }.map(\.angle).max())
        let end = Geodesy.destination(from: Self.origin, bearing: 30, distance: reach)
        let points = try await terrain.profile(from: Self.origin, to: end, options: options).points
        let eye = try #require(points.first?.apparentElevation) + 1.7
        let highest = try #require(points.dropFirst().compactMap { point in
            point.apparentElevation.map { atan2($0 - eye, point.distance) }
        }.max())
        #expect(abs(skyline - highest) < 1e-6)
    }

    @Test func columnsWrapPastNorth() async throws {
        let panorama = try await terrain().panorama(
            from: Observer(coordinate: Self.origin), bearings: bearings(2, 17, 1), bands: [0, 1_000], options: ProfileOptions(step: 500))
        #expect(panorama.columns.count == 35)
        #expect(abs((panorama.columns.first?.bearing ?? 0) - 345) < 1e-9)
        #expect(abs((panorama.columns.last?.bearing ?? 0) - 19) < 1e-9)
        #expect(panorama.columns.allSatisfy { (0..<360).contains($0.bearing) })
    }

    /// A fan of bearings that `PanoramaBearings` refuses.
    struct Fan: Sendable, CustomTestStringConvertible {
        let label: String
        let centre: Double
        let halfWidth: Double
        let step: Double
        var testDescription: String { label }
    }

    static let invalidFans: [Fan] = [
        Fan(label: "a NaN centre", centre: .nan, halfWidth: 10, step: 1),
        Fan(label: "a half-width of 181", centre: 0, halfWidth: 181, step: 1),
        Fan(label: "a step of 0", centre: 0, halfWidth: 10, step: 0),
        Fan(label: "a step wider than the fan", centre: 0, halfWidth: 10, step: 21),
    ]

    @Test(arguments: invalidFans)
    func invalidBearingsAreInvalidInput(_ fan: Fan) throws {
        let error = try #require(throws: TerrainError.self) {
            try PanoramaBearings(centre: fan.centre, halfWidth: fan.halfWidth, step: fan.step)
        }
        guard case .invalidInput = error else { Issue.record("expected invalidInput, got \(error)"); return }
    }

    /// Band edges a panorama refuses.
    struct BandEdges: Sendable, CustomTestStringConvertible {
        let label: String
        let edges: [Double]
        var testDescription: String { label }
    }

    static let invalidBandEdges: [BandEdges] = [
        BandEdges(label: "one edge", edges: [1_000]),
        BandEdges(label: "edges out of order", edges: [0, 2_000, 1_000]),
        BandEdges(label: "a negative first edge", edges: [-1, 100]),
        BandEdges(label: "an infinite edge", edges: [0, .infinity]),
    ]

    @Test(arguments: invalidBandEdges)
    func invalidBandsAreInvalidInput(_ bands: BandEdges) async throws {
        let terrain = terrain()
        let observer = Observer(coordinate: Self.origin)
        let fan = try bearings(0, 0, 1)
        let error = try await #require(throws: TerrainError.self) {
            try await terrain.panorama(from: observer, bearings: fan, bands: bands.edges)
        }
        guard case .invalidInput = error else { Issue.record("expected invalidInput, got \(error)"); return }
    }

    /// A fan whose samples at a 1 m step pass the 2,000,000 cap.
    struct OversizedFan: Sendable, CustomTestStringConvertible {
        let label: String
        let halfWidth: Double
        let reach: Double
        var testDescription: String { label }
    }

    static let oversizedFans: [OversizedFan] = [
        OversizedFan(label: "one bearing one sample over the cap", halfWidth: 0, reach: 2_000_001),
        OversizedFan(label: "two bearings over the cap together", halfWidth: 1, reach: 1_000_001),
    ]

    /// The observer stands on the ground, so even the eye's tile would be read if the cap were checked late.
    @Test(arguments: oversizedFans)
    func morePanoramaSamplesThanTheCapAreInvalidInputBeforeAnyTileIsRead(_ fan: OversizedFan) async throws {
        let provider = SyntheticTerrain(tileSize: 512, zoomRange: 0...12, elevation: Self.elevation)
        let terrain = Terrain(providers: [provider], memoryCacheBytes: 64 << 20)
        let bearings = try bearings(0, fan.halfWidth, 2)
        let error = await #expect(throws: TerrainError.self) {
            try await terrain.panorama(
                from: Observer(coordinate: Self.origin), bearings: bearings, bands: [0, fan.reach], options: ProfileOptions(step: 1))
        }
        guard case .invalidInput = error else { Issue.record("expected invalidInput, got \(String(describing: error))"); return }
        #expect(provider.loads.isEmpty)
    }

    @Test func aCancelledPanoramaThrowsCancellation() async throws {
        let terrain = terrain()
        let task = Task {
            try await terrain.panorama(
                from: Observer(coordinate: Self.origin), bearings: try bearings(0, 10, 1), bands: Self.bands,
                options: ProfileOptions(step: 50))
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    /// Bearings are read in chunks bounded by samples as well as tiles, so a wide fan holds a few thousand points at a
    /// time and the actor serves other calls between chunks; the answer is the same however it is cut.
    @Test func chunkingKeepsTheAnswer() async throws {
        let terrain = terrain()
        let observer = Observer(coordinate: Self.origin)
        let options = ProfileOptions(step: 250)
        let whole = try await terrain.panorama(
            from: observer, bearings: bearings(20, 10, 1), bands: Self.bands, options: options, chunkSamples: .max)
        let cut = try await terrain.panorama(
            from: observer, bearings: bearings(20, 10, 1), bands: Self.bands, options: options, chunkSamples: 100)
        #expect(whole == cut)
        #expect(whole.columns.count == 21)
    }

    @Test func aPanoramaCancelledWhileItsTilesLoadThrowsCancellation() async throws {
        let gate = LoadGate()
        let terrain = Terrain(providers: [GatedTerrain(gate: gate, elevation: Self.elevation)], memoryCacheBytes: 64 << 20)
        let task = Task {
            try await terrain.panorama(
                from: Observer(coordinate: Self.origin, height: .absolute(600)), bearings: try bearings(0, 0, 1),
                bands: Self.bands, options: ProfileOptions(step: 500))
        }
        try await gate.waitUntilBlocked()
        task.cancel()
        await gate.open()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

