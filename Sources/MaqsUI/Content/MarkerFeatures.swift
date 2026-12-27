import CoreLocation
import Foundation
import os

/// What the GeoJSON of a marker needs, without the UIKit content type.
struct MarkerKey: Equatable {
    var id: String
    var coordinate: CLLocationCoordinate2D
    /// Empty when there is nothing to draw, which leaves the marker out.
    var imageName: String
    var label: String?
    var isHidden: Bool
    var rank: Double?
    var accessibilityLabel: String?
    /// Whether VoiceOver reads the marker as text where others are buttons.
    var readsAsText = false
    /// The part of the image on the coordinate, as `icon-anchor` names it; nil for its centre.
    var anchor: String?
    /// How far above the coordinate the middle of the marker is, in points; nil when it is on it.
    var lift: Double?
    /// How far right and down the image is moved from its anchor, in points, so that its alignment rect stands on the
    /// coordinate; nil for an image without alignment insets.
    var offset: [Double]?
    /// The width and height of the alignment rect, in points; nil for an image without alignment insets.
    var size: [Double]?

    /// Whether the marker is drawn, and in the app's order rather than by its rank.
    var isDrawnInOrder: Bool {
        rank?.isFinite != true && coordinate.isOnEarth && !imageName.isEmpty
    }

    /// Written out because `CLLocationCoordinate2D` is not `Equatable`. The map view compares the keys it last set with
    /// new ones and skips an update that changes nothing, so every field the GeoJSON carries counts.
    static func == (lhs: MarkerKey, rhs: MarkerKey) -> Bool {
        lhs.id == rhs.id && lhs.coordinate.latitude == rhs.coordinate.latitude
            && lhs.coordinate.longitude == rhs.coordinate.longitude && lhs.imageName == rhs.imageName
            && lhs.label == rhs.label && lhs.isHidden == rhs.isHidden && lhs.rank == rhs.rank
            && lhs.accessibilityLabel == rhs.accessibilityLabel && lhs.anchor == rhs.anchor && lhs.lift == rhs.lift
            && lhs.offset == rhs.offset && lhs.size == rhs.size && lhs.readsAsText == rhs.readsAsText
    }
}

#if canImport(UIKit)
extension MarkerKey {
    /// `marker`, drawn with the image called `imageName`, which is the one for `selected` and `dark`. An artwork stands
    /// on the coordinate by its alignment rect, and has no label under it.
    init(_ marker: MapMarker, imageName: String, selected: Bool, dark: Bool, images: AppImages = AppImages()) {
        self.init(id: marker.id, coordinate: marker.coordinate, imageName: imageName, label: marker.label,
                  isHidden: marker.isHidden, rank: marker.rank,
                  accessibilityLabel: MarkerAccessibility.spokenLabel(for: marker), readsAsText: marker.readsAsText)
        guard case .artwork(let artwork) = marker.content else { return }
        label = nil
        guard let image = images.image(artwork.image(selected: selected), dark: dark) else { return }
        let rect = image.alignmentRect
        let isBottom = artwork.anchor == .bottom
        if isBottom {
            anchor = "bottom"
            lift = rect.height / 2
        }
        if image.hasInsets {
            offset = [image.size.width / 2 - rect.midX, isBottom ? image.size.height - rect.maxY : image.size.height / 2 - rect.midY]
            size = [rect.width, rect.height]
        }
    }
}
#endif

/// Builds the GeoJSON of the `maqs-markers` source.
enum MarkerFeatures {
    /// One `Point` feature per marker with `maqs_id`, `maqs_image`, `maqs_label` (omitted without a label),
    /// `maqs_hidden`, `maqs_selected`, `maqs_order` (its place in the app's order, which the style draws unranked
    /// markers in), `maqs_rank` (omitted for an unranked marker, and for a non-finite rank, which counts as none),
    /// `maqs_a11y` (omitted without a spoken label) and `maqs_a11y_text` (only for a marker VoiceOver reads as text). An
    /// app's own image adds how it stands on the coordinate, where that is not by its centre: `maqs_anchor`, `maqs_lift`,
    /// `maqs_offset` and `maqs_size` (``MarkerKey``).
    ///
    /// `imageName` is the name of the variant to draw, selected or not; the caller picks it. Duplicate ids keep the
    /// last marker, a marker with a bad coordinate or without an image is skipped, and an unknown `selectedID` marks
    /// nothing.
    static func geoJSON(_ markers: [MarkerKey], selectedID: String?) -> Data {
        let features: [[String: Any]] = GeoJSONInput.lastWins(markers, id: \.id).enumerated().compactMap { order, marker in
            guard marker.coordinate.isOnEarth else {
                logger.debug("skipped a marker with a bad coordinate")
                return nil
            }
            guard !marker.imageName.isEmpty else {
                logger.debug("skipped a marker whose image has no size")
                return nil
            }
            var properties: [String: Any] = [
                "maqs_id": marker.id,
                "maqs_image": marker.imageName,
                "maqs_hidden": marker.isHidden,
                "maqs_selected": marker.id == selectedID,
                "maqs_order": order,
            ]
            if let label = marker.label { properties["maqs_label"] = label }
            if let rank = marker.rank {
                if rank.isFinite {
                    properties["maqs_rank"] = rank
                } else {
                    logger.debug("drew a marker with a non-finite rank as unranked")
                }
            }
            if let spoken = marker.accessibilityLabel { properties["maqs_a11y"] = spoken }
            if marker.readsAsText { properties["maqs_a11y_text"] = true }
            if let anchor = marker.anchor { properties["maqs_anchor"] = anchor }
            if let lift = marker.lift { properties["maqs_lift"] = lift }
            if let offset = marker.offset { properties["maqs_offset"] = offset }
            if let size = marker.size { properties["maqs_size"] = size }
            return [
                "type": "Feature",
                "geometry": ["type": "Point", "coordinates": [marker.coordinate.longitude, marker.coordinate.latitude]] as [String: Any],
                "properties": properties,
            ]
        }
        return GeoJSONInput.featureCollection(features)
    }
}
