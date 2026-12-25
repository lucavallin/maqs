import CoreLocation
import Testing

@testable import MaqsUI

struct MarkerOrderTests {
    /// `#expect` cannot call a mutating method, so the tests hold the order by reference.
    private final class Order {
        private var order = MarkerOrder()

        func covers(_ tiles: Set<MarkerTile>?, moved: Bool = true, at now: ContinuousClock.Instant) {
            order.covers(tiles, moved: moved, at: now)
        }
        func tilesWillCome(at now: ContinuousClock.Instant) { order.tilesWillCome(at: now) }
        func becameIdle() -> Bool { order.becameIdle() }
        func moveEnded(at now: ContinuousClock.Instant) -> Bool { order.moveEnded(at: now) }
        func tilesCame(at now: ContinuousClock.Instant) -> Bool { order.tilesCame(at: now) }
        func isAtStake(for markers: [CLLocationCoordinate2D], zoom: Double) -> Bool { order.isAtStake(for: markers, zoom: zoom) }
    }

    private let start = ContinuousClock.now
    /// The middle of a tile at zoom 13.
    private static let middle = place(4374.5, 2910.5)

    private func at(_ milliseconds: Int) -> ContinuousClock.Instant { start + .milliseconds(milliseconds) }

    /// The place `x`, `y` tiles of zoom 13 from the north-west corner of the map.
    private static func place(_ x: Double, _ y: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - 2 * y / 8192))) * 180 / .pi, longitude: x / 8192 * 360 - 180)
    }

    /// What a view `width` × `height` tiles around `x`, `y` covers, turned by `heading` degrees.
    private static func view(
        _ x: Double, _ y: Double, width: Double = 0.8, height: Double = 0.8, heading: Double = 0, zoom: Double = 13
    ) -> Set<MarkerTile>? {
        let (sine, cosine) = (sin(heading * .pi / 180), cos(heading * .pi / 180))
        return MarkerTile.covered(by: [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].map { side in
            let (right, down) = (side.0 * width / 2, side.1 * height / 2)
            return place(x + right * cosine - down * sine, y + right * sine + down * cosine)
        }, zoom: zoom)
    }

    private static func tiles(_ places: [(Double, Double)]) -> Set<MarkerTile> {
        Set(places.map { MarkerTile(containing: place($0.0 + 0.5, $0.1 + 0.5), zoom: 13) })
    }

    // MARK: Tiles

    @Test func aViewCoversTheTilesItTouches() {
        #expect(Self.view(4374.5, 2910.5) == Self.tiles([(4374, 2910)]))
        #expect(Self.view(4375, 2910.5) == Self.tiles([(4374, 2910), (4375, 2910)]))
        #expect(Self.view(4375, 2911, width: 2.2)
            == Self.tiles([4373, 4374, 4375, 4376].flatMap { x in [2910, 2911].map { (Double(x), $0) } }))
    }

    /// The box around a view turned by 45 degrees covers nine tiles here, the view itself not the ones in the corners.
    @Test func aTurnedViewDoesNotCoverTheCornersOfItsBox() {
        #expect(Self.view(4374.5, 2910.5, width: 1.2, height: 1.2, heading: 45)
            == Self.tiles([(4374, 2910), (4373, 2910), (4375, 2910), (4374, 2909), (4374, 2911)]))
    }

    @Test func tilesOfAnotherZoomAreOtherTiles() throws {
        func small(_ zoom: Double) throws -> Set<MarkerTile> {
            try #require(Self.view(4374.5, 2910.5, width: 0.1, height: 0.1, zoom: zoom))
        }
        #expect(try small(13.9) == small(13))
        #expect(try small(12.9).isDisjoint(with: small(13)))
        // Cut no smaller past zoom 18, but cut again.
        #expect(try small(19).count == small(18).count)
        #expect(try small(19).isDisjoint(with: small(18)))
    }

    @Test func aViewAcrossTheDateLineCoversBothSides() {
        #expect(Self.view(8192, 2910.5) == Self.tiles([(8191, 2910), (0, 2910)]))
        let corners = [(179.99, 0.01), (-179.99, 0.01), (-179.99, 0.005), (179.99, 0.005)].map {
            CLLocationCoordinate2D(latitude: $0.1, longitude: $0.0)
        }
        #expect(MarkerTile.covered(by: corners, zoom: 13) == Self.tiles([(8191, 4095), (0, 4095)]))
    }

    private static func corners(_ places: [(longitude: Double, latitude: Double)]) -> [CLLocationCoordinate2D] {
        places.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
    }

    /// Far out the corners don't tell which way round the earth the view goes.
    @Test func aViewOfMuchOfTheEarthIsNotWorkedOut() {
        let world = Self.corners([(-180, 90), (180, 90), (180, -90), (-180, -90)])
        for zoom in [0, 1.5, 2.9, 3, 5] {
            #expect(MarkerTile.covered(by: world, zoom: zoom) == nil, "zoom \(zoom)")
        }
        let alps = Self.corners([(5, 50), (15, 50), (15, 42), (5, 42)])
        #expect(MarkerTile.covered(by: alps, zoom: 2.9) == nil)
        #expect(MarkerTile.covered(by: alps, zoom: 3)?.isEmpty == false)
        // Across the other half of the earth: the corners are as close as those of a small view, on the wrong side.
        #expect(MarkerTile.covered(by: Self.corners([(-100, 40), (100, 40), (20, 0), (-20, 0)]), zoom: 3) == nil)
    }

    /// Tilted, the view's far corners are any distance away near the horizon, and behind the camera above it.
    @Test func aViewUpToTheHorizonIsNotWorkedOut() {
        func covered(_ places: [(Double, Double)]) -> Set<MarkerTile>? {
            MarkerTile.covered(by: places.map { Self.place(4374.5 + $0.0, 2910.5 + $0.1) }, zoom: 13)
        }
        #expect(covered([(-3, -4), (3, -4), (1, 1), (-1, 1)])?.isEmpty == false)
        #expect(covered([(-300, -400), (300, -400), (1, 1), (-1, 1)]) == nil)
        #expect(covered([(3, 4), (-3, 4), (1, 1), (-1, 1)]) == nil)
        #expect(covered([(-3, -4), (-3, 4), (1, 1), (-1, 1)]) == nil)
    }

    /// Beyond the poles' ends of the map, a view of no size and corners that are no places: nothing traps.
    @Test func oddViewsCoverWhatThereIs() {
        let pole = [CLLocationCoordinate2D](repeating: CLLocationCoordinate2D(latitude: -90, longitude: 0), count: 4)
        #expect(MarkerTile.covered(by: pole, zoom: 13)?.isEmpty == false)
        #expect(MarkerTile.covered(by: [CLLocationCoordinate2D](repeating: Self.middle, count: 4), zoom: 13)
            == Self.tiles([(4374, 2910)]))
        #expect(MarkerTile.covered(by: [], zoom: 13) == nil)
        #expect(MarkerTile.covered(by: [CLLocationCoordinate2D(latitude: .nan, longitude: 0)], zoom: 13) == nil)
    }

    // MARK: Order

    @Test func anIdleMapRepairsOnceForATileThatCame() {
        let order = Order()
        order.covers(Self.view(4374.5, 2910.5), at: at(0))
        #expect(order.becameIdle())
        #expect(!order.becameIdle())
        order.covers(Self.view(4375, 2910.5), at: at(10))
        #expect(order.becameIdle())
        #expect(!order.becameIdle())
    }

    /// Following the location and the heading: a move ends many times a second, inside the same tiles.
    @Test func movesInsideTheSameTilesNeedNoRepair() {
        let order = Order()
        order.covers(Self.view(4375, 2910.5), at: at(0))
        #expect(order.becameIdle())
        for step in 1...600 {
            order.covers(Self.view(4375 + Double(step % 7) * 0.01, 2910.5, heading: Double(step % 9)), at: at(step * 100))
            #expect(!order.moveEnded(at: at(step * 100)))
        }
        #expect(!order.becameIdle())
    }

    /// MapLibre keeps tiles that left the view, and draws one that is back over the others like a new one.
    @Test func aTileThatComesBackCountsAsNew() {
        let order = Order()
        order.covers(Self.view(4375, 2910.5), at: at(0))
        #expect(order.becameIdle())
        order.covers(Self.view(4374.5, 2910.5), at: at(10))
        #expect(!order.becameIdle())
        order.covers(Self.view(4375, 2910.5), at: at(20))
        #expect(order.becameIdle())
    }

    /// Every move may have brought a tile then, but an idle map has nothing new: a repair ends in an idle, too.
    @Test func whereTheTilesAreNotKnownEachMoveIsFollowedByOneRepair() {
        let order = Order()
        order.covers(nil, moved: false, at: at(0))
        #expect(order.becameIdle())
        for step in 1...3 {
            order.covers(nil, moved: false, at: at(step * 1_000))
            #expect(!order.becameIdle())
            order.covers(nil, at: at(step * 1_000 + 500))
            order.covers(nil, moved: false, at: at(step * 1_000 + 900))
            #expect(order.becameIdle())
        }
        // Back to a view whose tiles are known.
        order.covers(Self.view(4374.5, 2910.5), moved: false, at: at(5_000))
        #expect(order.becameIdle())
        order.covers(Self.view(4374.5, 2910.5), moved: false, at: at(6_000))
        #expect(!order.becameIdle())
    }

    /// Following the compass, a move ends 20 times a second. The repairs are bounded all the same.
    @Test func whereTheTilesAreNotKnownRepairsComeTwiceASecondAtMost() {
        let order = Order()
        var repairs = 0
        for time in stride(from: 0, to: 10_000, by: 50) {
            order.covers(nil, at: at(time))
            if order.moveEnded(at: at(time)) { repairs += 1 }
        }
        #expect((10...20).contains(repairs), "\(repairs)")
    }

    @Test func newMarkersNeedARepairInTheSameTiles() {
        let order = Order()
        order.covers(Self.view(4375, 2910.5), at: at(0))
        #expect(order.becameIdle())
        order.tilesWillCome(at: at(10))
        #expect(order.becameIdle())
    }

    /// On a map that never becomes idle a repair waits for the end of a move half a second after the tile was asked for,
    /// and is not repeated until another tile comes.
    @Test func aMapThatIsNeverIdleRepairsAtTheEndOfAMove() {
        let order = Order()
        order.covers(Self.view(4374.5, 2910.5), at: at(0))
        #expect(!order.moveEnded(at: at(499)))
        #expect(order.moveEnded(at: at(500)))
        #expect(!order.moveEnded(at: at(2_000)))
        order.covers(Self.view(4375, 2910.5), at: at(3_000))
        #expect(!order.moveEnded(at: at(3_100)))
        #expect(order.moveEnded(at: at(3_600)))
        #expect(!order.moveEnded(at: at(9_000)))
    }

    /// Tiles keep coming during one long move: the one asked for last gets its time too.
    @Test func theLastTileOfALongMoveIsNotForgotten() {
        let order = Order()
        order.covers(Self.view(4374.5, 2910.5), at: at(0))
        order.covers(Self.view(4375, 2910.5), at: at(1_000))
        #expect(order.moveEnded(at: at(1_100)))
        #expect(!order.moveEnded(at: at(1_200)))
        #expect(order.moveEnded(at: at(1_500)))
        #expect(!order.moveEnded(at: at(3_000)))
    }

    /// Something else keeps the map drawing, and asks at every step of its own: one repair for tiles that come one after the
    /// other, half a second after the last.
    @Test func aMapThatIsKeptDrawingRepairsOnceForABatchOfTiles() {
        let order = Order()
        order.covers(Self.view(4374.5, 2910.5), at: at(0))
        order.covers(Self.view(4375, 2910.5), at: at(300))
        let repairs = stride(from: 0, through: 5_000, by: 33).filter { order.tilesCame(at: at($0)) }
        #expect(repairs.count == 1)
        #expect(repairs.allSatisfy { (800..<850).contains($0) })
        #expect(!order.moveEnded(at: at(6_000)))
        // As after a repair at the end of a move: a tile may have taken longer.
        #expect(order.becameIdle())
        #expect(!order.tilesCame(at: at(9_000)))
    }

    /// A tile may take longer than half a second. Only an idle map is known to have them all.
    @Test func anIdleMapRepairsAgainAfterARepairDuringAMove() {
        let order = Order()
        order.covers(Self.view(4375, 2910.5), at: at(0))
        #expect(order.moveEnded(at: at(600)))
        #expect(order.becameIdle())
        #expect(!order.becameIdle())
    }

    @Test func onlyMarkersInTwoCoveredTilesCanLieInTheWrongOrder() {
        let order = Order()
        order.covers(Self.view(4375, 2910.5), at: at(0))
        let (left, right, outside) = (Self.place(4374.9, 2910.5), Self.place(4375.1, 2910.5), Self.place(4380, 2910.5))
        #expect(order.isAtStake(for: [left, outside, right], zoom: 13.4))
        #expect(!order.isAtStake(for: [left, left, outside], zoom: 13.4))
        #expect(!order.isAtStake(for: [right], zoom: 13.4))
        #expect(!order.isAtStake(for: [], zoom: 13.4))
        // Where the tiles are not known, any two.
        order.covers(nil, at: at(10))
        #expect(order.isAtStake(for: [left, outside], zoom: 13.4))
        #expect(!order.isAtStake(for: [left], zoom: 13.4))
    }
}
