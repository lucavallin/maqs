import Foundation

/// Turns a base style plus the run-time inputs into the one style JSON the map loads.
///
/// The package's own layers (installed-region overlays and the content areas, lines and markers) are part of the
/// assembled JSON, so a style load needs only their data set again. Works on `JSONSerialization` values, not a model of
/// the style specification: whatever the base style says and this type does not touch passes through unchanged.
enum StyleAssembler {
    private typealias JSON = [String: Any]

    static let reservedPrefix = "maqs-"
    static let transparent = "rgba(0,0,0,0)"

    static func assemble(_ base: Data, _ inputs: StyleInputs) throws(MapError) -> String {
        var style = try parse(base)
        var sources = style["sources"] as? JSON ?? [:]
        var layers = style["layers"] as? [JSON] ?? []

        sources["basemap"] = tileSource(sources["basemap"] as? JSON ?? [:], inputs.basemap, encoding: nil)
        if let terrain = inputs.terrain {
            if let source = sources["terrain"] as? JSON {
                sources["terrain"] = tileSource(source, terrain, encoding: "terrarium")
            }
        } else {
            sources["terrain"] = nil
            layers.removeAll { $0["source"] as? String == "terrain" }
        }
        if let landcover = inputs.landcover, let source = sources["landcover"] as? JSON {
            sources["landcover"] = tileSource(source, landcover, encoding: nil)
        } else {
            sources["landcover"] = nil
            layers.removeAll { $0["source"] as? String == "landcover" }
        }

        style["glyphs"] = inputs.glyphs
        style["sprite"] = inputs.sprite
        layers = layers.map { adapt($0, inputs) }

        let overlay = overlayStyle(inputs)
        let content = contentStyle(inputs)
        sources.merge(overlay.sources) { _, new in new }
        sources.merge(content.sources) { _, new in new }
        // Every overlay layer goes under the base map's labels: place and road names stay readable over the trails,
        // and the base map's labels, towns among them, always win label placement over the overlays' plates and places.
        // Of the app's own content the lines and markers draw above them, and the areas below the roads. An app can have
        // the lines go under the labels as well, right above the overlays' trails.
        let firstSymbol = layers.firstIndex { $0["type"] as? String == "symbol" } ?? layers.endIndex
        let firstRoad = layers.firstIndex { roadLayers.contains($0["source-layer"] as? String ?? "") } ?? layers.endIndex
        let underLabels = overlay.lines + (inputs.content.lineLook.liesUnderLabels ? content.lines : [])
        layers.insert(contentsOf: underLabels + overlay.symbols, at: firstSymbol)
        layers.insert(areasLayer, at: min(firstRoad, firstSymbol))
        layers += (inputs.content.lineLook.liesUnderLabels ? [] : content.lines) + content.markers
        style["sources"] = sources
        style["layers"] = layers

        do {
            // Sorted keys make the text depend on the inputs only: the map loads a style only when the text changes.
            let data = try JSONSerialization.data(withJSONObject: style, options: [.withoutEscapingSlashes, .sortedKeys])
            return String(decoding: data, as: UTF8.self)
        } catch {
            throw .invalidStyle("the assembled style cannot be written as JSON")
        }
    }

    // MARK: Base style

    private static func parse(_ base: Data) throws(MapError) -> JSON {
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: base)
        } catch {
            throw .invalidStyle("the style is not valid JSON")
        }
        guard let style = parsed as? JSON else { throw .invalidStyle("the style is not a JSON object") }
        guard let layers = style["layers"] as? [Any] else { throw .invalidStyle("the style has no \"layers\" array") }
        guard let sources = style["sources"] as? JSON, let basemap = sources["basemap"] as? JSON else {
            throw .invalidStyle("the style has no \"basemap\" source")
        }
        guard basemap["type"] as? String == "vector" else { throw .invalidStyle("the \"basemap\" source is not a vector source") }
        if let name = sources.first(where: { !($0.value is JSON) })?.key {
            throw .invalidStyle("the source \"\(name)\" is not a JSON object")
        }
        if layers.contains(where: { !($0 is JSON) }) { throw .invalidStyle("a \"layers\" element is not a JSON object") }
        if let id = sources.keys.first(where: { $0.hasPrefix(reservedPrefix) }) {
            throw .invalidStyle("the source id \"\(id)\" starts with \"\(reservedPrefix)\", which the package reserves")
        }
        for case let layer as JSON in layers {
            if let id = layer["id"] as? String, id.hasPrefix(reservedPrefix) {
                throw .invalidStyle("the layer id \"\(id)\" starts with \"\(reservedPrefix)\", which the package reserves")
            }
        }
        return style
    }

    private static func tileSource(_ source: JSON, _ template: TileTemplate, encoding: String?) -> JSON {
        var source = source
        // MapLibre ignores `tiles` when a `url` is present, which would keep a custom style on its own host.
        source["url"] = nil
        source["tiles"] = [template.template]
        source["minzoom"] = template.minZoom
        source["maxzoom"] = template.maxZoom
        source["tileSize"] = template.tileSize
        source["attribution"] = template.attribution.joined(separator: " · ")
        source["encoding"] = encoding
        return source
    }

    /// Language coalescing for labels and visibility plus filter for point-of-interest layers.
    private static func adapt(_ layer: JSON, _ inputs: StyleInputs) -> JSON {
        var layer = layer
        var layout = layer["layout"] as? JSON ?? [:]
        if let language = inputs.labelLanguage, isPlainName(layout["text-field"]) {
            layout["text-field"] = nameExpression(language)
        }
        if let key = (layer["metadata"] as? JSON)?["maqs:poi-key"] as? String {
            let values = inputs.pointsOfInterest.filter { $0.key == key }.map(\.value).sorted()
            if values.isEmpty {
                layout["visibility"] = "none"
            } else {
                layout["visibility"] = "visible"
                let match: [Any] = ["in", ["get", key], ["literal", values]]
                layer["filter"] = layer["filter"].map { ["all", $0, match] as [Any] } ?? match
            }
        }
        if !layout.isEmpty { layer["layout"] = layout }
        return layer
    }

    private static func isPlainName(_ field: Any?) -> Bool {
        if let text = field as? String { return text == "{name}" }
        if let list = field as? [Any], list.count == 2 {
            return list[0] as? String == "get" && list[1] as? String == "name"
        }
        return false
    }

    private static func nameExpression(_ language: String?) -> [Any] {
        guard let language else { return ["get", "name"] }
        return ["coalesce", ["get", "name_\(language)"], ["get", "name"]]
    }

    // MARK: Palette

    /// The scheme's ``MapPalette`` colours as the style writes them, with the app's accent.
    private struct Palette {
        var accent: String
        var casing: String
        var hiddenLine: String
        var solidLine: String
        var text: String

        init(_ content: ContentStyle) {
            let colors = MapPalette.scheme(dark: content.dark)
            accent = content.accentHex
            casing = MapPalette.hex(colors.casing)
            hiddenLine = MapPalette.rgba(colors.text, alpha: content.lineLook.hiddenOpacity)
            solidLine = MapPalette.hex(colors.grey)
            text = MapPalette.hex(colors.text)
        }
    }

    private static var round: JSON { ["line-cap": "round", "line-join": "round"] }
    private static var boldFont: [String] { ["noto_sans_bold"] }
    private static func isSolid() -> [Any] { ["==", ["get", "maqs_style"], "solid"] }
    /// The line's own colour, else `color`.
    private static func ownColor(else color: String) -> [Any] { ["coalesce", ["get", "maqs_color"], color] }
    /// The line's own width, else `width`.
    private static func ownWidth(else width: Int) -> [Any] { ["coalesce", ["get", "maqs_width"], width] }
    /// `points` more than the line's width, for what lies under it. A line without a width of its own counts
    /// `LinePaint.width`, the active one too, so both lie on the same casing.
    private static func wider(by points: Double) -> [Any] { ["+", ownWidth(else: LinePaint.width), points] }

    private static func line(
        _ id: String, source: String, sourceLayer: String? = nil, filter: Any? = nil, paint: JSON
    ) -> JSON {
        var layer: JSON = ["id": id, "type": "line", "source": source, "layout": round, "paint": paint]
        layer["source-layer"] = sourceLayer
        layer["filter"] = filter
        return layer
    }

    // MARK: Overlays

    /// The overlays' sources and their layers, which go below the base map's labels: the trail lines, then the symbols,
    /// which are settlement names, trail plates and place markers, each group in region order. Higher layers are placed
    /// first, so a place marker wins over a plate and a plate over a settlement name.
    private static func overlayStyle(_ inputs: StyleInputs) -> (sources: JSON, lines: [JSON], symbols: [JSON]) {
        let palette = Palette(inputs.content)
        var sources: JSON = [:]
        var lines: [JSON] = []
        var plates: [JSON] = []
        var placeNames: [JSON] = []
        var placeMarkers: [JSON] = []
        for overlay in inputs.overlays {
            let id = "maqs-\(overlay.layer.rawValue)-\(overlay.region)"
            sources[id] = ["type": "vector", "url": "pmtiles://" + overlay.fileURL.absoluteString] as JSON
            switch overlay.layer {
            case .trails:
                guard inputs.showsTrails else { continue }
                lines += trailLines(id, palette)
                plates.append(trailPlate(id, dark: inputs.content.dark))
            case .places:
                placeNames.append(placesLayer(id, inputs, palette, settlements: true))
                placeMarkers.append(placesLayer(id, inputs, palette, settlements: false))
            }
        }
        return (sources, lines, placeNames + plates + placeMarkers)
    }

    /// The zoom from which the grey trails and their plates draw: below it a region's network is a solid mass. The
    /// selected trail draws at every zoom.
    private static let trailMinZoom = 11

    private static func trailLines(_ source: String, _ palette: Palette) -> [JSON] {
        func trailLine(_ suffix: String, minZoom: Int? = nil, filter: Any? = nil, paint: JSON) -> JSON {
            var layer = line("\(source)-\(suffix)", source: source, sourceLayer: "trails", filter: filter, paint: paint)
            layer["minzoom"] = minZoom
            return layer
        }
        return [
            trailLine("casing", minZoom: trailMinZoom, paint: ["line-color": palette.casing, "line-width": 8]),
            trailLine("line", minZoom: trailMinZoom, paint: ["line-color": palette.solidLine, "line-width": 4]),
            trailLine("selected", filter: ["==", ["get", "id"], -1] as [Any], paint: ["line-color": palette.accent, "line-width": 5]),
        ]
    }

    private static func trailPlate(_ source: String, dark: Bool) -> JSON {
        [
            "id": "\(source)-plate", "type": "symbol", "source": source, "source-layer": "trails", "minzoom": trailMinZoom,
            "layout": [
                "symbol-placement": "line", "icon-image": dark ? "maqs-plate-dark" : "maqs-plate-light", "icon-text-fit": "both",
                "text-field": ["get", "ref"], "text-font": boldFont, "text-size": 11,
            ] as JSON,
            "filter": ["all", ["has", "ref"], ["!=", ["get", "ref"], ""]] as [Any],
            "paint": ["text-color": MapPalette.hex(MapPalette.plateText)] as JSON,
        ]
    }

    /// The kinds the places overlay draws as a name only, without a marker.
    private static let settlementKinds = ["city", "hamlet", "isolated_dwelling", "town", "village"]

    /// One of a region's two places layers: its settlements as a name only (`<source>-names`), or every other kind as a
    /// round marker with the name under it (`<source>-markers`). Like every overlay layer, each id is its source id plus
    /// a one-word suffix, so no region id can make two layer ids equal.
    private static func placesLayer(_ source: String, _ inputs: StyleInputs, _ palette: Palette, settlements: Bool) -> JSON {
        let scheme = inputs.content.dark ? "-dark" : "-light"
        var layout: JSON = [
            "text-field": nameExpression(inputs.labelLanguage), "text-font": boldFont, "text-size": 13,
            "symbol-sort-key": ["-", 0, ["get", "rank_score"]] as [Any],
        ]
        if !settlements {
            layout["icon-image"] = [
                "coalesce", ["image", ["concat", "maqs-place-", ["get", "kind"], scheme]], ["image", "maqs-place-other\(scheme)"],
            ] as [Any]
            layout["text-anchor"] = "top"
            layout["text-offset"] = [0, 0.8]
            layout["text-optional"] = true
        }
        let isSettlement: [Any] = ["in", ["get", "kind"], ["literal", settlementKinds]]
        var filter: [Any] = settlements ? isSettlement : ["!", isSettlement]
        var layer: JSON = [
            "id": "\(source)-\(settlements ? "names" : "markers")", "type": "symbol", "source": source, "source-layer": "places",
            "paint": ["text-color": palette.text, "text-halo-color": palette.casing, "text-halo-width": 2] as JSON,
        ]
        if let kinds = inputs.visiblePlaceKinds {
            if kinds.isEmpty {
                layout["visibility"] = "none"
            } else {
                filter = ["all", filter, ["in", ["get", "kind"], ["literal", kinds.sorted()]]]
            }
        }
        layer["filter"] = filter
        layer["layout"] = layout
        return layer
    }

    // MARK: Content

    /// The Shortbread layers that hold the roads: the areas go below the first style layer that draws one, so above the
    /// land cover, the hillshade and the water. In a style that draws none they go below the overlays.
    private static let roadLayers: Set<String> = ["bridges", "street_polygons", "streets"]

    /// The app's areas. Their edges, where they have any, are layers of their own right above this one
    /// (``AreaPaint/edges(of:)``).
    private static var areasLayer: JSON {
        ["id": "maqs-areas", "type": "fill", "source": "maqs-areas", "paint": ["fill-color": AreaPaint.fillColor]]
    }

    /// The content's sources and their layers but for the areas': the app's lines, and the markers, which always end the
    /// style.
    private static func contentStyle(_ inputs: StyleInputs) -> (sources: JSON, lines: [JSON], markers: [JSON]) {
        let palette = Palette(inputs.content)
        let look = inputs.content.lineLook
        let empty: JSON = ["type": "FeatureCollection", "features": [Any]()]
        let sources: JSON = [
            "maqs-areas": ["type": "geojson", "data": empty] as JSON,
            "maqs-lines": ["type": "geojson", "data": empty] as JSON,
            "maqs-markers": ["type": "geojson", "data": empty] as JSON,
            "maqs-moving": ["type": "geojson", "data": empty] as JSON,
        ]
        let active: [Any] = ["==", ["get", "maqs_active"], true]
        let cased: [Any] = ["all", isSolid(), ["==", ["get", "maqs_casing"], true]]
        let unselected: [Any] = ["!=", ["get", "maqs_selected"], true]
        var lines: [JSON] = [
            line("maqs-lines-hidden", source: "maqs-lines", filter: ["==", ["get", "maqs_style"], "hidden"] as [Any], paint: [
                "line-color": palette.hiddenLine, "line-width": look.hiddenWidth, "line-dasharray": LinePaint.hiddenDash,
            ]),
        ]
        if inputs.content.dark {
            lines.append(line("maqs-lines-glow", source: "maqs-lines", filter: ["all", isSolid(), ["==", ["get", "maqs_glow"], true]] as [Any], paint: [
                "line-color": ownColor(else: palette.accent), "line-opacity": look.glowOpacity,
                "line-width": wider(by: look.glowMargin), "line-blur": look.glowBlur,
            ]))
        } else {
            lines.append(line("maqs-lines-casing-edge", source: "maqs-lines", filter: cased, paint: [
                "line-color": palette.text, "line-opacity": look.edgeOpacity, "line-width": wider(by: look.edgeMargin),
            ]))
        }
        lines += [
            line("maqs-lines-casing", source: "maqs-lines", filter: cased, paint: [
                "line-color": palette.casing, "line-width": wider(by: look.casingMargin),
            ]),
            line("maqs-lines-solid", source: "maqs-lines", filter: ["all", isSolid(), ["!=", ["get", "maqs_active"], true]] as [Any], paint: [
                "line-color": ownColor(else: palette.solidLine), "line-width": ownWidth(else: LinePaint.width),
            ]),
            line("maqs-lines-active", source: "maqs-lines", filter: ["all", isSolid(), active] as [Any], paint: [
                "line-color": ownColor(else: palette.accent), "line-width": ownWidth(else: LinePaint.activeWidth),
            ]),
        ]
        let markers = [
            markerLayer("maqs-markers-ranked", filter: ["all", ["has", "maqs_rank"], unselected] as [Any], palette, ranked: true),
            markerLayer("maqs-markers", filter: ["all", ["!", ["has", "maqs_rank"]], unselected] as [Any], palette),
            markerLayer("maqs-markers-selected", filter: ["==", ["get", "maqs_selected"], true], palette),
            movingMarkerLayer,
        ]
        return (sources, lines, markers)
    }

    /// The one marker that moves. It is always drawn, and neither pushes a label aside nor makes one come and go where it
    /// passes.
    private static var movingMarkerLayer: JSON {
        let layout: JSON = markerPlacement.merging(["icon-allow-overlap": true, "icon-ignore-placement": true]) { _, new in new }
        return ["id": "maqs-moving", "type": "symbol", "source": "maqs-moving", "layout": layout]
    }

    /// An image stands on its coordinate by its centre, or as the marker's data says.
    private static var markerPlacement: JSON {
        [
            "icon-image": ["get", "maqs_image"],
            "icon-anchor": ["coalesce", ["get", "maqs_anchor"], "center"] as [Any],
            "icon-offset": ["coalesce", ["get", "maqs_offset"], ["literal", [0, 0]]] as [Any],
        ]
    }

    /// The markers' symbol layer. Ranked markers (`maqs_rank`) do not overlap one another and are placed highest rank
    /// first, so the less important give way; the others are always drawn, in the app's order (`maqs_order`), the last
    /// on top.
    private static func markerLayer(_ id: String, filter: [Any], _ palette: Palette, ranked: Bool = false) -> JSON {
        let sortKey: [Any] = ranked ? ["-", 0, ["get", "maqs_rank"]] : ["get", "maqs_order"]
        let layout: JSON = markerPlacement.merging([
            "icon-allow-overlap": !ranked, "symbol-sort-key": sortKey,
            "text-field": ["get", "maqs_label"], "text-font": boldFont, "text-size": 13,
            "text-anchor": "top", "text-offset": [0, 0.8], "text-optional": true,
        ]) { _, new in new }
        return [
            "id": id, "type": "symbol", "source": "maqs-markers", "filter": filter,
            "layout": layout,
            "paint": ["text-color": palette.text, "text-halo-color": palette.casing, "text-halo-width": 2] as JSON,
        ]
    }
}
