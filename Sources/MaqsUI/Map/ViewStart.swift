import MaqsCore

/// What a new view of a map starts with: where the last one looked or was going, and whether it had flown to the
/// location the map follows. The map keeps it, because SwiftUI makes a new view whenever a map comes back on screen.
struct ViewStart: Sendable {
    var target: CameraTarget
    var heading: Double
    var pitch: Double
    /// MapLibre flies to the location once, and a view that goes on following must not fly again.
    var hasFlownToLocation = false

    init(_ camera: MapCamera) {
        target = CameraTarget(center: camera.center, zoom: camera.zoom)
        heading = camera.heading
        pitch = camera.pitch
    }

    /// The same once `move` has ended. A box is not known as a camera, because it depends on the view's size.
    func after(_ move: CameraMove?) -> ViewStart {
        var start = self
        switch move {
        case .to(let target)?: start.target = target
        case .turn(let heading, let pitch)?:
            start.heading = heading ?? start.heading
            start.pitch = pitch ?? start.pitch
        case .box?, nil: break
        }
        return start
    }
}

/// Where a camera move that runs is going, as far as the map knows.
enum CameraMove: Sendable {
    /// A step, a place shown, or MapLibre's own move to the followed location.
    case to(CameraTarget)
    /// A box to fit in the view.
    case box(BoundingBox)
    /// A turn or a tilt around the centre; `nil` for what stays.
    case turn(heading: Double?, pitch: Double?)
}
