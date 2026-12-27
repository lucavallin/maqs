import CoreGraphics

/// A marker MapLibre drew, as the map view reads it back from the style.
struct DrawnMarker: Equatable {
    var id: String
    /// The text under the marker, if any.
    var label: String?
    /// What VoiceOver says instead (`maqs_a11y`, ``MarkerAccessibility/spokenLabel(for:)``), if anything; empty to
    /// leave it out.
    var spokenLabel: String?
    /// Whether the app wants it read as text (`maqs_a11y_text`, ``MapMarker/readsAsText``).
    var readsAsText = false
    var isSelected: Bool
    /// Where its coordinate is, in the map view's coordinates.
    var point: CGPoint
    /// How far above that its middle is drawn, for a marker that stands on its coordinate.
    var lift: CGFloat = 0

    /// Where its middle is drawn.
    var center: CGPoint { CGPoint(x: point.x, y: point.y - lift) }
}

/// One marker as VoiceOver reaches it: a button over where it is drawn, or its label when nothing handles a tap on it.
struct MarkerAccessibilityItem: Equatable {
    var id: String
    /// The marker's spoken label, else its label, else its id.
    var label: String
    var isSelected: Bool
    /// Whether activating it taps the map: false when the app handles no tap or none on this marker, which then reads as
    /// text.
    var isActionable: Bool
    /// A ``MarkerAccessibility/side``-point square around the middle of the marker, in the map view's coordinates.
    var frame: CGRect
}

/// The accessibility elements for the markers MapLibre drew, which VoiceOver cannot see on its own: a button each, or
/// text when the app sets no `onTap` or the marker is to be read as text (``MapMarker/readsAsText``), labelled with the
/// marker's `accessibilityLabel`, else its label, else the number or plate it shows, else its id.
enum MarkerAccessibility {
    /// The button's side, the minimum hit area.
    static let side: CGFloat = 44

    /// One item per drawn marker inside `bounds`, in reading order (top to bottom, then left to right). A marker drawn
    /// in several tiles comes back from MapLibre once per tile and counts once; a marker whose spoken label is empty is
    /// left out. `isActionable` is whether the app handles a tap on the map.
    static func items(_ drawn: [DrawnMarker], in bounds: CGRect, isActionable: Bool) -> [MarkerAccessibilityItem] {
        var seen: Set<String> = []
        return drawn
            .filter { bounds.contains($0.center) && seen.insert($0.id).inserted && $0.spokenLabel != "" }
            .sorted { ($0.center.y, $0.center.x) < ($1.center.y, $1.center.x) }
            .map { marker in
                MarkerAccessibilityItem(
                    id: marker.id, label: marker.spokenLabel ?? marker.label ?? marker.id, isSelected: marker.isSelected,
                    isActionable: isActionable && !marker.readsAsText,
                    frame: CGRect(x: marker.center.x - side / 2, y: marker.center.y - side / 2, width: side, height: side))
            }
    }
}

#if canImport(UIKit)
extension MarkerAccessibility {
    /// What the marker's data carries for VoiceOver: the app's ``MapMarker/accessibilityLabel``, else, for a marker
    /// with no label, the number or plate text it shows, so VoiceOver does not read its id, which may be a UUID; for an
    /// artwork its label, which the map does not draw. `nil` leaves the label, else the id, to
    /// ``items(_:in:isActionable:)``.
    static func spokenLabel(for marker: MapMarker) -> String? {
        if let spoken = marker.accessibilityLabel { return spoken }
        if case .artwork = marker.content { return marker.label?.isEmpty == true ? nil : marker.label }
        guard marker.label == nil else { return nil }
        switch marker.content {
        case .count(let number): return MarkerImages.countText(number)
        case .plate(let text): return text.isEmpty ? nil : text
        case .dot, .image, .symbol, .artwork: return nil
        }
    }
}
#endif
