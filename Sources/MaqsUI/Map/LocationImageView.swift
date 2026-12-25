#if canImport(MapLibre)
import CoreLocation
internal import MapLibre
import UIKit

/// The user's location as the app's own image, in place of MapLibre's dot. It lies flat on the screen: MapLibre moves the
/// view with the map, but neither turns nor tilts it. Its superclass makes what VoiceOver reads.
final class LocationImageView: MLNUserLocationAnnotationView {
    /// Made with a frame, not a reuse identifier: only that initialiser sets up the coordinate VoiceOver reads.
    init(_ image: AppImage) {
        super.init(frame: .zero)
        show(image)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    /// Draws `image`, with the middle of its alignment rect on the location.
    func show(_ image: AppImage) {
        let place = center
        let drawn = image.drawn()
        layer.contents = drawn.cgImage
        layer.contentsScale = drawn.scale
        bounds.size = image.size
        centerOffset = CGVector(dx: image.size.width / 2 - image.alignmentRect.midX,
                                dy: image.size.height / 2 - image.alignmentRect.midY)
        // `center` leaves the offset out, and a new offset alone does not move the view: MapLibre would, at its next frame.
        center = place
    }
}

extension MaqsMapView.Coordinator {
    // MARK: The app's own image for the location

    /// The app's image in the map's scheme; nil without one, and for one of no size.
    var userLocationImage: AppImage? {
        map?.userLocationImage.flatMap { AppImage($0, dark: styleLoad.isDark) }
    }

    /// Draws the location with the map's image, or as MapLibre's dot without one. While the location is off there is
    /// nothing to do: MapLibre asks for its view when it turns on.
    func showUserLocationImage() {
        guard map != nil, let location = mapView.userLocation, mapView.showsUserLocation else { return }
        switch (mapView.view(for: location) as? LocationImageView, userLocationImage) {
        case (let view?, let image?): view.show(image)
        case (nil, nil): break
        case (_?, nil), (nil, _?): replaceLocationView(at: location.location)
        }
    }

    /// Has MapLibre ask for the location's view again, which it does only when the location turns on. Turning it off
    /// forgets the last fix, `fix`, and stops following, so both come back: without another flight, unless one was still
    /// to come.
    private func replaceLocationView(at fix: CLLocation?) {
        // MapLibre's own mode: before the first layout it follows nothing yet, whatever the map is to do later.
        let mode = mapView.userTrackingMode
        let flies = startsWithAFlight(mode)
        let move = mode == .none ? nil : cameraStep
        mapView.showsUserLocation = false
        mapView.showsUserLocation = true
        if mode != .none { mapView.setUserTrackingMode(mode, animated: flies, completionHandler: nil) }
        // Without a fix MapLibre has nowhere to go yet, and a move that runs goes on.
        guard let fix, let manager = mapView.locationManager else { return }
        // The delegate is the map view: this is how a location manager hands it a fix.
        manager.delegate?.locationManager(manager, didUpdate: [fix])
        // From here MapLibre glides to the fix at the zoom it is passing, which a flight changes on its way.
        if let move, abs(move.zoom - mapView.zoomLevel) > 0.01 { setCameraWhileFollowing(move) }
    }
}
#endif
