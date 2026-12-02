import CoreLocation
import Testing
@testable import MaqsTerrain

@Suite(.timeLimit(.minutes(1))) struct VisibilityTests {
    private let observer = Observer(coordinate: CLLocationCoordinate2D(latitude: 46, longitude: 12), height: .absolute(1000))
    private let flat = VisibilityOptions(earth: .none)

    private func terrain(
        elevation: @escaping @Sendable (Double, Double) -> Double = { _, _ in 0 },
        gap: @escaping @Sendable (TileKey) -> Bool = { _ in false }
    ) -> Terrain {
        let provider = SyntheticTerrain(tileSize: 512, zoomRange: 0...12, elevation: elevation, gap: gap)
        return Terrain(providers: [provider], memoryCacheBytes: 64 << 20)
    }

    private func east(_ metres: Double, elevation: Double? = nil) -> SightTarget {
        SightTarget(coordinate: Geodesy.destination(from: observer.coordinate, bearing: 90, distance: metres), elevation: elevation)
    }

    /// A tile whose longitude span overlaps `range`, at any zoom.
    private static func overlaps(_ key: TileKey, _ range: ClosedRange<Double>) -> Bool {
        let count = Double(1 << key.z)
        let west = Double(key.x) / count * 360 - 180
        let eastEdge = Double(key.x + 1) / count * 360 - 180
        return west <= range.upperBound && eastEdge >= range.lowerBound
    }

    private static func ridge(_ height: Double, _ range: ClosedRange<Double>) -> @Sendable (Double, Double) -> Double {
        { lon, _ in range.contains(lon) ? height : 0 }
    }

    @Test func flatGroundShowsATarget() async throws {
        let target = east(20_000, elevation: 1000)
        let result = try await terrain().visibility(of: [target], from: observer, options: flat)
        guard case .visible(let distance, let bearing, let angle) = result[0] else { Issue.record("\(result[0])"); return }
        #expect(abs(distance - 20_000) < 1e-3)
        #expect(abs(bearing - 90) < 1e-6)
        #expect(abs(angle) < 1e-9)
    }

    @Test func aRidgeHidesIt() async throws {
        let terrain = terrain(elevation: Self.ridge(1500, 12.06...12.07))
        let result = try await terrain.visibility(of: [east(20_000, elevation: 1000)], from: observer, options: flat)
        guard case .hidden(let distance, _, let blockedDistance, let clearance, _, _) = result[0] else { Issue.record("\(result[0])"); return }
        #expect(abs(distance - 20_000) < 1e-3)
        #expect((4_000...6_000).contains(blockedDistance))
        #expect(abs(clearance - 500) < 1)
    }

    /// The ridge that rises furthest above the sight line is not always the one a viewer sees in front of the target:
    /// here the far ridge clears the line by 600 m at 1.1°, the near one by 300 m at 1.7°, so the horizon is the near one.
    @Test func hiddenReportsTheHighestAngleSampleAsTheHorizon() async throws {
        let near = 12.125...12.135, far = 12.385...12.395
        let terrain = terrain(elevation: { lon, lat in
            Self.ridge(1300, near)(lon, lat) + Self.ridge(1600, far)(lon, lat)
        })
        let result = try await terrain.visibility(of: [east(40_000, elevation: 1000)], from: observer, options: flat)
        guard case .hidden(_, _, let blockedDistance, _, let horizonAt, let horizonDistance) = result[0] else {
            Issue.record("\(result[0])"); return
        }
        #expect((29_000...31_000).contains(blockedDistance))
        #expect((9_000...11_000).contains(horizonDistance))
        let expected = Geodesy.destination(from: observer.coordinate, bearing: 90, distance: horizonDistance)
        #expect(abs(horizonAt.latitude - expected.latitude) < 1e-9)
        #expect(abs(horizonAt.longitude - expected.longitude) < 1e-9)
    }

    @Test func aRidgeWithinTheMarginDoesNot() async throws {
        let terrain = terrain(elevation: Self.ridge(1008, 12.06...12.07))
        let result = try await terrain.visibility(of: [east(20_000, elevation: 1000)], from: observer, options: flat)
        guard case .visible = result[0] else { Issue.record("\(result[0])"); return }
    }

    @Test func theTargetsOwnSlopeIsIgnored() async throws {
        let target = east(20_000, elevation: 1000)
        let slopeStart = target.coordinate.longitude - 0.0018
        let terrain = terrain(elevation: { lon, _ in lon > slopeStart ? 1050 : 0 })
        let ignored = try await terrain.visibility(of: [target], from: observer, options: flat)
        guard case .visible = ignored[0] else { Issue.record("\(ignored[0])"); return }
        let strict = VisibilityOptions(targetClearance: 0, earth: .none)
        let tested = try await terrain.visibility(of: [target], from: observer, options: strict)
        guard case .hidden = tested[0] else { Issue.record("\(tested[0])"); return }
    }

    @Test func theTrueSummitMakesAPeakVisible() async throws {
        let terrain = terrain(elevation: { lon, _ in (12.06...12.07).contains(lon) ? 1100 : 1000 })
        let ground = east(10_000)
        let withoutHeight = try await terrain.visibility(of: [ground], from: observer, options: flat)
        guard case .hidden = withoutHeight[0] else { Issue.record("\(withoutHeight[0])"); return }
        let withHeight = try await terrain.visibility(of: [east(10_000, elevation: 1600)], from: observer, options: flat)
        guard case .visible = withHeight[0] else { Issue.record("\(withHeight[0])"); return }
    }

    @Test func aGapIsUnknown() async throws {
        let terrain = terrain(gap: { Self.overlaps($0, 12.15...12.16) })
        let result = try await terrain.visibility(of: [east(20_000, elevation: 1000)], from: observer, options: flat)
        guard case .unknown(let at, let reason, _) = result[0] else { Issue.record("\(result[0])"); return }
        #expect(at == .path)
        #expect(reason == .noData)
    }

    @Test func aKnownRidgeBeatsAGap() async throws {
        let terrain = terrain(elevation: Self.ridge(1500, 12.06...12.07), gap: { Self.overlaps($0, 12.15...12.16) })
        let result = try await terrain.visibility(of: [east(20_000, elevation: 1000)], from: observer, options: flat)
        guard case .hidden = result[0] else { Issue.record("\(result[0])"); return }
    }

    @Test func beyondTheRangeIsOutOfRange() async throws {
        let result = try await terrain().visibility(of: [east(150_000, elevation: 1000)], from: observer, options: flat)
        guard case .outOfRange(let distance) = result[0] else { Issue.record("\(result[0])"); return }
        #expect(abs(distance - 150_000) < 1e-2)
    }

    @Test func anUnknownObserverIsUnknown() async throws {
        let terrain = terrain(gap: { Self.overlaps($0, 11.99...12.01) })
        let grounded = Observer(coordinate: observer.coordinate)
        let result = try await terrain.visibility(of: [east(20_000, elevation: 1000)], from: grounded, options: flat)
        guard case .unknown(let at, let reason, let distance) = result[0] else { Issue.record("\(result[0])"); return }
        #expect(at == .observer)
        #expect(reason == .noData)
        #expect(abs(distance - 20_000) < 1e-3)
    }

    @Test func anUnknownTargetIsUnknown() async throws {
        let target = east(20_000)
        let terrain = terrain(gap: { Self.overlaps($0, 12.25...12.27) })
        let result = try await terrain.visibility(of: [target], from: observer, options: flat)
        guard case .unknown(let at, let reason, _) = result[0] else { Issue.record("\(result[0])"); return }
        #expect(at == .target)
        #expect(reason == .noData)
        let known = try await terrain.visibility(of: [east(20_000, elevation: 1000)], from: observer, options: flat)
        guard case .unknown(let pathAt, _, _) = known[0] else { Issue.record("\(known[0])"); return }
        #expect(pathAt == .path)
    }

    @Test func curvatureHidesADistantLowTarget() async throws {
        let low = Observer(coordinate: observer.coordinate, height: .absolute(2))
        let target = east(50_000, elevation: 100)
        let curved = try await terrain().visibility(of: [target], from: low, options: VisibilityOptions(margin: 0))
        guard case .hidden = curved[0] else { Issue.record("\(curved[0])"); return }
        let straight = try await terrain().visibility(of: [target], from: low, options: VisibilityOptions(margin: 0, earth: .none))
        guard case .visible = straight[0] else { Issue.record("\(straight[0])"); return }
    }

    @Test func resultsKeepInputOrder() async throws {
        let terrain = terrain(elevation: Self.ridge(1500, 12.06...12.07))
        let north = SightTarget(coordinate: Geodesy.destination(from: observer.coordinate, bearing: 0, distance: 8_000), elevation: 1000)
        let south = SightTarget(coordinate: Geodesy.destination(from: observer.coordinate, bearing: 180, distance: 12_000), elevation: 1000)
        let result = try await terrain.visibility(of: [north, south, east(20_000, elevation: 1000)], from: observer, options: flat)
        #expect(result.count == 3)
        guard case .visible(let first, _, _) = result[0], case .visible(let second, _, _) = result[1], case .hidden = result[2] else {
            Issue.record("\(result)")
            return
        }
        #expect(abs(first - 8_000) < 1e-3)
        #expect(abs(second - 12_000) < 1e-3)
    }

    @Test(arguments: [ObserverHeight.absolute(1000), .aboveGround(1.7)])
    func aTargetAtTheObserverIsVisibleWithFiniteValues(_ height: ObserverHeight) async throws {
        let here = Observer(coordinate: observer.coordinate, height: height)
        let result = try await terrain().visibility(of: [SightTarget(coordinate: observer.coordinate)], from: here, options: flat)
        guard case .visible(let distance, let bearing, let angle) = result[0] else { Issue.record("\(result[0])"); return }
        #expect(distance.isFinite && bearing == 0 && angle == 0)
    }

    @Test func aNaNTargetIsUnknown() async throws {
        let nowhere = SightTarget(coordinate: CLLocationCoordinate2D(latitude: .nan, longitude: 12))
        let result = try await terrain().visibility(of: [nowhere], from: observer, options: flat)
        guard case .unknown(let at, let reason, let distance) = result[0] else { Issue.record("\(result[0])"); return }
        #expect(at == .target && reason == .noData && distance == 0)
    }

    @Test func aNaNObserverIsInvalidInput() async throws {
        let lost = Observer(coordinate: CLLocationCoordinate2D(latitude: .nan, longitude: 12), height: .absolute(1000))
        await #expect(throws: TerrainError.self) {
            try await terrain().visibility(of: [east(1_000, elevation: 1000)], from: lost, options: flat)
        }
    }

    @Test func moreThanFiveThousandTargetsAreInvalidInput() async throws {
        let targets = Array(repeating: east(1_000, elevation: 1000), count: 5_001)
        await #expect(throws: TerrainError.self) {
            try await terrain().visibility(of: targets, from: observer, options: flat)
        }
    }

    @Test(arguments: ProfileTests.unusableEarths)
    func anUnusableEarthModelIsInvalidInputBeforeAnyTileIsRead(_ earth: EarthModel) async throws {
        let provider = SyntheticTerrain(tileSize: 512, zoomRange: 0...12, elevation: { _, _ in 0 })
        let terrain = Terrain(providers: [provider], memoryCacheBytes: 64 << 20)
        let grounded = Observer(coordinate: observer.coordinate)
        let error = await #expect(throws: TerrainError.self) {
            try await terrain.visibility(of: [east(20_000, elevation: 1000)], from: grounded, options: VisibilityOptions(earth: earth))
        }
        guard case .invalidInput = error else { Issue.record("expected invalidInput, got \(String(describing: error))"); return }
        #expect(provider.loads.isEmpty)
    }

    @Test func aFlatEarthIsAccepted() async throws {
        let result = try await terrain().visibility(of: [east(20_000, elevation: 1000)], from: Observer(coordinate: observer.coordinate),
                                                   options: VisibilityOptions(earth: .none))
        guard case .visible = result[0] else { Issue.record("\(result[0])"); return }
    }

    /// A z12 pixel is about 13.3 m at 46° N, so a sight line of 1,500 km has some 113,000 samples. The eye is
    /// `.absolute`: with `.aboveGround` its ground tile would load before the line is measured.
    @Test func aSightLineOfMoreThan100000SamplesIsInvalidInputBeforeAnyTileIsRead() async throws {
        let provider = SyntheticTerrain(tileSize: 512, zoomRange: 0...12, elevation: { _, _ in 0 })
        let terrain = Terrain(providers: [provider], memoryCacheBytes: 64 << 20)
        let options = VisibilityOptions(
            maxDistance: 2_000_000, earth: .none, bands: try ZoomBands([ZoomBand(upTo: .infinity, zoom: 12)]))
        let error = await #expect(throws: TerrainError.self) {
            try await terrain.visibility(of: [east(1_500_000, elevation: 1000)], from: observer, options: options)
        }
        guard case .invalidInput = error else { Issue.record("expected invalidInput, got \(String(describing: error))"); return }
        #expect(provider.loads.isEmpty)
    }

    @Test func aLookCancelledWhileItsTilesLoadThrowsCancellation() async throws {
        let gate = LoadGate()
        let terrain = Terrain(providers: [GatedTerrain(gate: gate)], memoryCacheBytes: 64 << 20)
        let targets = [east(20_000, elevation: 1000)]
        let observer = observer
        let options = flat
        let look = Task { try await terrain.visibility(of: targets, from: observer, options: options) }
        try await gate.waitUntilBlocked()
        look.cancel()
        await gate.open()
        await #expect(throws: CancellationError.self) { try await look.value }
    }

    // MARK: Several chunks

    private func ring(_ bearings: [Double], distance: Double, elevation: Double? = 1200) -> [SightTarget] {
        bearings.enumerated().map { offset, bearing in
            SightTarget(coordinate: Geodesy.destination(from: observer.coordinate, bearing: bearing, distance: distance + Double(offset) * 10), elevation: elevation)
        }
    }

    @Test func aLookSplitIntoChunksAnswersLikeOneChunk() async throws {
        let bumpy: @Sendable (Double, Double) -> Double = { lon, lat in 1000 + 500 * sin(lon * 300) * cos(lat * 300) }
        let targets = ring((0..<40).map { 50 + Double($0) * 1.5 }, distance: 9_000) + ring((0..<40).map { 200 + Double($0) * 3 }, distance: 25_000)
        let whole = SyntheticTerrain(tileSize: 512, zoomRange: 0...12, elevation: bumpy)
        let split = SyntheticTerrain(tileSize: 512, zoomRange: 0...12, elevation: bumpy)
        let expected = try await Terrain(providers: [whole], memoryCacheBytes: 64 << 20).visibility(of: targets, from: observer, options: flat)
        let actual = try await Terrain(providers: [split], memoryCacheBytes: 2 << 20).visibility(of: targets, from: observer, options: flat)
        #expect(actual.map { "\($0)" } == expected.map { "\($0)" })
        #expect(expected.count == targets.count)
        #expect(split.loads.count > whole.loads.count)
    }

    @Test func theOnlineCapHoldsAcrossChunks() async throws {
        let provider = SyntheticTerrain(tileSize: 512, zoomRange: 0...12, isOnline: true, elevation: { _, _ in 0 })
        let terrain = Terrain(providers: [provider], memoryCacheBytes: 3 << 20)
        let everywhere = VisibilityOptions(earth: .none, bands: try ZoomBands([ZoomBand(upTo: .infinity, zoom: 12)]))
        let targets = ring((0..<48).map { Double($0) * 7.5 }, distance: 50_000, elevation: 1000)
        let results = try await terrain.visibility(of: targets, from: observer, options: everywhere)
        #expect(provider.loads.count == 128)
        let capped = results.filter {
            if case .unknown(.path, .requestCap, _) = $0 { return true }
            return false
        }
        #expect(!capped.isEmpty)
    }

    @Test func replacingArchivesDuringALookDoesNotTrap() async throws {
        let gate = LoadGate()
        let provider = GatedTerrain(gate: gate)
        let terrain = Terrain(providers: [provider], memoryCacheBytes: 64 << 20)
        let targets = ring((0..<70).map { 80 + Double($0) * 0.2 }, distance: 20_000, elevation: 1000)
        let observer = observer
        let options = flat
        let look = Task { try await terrain.visibility(of: targets, from: observer, options: options) }
        try await gate.waitUntilBlocked()
        try await terrain.setArchives([])
        await gate.open()
        let results = try await look.value
        #expect(results.count == targets.count)
    }

    /// 70 targets make two chunks; the look is cancelled while the first one's tiles load.
    @Test func aLookCancelledDuringAnEarlierChunkThrowsCancellation() async throws {
        let gate = LoadGate()
        let terrain = Terrain(providers: [GatedTerrain(gate: gate)], memoryCacheBytes: 64 << 20)
        let targets = ring((0..<70).map { 80 + Double($0) * 0.2 }, distance: 20_000, elevation: 1000)
        let observer = observer
        let options = flat
        let look = Task { try await terrain.visibility(of: targets, from: observer, options: options) }
        try await gate.waitUntilBlocked()
        look.cancel()
        await gate.open()
        await #expect(throws: CancellationError.self) { try await look.value }
    }
}
