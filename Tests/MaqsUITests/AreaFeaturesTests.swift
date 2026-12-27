import CoreLocation
import Foundation
import SwiftUI
import Testing

@testable import MaqsUI

@Suite struct AreaFeaturesTests {
    private func features(_ areas: [MapArea]) throws -> [[String: Any]] {
        let object = try #require(try JSONSerialization.jsonObject(
            with: AreaFeatures.geoJSON(AreaFeatures.outlines(of: areas), looks: [:])) as? [String: Any])
        #expect(object["type"] as? String == "FeatureCollection")
        return try #require(object["features"] as? [[String: Any]])
    }

    /// The features of `areas` with their looks.
    private func drawn(_ areas: [MapArea], looks: [MapArea.ID: AreaLook]) throws -> [[String: Any]] {
        let data = AreaFeatures.geoJSON(AreaFeatures.outlines(of: areas), looks: looks)
        return try #require((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["features"] as? [[String: Any]])
    }

    /// The area's id, without the prefix it has in the data.
    private func id(_ feature: [String: Any]) -> String? {
        guard let key = (feature["properties"] as? [String: Any])?["maqs_id"] as? String,
              key.hasPrefix("area:") else { return nil }
        return String(key.dropFirst("area:".count))
    }

    /// The polygons of a feature, each its rings, each its points with the longitude first.
    private func polygons(_ feature: [String: Any]) throws -> [[[[Double]]]] {
        let geometry = try #require(feature["geometry"] as? [String: Any])
        #expect(geometry["type"] as? String == "MultiPolygon")
        return try #require(geometry["coordinates"] as? [[[[Double]]]])
    }

    private func points(_ pairs: [(Double, Double)]) -> [CLLocationCoordinate2D] {
        pairs.map { CLLocationCoordinate2D(latitude: $0.1, longitude: $0.0) }
    }

    /// A closed square with its south-west corner at (`west`, `south`).
    private func square(_ west: Double, _ south: Double, side: Double = 1) -> [CLLocationCoordinate2D] {
        points([(west, south), (west + side, south), (west + side, south + side), (west, south + side), (west, south)])
    }

    // MARK: Outlines

    @Test func anAreaKeepsItsHoles() throws {
        let area = MapArea(id: "a", polygons: [[square(10, 40, side: 4), square(11, 41)], [square(20, 40)]])
        let list = try features([area])
        try #require(list.count == 1)
        #expect(id(list[0]) == "a")
        #expect(try polygons(list[0]) == [
            [[[10, 40], [14, 40], [14, 44], [10, 44], [10, 40]], [[11, 41], [12, 41], [12, 42], [11, 42], [11, 41]]],
            [[[20, 40], [21, 40], [21, 41], [20, 41], [20, 40]]],
        ])
    }

    /// A bad point leaves its ring, a ring without three corners its polygon, and a polygon without its outer ring goes
    /// with its holes, which would otherwise be filled.
    @Test func badRingsAreDropped() throws {
        let bad = points([(.nan, 40), (12, .infinity), (181, 40), (12, -91)])
        let twoCorners = points([(11, 41), (12, 41), (11, 41)])
        let list = try features([
            MapArea(id: "bad points", polygons: [[bad + square(10, 40)]]),
            MapArea(id: "bad hole", polygons: [[square(10, 40, side: 4), twoCorners, bad, []]]),
            MapArea(id: "bad outer ring", polygons: [[twoCorners, square(11, 41)], [square(20, 40)]]),
            MapArea(id: "nothing left", polygons: [[bad], [twoCorners], []]),
            MapArea(id: "empty", polygons: []),
        ])
        #expect(list.map(id) == ["bad points", "bad hole", "bad outer ring"])
        try #require(list.count == 3)
        #expect(try polygons(list[0]) == [[[[10, 40], [11, 40], [11, 41], [10, 41], [10, 40]]]])
        #expect(try polygons(list[1]) == [[[[10, 40], [14, 40], [14, 44], [10, 44], [10, 40]]]])
        #expect(try polygons(list[2]) == [[[[20, 40], [21, 40], [21, 41], [20, 41], [20, 40]]]])
    }

    /// Also a ring that was closed until its first point turned out to be bad.
    @Test func anOpenRingIsClosed() throws {
        let corners = points([(10, 40), (11, 40), (11, 41)])
        let bad = points([(10, 99)])
        let list = try features([MapArea(id: "open", polygons: [[corners], [bad + corners + bad]])])
        try #require(list.count == 1)
        let closed: [[[Double]]] = [[[10, 40], [11, 40], [11, 41], [10, 40]]]
        #expect(try polygons(list[0]) == [closed, closed])
    }

    @Test func ofTwoAreasWithOneIDTheLastIsFilled() throws {
        let list = try features([
            MapArea(id: "x", polygons: [[square(10, 40)]]), MapArea(id: "y", polygons: [[square(30, 40)]]),
            MapArea(id: "x", polygons: [[square(20, 40)]]),
        ])
        #expect(list.map(id) == ["y", "x"], "the last one's place in the order counts too")
        try #require(list.count == 2)
        #expect(try polygons(list[1])[0][0][0] == [20, 40])
    }

    /// The outlines are written as text, so whatever an id holds has to be escaped.
    @Test func anIDCanHoldAnything() throws {
        let ids = ["\"quoted\"", "back\\slash", "new\nline", "Zürich · 8001", ""]
        #expect(try features(ids.map { MapArea(id: $0, polygons: [[square(10, 40)]]) }).map(id) == ids)
    }

    #if canImport(UIKit)
    /// Swift takes "\u{e9}" and "e\u{301}" for one id, MapLibre compares bytes: the outline, its colours and a change of
    /// them later are all written alike, or the area would be transparent or keep its old colour.
    @Test func twoSpellingsOfOneIDAreOneArea() throws {
        let areas = [MapArea(id: "e\u{301}", polygons: [[square(10, 40)]], color: .red, opacity: 1),
                     MapArea(id: "\u{e9}", polygons: [[square(20, 40)]], color: .red, opacity: 1)]
        for given in [areas, areas.reversed()] {
            let looks = AreaFeatures.looks(of: given, accent: 0, dark: false)
            let list = try drawn(given, looks: looks)
            try #require(list.count == 1)
            let feature = try #require(list[0]["id"] as? String)
            #expect(Array(feature.utf8) == Array(AreaFeatures.key("\u{e9}").utf8))
            #expect(Array(feature.utf8) == Array(AreaFeatures.key("e\u{301}").utf8))
            #expect((list[0]["properties"] as? [String: Any])?["maqs_fill"] != nil)
        }
    }
    #endif

    @Test func noAreasGiveAnEmptyCollection() throws {
        #expect(try features([]).isEmpty)
    }

    // MARK: Taps

    /// The area at a longitude and latitude.
    private func top(_ areas: [MapArea], _ longitude: Double, _ latitude: Double) -> MapArea.ID? {
        AreaFeatures.top(AreaFeatures.outlines(of: areas), at: CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
    }

    /// An enclave has a neighbour all around it: a tap on it is no tap on the neighbour, wherever that is in the order.
    @Test func aHoleIsNotPartOfItsArea() {
        let around = MapArea(id: "around", polygons: [[square(10, 40, side: 4), square(11, 41)], [square(20, 40)]])
        let enclave = MapArea(id: "enclave", polygons: [[square(11, 41)]])
        #expect(top([enclave, around], 11.5, 41.5) == "enclave")
        #expect(top([around], 11.5, 41.5) == nil)
        #expect(top([around], 13, 43) == "around")
        #expect(top([around], 20.5, 40.5) == "around", "its other polygon")
        #expect(top([around], 15, 43) == nil)
    }

    /// The one that is drawn last, and of two with one id the one that is drawn at all.
    @Test func theLastOfOverlappingAreasIsOnTop() {
        let areas = [MapArea(id: "x", polygons: [[square(10, 40)]]), MapArea(id: "y", polygons: [[square(10, 40)]])]
        #expect(top(areas, 10.5, 40.5) == "y")
        #expect(top(areas.reversed(), 10.5, 40.5) == "x")
        #expect(top(areas + [MapArea(id: "y", polygons: [[square(20, 40)]])], 10.5, 40.5) == "x")
    }

    /// What is not drawn is not there: a hole or an outer ring that was dropped, a bad point, and the edge an open ring
    /// lacks.
    @Test func aTapSeesTheRingsAsTheyAreDrawn() {
        let line = points([(11, 41), (12, 41), (11, 41)])
        #expect(top([MapArea(id: "a", polygons: [[square(10, 40, side: 4), line]])], 11.5, 41) == "a")
        #expect(top([MapArea(id: "a", polygons: [[line, square(10, 40)]])], 10.5, 40.5) == nil)
        #expect(top([MapArea(id: "a", polygons: [[points([(.nan, 0)]) + square(10, 40)]])], 10.5, 40.5) == "a")
        let open = MapArea(id: "a", polygons: [[points([(10, 40), (11, 40), (11, 41)])]])
        #expect(top([open], 10.9, 40.1) == "a")
        #expect(top([open], 10.1, 40.9) == nil)
    }

    /// The map draws an edge straight in Web Mercator, where the middle of one from the equator to 70 degrees north
    /// lies at 44.4 degrees, not at 35.
    @Test func anEdgeIsStraightOnTheMap() {
        let area = MapArea(id: "a", polygons: [[points([(0, 0), (40, 70), (0, 70), (0, 0)])]])
        #expect(top([area], 20, 43.9) == nil)
        #expect(top([area], 20, 44.9) == "a")
    }

    // MARK: Looks

    @Test(arguments: [(-1, 0), (0, 0), (0.6, 0.6), (1, 1), (7, 1), (.nan, 0.35), (.infinity, 0.35)] as [(Double, Double)])
    func theOpacityStaysWithinItsRange(given: Double, drawn: Double) {
        #expect(MapArea(id: "a", polygons: [], opacity: given).opacity == drawn)
    }

    /// The map leaves areas alone that did not change, and sets only the colours when the outlines did not.
    @Test func areasThatDifferInAnythingAreNotEqual() {
        let area = MapArea(id: "a", polygons: [[square(10, 40)]], color: .red, opacity: 0.5)
        #expect(area == MapArea(id: "a", polygons: [[square(10, 40)]], color: .red, opacity: 0.5))
        for look in [MapArea(id: "a", polygons: area.polygons, color: .blue, opacity: 0.5),
                     MapArea(id: "a", polygons: area.polygons, color: .red, opacity: 0.6)] {
            #expect(area != look)
            #expect(area.hasSameOutline(as: look))
        }
        for other in [MapArea(id: "b", polygons: area.polygons, color: .red, opacity: 0.5),
                      MapArea(id: "a", polygons: [[square(10, 40.5)]], color: .red, opacity: 0.5),
                      MapArea(id: "a", polygons: [[square(10, 40), square(10.2, 40.2, side: 0.1)]], color: .red, opacity: 0.5)] {
            #expect(area != other)
            #expect(!area.hasSameOutline(as: other))
        }
    }

    /// The colours are in the data, and how large the area is, which its edge goes by. The id is there twice: MapLibre
    /// finds a feature's state by the one outside the properties, and a filter reads the one inside.
    @Test func anAreasFeatureHoldsItsLook() throws {
        let areas = [MapArea(id: "a", polygons: [[square(10, 40)]]), MapArea(id: "b", polygons: [[square(20, 40)]])]
        let list = try drawn(areas, looks: ["a": AreaLook(fill: "rgba(1,2,3,0.5)", edge: "rgba(4,5,6,1.0)"),
                                            "b": AreaLook(fill: "rgba(7,8,9,1.0)", edge: nil)])
        try #require(list.count == 2)
        let properties = list.compactMap { $0["properties"] as? [String: Any] }
        #expect(list.map { $0["id"] as? String } == ["area:a", "area:b"])
        #expect(properties.map { $0["maqs_id"] as? String } == ["area:a", "area:b"])
        #expect(properties.map { $0["maqs_fill"] as? String } == ["rgba(1,2,3,0.5)", "rgba(7,8,9,1.0)"])
        #expect(properties.map { $0["maqs_edge"] as? String } == ["rgba(4,5,6,1.0)", nil])
        let across = try #require(AreaFeatures.outlines(of: areas).first).across
        #expect(across > 0)
        #expect(properties.map { $0["maqs_across"] as? Double } == [across, across])
    }

    #if canImport(UIKit)
    @Test func aColoursOwnOpacityMultipliesTheAreas() {
        let red = Color(.sRGB, red: 1, green: 0, blue: 0)
        let looks = AreaFeatures.looks(of: [
            MapArea(id: "plain", polygons: [], color: red, opacity: 0.5),
            MapArea(id: "both", polygons: [], color: red.opacity(0.5), opacity: 0.5),
            MapArea(id: "clear", polygons: [], color: .clear, opacity: 1),
        ], accent: 0xFF5500, dark: false)
        #expect(looks.mapValues(\.fill) == ["plain": "rgba(255,0,0,0.5)", "both": "rgba(255,0,0,0.25)", "clear": "rgba(0,0,0,0.0)"])
    }

    /// The accent stands in for no colour and for one the style cannot write; of two areas with one id the last
    /// decides.
    @Test func anAreaWithoutAColourTakesTheAccent() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { _ in }
        let pattern = Color(uiColor: UIColor(patternImage: image))
        let looks = AreaFeatures.looks(of: [
            MapArea(id: "a", polygons: [], color: .red), MapArea(id: "a", polygons: []),
            MapArea(id: "pattern", polygons: [], color: pattern, opacity: 0.8),
        ], accent: 0xFF5500, dark: false)
        #expect(looks.mapValues(\.fill) == ["a": "rgba(255,85,0,0.35)", "pattern": "rgba(255,85,0,0.8)"])
    }

    /// An edge without a colour is the area's own at full strength, whatever the fill's opacity: a faint fill still has a
    /// clear border. An edge's colour keeps its own opacity and follows the scheme.
    @Test(arguments: [false, true])
    func anEdgeIsInItsColourOrTheAreas(dark: Bool) {
        let red = Color(.sRGB, red: 1, green: 0, blue: 0)
        let adaptive = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .blue : .green })
        let looks = AreaFeatures.looks(of: [
            MapArea(id: "none", polygons: [], color: red),
            MapArea(id: "own", polygons: [], color: red.opacity(0.5), opacity: 0.1, edge: MapArea.Edge()),
            MapArea(id: "accent", polygons: [], opacity: 0.1, edge: MapArea.Edge()),
            MapArea(id: "faint", polygons: [], color: red, opacity: 0.1, edge: MapArea.Edge(color: .black.opacity(0.5))),
            MapArea(id: "adaptive", polygons: [], color: red, edge: MapArea.Edge(color: adaptive)),
        ], accent: 0xFF5500, dark: dark)
        #expect(looks.compactMapValues(\.edge) == [
            "own": "rgba(255,0,0,1.0)", "accent": "rgba(255,85,0,1.0)", "faint": "rgba(0,0,0,0.5)",
            "adaptive": dark ? "rgba(0,0,255,1.0)" : "rgba(0,255,0,1.0)",
        ])
    }
    #endif
}
