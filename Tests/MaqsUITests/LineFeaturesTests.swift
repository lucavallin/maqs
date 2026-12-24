import CoreLocation
import Foundation
import SwiftUI
import Testing

@testable import MaqsUI

@Suite struct LineFeaturesTests {
    private func features(_ data: Data) throws -> [[String: Any]] {
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["type"] as? String == "FeatureCollection")
        return try #require(object["features"] as? [[String: Any]])
    }

    private func properties(_ feature: [String: Any]) -> [String: Any] { feature["properties"] as? [String: Any] ?? [:] }

    private func coordinates(_ feature: [String: Any]) -> [[Double]] {
        ((feature["geometry"] as? [String: Any])?["coordinates"] as? [[Double]]) ?? []
    }

    private static let a = [CLLocationCoordinate2D(latitude: 46.1, longitude: 12.2), CLLocationCoordinate2D(latitude: 46.2, longitude: 12.3)]

    @Test func encodesLinesWithLongitudeFirstAndAllProperties() throws {
        let lines = [
            MapLine(id: "route", coordinates: Self.a, style: .solid, glows: true),
            MapLine(id: "alt", coordinates: Self.a, style: .hidden),
        ]
        let list = try features(LineFeatures.geoJSON(lines, activeID: "route", colors: [:]))
        #expect(list.count == 2)
        #expect((list[0]["geometry"] as? [String: Any])?["type"] as? String == "LineString")
        #expect(coordinates(list[0]) == [[12.2, 46.1], [12.3, 46.2]])
        let first = properties(list[0])
        #expect(first["maqs_id"] as? String == "route")
        #expect(first["maqs_style"] as? String == "solid")
        #expect(first["maqs_active"] as? Bool == true)
        #expect(first["maqs_glow"] as? Bool == true)
        let second = properties(list[1])
        #expect(second["maqs_id"] as? String == "alt")
        #expect(second["maqs_style"] as? String == "hidden")
        #expect(second["maqs_active"] as? Bool == false)
        #expect(second["maqs_glow"] as? Bool == false)
    }

    @Test func duplicateIdsKeepTheLast() throws {
        let other = [CLLocationCoordinate2D(latitude: 1, longitude: 2), CLLocationCoordinate2D(latitude: 3, longitude: 4)]
        let list = try features(LineFeatures.geoJSON([MapLine(id: "x", coordinates: Self.a), MapLine(id: "x", coordinates: other)], activeID: nil, colors: [:]))
        #expect(list.count == 1)
        #expect(coordinates(list[0]) == [[2, 1], [4, 3]])
    }

    @Test func dropsBadPointsAndSkipsLinesLeftWithFewerThanTwo() throws {
        let bad = [
            CLLocationCoordinate2D(latitude: .nan, longitude: 12), CLLocationCoordinate2D(latitude: 91, longitude: 12),
            CLLocationCoordinate2D(latitude: 10, longitude: 181), CLLocationCoordinate2D(latitude: 10, longitude: .infinity),
        ]
        let list = try features(LineFeatures.geoJSON([
            MapLine(id: "mixed", coordinates: bad + Self.a),
            MapLine(id: "one-left", coordinates: bad + [Self.a[0]]),
            MapLine(id: "empty", coordinates: []),
        ], activeID: nil, colors: [:]))
        #expect(list.map { properties($0)["maqs_id"] as? String } == ["mixed"])
        #expect(coordinates(list[0]) == [[12.2, 46.1], [12.3, 46.2]])
    }

    @Test func unknownActiveIdMarksNothing() throws {
        let list = try features(LineFeatures.geoJSON([MapLine(id: "a", coordinates: Self.a)], activeID: "missing", colors: [:]))
        #expect(properties(list[0])["maqs_active"] as? Bool == false)
    }

    @Test func noLinesGiveAnEmptyCollection() throws {
        #expect(try features(LineFeatures.geoJSON([], activeID: nil, colors: [:])).isEmpty)
    }

    private static let b = [CLLocationCoordinate2D(latitude: 46.3, longitude: 12.4), CLLocationCoordinate2D(latitude: 46.4, longitude: 12.5)]

    @Test func drawsSeveralRunsAsOneMultiLineStringFeature() throws {
        let line = MapLine(id: "sight", segments: [Self.a, Self.b])
        let list = try features(LineFeatures.geoJSON([line], activeID: "sight", colors: [:]))
        #expect(list.count == 1)
        let geometry = try #require(list[0]["geometry"] as? [String: Any])
        #expect(geometry["type"] as? String == "MultiLineString")
        #expect(geometry["coordinates"] as? [[[Double]]] == [[[12.2, 46.1], [12.3, 46.2]], [[12.4, 46.3], [12.5, 46.4]]])
        #expect(properties(list[0])["maqs_id"] as? String == "sight")
        #expect(properties(list[0])["maqs_active"] as? Bool == true)
        #expect(line.coordinates.count == 4)
    }

    @Test func dropsRunsWithFewerThanTwoUsablePoints() throws {
        let lone = [CLLocationCoordinate2D(latitude: 46.5, longitude: 12.6)]
        let list = try features(LineFeatures.geoJSON([MapLine(id: "one", segments: [Self.a, lone])], activeID: nil, colors: [:]))
        #expect((list[0]["geometry"] as? [String: Any])?["type"] as? String == "LineString")
        #expect(coordinates(list[0]) == [[12.2, 46.1], [12.3, 46.2]])
        #expect(try features(LineFeatures.geoJSON([MapLine(id: "none", segments: [lone, []])], activeID: nil, colors: [:])).isEmpty)
    }

    // MARK: Colour, width and casing

    @Test func aLinesColourAndWidthReachItsFeature() throws {
        let lines = [
            MapLine(id: "own", coordinates: Self.a, color: .red, width: 7.5, hasCasing: false),
            MapLine(id: "plain", coordinates: Self.a),
        ]
        let list = try features(LineFeatures.geoJSON(lines, activeID: nil, colors: ["own": "#FF0000"]))
        let own = properties(list[0])
        #expect(own["maqs_color"] as? String == "#FF0000")
        #expect(own["maqs_width"] as? Double == 7.5)
        #expect(own["maqs_casing"] as? Bool == false)
        let plain = properties(list[1])
        #expect(plain["maqs_color"] == nil, "an absent colour must leave the key out, or the style draws no default")
        #expect(plain["maqs_width"] == nil)
        #expect(plain["maqs_casing"] as? Bool == true)
    }

    @Test(arguments: [(0, 1), (-3, 1), (1, 1), (4.5, 4.5), (20, 20), (50, 20)] as [(Double, Double)])
    func aWidthOutsideTheRangeIsClamped(given: Double, drawn: Double) throws {
        let line = MapLine(id: "a", coordinates: Self.a, width: given)
        #expect(line.width == drawn)
        let list = try features(LineFeatures.geoJSON([line], activeID: nil, colors: [:]))
        #expect(properties(list[0])["maqs_width"] as? Double == drawn)
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func aWidthThatIsNotFiniteCountsAsNone(width: Double) throws {
        let line = MapLine(id: "a", segments: [Self.a], width: width)
        #expect(line.width == nil)
        #expect(line == MapLine(id: "a", segments: [Self.a]))
        let list = try features(LineFeatures.geoJSON([line], activeID: nil, colors: [:]))
        #expect(list.count == 1)
        #expect(properties(list[0])["maqs_width"] == nil)
    }

    /// The map redraws its lines only when they differ, so each of the three has to count.
    @Test func linesThatDifferInColourWidthOrCasingAreNotEqual() {
        let line = MapLine(id: "a", coordinates: Self.a, color: .red, width: 6)
        #expect(line == MapLine(id: "a", coordinates: Self.a, color: .red, width: 6))
        #expect(line != MapLine(id: "a", coordinates: Self.a, color: .blue, width: 6))
        #expect(line != MapLine(id: "a", coordinates: Self.a, width: 6))
        #expect(line != MapLine(id: "a", coordinates: Self.a, color: .red, width: 7))
        #expect(line != MapLine(id: "a", coordinates: Self.a, color: .red, width: 6, hasCasing: false))
    }
}
