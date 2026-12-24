#if canImport(MapLibre)
import CoreLocation
internal import MapLibre
import UIKit

extension MaqsMapView.Coordinator {
    // MARK: Zoom and pan without a finger

    /// Where the next zoom or pan starts: where the running one ends, or where the camera is.
    private var stepStart: CameraTarget {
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
            zoomWhileFollowing(to: zoom)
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
        nextStep = target
        defer { nextStep = nil }
        mapView.setCenter(target.center, zoomLevel: target.zoom, animated: map?.seams.reducesMotion() != true)
    }

    /// Zooms at once and keeps following. The centre goes to the location in the same call, because a zoom alone would
    /// end MapLibre's move to the location partway, until the next fix. `setCamera` keeps following; `setCenter` stops it.
    private func zoomWhileFollowing(to zoom: Double) {
        guard let location = mapView.userLocation?.location else {
            mapView.setZoomLevel(zoom, animated: false)
            return
        }
        let camera = mapView.camera
        camera.centerCoordinate = location.coordinate
        camera.altitude = MLNAltitudeForZoomLevel(zoom, camera.pitch, location.coordinate.latitude, mapView.frame.size)
        if mapView.userTrackingMode == .followWithCourse, location.course >= 0 { camera.heading = location.course }
        mapView.setCamera(camera, animated: false)
    }

    /// Where the move that starts now ends, when that is known: a step's target, or for MapLibre's own move to the
    /// followed location the location at the zoom the move starts with. A long one zooms out on the way.
    func endOfStartingMove(_ reason: MLNCameraChangeReason) -> CameraTarget? {
        if let nextStep { return nextStep }
        guard mapView.userTrackingMode != .none, reason.contains(.programmatic),
              let location = mapView.userLocation?.location else { return nil }
        return CameraTarget(center: location.coordinate, zoom: mapView.zoomLevel)
    }
}
#endif
