#if canImport(MapLibre)
import CoreLocation
internal import MapLibre
import UIKit

extension MaqsMapView.Coordinator {
    // MARK: Zoom and pan without a finger

    /// Where the running move ends, when it is one that a zoom or a pan adds to.
    var cameraStep: CameraTarget? {
        guard case .to(let target)? = cameraMove else { return nil }
        return target
    }

    /// Where the next zoom or pan starts: where the running one ends, or where the camera is.
    var stepStart: CameraTarget {
        cameraStep ?? CameraTarget(center: mapView.centerCoordinate, zoom: mapView.zoomLevel)
    }

    func zoom(by levels: Double) {
        let start = stepStart
        let zoom = withinLimits(start.zoom + levels)
        // At a limit nothing changes, and a move that runs goes on.
        guard zoom != start.zoom else { return }
        if mapView.userTrackingMode == .none {
            step(to: CameraTarget(center: start.center, zoom: zoom))
        } else {
            setCameraWhileFollowing(CameraTarget(center: start.center, zoom: zoom))
        }
    }

    func pan(by offset: CGSize) {
        step(to: stepStart.panned(by: offset, heading: mapView.direction))
    }

    func show(_ coordinate: CLLocationCoordinate2D, zoom: Double?) {
        step(to: CameraTarget(center: coordinate, zoom: withinLimits(zoom ?? stepStart.zoom)))
    }

    private func withinLimits(_ zoom: Double) -> Double {
        min(max(zoom, mapView.minimumZoomLevel), mapView.maximumZoomLevel)
    }

    /// Moves to `target` and stops following.
    private func step(to target: CameraTarget) {
        // MapLibre ignores a call to where the camera already is and lets the running move go on, so a zoom out right
        // after a zoom in would be lost. It has no call to end a move; a zoom that differs by a hair does.
        if cameraStep != nil { mapView.setZoomLevel(mapView.zoomLevel.nextUp, animated: false) }
        // `regionWillChangeWith` takes it, inside the call, when a move really starts.
        nextMove = .to(target)
        defer { nextMove = nil }
        mapView.setCenter(target.center, zoomLevel: target.zoom, animated: glides)
    }

    /// Turns, tilts or zooms the map at once and keeps following; `setCenter` would stop it. While MapLibre follows, each
    /// location or heading update cancels a running animation and drops its pitch and zoom, so none is made.
    ///
    /// The centre goes to the location in the same call, because the change would end MapLibre's move there partway, until
    /// the next fix. Before the first fix it goes to `target`'s, where the move that runs ends.
    func setCameraWhileFollowing(_ target: CameraTarget, heading: Double? = nil, pitch: Double? = nil) {
        guard canFitBounds else { return }
        let location = mapView.userLocation?.location
        let center = location?.coordinate ?? target.center
        let camera = mapView.camera
        camera.centerCoordinate = center
        if let pitch { camera.pitch = pitch }
        camera.altitude = MLNAltitudeForZoomLevel(target.zoom, camera.pitch, center.latitude, mapView.frame.size)
        if let heading {
            camera.heading = heading
        } else if mapView.userTrackingMode == .followWithCourse, let course = location?.course, course >= 0 {
            camera.heading = course
        }
        // Named, so that this move is not taken for MapLibre's flight to the location.
        nextMove = .to(CameraTarget(center: center, zoom: target.zoom))
        defer { nextMove = nil }
        mapView.setCamera(camera, animated: false)
    }

    /// Where the move that starts now ends, when that is known: where the call being made goes, or for MapLibre's own
    /// move to the followed location the location at the zoom the move ends with. A long one zooms out on the way.
    func endOfStartingMove(_ reason: MLNCameraChangeReason) -> CameraMove? {
        if let nextMove { return nextMove }
        let mode = mapView.userTrackingMode
        guard mode != .none, reason.contains(.programmatic),
              let location = mapView.userLocation?.location else { return nil }
        let isFlight = startsWithAFlight(mode) && (mode == .followWithCourse || isAway(from: location.coordinate))
        if isFlight { flownMode = mode }
        let zoomsIn = isFlight && mapView.zoomLevel < Self.lowestZoomAFlightKeeps
        return .to(CameraTarget(center: location.coordinate,
                                zoom: zoomsIn ? withinLimits(Self.zoomOfAFlightFromBelow) : mapView.zoomLevel))
    }

    /// `MLNMinimumZoomLevelForUserTracking` and `MLNDefaultZoomLevelForUserTracking` in `MLNMapView.mm` at `ios-v7.1.0`.
    private static let lowestZoomAFlightKeeps = 10.5
    private static let zoomOfAFlightFromBelow = 14.0

    /// Whether the map is a point or more from having `coordinate` in its middle. When it is not, MapLibre does not move to
    /// the location, except to turn to the course (`userLocationUpdateIsSignificant`), and what moves the map is a turn to
    /// the heading. The middle is that of the content insets as they are set now: when they change, the map's centre is
    /// still drawn in the middle of the old ones as the move there starts.
    private func isAway(from coordinate: CLLocationCoordinate2D) -> Bool {
        let place = mapView.convert(coordinate, toPointTo: mapView)
        let content = mapView.bounds.inset(by: mapView.contentInset)
        return abs(place.x - content.midX) >= 1 || abs(place.y - content.midY) >= 1
    }

    /// Whether a new mode the app asks for may fly to the location: the first time, and again from a flight that still runs,
    /// which would otherwise end at the zoom it is passing. After that MapLibre glides there and the map keeps its zoom; a
    /// flight from below ``lowestZoomAFlightKeeps`` would zoom in.
    var mayFly: Bool {
        guard mapView.userTrackingMode != .none, flownMode != .none else { return true }
        return cameraStep.map { abs($0.zoom - mapView.zoomLevel) > 0.01 } ?? false
    }

    /// Whether MapLibre's next move to the location in `mode` is its flight. Turning to the heading from another mode that
    /// has flown needs none.
    func startsWithAFlight(_ mode: MLNUserTrackingMode) -> Bool {
        mode == .followWithHeading ? flownMode == .none : mode != flownMode
    }
}
#endif
