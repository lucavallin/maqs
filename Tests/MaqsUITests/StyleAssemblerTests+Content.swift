import Foundation
import Testing

@testable import MaqsUI

extension StyleAssemblerTests {
    @Test func appendsTheContentLayersLastInOrder() throws {
        let light = ids(try bundled(dark: false, Self.inputs()))
        #expect(Array(light.suffix(9)) == [
            "maqs-lines-hidden", "maqs-lines-casing-edge", "maqs-lines-casing", "maqs-lines-solid", "maqs-lines-active",
            "maqs-markers-ranked", "maqs-markers", "maqs-markers-selected", "maqs-moving",
        ])
        let dark = ids(try bundled(dark: true, Self.inputs(dark: true)))
        #expect(Array(dark.suffix(9)) == [
            "maqs-lines-hidden", "maqs-lines-glow", "maqs-lines-casing", "maqs-lines-solid", "maqs-lines-active",
            "maqs-markers-ranked", "maqs-markers", "maqs-markers-selected", "maqs-moving",
        ])
        #expect(!light.contains("maqs-lines-glow"))
        #expect(!dark.contains("maqs-lines-casing-edge"))
    }

    @Test func contentSourcesAreEmptyGeoJSON() throws {
        let style = try bundled(dark: false, Self.inputs())
        for name in ["maqs-areas", "maqs-lines", "maqs-markers", "maqs-moving"] {
            let source = try #require(sources(style)[name] as? JSON)
            #expect(source["type"] as? String == "geojson")
            #expect(json(source["data"]) == #"{"features":[],"type":"FeatureCollection"}"#)
        }
    }

    /// The fill covers the ground, water included, and nothing that is drawn on it: the roads, the overlays and the
    /// labels.
    @Test(arguments: [false, true])
    func areasSitBelowRoadsAndLabels(dark: Bool) throws {
        let style = try bundled(dark: dark, Self.inputs(dark: dark, overlays: Self.overlays(["veneto"])))
        let all = layers(style)
        let area = try #require(all.firstIndex { $0["id"] as? String == "maqs-areas" })
        #expect(all[area]["type"] as? String == "fill")
        #expect(all[area]["source"] as? String == "maqs-areas")
        #expect(json((all[area]["paint"] as? JSON)?["fill-color"])
            == #"["to-color",["coalesce",["feature-state","maqs_fill"],["get","maqs_fill"]],"rgba(0,0,0,0)"]"#)
        let ground = all.indices.filter {
            ["terrain", "landcover"].contains(all[$0]["source"] as? String)
                || ["ocean", "land", "water_polygons", "water_lines"].contains(all[$0]["source-layer"] as? String)
        }
        #expect(ground.count > 30)
        #expect(ground.allSatisfy { $0 < area })
        let above = all.indices.filter {
            ["streets", "street_polygons", "bridges"].contains(all[$0]["source-layer"] as? String)
                || all[$0]["type"] as? String == "symbol" || (all[$0]["id"] as? String)?.hasPrefix("maqs-") == true
        }
        #expect(above.count > 150)
        #expect(above.allSatisfy { $0 >= area })
    }

    /// A custom style without roads: the areas go below its labels and the overlays. Without labels either, on top of
    /// it.
    @Test func withoutRoadsAreasSitBelowTheOverlaysAndTheLabels() throws {
        let style = try assemble(Self.minimal, Self.inputs(overlays: Self.overlays(["v"])))
        #expect(Array(ids(style).prefix(4)) == ["background", "fill", "maqs-areas", "maqs-trails-v-casing"])
        let bare = Data(#"{"sources":{"basemap":{"type":"vector"}},"layers":[{"id":"background","type":"background"}]}"#.utf8)
        #expect(Array(ids(try assemble(bare, Self.inputs())).prefix(3)) == ["background", "maqs-areas", "maqs-lines-hidden"])
    }

    @Test(arguments: [false, true])
    func stylesTheContentLines(dark: Bool) throws {
        let style = try bundled(dark: dark, Self.inputs(dark: dark))
        let casingColor = dark ? "#191F28" : "#FFFFFF"
        let hidden = try layer(style, "maqs-lines-hidden")
        #expect(json(hidden["filter"]) == #"["==",["get","maqs_style"],"hidden"]"#)
        #expect(json((hidden["paint"] as? JSON)?["line-dasharray"]) == "[1.333,1.667]")
        #expect((hidden["paint"] as? JSON)?["line-width"] as? Double == 3)
        #expect((hidden["paint"] as? JSON)?["line-color"] as? String == (dark ? "rgba(230,237,243,0.5)" : "rgba(16,22,32,0.5)"))
        let casing = try layer(style, "maqs-lines-casing")
        #expect((casing["paint"] as? JSON)?["line-color"] as? String == casingColor)
        let solid = try layer(style, "maqs-lines-solid")
        #expect(json(solid["filter"]) == #"["all",["==",["get","maqs_style"],"solid"],["!=",["get","maqs_active"],true]]"#)
        let active = try layer(style, "maqs-lines-active")
        #expect(json(active["filter"]) == #"["all",["==",["get","maqs_style"],"solid"],["==",["get","maqs_active"],true]]"#)
        for id in ["maqs-lines-hidden", "maqs-lines-casing", "maqs-lines-solid", "maqs-lines-active"] {
            let layout = try #require(layer(style, id)["layout"] as? JSON)
            #expect(layout["line-cap"] as? String == "round")
            #expect(layout["line-join"] as? String == "round")
            #expect(try layer(style, id)["source"] as? String == "maqs-lines")
        }
    }

    /// A line's own colour and width come first, the active line's too; without them the map's own are the fallbacks:
    /// grey at 4 points, the accent at 5.
    @Test(arguments: [false, true])
    func theStylePrefersTheLinesOwnColourAndWidth(dark: Bool) throws {
        let style = try bundled(dark: dark, Self.inputs(dark: dark))
        let solid = try #require(layer(style, "maqs-lines-solid")["paint"] as? JSON)
        #expect(json(solid["line-color"]) == #"["coalesce",["get","maqs_color"],"\#(dark ? "#737980" : "#8A8F96")"]"#)
        #expect(json(solid["line-width"]) == #"["coalesce",["get","maqs_width"],4]"#)
        let active = try #require(layer(style, "maqs-lines-active")["paint"] as? JSON)
        #expect(json(active["line-color"]) == ##"["coalesce",["get","maqs_color"],"#FF5500"]"##)
        #expect(json(active["line-width"]) == #"["coalesce",["get","maqs_width"],5]"#)
    }

    /// What `value`, a paint value of the content lines, comes to for a line that sets neither colour nor width.
    private func withoutOwnValues(_ value: Any?) -> Any? {
        guard let expression = value as? [Any], let name = expression.first as? String else { return value }
        switch name {
        case "coalesce": return expression.last
        case "+": return expression.dropFirst().compactMap { withoutOwnValues($0) as? Double }.reduce(0, +)
        default: return nil
        }
    }

    @Test(arguments: [false, true])
    func aLineWithoutAColourLooksAsBefore(dark: Bool) throws {
        let style = try bundled(dark: dark, Self.inputs(dark: dark))
        let expected: [(layer: String, color: String, width: Double)] = [
            ("maqs-lines-solid", dark ? "#737980" : "#8A8F96", 4),
            ("maqs-lines-active", "#FF5500", 5),
            ("maqs-lines-casing", dark ? "#191F28" : "#FFFFFF", 8),
            dark ? ("maqs-lines-glow", "#FF5500", 12) : ("maqs-lines-casing-edge", "#101620", 9),
        ]
        for (id, color, width) in expected {
            let paint = try #require(layer(style, id)["paint"] as? JSON)
            #expect(withoutOwnValues(paint["line-color"]) as? String == color, "\(id)")
            #expect(withoutOwnValues(paint["line-width"]) as? Double == width, "\(id)")
        }
    }

    /// The casing is 4 points wider than the line, 8 for a line without a width of its own, active or not, and drawn
    /// only for the lines that have one.
    @Test(arguments: [false, true])
    func theCasingFollowsTheLinesWidthAndItsSwitch(dark: Bool) throws {
        let casing = try layer(bundled(dark: dark, Self.inputs(dark: dark)), "maqs-lines-casing")
        #expect(json((casing["paint"] as? JSON)?["line-width"]) == #"["+",["coalesce",["get","maqs_width"],4],4]"#)
        #expect(json(casing["filter"]) == #"["all",["==",["get","maqs_style"],"solid"],["==",["get","maqs_casing"],true]]"#)
    }

    /// The glow takes the line's own colour, else the accent, and stays 8 points wider than the line: 12 without a width.
    @Test func glowIsBlurredAndDarkOnlyInTheLinesColour() throws {
        let glow = try layer(bundled(dark: true, Self.inputs(dark: true)), "maqs-lines-glow")
        let paint = try #require(glow["paint"] as? JSON)
        #expect(json(paint["line-color"]) == ##"["coalesce",["get","maqs_color"],"#FF5500"]"##)
        #expect(paint["line-opacity"] as? Double == 0.6)
        #expect(json(paint["line-width"]) == #"["+",["coalesce",["get","maqs_width"],4],8]"#)
        #expect(paint["line-blur"] as? Double == 6)
        #expect(json(glow["filter"]) == #"["all",["==",["get","maqs_style"],"solid"],["==",["get","maqs_glow"],true]]"#)
    }

    @Test func casingEdgeIsALightOnlyThinOutline() throws {
        let edge = try layer(bundled(dark: false, Self.inputs()), "maqs-lines-casing-edge")
        let paint = try #require(edge["paint"] as? JSON)
        #expect(json(paint["line-width"]) == #"["+",["coalesce",["get","maqs_width"],4],5]"#)
        #expect(paint["line-color"] as? String == "#101620")
        #expect(paint["line-opacity"] as? Double == 0.25)
        #expect(json(edge["filter"]) == #"["all",["==",["get","maqs_style"],"solid"],["==",["get","maqs_casing"],true]]"#)
    }

    @Test func stylesTheMarkers() throws {
        let style = try bundled(dark: false, Self.inputs())
        let markers = try layer(style, "maqs-markers")
        #expect(markers["source"] as? String == "maqs-markers")
        #expect(json(markers["filter"]) == #"["all",["!",["has","maqs_rank"]],["!=",["get","maqs_selected"],true]]"#)
        let layout = try #require(markers["layout"] as? JSON)
        #expect(json(layout["icon-image"]) == #"["get","maqs_image"]"#)
        #expect(json(layout["text-field"]) == #"["get","maqs_label"]"#)
        #expect(layout["text-anchor"] as? String == "top")
        #expect(layout["icon-allow-overlap"] as? Bool == true)
        #expect(layout["text-optional"] as? Bool == true)
        #expect(json(layout["text-font"]) == #"["noto_sans_bold"]"#)
        #expect(layout["text-size"] as? Double == 13)
        #expect((markers["paint"] as? JSON)?["text-halo-width"] as? Double == 2)
        #expect((markers["paint"] as? JSON)?["text-halo-color"] as? String == "#FFFFFF")
        let selected = try layer(style, "maqs-markers-selected")
        #expect(json(selected["filter"]) == #"["==",["get","maqs_selected"],true]"#)
        #expect(json((selected["layout"] as? JSON)?["icon-image"]) == #"["get","maqs_image"]"#)
    }

    /// Unranked markers are drawn in the app's order, the last on top; ranked ones by their rank.
    @Test func unrankedMarkersAreDrawnInTheAppsOrder() throws {
        let style = try bundled(dark: false, Self.inputs())
        #expect(json((try layer(style, "maqs-markers")["layout"] as? JSON)?["symbol-sort-key"]) == #"["get","maqs_order"]"#)
        #expect(json((try layer(style, "maqs-markers-ranked")["layout"] as? JSON)?["symbol-sort-key"])
            == #"["-",0,["get","maqs_rank"]]"#)
    }

    /// Each marker says how its image stands on its coordinate: by its centre, unless its data says otherwise.
    @Test func everyMarkerLayerPlacesTheImageAsItsDataSays() throws {
        let style = try bundled(dark: false, Self.inputs())
        for id in ["maqs-markers-ranked", "maqs-markers", "maqs-markers-selected"] {
            let layout = try #require(layer(style, id)["layout"] as? JSON)
            #expect(json(layout["icon-anchor"]) == #"["coalesce",["get","maqs_anchor"],"center"]"#, "\(id)")
            #expect(json(layout["icon-offset"]) == #"["coalesce",["get","maqs_offset"],["literal",[0,0]]]"#, "\(id)")
        }
    }

    /// The moving marker is alone in its source and its layer, on top of the selected one. It is always drawn, pushes no
    /// label aside, and has none of its own.
    @Test(arguments: [false, true])
    func theMovingMarkerIsAboveASelectedOne(dark: Bool) throws {
        let style = try bundled(dark: dark, Self.inputs(dark: dark))
        #expect(Array(ids(style).suffix(2)) == ["maqs-markers-selected", "maqs-moving"])
        #expect(layers(style).filter { $0["source"] as? String == "maqs-moving" }.count == 1)
        let moving = try layer(style, "maqs-moving")
        #expect(moving["type"] as? String == "symbol" && moving["source"] as? String == "maqs-moving")
        let layout = try #require(moving["layout"] as? JSON)
        #expect(layout["icon-allow-overlap"] as? Bool == true)
        #expect(layout["icon-ignore-placement"] as? Bool == true)
        #expect(json(layout["icon-image"]) == #"["get","maqs_image"]"#)
        #expect(json(layout["icon-anchor"]) == #"["coalesce",["get","maqs_anchor"],"center"]"#)
        #expect(json(layout["icon-offset"]) == #"["coalesce",["get","maqs_offset"],["literal",[0,0]]]"#)
        #expect(layout["text-field"] == nil)
    }

    /// Every marker layer's labels take the scheme's text colour and casing halo, read from the scheme itself.
    @Test(arguments: [false, true])
    func markerLabelsTakeTheSchemesTextAndHalo(dark: Bool) throws {
        let style = try bundled(dark: dark, Self.inputs(dark: dark))
        for id in ["maqs-markers-ranked", "maqs-markers", "maqs-markers-selected"] {
            let paint = try #require(layer(style, id)["paint"] as? JSON)
            #expect(paint["text-color"] as? String == (dark ? "#E6EDF3" : "#101620"), "\(id)")
            #expect(paint["text-halo-color"] as? String == (dark ? "#191F28" : "#FFFFFF"), "\(id)")
        }
    }

    /// Ranked markers give way: they never overlap one another, the higher rank is placed first, and a label that does
    /// not fit is dropped before its marker.
    @Test func rankedMarkersGiveWayToHigherRankedOnes() throws {
        let style = try bundled(dark: false, Self.inputs())
        let ranked = try layer(style, "maqs-markers-ranked")
        #expect(ranked["source"] as? String == "maqs-markers")
        #expect(json(ranked["filter"]) == #"["all",["has","maqs_rank"],["!=",["get","maqs_selected"],true]]"#)
        let layout = try #require(ranked["layout"] as? JSON)
        #expect(layout["icon-allow-overlap"] as? Bool == false)
        #expect(json(layout["symbol-sort-key"]) == #"["-",0,["get","maqs_rank"]]"#)
        #expect(layout["text-optional"] as? Bool == true)
        #expect(json(layout["icon-image"]) == #"["get","maqs_image"]"#)
        #expect(json(layout["text-field"]) == #"["get","maqs_label"]"#)
    }

    /// A still picture's style: the map's, with the content in it and URLs the gateway knows for a picture's. MapLibre
    /// starts from the addresses of its letters and icons alone.
    @Test func aPicturesStyleHoldsTheContentAndMarksItsTiles() throws {
        let style = try StyleAssembler.assemble(try BundledAssets.defaultStyle(dark: false), Self.inputs())
        let before = try #require(JSONSerialization.jsonObject(with: Data(style.utf8)) as? JSON)
        let lines = LineFeatures.geoJSON([], activeID: nil, colors: [:])
        let areas = Data(#"{"type":"FeatureCollection","features":[{"type":"Feature","id":2}]}"#.utf8)
        let markers = Data(#"{"type":"FeatureCollection","features":[{"type":"Feature","id":1}]}"#.utf8)
        let snapshot = try StyleAssembler.snapshot(style, areas: areas, areaEdges: [], lines: lines, markers: markers)
        let picture = try #require(JSONSerialization.jsonObject(with: Data(snapshot.full.utf8)) as? JSON)
        #expect(ids(picture) == ids(before))
        #expect(json(layers(picture)) == json(layers(before)), "the areas' colours are in their data")
        #expect(json((sources(picture)["maqs-areas"] as? JSON)?["data"])
            == #"{"features":[{"id":2,"type":"Feature"}],"type":"FeatureCollection"}"#)
        #expect(json((sources(picture)["maqs-markers"] as? JSON)?["data"])
            == #"{"features":[{"id":1,"type":"Feature"}],"type":"FeatureCollection"}"#)
        #expect((sources(picture)["maqs-lines"] as? JSON)?["type"] as? String == "geojson")
        for (id, template) in [("basemap", Self.basemap), ("terrain", Self.terrain), ("landcover", Self.landcover)] {
            #expect((sources(picture)[id] as? JSON)?["tiles"] as? [String] == [template.template + SnapshotTiles.mark])
        }
        #expect(picture["glyphs"] as? String == SnapshotGlyphs.template)
        #expect(picture["sprite"] as? String == before["sprite"] as? String)
        let start = try #require(JSONSerialization.jsonObject(with: snapshot.start) as? JSON)
        #expect(sources(start).isEmpty && (start["layers"] as? [JSON])?.isEmpty == true)
        for key in ["version", "glyphs", "sprite"] { #expect(json(start[key]) == json(picture[key])) }
        // MapLibre would read the credits as HTML on the main thread.
        #expect(sources(before).values.contains { ($0 as? JSON)?["attribution"] != nil })
        #expect(sources(picture).values.allSatisfy { ($0 as? JSON)?["attribution"] == nil })
    }

    /// A picture has the edges a map adds once its style has loaded, in the place it puts them: right above the fill, so
    /// under the roads and all that lies above those.
    @Test func aPicturesEdgesLieRightAboveItsFill() throws {
        let style = try StyleAssembler.assemble(try BundledAssets.defaultStyle(dark: false), Self.inputs())
        let edges = AreaPaint.edges(of: [
            MapArea(id: "wide", polygons: [], edge: MapArea.Edge(width: 3)),
            MapArea(id: "thin", polygons: [], edge: MapArea.Edge(width: 1)),
        ])
        let empty = LineFeatures.geoJSON([], activeID: nil, colors: [:])
        let full = try StyleAssembler.snapshot(style, areas: empty, areaEdges: edges, lines: empty, markers: empty).full
        let picture = try #require(JSONSerialization.jsonObject(with: Data(full.utf8)) as? JSON)
        let before = try #require(JSONSerialization.jsonObject(with: Data(style.utf8)) as? JSON)
        let fill = try #require(ids(before).firstIndex(of: "maqs-areas"))
        #expect(Array(ids(picture)[(fill + 1)...(fill + 2)]) == edges.map(\.look.layerID))
        #expect(ids(picture).filter { !$0.hasPrefix("maqs-areas-edge-") } == ids(before))
        #expect(json(try layer(picture, edges[0].look.layerID)) == json(edges[0].styleLayer))
    }

    @Test func aStyleThatIsNoJSONGivesNoPicture() {
        #expect(throws: MapError.snapshotFailed) {
            try StyleAssembler.snapshot("{", areas: Data("{}".utf8), areaEdges: [], lines: Data("{}".utf8), markers: Data("{}".utf8))
        }
    }
}
