import CoreLocation
import Foundation
import os

/// What the GeoJSON of a marker needs, without the UIKit content type.
struct MarkerKey: Equatable {
    var id: String
    var coordinate: CLLocationCoordinate2D
    var imageName: String
    var label: String?
    var isHidden: Bool
    var rank: Double?
    var accessibilityLabel: String?

    /// Written out because `CLLocationCoordinate2D` is not `Equatable`. The map view compares the keys it last set with
    /// new ones and skips an update that changes nothing, so every field the GeoJSON carries counts.
    static func == (lhs: MarkerKey, rhs: MarkerKey) -> Bool {
        lhs.id == rhs.id && lhs.coordinate.latitude == rhs.coordinate.latitude
            && lhs.coordinate.longitude == rhs.coordinate.longitude && lhs.imageName == rhs.imageName
            && lhs.label == rhs.label && lhs.isHidden == rhs.isHidden && lhs.rank == rhs.rank
            && lhs.accessibilityLabel == rhs.accessibilityLabel
    }
}

#if canImport(UIKit)
extension MarkerKey {
    /// `marker`, drawn with the image called `imageName`.
    init(_ marker: MapMarker, imageName: String) {
        self.init(id: marker.id, coordinate: marker.coordinate, imageName: imageName, label: marker.label,
                  isHidden: marker.isHidden, rank: marker.rank,
                  accessibilityLabel: MarkerAccessibility.spokenLabel(for: marker))
    }
}
#endif

/// Builds the GeoJSON of the `maqs-markers` source.
enum MarkerFeatures {
    /// One `Point` feature per marker with `maqs_id`, `maqs_image`, `maqs_label` (omitted without a label),
    /// `maqs_hidden`, `maqs_selected`, `maqs_rank` (omitted for an unranked marker, and for a non-finite rank, which
    /// counts as none) and `maqs_a11y` (omitted without a spoken label).
    ///
    /// `imageName` is the name of the variant to draw, selected or not; the caller picks it. Duplicate ids keep the
    /// last marker, a marker with a bad coordinate is skipped, and an unknown `selectedID` marks nothing.
    static func geoJSON(_ markers: [MarkerKey], selectedID: String?) -> Data {
        let features: [[String: Any]] = GeoJSONInput.lastWins(markers, id: \.id).compactMap { marker in
            guard marker.coordinate.isOnEarth else {
                logger.debug("skipped a marker with a bad coordinate")
                return nil
            }
            var properties: [String: Any] = [
                "maqs_id": marker.id,
                "maqs_image": marker.imageName,
                "maqs_hidden": marker.isHidden,
                "maqs_selected": marker.id == selectedID,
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
            return [
                "type": "Feature",
                "geometry": ["type": "Point", "coordinates": [marker.coordinate.longitude, marker.coordinate.latitude]] as [String: Any],
                "properties": properties,
            ]
        }
        return GeoJSONInput.featureCollection(features)
    }
}
