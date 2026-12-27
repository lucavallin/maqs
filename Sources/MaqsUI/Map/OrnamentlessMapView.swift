#if canImport(MapLibre)
internal import MapLibre
import UIKit

/// MapLibre's view without its ornaments among its accessibility children, and with the app's markers among them.
///
/// `MLNMapView` answers the accessibility container calls with the compass and the attribution button whatever they
/// show, so the accessibility tree keeps both nodes while the map hides them, and VoiceOver could open MapLibre's own
/// credits sheet. This view leaves them and the logo out and passes every other child through in MapLibre's order:
/// the user's location, annotations and the map element itself. After them come the markers MapLibre drew, which
/// VoiceOver cannot otherwise reach: one element each, a button or, when the app sets no `onTap` or says so for the
/// marker, text, labelled with the marker's `accessibilityLabel`, else its label, else the number or plate it shows, else
/// its id, made by ``markerElements`` and kept until ``invalidateMarkerElements()``.
///
/// While ``takesTouches`` is off, touches pass the view by and VoiceOver cannot move the map either: MapLibre makes the
/// user's location an adjustable button whose swipes zoom the map, so a ``LocationElement`` stands in for it, as it does
/// while ``gestures`` has no zoom.
final class OrnamentlessMapView: MLNMapView {
    /// Whether touches reach the map. Turning it off also ends a gesture under way: a finger already on the map would
    /// go on moving it. MapLibre would let the map coast after a gesture ended that way, so the coasting goes too.
    var takesTouches = true {
        didSet {
            isUserInteractionEnabled = takesTouches
            let rate: MLNMapViewDecelerationRate = takesTouches ? .normal : .immediate
            decelerationRate = rate.rawValue
            if oldValue, !takesTouches { endGestures() }
        }
    }

    /// Ends the gestures under way where they are, without coasting.
    private func endGestures() {
        let rate = decelerationRate
        decelerationRate = MLNMapViewDecelerationRate.immediate.rawValue
        // UIKit cancels the gesture of a recognizer that is switched off.
        for recognizer in gestureRecognizers ?? [] where recognizer.isEnabled {
            recognizer.isEnabled = false
            recognizer.isEnabled = true
        }
        decelerationRate = rate
    }

    /// MapLibre stops the camera at any touch, a tap too, and following with it while the map still flies to the location.
    /// On a map without the pan a touch does neither. A gesture that is left still stops the camera, but not following: a
    /// flight it stops ends partway, the next location takes the middle of the map the rest of the way, and the zoom stays
    /// what the flight had reached.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard gestures.contains(.pan) else { return }
        super.touchesBegan(touches, with: event)
    }

    /// The gestures the user has while ``takesTouches`` is on. MapLibre has a switch for each, but the
    /// gestures left on still do some of what is off. That is taken from them here, in ``touchesBegan(_:with:)`` and in
    /// the delegate's answer to a pinch.
    var gestures: MapGestures = .all {
        didSet {
            // First, and also when only a gesture is added. MapLibre ignores what the recognizer of a gesture that is off
            // reports, the end of one under way too, and then waits for it and reports no camera again. And a pinch under
            // way would go on about another point than before, which moves the map by up to half a screen.
            endGestures()
            isScrollEnabled = gestures.contains(.pan)
            isZoomEnabled = gestures.contains(.zoom)
            isRotateEnabled = gestures.contains(.rotate)
            isPitchEnabled = gestures.contains(.tilt)
            // A pinch drags the map along with the fingers, unless it goes about the middle.
            anchorRotateOrZoomGesturesToCenterCoordinate = !gestures.contains(.pan)
            // Any gesture that ends this close to north turns the map there.
            toleranceForSnappingToNorth = gestures.contains(.rotate) ? Self.northTolerance : 0
        }
    }

    /// MapLibre's default for ``toleranceForSnappingToNorth``, in degrees.
    private static let northTolerance: CGFloat = 7

    /// Never on while ``takesTouches`` is off. MapLibre switches it off and on again itself when it turns a rotated map
    /// below zoom 3 to north, on a location update too, which would give the map its gestures back.
    override var isUserInteractionEnabled: Bool {
        get { super.isUserInteractionEnabled }
        set { super.isUserInteractionEnabled = newValue && takesTouches }
    }

    /// Called after every layout, once MapLibre has the view's new size.
    var onLayout: () -> Void = {}

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout()
    }

    /// Makes the accessibility elements of the markers drawn now.
    var markerElements: () -> [Any] = { [] }
    private var cachedMarkerElements: [Any]?
    private var locationElement: LocationElement?

    /// Forgets the marker elements, after a frame was drawn or the camera or the markers changed; the next accessibility
    /// call makes them again.
    func invalidateMarkerElements() {
        cachedMarkerElements = nil
    }

    /// MapLibre's accessibility children without the ornaments, read again on every call: MapLibre's own list
    /// changes as the location, annotations and callouts come and go.
    private var accessibleChildren: [Any] {
        let ornaments: [UIView] = [compassView, attributionButton, logoView]
        let count = super.accessibilityElementCount()
        var children: [Any] = []
        if count != NSNotFound {
            for index in 0..<max(count, 0) {
                guard let child = super.accessibilityElement(at: index) else { continue }
                if ornaments.contains(where: { $0 === child as AnyObject }) { continue }
                if !takesTouches || !gestures.contains(.zoom), let location = child as? MLNUserLocationAnnotationView {
                    children.append(element(for: location))
                } else {
                    children.append(child)
                }
            }
        }
        let markers = cachedMarkerElements ?? markerElements()
        cachedMarkerElements = markers
        return children + markers
    }

    /// The same element for as long as MapLibre keeps the view, so VoiceOver does not lose its place.
    private func element(for location: MLNUserLocationAnnotationView) -> LocationElement {
        if let locationElement, locationElement.location === location { return locationElement }
        let element = LocationElement(location, in: self)
        locationElement = element
        return element
    }

    override func accessibilityElementCount() -> Int {
        accessibleChildren.count
    }

    override func accessibilityElement(at index: Int) -> Any? {
        let children = accessibleChildren
        return children.indices.contains(index) ? children[index] : nil
    }

    override func index(ofAccessibilityElement element: Any) -> Int {
        accessibleChildren.firstIndex { $0 as AnyObject === element as AnyObject } ?? NSNotFound
    }
}

/// The user's location as VoiceOver reads it on a map it cannot zoom: what MapLibre's view says and where it is, as a
/// button that taps it or, on a map that takes no touches, as text. The view itself always answers as an adjustable button,
/// whatever traits it is given.
final class LocationElement: UIAccessibilityElement {
    private(set) weak var location: MLNUserLocationAnnotationView?
    private weak var map: OrnamentlessMapView?

    init(_ location: MLNUserLocationAnnotationView, in map: OrnamentlessMapView) {
        self.location = location
        self.map = map
        super.init(accessibilityContainer: map)
    }

    // Read on every call: the element outlives a change of `takesTouches`.
    override var accessibilityTraits: UIAccessibilityTraits {
        get { [map?.takesTouches == true ? .button : .staticText, .updatesFrequently] }
        set {}
    }

    // Read from the view on every call: it moves, and its coordinate is its value.
    override var accessibilityLabel: String? {
        get { location?.accessibilityLabel }
        set {}
    }

    override var accessibilityValue: String? {
        get { location?.accessibilityValue }
        set {}
    }

    override var accessibilityFrame: CGRect {
        get { location.map { UIAccessibility.convertToScreenCoordinates($0.bounds, in: $0) } ?? .zero }
        set {}
    }
}

/// A drawn marker as VoiceOver reaches it: activating it taps the map on the marker; with no action it is text, and
/// activation is not handled.
final class MarkerAccessibilityElement: UIAccessibilityElement {
    var onActivate: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        guard let onActivate else { return false }
        onActivate()
        return true
    }
}
#endif
