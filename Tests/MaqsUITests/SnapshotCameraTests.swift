import CoreLocation
import MaqsCore
import SwiftUI
import Testing

@testable import MaqsUI

/// Where a still picture looks. At zoom 2 the world is 2,048 points wide, so 512 points are a quarter of it.
@Suite struct SnapshotCameraTests {
    private static let size = CGSize(width: 300, height: 200)
    private static let box = BoundingBox(minLon: 12.21, minLat: 46.08, maxLon: 12.29, maxLat: 46.13)

    private func at(_ lat: Double, _ lon: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    private func fit(_ box: BoundingBox, _ insets: EdgeInsets = EdgeInsets(), size: CGSize = size) throws -> SnapshotCamera {
        try SnapshotCamera(bounds: box, insets: insets, size: size, scale: 2)
    }

    private func corners(_ box: BoundingBox, on camera: SnapshotCamera) -> CGRect {
        let topLeft = camera.point(for: at(box.maxLat, box.minLon))
        let bottomRight = camera.point(for: at(box.minLat, box.maxLon))
        return CGRect(x: topLeft.x, y: topLeft.y, width: bottomRight.x - topLeft.x, height: bottomRight.y - topLeft.y)
    }

    private func isClose(_ a: CGPoint, _ x: Double, _ y: Double) -> Bool {
        abs(a.x - x) < 1e-6 && abs(a.y - y) < 1e-6
    }

    @Test func aCentreAndAZoomPutPlacesOnTheProjection() throws {
        let camera = try SnapshotCamera(center: at(0, 0), zoom: 2, size: CGSize(width: 1024, height: 600), scale: 1)
        #expect(camera.zoom == 2)
        #expect(isClose(camera.point(for: at(0, 0)), 512, 300))
        #expect(isClose(camera.point(for: at(0, 45)), 768, 300))
        #expect(isClose(camera.point(for: at(66.513_260_443_111_86, 0)), 512, -212))
    }

    /// The box touches the insets on its longer side and sits in the middle on the other.
    @Test func aBoxFitsInsideItsInsets() throws {
        let camera = try fit(Self.box, EdgeInsets(top: 10, leading: 30, bottom: 20, trailing: 40))
        let drawn = corners(Self.box, on: camera)
        #expect(abs(drawn.height - 170) < 1e-3 || abs(drawn.width - 230) < 1e-3)
        #expect(drawn.width <= 230.001 && drawn.height <= 170.001)
        #expect(abs(drawn.midX - (30 + 115)) < 1e-3)
        #expect(abs(drawn.midY - (10 + 85)) < 1e-3)
    }

    @Test func insetsThatAreNoLengthsCountAsNone() throws {
        let plain = try fit(Self.box)
        let odd = try fit(Self.box, EdgeInsets(top: -10, leading: .nan, bottom: .infinity, trailing: -1))
        #expect(odd.zoom == plain.zoom && odd.center.latitude == plain.center.latitude)
    }

    @Test(arguments: [
        BoundingBox(minLon: 12.25, minLat: 46.1, maxLon: 12.25, maxLat: 46.1),
        BoundingBox(minLon: 0, minLat: 0, maxLon: 0, maxLat: 0),
    ])
    func aSinglePointAndAnEmptyBoxGetZoom15(_ box: BoundingBox) throws {
        let camera = try fit(box)
        #expect(camera.zoom == 15)
        #expect(isClose(camera.point(for: at(box.minLat, box.minLon)), 150, 100))
    }

    /// A box a few metres wide is no closer than 17: closer there is hardly a street to tell the place by.
    @Test func aTinyBoxIsNoCloserThanZoom17() throws {
        #expect(try fit(BoundingBox(minLon: 12.25, minLat: 46.1, maxLon: 12.25001, maxLat: 46.10001)).zoom == 17)
        #expect(try fit(BoundingBox(minLon: 12.25, minLat: 46.1, maxLon: 12.25, maxLat: 46.10001)).zoom == 17)
    }

    /// A line due north has a box of no width, and still fits by its height.
    @Test func aBoxWithOneSideStillFits() throws {
        let north = BoundingBox(minLon: 12.25, minLat: 46.08, maxLon: 12.25, maxLat: 46.13)
        #expect(abs(corners(north, on: try fit(north)).height - 200) < 1e-3)
        let east = BoundingBox(minLon: 12.21, minLat: 46.1, maxLon: 12.29, maxLat: 46.1)
        #expect(abs(corners(east, on: try fit(east)).width - 300) < 1e-3)
    }

    @Test func theZoomStaysOnTheMapsScale() throws {
        #expect(try SnapshotCamera(center: at(46, 12), zoom: 30, size: Self.size, scale: 2).zoom == 22)
        #expect(try SnapshotCamera(center: at(46, 12), zoom: -3, size: Self.size, scale: 2).zoom == 0)
        // A picture taller than the world at zoom 0 zooms in until the world fills it, as MapLibre does.
        #expect(try SnapshotCamera(center: at(0, 0), zoom: 0, size: CGSize(width: 100, height: 1024), scale: 2).zoom == 1)
    }

    /// MapLibre never shows past the ends of the world, so near a pole the place asked for is not in the middle.
    @Test func nearAPoleThePictureStopsAtTheEdgeOfTheWorld() throws {
        let camera = try SnapshotCamera(center: at(89, 0), zoom: 2, size: Self.size, scale: 2)
        #expect(abs(camera.point(for: at(85.051_128_779_806_6, 0)).y) < 1e-3)
    }

    @Test func aPlaceAcrossTheAntimeridianIsTheShortWayRound() throws {
        let camera = try SnapshotCamera(center: at(0, 179), zoom: 2, size: Self.size, scale: 2)
        #expect(abs(camera.point(for: at(0, -179)).x - (150 + 2048.0 / 180)) < 1e-6)
    }

    /// MapLibre draws at least 64 whole points a side; the picture is cut out of the middle in whole pixels.
    @Test func aSmallOrOddSizeIsCutOutOfALargerDrawing() throws {
        let camera = try SnapshotCamera(center: at(46, 12), zoom: 10, size: CGSize(width: 40, height: 100.5), scale: 2)
        #expect(camera.renderSize == CGSize(width: 64, height: 101))
        #expect(camera.size == CGSize(width: 40, height: 100.5))
        #expect(camera.origin == CGPoint(x: 12, y: 0))
        #expect(isClose(camera.point(for: at(46, 12)), 20, 50.5))
    }

    @Test(arguments: [
        (CGSize(width: 0, height: 100), 2.0), (CGSize(width: 100, height: -1), 2), (CGSize(width: 0.1, height: 100), 2),
        (CGSize(width: 4097, height: 100), 1), (CGSize(width: 100, height: 1366), 3), (CGSize(width: CGFloat.nan, height: 100), 2),
        (CGSize(width: CGFloat.infinity, height: 100), 2), (CGSize(width: 100, height: 100), 0.5),
        (CGSize(width: 100, height: 100), 3.5), (CGSize(width: 100, height: 100), .nan),
    ])
    func aSizeOfZeroOrTooLargeIsRefused(_ size: CGSize, _ scale: Double) {
        #expect(throws: MapError.invalidSnapshotRequest) {
            try SnapshotCamera(center: at(46, 12), zoom: 10, size: size, scale: scale)
        }
        #expect(throws: MapError.invalidSnapshotRequest) {
            try SnapshotCamera(bounds: Self.box, insets: EdgeInsets(), size: size, scale: scale)
        }
    }

    @Test func theLargestSizeIsAccepted() throws {
        #expect(try SnapshotCamera(center: at(46, 12), zoom: 10, size: CGSize(width: 4096, height: 1), scale: 1).size.width == 4096)
    }

    @Test func aPlaceThatIsNoneIsRefused() {
        for (center, zoom) in [(at(91, 0), 10.0), (at(.nan, 0), 10), (at(46, 12), .nan), (at(46, 12), .infinity)] {
            #expect(throws: MapError.invalidSnapshotRequest) {
                try SnapshotCamera(center: center, zoom: zoom, size: Self.size, scale: 2)
            }
        }
        let inverted = BoundingBox(minLon: 13, minLat: 46, maxLon: 12, maxLat: 47)
        let offEarth = BoundingBox(minLon: 13, minLat: 46, maxLon: 190, maxLat: 47)
        for box in [inverted, offEarth] {
            #expect(throws: MapError.invalidSnapshotRequest) { try fit(box) }
        }
        #expect(throws: MapError.invalidSnapshotRequest) {
            try fit(Self.box, EdgeInsets(top: 0, leading: 200, bottom: 0, trailing: 100))
        }
    }
}
