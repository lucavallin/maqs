import Foundation

/// The width and the dash of an edge, which a layer has for all the areas in it.
struct AreaEdgeLook: Hashable, Comparable {
    /// In points.
    var width: Double
    /// In points; empty for a solid edge.
    var dash: [Double]

    /// The id of the layer that draws it.
    var layerID: String {
        (["maqs-areas-edge", "\(width)"] + dash.map { "\($0)" }).joined(separator: "-")
    }

    /// Whether it lies under `other`: the thinner one does, and of one width the solid one.
    static func < (one: AreaEdgeLook, other: AreaEdgeLook) -> Bool {
        one.width == other.width ? one.dash.lexicographicallyPrecedes(other.dash) : one.width < other.width
    }
}

/// One layer of edges, and the areas it draws.
struct AreaEdges: Equatable {
    var look: AreaEdgeLook
    /// The areas with such an edge, each as ``AreaFeatures/key(_:)`` writes its id, sorted. None for a layer that is only
    /// kept until the edges it drew are drawn by others.
    var areas: [String]

    /// The layer's `filter`: a `match`, which looks an area up in one step however many there are. It takes no empty list,
    /// and `none` is no area's: each has a prefix.
    var filter: [Any] {
        ["match", ["get", "maqs_id"], areas.isEmpty ? ["none"] : areas, true, false]
    }

    /// The layer as a style holds it, on the source of the fills.
    var styleLayer: [String: Any] {
        var paint: [String: Any] = ["line-color": AreaPaint.edgeColor, "line-width": AreaPaint.width(look.width),
                                    "line-opacity": AreaPaint.edgeOpacity]
        if let dash = AreaPaint.dash(look) { paint["line-dasharray"] = dash }
        return ["id": look.layerID, "type": "line", "source": "maqs-areas", "filter": filter,
                "layout": ["line-join": "round"], "paint": paint]
    }
}

/// How the style draws the app's areas.
///
/// The colours are in the areas' data, so a still picture needs nothing else, and a state MapLibre keeps for a feature
/// goes before them, so a map can change one area's without its outline. A dash can be neither: MapLibre takes one for a
/// whole layer. So the edges of one width and dash are a layer.
enum AreaPaint {
    static let fillKey = "maqs_fill"
    static let edgeKey = "maqs_edge"
    static let acrossKey = "maqs_across"

    /// The `fill-color` of `maqs-areas`.
    static var fillColor: Any { color(fillKey) }
    /// The `line-color` of every layer of edges.
    static var edgeColor: Any { color(edgeKey) }

    /// The colour a feature's state has under `key`, else the one in its data, else none.
    private static func color(_ key: String) -> [Any] {
        ["to-color", ["coalesce", ["feature-state", key], ["get", key]] as [Any], StyleAssembler.transparent]
    }

    // MARK: Edges

    /// The most layers of edges a map gets. Each costs a draw call for every tile in view and its share of every layout,
    /// and an app that marks a state or two needs three or four.
    static let mostLayers = 16

    /// The layers of the areas' edges, from the bottom up: thin ones first, because neighbours share a border and a wide
    /// edge, which marks one of them, is not to lose half of itself under the other's. Of two areas with one id the last
    /// decides, as it does for the fill. None for areas without an edge.
    ///
    /// With more than ``mostLayers`` looks, those that come first in `areas` have a layer, and the others are drawn as the
    /// nearest of them.
    static func edges(of areas: [MapArea]) -> [AreaEdges] {
        guard areas.contains(where: { $0.edge != nil }) else { return [] }
        var looks: [String: AreaEdgeLook] = [:]
        for area in areas {
            looks[AreaFeatures.key(area.id)] = area.edge.map { AreaEdgeLook(width: $0.width, dash: $0.dash) }
        }
        if Set(looks.values).count > mostLayers {
            logger.warning("the areas' edges have more than \(mostLayers) widths and dashes: some are drawn as the nearest")
            var drawn: [AreaEdgeLook] = []
            for area in areas where drawn.count < mostLayers {
                if let look = looks[AreaFeatures.key(area.id)], !drawn.contains(look) { drawn.append(look) }
            }
            looks = looks.mapValues { nearest(to: $0, of: drawn) }
        }
        return Dictionary(grouping: looks.keys) { looks[$0] }
            .compactMap { look, areas in look.map { AreaEdges(look: $0, areas: areas.sorted()) } }
            .sorted { $0.look < $1.look }
    }

    /// The one of `drawn` that looks most like `look`: dashed or solid as it is, then as wide.
    private static func nearest(to look: AreaEdgeLook, of drawn: [AreaEdgeLook]) -> AreaEdgeLook {
        guard !drawn.contains(look) else { return look }
        func distance(_ other: AreaEdgeLook) -> Double {
            abs(other.width - look.width) + (other.dash.isEmpty == look.dash.isEmpty ? 0 : 1000)
        }
        return drawn.min { distance($0) < distance($1) } ?? look
    }

    /// The share of the area's size an edge is at most.
    private static let share = 1.0 / 24
    /// The size in points from which an area has an edge. An edge there is a third of a point wide, a pixel, and MapLibre
    /// draws a thinner line no fainter than half a pixel's worth.
    private static let smallest = 8
    /// The least width in points, for an area without any extent.
    private static let thinnest = 0.01
    /// The last zoom with a stop of its own. The map goes no further than 25.5, where every area has its full edge.
    private static let deepestZoom = 24

    /// The `line-width` for edges of `width` points, by how large the area is on the screen: a ``share`` of it at most.
    ///
    /// Never 0, also where ``edgeOpacity`` hides the edge: between two zooms MapLibre's shader divides a dash by the width
    /// at the lower one.
    static func width(_ width: Double) -> Any {
        byZoom { scale in
            ["min", width, ["max", thinnest, ["*", ["get", acrossKey], scale * share] as [Any]] as [Any]]
        }
    }

    /// The `line-opacity` of the edges: 0 on an area under ``smallest`` points at a whole zoom, else 1.
    static var edgeOpacity: Any {
        byZoom { scale in ["case", ["<", ["*", ["get", acrossKey], scale] as [Any], smallest] as [Any], 0, 1] }
    }

    /// An expression that is `value` at every whole zoom, given how many times larger the map is there than at zoom 0.
    ///
    /// MapLibre works out a value that depends on the feature at whole zooms, so every zoom has a stop. Between two it goes
    /// by powers of two, as an area's size does.
    private static func byZoom(_ value: (Double) -> [Any]) -> Any {
        var expression: [Any] = ["interpolate", ["exponential", 2] as [Any], ["zoom"]]
        for zoom in 0...deepestZoom { expression += [zoom, value(Double(1 << zoom))] as [Any] }
        return expression
    }

    /// The `line-dasharray` of `look`, which MapLibre counts in widths of the line; nil for a solid edge.
    static func dash(_ look: AreaEdgeLook) -> [Double]? {
        look.dash.isEmpty ? nil : look.dash.map { $0 / look.width }
    }
}
