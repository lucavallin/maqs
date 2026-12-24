#if canImport(MapLibre)
internal import MapLibre
import UIKit

extension MaqsMapView.Coordinator {
    // MARK: Zoom and pan without a finger

    /// Where the next zoom or pan starts: where the running one ends, or where the camera is.
    private var stepStart: CameraTarget {
        cameraStep ?? CameraTarget(center: mapView.centerCoordinate, zoom: mapView.zoomLevel)
    }

    /// Only `setZoomLevel` keeps MapLibre following; `setCenter` would stop it.
    func zoom(by levels: Double) {
        var target = stepStart
        target.zoom = min(max(target.zoom + levels, mapView.minimumZoomLevel), mapView.maximumZoomLevel)
        if cameraMayAnimate {
            step(to: target)
        } else {
            mapView.setZoomLevel(target.zoom, animated: false)
        }
    }

    func pan(by offset: CGSize) {
        step(to: stepStart.panned(by: offset, heading: mapView.direction))
    }

    private func step(to target: CameraTarget) {
        // MapLibre ignores a call to where the camera already is and lets the running move go on, so a zoom out right
        // after a zoom in would be lost. It has no call to end a move; a zoom that differs by a hair does.
        if cameraStep != nil { mapView.setZoomLevel(mapView.zoomLevel.nextUp, animated: false) }
        let animated = map?.seams.reducesMotion() != true
        mapView.setCenter(target.center, zoomLevel: target.zoom, animated: animated)
        // Set last: ending a move, inside the calls above, clears it.
        cameraStep = animated ? target : nil
    }
}
#endif
