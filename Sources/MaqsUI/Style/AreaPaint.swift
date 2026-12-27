import Foundation

/// The width and the dash of an edge, which a layer has for all the areas in it.
struct AreaEdgeLook: Hashable {
    /// In points.
    var width: Double
    /// In points; empty for a solid edge.
    var dash: [Double]

    /// The id of the layer that draws it.
    var layerID: String {
        (["maqs-areas-edge", "\(width)"] + dash.map { "\($0)" }).joined(separator: "-")
    }
}

/// One layer of edges, and the areas it draws.
struct AreaEdges: Equatable {
    var look: AreaEdgeLook
    /// The areas with such an edge, each as ``AreaFeatures/key(_:)`` writes its id, sorted.
    var areas: [String]

    /// The layer's `filter`: a `match`, which looks an area up in one step however many there are.
    var filter: [Any] {
        ["match", ["get", "maqs_id"], areas, true, false]
    }

    /// The layer as a style holds it, on the source of the fills.
    var styleLayer: [String: Any] {
        var paint: [String: Any] = ["line-color": AreaPaint.edgeColor, "line-width": AreaPaint.width(look.width)]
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

    /// The layers of the areas' edges, from the bottom up: thin ones first, because neighbours share a border and a wide
    /// edge, which marks one of them, is not to lose half of itself under the other's. Of two areas with one id the last
    /// decides, as it does for the fill. None for areas without an edge.
    static func edges(of areas: [MapArea]) -> [AreaEdges] {
        guard areas.contains(where: { $0.edge != nil }) else { return [] }
        var looks: [String: AreaEdgeLook] = [:]
        for area in areas {
            looks[AreaFeatures.key(area.id)] = area.edge.map { AreaEdgeLook(width: $0.width, dash: $0.dash) }
        }
        return Dictionary(grouping: looks.keys) { looks[$0] }
            .compactMap { look, areas in look.map { AreaEdges(look: $0, areas: areas.sorted()) } }
            .sorted { one, other in
                one.look.width == other.look.width
                    ? one.look.dash.lexicographicallyPrecedes(other.look.dash) : one.look.width < other.look.width
            }
    }

    /// The share of the area's size an edge is at most.
    private static let share = 1.0 / 24
    /// The size in points from which an area has an edge. An edge there is a third of a point wide, a pixel, and MapLibre
    /// draws a thinner line no fainter than half a pixel's worth.
    private static let smallest = 8
    /// The last zoom with a stop of its own. The map goes no further than 25.5, where every area has its full edge.
    private static let deepestZoom = 24

    /// The `line-width` for edges of `width` points, by how large the area is on the screen: a ``share`` of it at most, and
    /// nothing under ``smallest``.
    ///
    /// MapLibre works out a width that depends on the feature at whole zooms, so every zoom has a stop. Between two it goes
    /// by powers of two, as the area's size does.
    static func width(_ width: Double) -> Any {
        var expression: [Any] = ["interpolate", ["exponential", 2] as [Any], ["zoom"]]
        for zoom in 0...deepestZoom {
            let scale = Double(1 << zoom)
            expression += [zoom, [
                "case", ["<", ["*", ["get", acrossKey], scale] as [Any], smallest] as [Any], 0,
                ["min", width, ["*", ["get", acrossKey], scale * share] as [Any]] as [Any],
            ] as [Any]]
        }
        return expression
    }

    /// The `line-dasharray` of `look`, which MapLibre counts in widths of the line; nil for a solid edge.
    static func dash(_ look: AreaEdgeLook) -> [Double]? {
        look.dash.isEmpty ? nil : look.dash.map { $0 / look.width }
    }
}
