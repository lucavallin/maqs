import CoreLocation
import Foundation

/// Shared input hygiene for the area, line and marker builders.
enum GeoJSONInput {
    /// Keeps the last element for each id, in the order of the last occurrences.
    static func lastWins<T>(_ items: [T], id: (T) -> String) -> [T] {
        var lastIndex: [String: Int] = [:]
        for (index, item) in items.enumerated() { lastIndex[id(item)] = index }
        return items.enumerated().filter { lastIndex[id($0.element)] == $0.offset }.map(\.element)
    }

    static func featureCollection(_ features: [[String: Any]]) -> Data {
        let object: [String: Any] = ["type": "FeatureCollection", "features": features]
        // JSONSerialization raises an Objective-C exception, which Swift cannot catch, on a non-finite number, so the
        // builders put in only strings, booleans and finite numbers. This check is the backstop that turns a slip into
        // an empty source instead of a crash; once it passes, writing does not throw.
        guard JSONSerialization.isValidJSONObject(object) else {
            logger.error("map content not written: a feature holds a value JSON cannot carry")
            return Data(#"{"features":[],"type":"FeatureCollection"}"#.utf8)
        }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }
}

extension CLLocationCoordinate2D {
    /// Whether the map can use the coordinate: finite, latitude within ±90 and longitude within ±180. The one check the
    /// module makes, for areas, lines, markers, the camera and the region offer: MapLibre crashes on NaN, and Apple
    /// documents only the ranges for `CLLocationCoordinate2DIsValid`, so finiteness is checked explicitly.
    var isOnEarth: Bool {
        latitude.isFinite && longitude.isFinite && abs(latitude) <= 90 && abs(longitude) <= 180
    }
}
