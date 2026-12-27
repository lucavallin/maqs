#if canImport(UIKit)
import CoreLocation

/// A marker the app asks the map to draw.
///
/// A marker with a non-finite or out-of-range coordinate is not drawn. Markers with the same `id` replace each other:
/// the last one wins.
///
/// Markers without a ``rank`` are drawn in the order of the array, the last on top, and the selected one above them
/// all.
public struct MapMarker: Identifiable, Sendable {
    /// The app's own identifier for the marker.
    public let id: String
    /// Where the marker is.
    public let coordinate: CLLocationCoordinate2D
    /// What the marker shows.
    public let content: MarkerContent
    /// A text under the marker, if any. Under a ``MarkerContent/artwork(_:)`` it is not drawn, and VoiceOver reads it.
    public let label: String?
    /// Whether the marker is drawn muted, for something that is not part of the current choice: grey, or a
    /// ``MarkerContent/artwork(_:)`` at half its opacity.
    public let isHidden: Bool
    /// How much the marker matters next to the other ranked ones. A ranked marker gives way: where ranked markers would
    /// overlap, the higher rank is drawn and the others are left out until there is room, and a label that does not
    /// fit goes before its marker. An unranked marker, nil, is always drawn, as is the selected one. A non-finite rank
    /// (NaN or an infinity) counts as none.
    public let rank: Double?
    /// What VoiceOver says for the marker, when its label alone does not say enough (that a place is dimmed, say).
    /// Nil reads the label, else the number or plate text the marker shows, else the id; an empty string leaves the
    /// marker out of VoiceOver, for one that only decorates.
    public let accessibilityLabel: String?
    /// Whether VoiceOver reads the marker as text and not as a button, with nothing to activate: for one the app does
    /// nothing with, on a map whose other markers can be tapped. It says nothing about touches: ``MaqsMap/onTap`` reports
    /// the marker as any other.
    public let readsAsText: Bool

    /// Creates a marker that VoiceOver reads as a button wherever the app handles taps.
    ///
    /// - Parameters:
    ///   - id: The app's own identifier.
    ///   - coordinate: Where the marker is.
    ///   - content: What the marker shows.
    ///   - label: A text under the marker, if any; for an artwork, only what VoiceOver reads.
    ///   - isHidden: Whether the marker is drawn muted.
    ///   - rank: How much the marker matters, for markers that give way to one another; nil to always draw it. A
    ///     non-finite rank counts as nil.
    ///   - accessibilityLabel: What VoiceOver says for it; nil reads the label, else the number or plate text it shows,
    ///     else the id; empty leaves it out.
    public init(
        id: String, coordinate: CLLocationCoordinate2D, content: MarkerContent = .dot, label: String? = nil,
        isHidden: Bool = false, rank: Double? = nil, accessibilityLabel: String? = nil
    ) {
        self.init(id: id, coordinate: coordinate, content: content, label: label, isHidden: isHidden, rank: rank,
                  accessibilityLabel: accessibilityLabel, readsAsText: false)
    }

    /// Creates a marker, and says whether VoiceOver reads it as text.
    ///
    /// - Parameters:
    ///   - id: The app's own identifier.
    ///   - coordinate: Where the marker is.
    ///   - content: What the marker shows.
    ///   - label: A text under the marker, if any; for an artwork, only what VoiceOver reads.
    ///   - isHidden: Whether the marker is drawn muted.
    ///   - rank: How much the marker matters, for markers that give way to one another; nil to always draw it. A
    ///     non-finite rank counts as nil.
    ///   - accessibilityLabel: What VoiceOver says for it; nil reads the label, else the number or plate text it shows,
    ///     else the id; empty leaves it out.
    ///   - readsAsText: Whether VoiceOver reads it as text, with nothing to activate.
    public init(
        id: String, coordinate: CLLocationCoordinate2D, content: MarkerContent = .dot, label: String? = nil,
        isHidden: Bool = false, rank: Double? = nil, accessibilityLabel: String? = nil, readsAsText: Bool
    ) {
        self.id = id
        self.coordinate = coordinate
        self.content = content
        self.label = label
        self.isHidden = isHidden
        self.rank = rank
        self.accessibilityLabel = accessibilityLabel
        self.readsAsText = readsAsText
    }
}
#endif
