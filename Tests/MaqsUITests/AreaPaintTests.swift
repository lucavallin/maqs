import CoreLocation
import Foundation
import SwiftUI
import Testing

@testable import MaqsUI

/// The edges of the areas as the style draws them: which layers there are, and how wide an edge is.
@Suite struct AreaPaintTests {
    /// A closed square of `side` degrees with its south-west corner at (`west`, `south`).
    private func square(_ west: Double, _ south: Double, side: Double = 1) -> [CLLocationCoordinate2D] {
        [(west, south), (west + side, south), (west + side, south + side), (west, south + side), (west, south)].map {
            CLLocationCoordinate2D(latitude: $0.1, longitude: $0.0)
        }
    }

    private func area(_ id: String, _ edge: MapArea.Edge?) -> MapArea {
        MapArea(id: id, polygons: [[square(10, 40)]], color: .red, opacity: 0.5, edge: edge)
    }

    // MARK: The app's values

    @Test(arguments: [(2, 2), (0.5, 0.5), (0, 0.25), (-3, 0.25), (90, 20), (.nan, 1), (.infinity, 1),
                      (1.1, 1), (1.13, 1.25)] as [(Double, Double)])
    func anEdgesWidthStaysWithinItsRange(given: Double, drawn: Double) {
        #expect(MapArea.Edge(width: given).width == drawn)
    }

    /// An odd number of lengths is gone through twice, as Core Graphics does; a dash MapLibre could not draw is none. The
    /// lengths are quarters of a point like the width, 100 points at most and eight in all.
    @Test(arguments: [([], []), ([4, 2], [4, 2]), ([3], [3, 3]), ([1, 2, 3], [1, 2, 3, 1, 2, 3]), ([0, 4], [0, 4]),
                      ([0, 0], []), ([-1, 2], []), ([.nan, 2], []), ([4, .infinity], []),
                      ([1e308, 4.1], [100, 4]), ([0.1, 0.1], []), (Array(repeating: 2, count: 30), Array(repeating: 2, count: 8))] as [([Double], [Double])])
    func aDashIsOneThatCanBeDrawn(given: [Double], drawn: [Double]) {
        #expect(MapArea.Edge(dash: given).dash == drawn)
    }

    /// Two dashes that are equal have one layer id, so a change from the one to the other leaves no layer behind.
    @Test func aDashHasNoNegativeZero() {
        #expect(MapArea.Edge(dash: [-0.0, 4]).dash.map(\.sign) == [.plus, .plus])
    }

    /// The initialiser without an edge is the one from before.
    @Test func anAreaHasNoEdgeUnlessItIsGivenOne() {
        #expect(MapArea(id: "a", polygons: []).edge == nil)
        #expect(area("a", MapArea.Edge(color: .blue, width: 2)).edge == MapArea.Edge(color: .blue, width: 2))
    }

    /// The map leaves an area alone that did not change, and keeps its outline when only the edge did.
    @Test func anotherEdgeMakesAnotherAreaWithTheSameOutline() {
        let plain = area("a", MapArea.Edge(color: .blue, width: 2, dash: [4, 2]))
        #expect(plain == area("a", MapArea.Edge(color: .blue, width: 2, dash: [4, 2])))
        for edge in [nil, MapArea.Edge(color: .green, width: 2, dash: [4, 2]), MapArea.Edge(color: .blue, width: 3, dash: [4, 2]),
                     MapArea.Edge(color: .blue, width: 2)] {
            #expect(plain != area("a", edge))
            #expect(plain.hasSameOutline(as: area("a", edge)))
        }
    }

    // MARK: Layers

    @Test func areasWithoutAnEdgeNeedNoLayer() {
        #expect(AreaPaint.edges(of: []).isEmpty)
        #expect(AreaPaint.edges(of: [area("a", nil), area("b", nil)]).isEmpty)
    }

    /// One layer per width and dash, whatever the colours, the thin ones first and so under the wide ones, a solid edge
    /// under a dashed one of the same width.
    @Test func edgesOfOneWidthAndDashShareALayer() {
        let edges = AreaPaint.edges(of: [
            area("chosen", MapArea.Edge(color: .white, width: 3)), area("b", MapArea.Edge(color: .red, width: 1)),
            area("plain", nil), area("a", MapArea.Edge(color: .blue, width: 1)),
            area("dashed", MapArea.Edge(width: 1, dash: [4, 2])),
        ])
        #expect(edges.map(\.look) == [AreaEdgeLook(width: 1, dash: []), AreaEdgeLook(width: 1, dash: [4, 2]),
                                      AreaEdgeLook(width: 3, dash: [])])
        #expect(edges.map(\.areas) == [["area:a", "area:b"], ["area:dashed"], ["area:chosen"]])
        #expect(Set(edges.map(\.look.layerID)).count == 3, "MapLibre raises an exception for two layers with one id")
        #expect(edges.allSatisfy { $0.look.layerID.hasPrefix("maqs-areas-edge-") })
    }

    /// However many widths and dashes an app comes up with, the map gets no more than 16 layers. The first 16 are drawn as
    /// they are, and any other as the nearest of them: a dashed one dashed, and of those by the width.
    @Test func thereAreNoMoreThanSixteenLayers() {
        let first = (1...15).map { area("solid\($0)", MapArea.Edge(width: Double($0))) }
            + [area("dashed", MapArea.Edge(width: 1, dash: [4, 2]))]
        #expect(AreaPaint.edges(of: first).count == 16)
        let more = [area("wide", MapArea.Edge(width: 20)), area("between", MapArea.Edge(width: 3.25)),
                    area("other dash", MapArea.Edge(width: 9, dash: [1, 1])), area("known", MapArea.Edge(width: 2))]
        let edges = AreaPaint.edges(of: first + more)
        #expect(edges.count == 16)
        func look(_ id: String) -> AreaEdgeLook? { edges.first { $0.areas.contains("area:\(id)") }?.look }
        #expect(look("wide") == AreaEdgeLook(width: 15, dash: []))
        #expect(look("between") == AreaEdgeLook(width: 3, dash: []))
        #expect(look("other dash") == AreaEdgeLook(width: 1, dash: [4, 2]))
        #expect(look("known") == AreaEdgeLook(width: 2, dash: []))
        #expect(edges.map(\.areas.count).reduce(0, +) == 20, "every area has its edge")
    }

    /// As with the fill, the last of two areas with one id decides, also when it has no edge.
    @Test func ofTwoAreasWithOneIDTheLastsEdgeIsDrawn() {
        let (thin, wide) = (area("a", MapArea.Edge(width: 1)), area("a", MapArea.Edge(width: 3)))
        #expect(AreaPaint.edges(of: [thin, wide]).map(\.look.width) == [3])
        #expect(AreaPaint.edges(of: [thin, area("a", nil)]).isEmpty)
    }

    /// The filter names the areas by the key their data has, which no operator of MapLibre's starts with.
    @Test func anEdgesLayerIsMadeOfItsAreas() throws {
        let edge = try #require(AreaPaint.edges(of: [area("at", MapArea.Edge(width: 2, dash: [4, 2]))]).first)
        #expect(json(edge.filter) == #"["match",["get","maqs_id"],["area:at"],true,false]"#)
        let layer = edge.styleLayer
        #expect(layer["type"] as? String == "line" && layer["source"] as? String == "maqs-areas")
        #expect(json(layer["filter"]) == json(edge.filter))
        let paint = try #require(layer["paint"] as? [String: Any])
        #expect(json(paint["line-color"])
            == #"["to-color",["coalesce",["feature-state","maqs_edge"],["get","maqs_edge"]],"rgba(0,0,0,0)"]"#)
        #expect(paint["line-dasharray"] as? [Double] == [2, 1], "MapLibre counts in widths of the line, an app in points")
        let solid = try #require(AreaPaint.edges(of: [area("a", MapArea.Edge())]).first)
        #expect((solid.styleLayer["paint"] as? [String: Any])?["line-dasharray"] == nil)
    }

    // MARK: Width

    /// A square whose side is a 512th of the world is one point across at zoom 0.
    @Test func anAreaKnowsHowLargeItIsOnTheMap() throws {
        let side = 360.0 / 512
        func across(_ polygons: [[[CLLocationCoordinate2D]]]) throws -> Double {
            try #require(AreaOutline(MapArea(id: "a", polygons: polygons))).across
        }
        #expect(abs(try across([[square(10, -side / 2, side: side)]]) - 1) < 0.001)
        #expect(abs(try across([[square(10, 0, side: 4 * side)]]) - 4) < 0.01)
        // The map stretches the ground both ways away from the equator, and degrees of longitude not at all.
        #expect(abs(try across([[square(10, 60, side: side)]]) - 2.0.squareRoot()) < 0.02)
        // Its islands do not make an area larger, nor does the order of the corners.
        #expect(abs(try across([[square(20, 0, side: side)], [square(10, 0, side: 4 * side).reversed()]]) - 4) < 0.01)
    }

    /// The edge of a shape some points across: half a point on 12 points, never more than a 24th of the shape, and what the
    /// app asked for from there on.
    @Test(arguments: [(7, 7.0 / 24), (8, 8.0 / 24), (12, 0.5), (24, 1), (47, 47.0 / 24), (48, 2), (500, 2)] as [(Double, Double)])
    func anEdgesWidthFollowsTheSizeOfTheShape(across: Double, drawn: Double) throws {
        let expression = try #require(AreaPaint.width(2) as? [Any])
        for zoom in [0, 7, 14, 22] {
            let atZoomZero = across / pow(2, Double(zoom))
            #expect(abs(try value(expression, zoom: zoom, across: atZoomZero) - drawn) < 1e-9, "zoom \(zoom)")
        }
    }

    /// From 8 points across at a whole zoom an area has its edge, and below that none, which its width does not say.
    @Test(arguments: [(0, 0), (7.9, 0), (8, 1), (500, 1)] as [(Double, Double)])
    func anEdgeIsOnlyDrawnOnAnAreaWithRoomForIt(across: Double, drawn: Double) throws {
        for zoom in [0, 7, 14, 22] {
            #expect(try value(AreaPaint.edgeOpacity, zoom: zoom, across: across / pow(2, Double(zoom))) == drawn)
        }
    }

    /// A layer that has lost its areas is kept for a moment, and MapLibre takes no `match` without a label.
    @Test func aLayerWithoutAreasDrawsNone() {
        let left = AreaEdges(look: AreaEdgeLook(width: 1, dash: []), areas: [])
        #expect(json(left.filter) == #"["match",["get","maqs_id"],["none"],true,false]"#)
        #expect(!AreaFeatures.key("").hasPrefix("none") && AreaFeatures.key("none") != "none")
    }

    /// MapLibre's shader divides a dash by the width at the whole zoom below without looking whether that is 0.
    @Test(arguments: [0, 1e-12, 0.001, 6]) func anEdgesWidthIsNeverNothing(across: Double) throws {
        for zoom in 0...24 {
            #expect(try value(AreaPaint.width(2), zoom: zoom, across: across / pow(2, Double(zoom))) > 0.005, "zoom \(zoom)")
        }
    }

    /// Between two zooms the width grows as the shape does, so that nothing jumps on the way.
    @Test func theWidthGrowsWithTheMap() throws {
        let expression = try #require(AreaPaint.width(2) as? [Any])
        #expect(json(expression[1]) == #"["exponential",2]"#)
        #expect(json(expression[2]) == #"["zoom"]"#)
        let zooms = stride(from: 3, to: expression.count, by: 2).compactMap { expression[$0] as? Int }
        #expect(zooms == Array(0...24), "MapLibre works a width out at whole zooms, so each has a stop")
    }

    /// What the width's expression says at a whole zoom for an area that is `across` points at zoom 0.
    private func value(_ expression: Any, zoom: Int, across: Double) throws -> Double {
        if let number = expression as? NSNumber { return number.doubleValue }
        let parts = try #require(expression as? [Any])
        func argument(_ index: Int) throws -> Double { try value(parts[index], zoom: zoom, across: across) }
        switch parts.first as? String {
        case "interpolate":
            let stop = try #require(stride(from: 3, to: parts.count, by: 2).first { parts[$0] as? Int == zoom })
            return try argument(stop + 1)
        case "case":
            let test = try #require(parts[1] as? [Any])
            try #require(test.first as? String == "<")
            let holds = try value(test[1], zoom: zoom, across: across) < value(test[2], zoom: zoom, across: across)
            return try argument(holds ? 2 : 3)
        case "max": return max(try argument(1), try argument(2))
        case "min": return min(try argument(1), try argument(2))
        case "*": return try argument(1) * argument(2)
        case "get":
            try #require(parts[1] as? String == "maqs_across")
            return across
        default: throw UnknownOperator()
        }
    }

    private struct UnknownOperator: Error {}

    private func json(_ value: Any?) -> String {
        guard let value, let data = try? JSONSerialization.data(
            withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}
