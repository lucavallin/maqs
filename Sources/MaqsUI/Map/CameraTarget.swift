import CoreLocation
import Foundation

/// Where a zoom or a pan takes the camera. Pure, so it is tested on every platform.
struct CameraTarget: Sendable {
    /// The side of the whole world at zoom 0, in points: MapLibre's zoom counts 512-point tiles.
    private static let worldSide = 512.0

    var center: CLLocationCoordinate2D
    var zoom: Double

    /// The target `offset` points away on a map whose top faces `heading` degrees clockwise from north: a positive width
    /// is to the right, a positive height towards the bottom. The tilt plays no part, so opposite offsets cancel out. It
    /// stops at the top and bottom of the Web Mercator world and goes round at the antimeridian.
    func panned(by offset: CGSize, heading: Double) -> CameraTarget {
        let side = Self.worldSide * exp2(zoom)
        let right = Double(offset.width) / side, down = Double(offset.height) / side
        let angle = heading * .pi / 180
        // Web Mercator's square, 0 to 1, with y growing to the south.
        let x = (center.longitude + 180) / 360 + right * cos(angle) - down * sin(angle)
        let y = 0.5 - asinh(tan(center.latitude * .pi / 180)) / (2 * .pi) + right * sin(angle) + down * cos(angle)
        return CameraTarget(
            center: CLLocationCoordinate2D(
                latitude: atan(sinh(.pi * (1 - 2 * min(max(y, 0), 1)))) * 180 / .pi,
                longitude: (x - x.rounded(.down)) * 360 - 180),
            zoom: zoom)
    }
}
