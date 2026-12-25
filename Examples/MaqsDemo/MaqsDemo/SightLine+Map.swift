import MaqsData
import MaqsUI
import SwiftUI
import UIKit

/// What the map draws for a sight line: its stretches as lines, the observer and the places as markers.
extension SightLine {
    /// The stretches in sight as solid lines, those out of sight as hidden ones. Unknown stretches are left out, so the
    /// line breaks where elevations are missing.
    var mapLines: [MapLine] {
        stretches.enumerated().compactMap { index, stretch in
            guard stretch.seen != .unknown else { return nil }
            return MapLine(id: "sight-\(index)", coordinates: stretch.coordinates,
                           style: stretch.seen == .inSight ? .solid : .hidden)
        }
    }

    /// The observer as the demo's own pin, and each place as a marker with its pictogram, muted unless it is in sight. VoiceOver
    /// reads a place's name and its answer in the sheet's words, since muted alone says nothing to it.
    var mapMarkers: [MapMarker] {
        let observer = MapMarker(id: "observer", coordinate: origin, content: .artwork(ObserverPin.artwork),
                                 accessibilityLabel: "Observer")
        return [observer] + sights.map { sight in
            let place = sight.found.place
            return MapMarker(id: sight.id, coordinate: place.coordinate, content: Self.content(for: place.kind),
                             label: place.name, isHidden: sight.seen != .inSight,
                             accessibilityLabel: "\(sight.name), \(sight.seen.words)")
        }
    }

    private static func content(for kind: PlaceKind) -> MarkerContent {
        let symbol = switch kind {
        case .peak, .volcano: "mountain.2.fill"
        case .saddle, .pass: "arrow.left.and.right"
        case .alpineHut, .wildernessHut, .shelter: "house.fill"
        case .city, .town, .village, .hamlet, .isolatedDwelling: "building.2.fill"
        case .other: "mappin"
        }
        return symbolContents[symbol] ?? .dot
    }

    /// Each pictogram's marker, made once: the map draws and hashes a picture once per `UIImage` instance, and
    /// `withTintColor` makes a new instance on every call, so fresh images would cost that work on the main actor for
    /// every marker at every bearing. A symbol image draws as it is given, so it is tinted white for the brown disc.
    private static let symbolContents: [String: MarkerContent] = {
        var contents: [String: MarkerContent] = [:]
        for symbol in ["mountain.2.fill", "arrow.left.and.right", "house.fill", "building.2.fill", "mappin"] {
            if let image = UIImage(systemName: symbol)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                contents[symbol] = .symbol(image, fill: .brown)
            }
        }
        return contents
    }()
}
