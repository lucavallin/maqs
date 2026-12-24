import CoreLocation
import MaqsCore
import SwiftUI

/// Where a still picture looks and which pixels it has. Pure, so it is tested on every platform.
///
/// MapLibre's snapshotter draws whole points and at least 64 a side, so the map is drawn at ``renderSize`` and the
/// picture cut out of its middle, in whole pixels.
struct SnapshotCamera: Sendable {
    /// The side of the whole world at zoom 0, in points: MapLibre's zoom counts 512-point tiles.
    private static let worldSide = 512.0
    private static let zooms = 0.0...22.0
    /// The zoom of a box of a single point.
    private static let pointZoom = 15.0
    /// The closest a box is fitted. Without it a track of a few metres is a picture of a doorstep.
    private static let closestFit = 17.0
    private static let sides = 1.0...4096.0
    private static let smallestRender = 64.0

    /// The picture's size in points: whole pixels at ``scale``.
    let size: CGSize
    let scale: Double
    /// What MapLibre draws, in points.
    let renderSize: CGSize
    /// Where the picture's top left corner is on what MapLibre draws, in points.
    let origin: CGPoint
    let center: CLLocationCoordinate2D
    let zoom: Double

    /// Looks at `center`. Throws ``MapError/invalidSnapshotRequest`` for a coordinate off the earth, a zoom that is not
    /// finite, or a size or scale out of range.
    init(center: CLLocationCoordinate2D, zoom: Double, size: CGSize, scale: Double) throws(MapError) {
        guard center.isOnEarth, zoom.isFinite else { throw .invalidSnapshotRequest }
        try self.init(worldCenter: Self.world(center), zoom: zoom, size: size, scale: scale)
    }

    /// Fits `bounds` inside `insets`, no closer than zoom 17, a single point at 15; an inset that is negative or
    /// not finite counts as none. Throws
    /// ``MapError/invalidSnapshotRequest`` for a box that is inverted or off the earth, insets that leave no room, or a
    /// size or scale out of range.
    init(bounds: BoundingBox, insets: EdgeInsets, size: CGSize, scale: Double) throws(MapError) {
        let southWest = CLLocationCoordinate2D(latitude: bounds.minLat, longitude: bounds.minLon)
        let northEast = CLLocationCoordinate2D(latitude: bounds.maxLat, longitude: bounds.maxLon)
        func usable(_ value: CGFloat) -> Double { value.isFinite ? max(value, 0) : 0 }
        let (left, right) = (usable(insets.leading), usable(insets.trailing))
        let (top, bottom) = (usable(insets.top), usable(insets.bottom))
        let room = CGSize(width: size.width - left - right, height: size.height - top - bottom)
        guard southWest.isOnEarth, northEast.isOnEarth, bounds.minLat <= bounds.maxLat, bounds.minLon <= bounds.maxLon,
              room.width > 0, room.height > 0 else { throw .invalidSnapshotRequest }
        let (low, high) = (Self.world(southWest), Self.world(northEast))
        // A side of no length fits at any zoom: log2 of infinity.
        let fit = min(log2(room.width / Self.worldSide / (high.x - low.x)), log2(room.height / Self.worldSide / (low.y - high.y)))
        let zoom = Self.usable(zoom: fit.isFinite ? min(fit, Self.closestFit) : Self.pointZoom, height: size.height)
        // The box goes in the middle of the room, which the insets move away from the picture's.
        let side = Self.worldSide * exp2(zoom)
        let middle = CGPoint(x: (low.x + high.x) / 2 + (right - left) / 2 / side,
                             y: (low.y + high.y) / 2 + (bottom - top) / 2 / side)
        try self.init(worldCenter: middle, zoom: zoom, size: size, scale: scale)
    }

    private init(worldCenter: CGPoint, zoom: Double, size: CGSize, scale: Double) throws(MapError) {
        let width = (size.width * scale).rounded(), height = (size.height * scale).rounded()
        guard (1...3).contains(scale), Self.sides.contains(width), Self.sides.contains(height) else {
            throw .invalidSnapshotRequest
        }
        self.size = CGSize(width: width / scale, height: height / scale)
        self.scale = scale
        renderSize = CGSize(width: max(size.width.rounded(.up), Self.smallestRender),
                            height: max(size.height.rounded(.up), Self.smallestRender))
        origin = CGPoint(x: ((renderSize.width * scale - width) / 2).rounded(.down) / scale,
                         y: ((renderSize.height * scale - height) / 2).rounded(.down) / scale)
        // MapLibre itself moves or zooms in a view that would show more than the world's height; the same is worked out
        // here so that `point(for:)` agrees with what it draws.
        let usable = Self.usable(zoom: zoom, height: renderSize.height)
        let half = min(renderSize.height / 2 / (Self.worldSide * exp2(usable)), 0.5)
        let (x, y) = (worldCenter.x, min(max(worldCenter.y, half), 1 - half))
        self.zoom = usable
        center = CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - 2 * y))) * 180 / .pi,
                                        longitude: (x - x.rounded(.down)) * 360 - 180)
    }

    /// Where `coordinate` is on the picture, in points, the shorter way round the earth from the picture's centre.
    func point(for coordinate: CLLocationCoordinate2D) -> CGPoint {
        let side = Self.worldSide * exp2(zoom)
        let (place, middle) = (Self.world(coordinate), Self.world(center))
        let across = place.x - middle.x
        return CGPoint(x: (across - across.rounded()) * side + renderSize.width / 2 - origin.x,
                       y: (place.y - middle.y) * side + renderSize.height / 2 - origin.y)
    }

    private static func usable(zoom: Double, height: Double) -> Double {
        max(min(max(zoom, zooms.lowerBound), zooms.upperBound), log2(height / worldSide))
    }

    /// Web Mercator's square, 0 to 1, with y growing to the south; a latitude beyond its edge counts as the edge.
    private static func world(_ coordinate: CLLocationCoordinate2D) -> CGPoint {
        let y = 0.5 - asinh(tan(coordinate.latitude * .pi / 180)) / (2 * .pi)
        return CGPoint(x: (coordinate.longitude + 180) / 360, y: min(max(y, 0), 1))
    }
}
