#if canImport(MapLibre)
internal import MapLibre
import UIKit

/// MapLibre's view without its ornaments among its accessibility children, and with the app's markers among them.
///
/// `MLNMapView` answers the accessibility container calls with the compass and the attribution button whatever they
/// show, so the accessibility tree keeps both nodes while the map hides them, and VoiceOver could open MapLibre's own
/// credits sheet. This view leaves them and the logo out and passes every other child through in MapLibre's order:
/// the user's location, annotations and the map element itself. After them come the markers MapLibre drew, which
/// VoiceOver cannot otherwise reach: one element each, a button or, when the app sets no `onTap`, text, labelled with
/// the marker's `accessibilityLabel`, else its label, else the number or plate it shows, else its id, made by
/// ``markerElements`` and kept until ``invalidateMarkerElements()``.
///
/// While ``takesTouches`` is off, touches pass the view by and VoiceOver cannot move the map either: MapLibre makes the
/// user's location an adjustable button whose swipes zoom the map, so a ``LocationTextElement`` stands in for it.
final class OrnamentlessMapView: MLNMapView {
    /// Whether touches reach the map. Turning it off also ends a gesture under way: a finger already on the map would
    /// go on moving it. MapLibre would let the map coast after a gesture ended that way, so the coasting goes too.
    var takesTouches = true {
        didSet {
            isUserInteractionEnabled = takesTouches
            let rate: MLNMapViewDecelerationRate = takesTouches ? .normal : .immediate
            decelerationRate = rate.rawValue
            guard oldValue, !takesTouches else { return }
            // UIKit cancels the gesture of a recognizer that is switched off.
            for recognizer in gestureRecognizers ?? [] where recognizer.isEnabled {
                recognizer.isEnabled = false
                recognizer.isEnabled = true
            }
        }
    }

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
    private var locationText: LocationTextElement?

    /// Forgets the marker elements, after the camera or the markers changed; the next accessibility call makes them
    /// again.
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
                if !takesTouches, let location = child as? MLNUserLocationAnnotationView {
                    children.append(text(for: location))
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
    private func text(for location: MLNUserLocationAnnotationView) -> LocationTextElement {
        if let locationText, locationText.location === location { return locationText }
        let element = LocationTextElement(location, in: self)
        locationText = element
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

/// The user's location as VoiceOver reads it on a map that takes no touches: what MapLibre's view says and where it is,
/// as text. The view itself always answers as an adjustable button, whatever traits it is given.
final class LocationTextElement: UIAccessibilityElement {
    private(set) weak var location: MLNUserLocationAnnotationView?

    init(_ location: MLNUserLocationAnnotationView, in map: OrnamentlessMapView) {
        self.location = location
        super.init(accessibilityContainer: map)
        accessibilityTraits = [.staticText, .updatesFrequently]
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
