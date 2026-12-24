import CoreLocation
import Foundation
import MaqsCore
import MaqsData
import MaqsUI
import SwiftUI

/// Every municipality of the open boundaries files as an area to fill, in one of five colours by the length of its roads:
/// a fifth of them has each colour, those with the least road the first.
nonisolated struct AreaFill {
    struct Municipality {
        let id: Area.ID
        let name: String
        let polygons: [[[CLLocationCoordinate2D]]]
        /// The length of its roads, 0 for one without any.
        let metres: Double
    }

    static let colors: [Color] = [.yellow, .orange, .red, .purple, .indigo]

    let areas: [MapArea]
    /// What a tap on an area says: its name and the length of its roads.
    let descriptions: [MapArea.ID: String]
    /// The box around all of them; nil when there are none.
    let bounds: BoundingBox?

    init(_ municipalities: [Municipality]) {
        let sorted = municipalities.sorted { $0.metres < $1.metres }
        areas = sorted.enumerated().map { index, municipality in
            MapArea(id: String(municipality.id), polygons: municipality.polygons,
                    color: Self.colors[index * Self.colors.count / sorted.count])
        }
        descriptions = Dictionary(uniqueKeysWithValues: sorted.map { municipality in
            let length = Measurement(value: municipality.metres / 1000, unit: UnitLength.kilometers)
            return (String(municipality.id), "\(municipality.name): \(length.formatted(.length(digits: 0))) of road")
        })
        let points = municipalities.lazy.flatMap(\.polygons).compactMap(\.first).joined()
        let (longitudes, latitudes) = (points.map(\.longitude), points.map(\.latitude))
        if let west = longitudes.min(), let east = longitudes.max(), let south = latitudes.min(), let north = latitudes.max() {
            bounds = BoundingBox(minLon: west, minLat: south, maxLon: east, maxLat: north)
        } else {
            bounds = nil
        }
    }

    /// Reads the municipalities from `reader`, with the outlines meant for drawing. `@concurrent` because it adds up a
    /// country's worth of points, off the main actor.
    @concurrent static func read(from reader: Areas) async throws(QueryError) -> AreaFill {
        let world = try QueryArea(minLongitude: -180, minLatitude: -90, maxLongitude: 180, maxLatitude: 90)
        var municipalities: [Municipality] = []
        for area in try await reader.areas(level: .municipality, in: world) {
            guard let outline = try await reader.outline(of: area.id) else { continue }
            let metres = try await reader.roadLengths(in: area.id).values.reduce(0, +)
            municipalities.append(Municipality(id: area.id, name: area.name, polygons: outline.polygons, metres: metres))
        }
        return AreaFill(municipalities)
    }
}
