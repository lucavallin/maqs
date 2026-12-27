import Foundation
import Testing

@testable import MaqsUI

/// The app's lines in the assembled style, by the map's ``MapLineLook``.
extension StyleAssemblerTests {
    // MARK: The default look

    /// A base style of one ground, one road and one label.
    private static let threeLayers = Data(
        #"""
        {"version": 8, "sources": {"basemap": {"type": "vector"}}, "layers": [
         {"id": "ground", "type": "background"},
         {"id": "road", "type": "line", "source": "basemap", "source-layer": "streets"},
         {"id": "name", "type": "symbol", "source": "basemap", "source-layer": "place_labels"}]}
        """#.utf8)

    /// What the assembler wrote before an app could set the look. The numbers are written again as Foundation writes
    /// them here, 0.6 as 0.59999999999999998 say; everything else is compared to the byte.
    @Test(arguments: [false, true])
    func theDefaultLookIsTheStyleFromBeforeThereWasOne(dark: Bool) throws {
        let style = try StyleAssembler.assemble(
            Self.threeLayers, Self.inputs(dark: dark, overlays: Self.overlays(["v"]), look: MapLineLook()))
        let before = try JSONSerialization.jsonObject(with: Data((dark ? Self.darkBefore : Self.lightBefore).utf8))
        let text = try JSONSerialization.data(withJSONObject: before, options: [.withoutEscapingSlashes, .sortedKeys])
        #expect(style == String(decoding: text, as: UTF8.self))
    }

    // MARK: Another look

    /// Every value unlike its default and unlike the others.
    static let otherLook = MapLineLook(
        casingMargin: 2.5, edgeMargin: 7, edgeOpacity: 0.75, glowMargin: 16, glowOpacity: 0.875, glowBlur: 9,
        hiddenWidth: 6, hiddenOpacity: 0.625)

    @Test func theLinesLayersFollowTheLook() throws {
        let light = try bundled(dark: false, Self.inputs(look: Self.otherLook))
        let dark = try bundled(dark: true, Self.inputs(dark: true, look: Self.otherLook))
        func paint(_ style: JSON, _ id: String) throws -> JSON {
            try #require(try layer(style, "maqs-lines-\(id)")["paint"] as? JSON)
        }
        func width(_ margin: String) -> String { #"["+",["coalesce",["get","maqs_width"],4],\#(margin)]"# }
        for style in [light, dark] {
            #expect(json(try paint(style, "casing")["line-width"]) == width("2.5"))
            #expect(json(try paint(style, "hidden")["line-width"]) == "6")
            #expect(json(try paint(style, "solid")["line-width"]) == #"["coalesce",["get","maqs_width"],4]"#)
            #expect(json(try paint(style, "active")["line-width"]) == #"["coalesce",["get","maqs_width"],5]"#)
        }
        #expect(json(try paint(light, "casing-edge")["line-width"]) == width("7"))
        #expect(json(try paint(light, "casing-edge")["line-opacity"]) == "0.75")
        #expect(json(try paint(dark, "glow")["line-width"]) == width("16"))
        #expect(json(try paint(dark, "glow")["line-opacity"]) == "0.875")
        #expect(json(try paint(dark, "glow")["line-blur"]) == "9")
        #expect(try paint(light, "hidden")["line-color"] as? String == "rgba(16,22,32,0.625)")
        #expect(try paint(dark, "hidden")["line-color"] as? String == "rgba(230,237,243,0.625)")
    }

    /// `line-dasharray` counts in widths, so the dashes grow with the line as long as it stays the same.
    @Test func aHiddenLinesDashesStayInProportionToItsWidth() throws {
        let dashes = try [MapLineLook(), Self.otherLook].map { look in
            let style = try bundled(dark: false, Self.inputs(look: look))
            return try #require(try layer(style, "maqs-lines-hidden")["paint"] as? JSON)["line-dasharray"] as? [Double]
        }
        #expect(dashes == [[1.333, 1.667], [1.333, 1.667]])
    }

    // MARK: Under the labels

    @Test(arguments: [false, true])
    func linesUnderTheLabelsLieRightAboveTheRoadsAndTheTrails(dark: Bool) throws {
        let look = MapLineLook(liesUnderLabels: true)
        let style = try bundled(dark: dark, Self.inputs(dark: dark, overlays: Self.overlays(["a", "b"]), look: look))
        let plain = try bundled(dark: dark, Self.inputs(dark: dark, overlays: Self.overlays(["a", "b"])))
        let (all, ids) = (layers(style), ids(style))
        let lines = ids.indices.filter { ids[$0].hasPrefix("maqs-lines-") }
        #expect(lines.map { ids[$0] } == self.ids(plain).filter { $0.hasPrefix("maqs-lines-") }, "in the same order")
        let first = try #require(lines.first), last = try #require(lines.last)
        #expect(lines == Array(first...last), "nothing between them")
        #expect(ids[first - 1] == "maqs-trails-b-selected")
        #expect(all.firstIndex { $0["type"] as? String == "symbol" } == last + 1)
        #expect(!all[last...].contains { ["fill", "hillshade", "raster"].contains($0["type"] as? String) })
        #expect(ids.suffix(4) == ["maqs-markers-ranked", "maqs-markers", "maqs-markers-selected", "maqs-moving"])
        #expect(ids.filter { !$0.hasPrefix("maqs-lines-") } == self.ids(plain).filter { !$0.hasPrefix("maqs-lines-") },
                "every other layer stays where it was")
    }

    /// A style without a label has nothing for the lines to go under.
    @Test func inAStyleWithoutLabelsTheLinesStayBelowTheMarkers() throws {
        let base = Data(#"{"sources":{"basemap":{"type":"vector"}},"layers":[{"id":"ground","type":"background"}]}"#.utf8)
        let under = try StyleAssembler.assemble(base, Self.inputs(look: MapLineLook(liesUnderLabels: true)))
        #expect(try under == StyleAssembler.assemble(base, Self.inputs()))
    }

    // MARK: The style from before

    private static let lightBefore = #"""
        {"glyphs":"glyphs://{fontstack}/{range}","sprite":"sprite://base","version":8,"sources":{
         "basemap":{"attribution":"A · B","maxzoom":14,"minzoom":0,"tiles":["https://tiles.example/osm/{z}/{x}/{y}"],"type":"vector"},
         "maqs-areas":{"data":{"features":[],"type":"FeatureCollection"},"type":"geojson"},
         "maqs-lines":{"data":{"features":[],"type":"FeatureCollection"},"type":"geojson"},
         "maqs-markers":{"data":{"features":[],"type":"FeatureCollection"},"type":"geojson"},
         "maqs-moving":{"data":{"features":[],"type":"FeatureCollection"},"type":"geojson"},
         "maqs-places-v":{"type":"vector","url":"pmtiles://file:///data/v-places.pmtiles"},
         "maqs-trails-v":{"type":"vector","url":"pmtiles://file:///data/v-trails.pmtiles"}},"layers":[
         {"id":"ground","type":"background"},
         {"id":"maqs-areas","paint":{"fill-color":["to-color",["coalesce",["feature-state","maqs_fill"],["get","maqs_fill"]],"rgba(0,0,0,0)"]},"source":"maqs-areas","type":"fill"},
         {"id":"road","source":"basemap","source-layer":"streets","type":"line"},
         {"id":"maqs-trails-v-casing","layout":{"line-cap":"round","line-join":"round"},"minzoom":11,"paint":{"line-color":"#FFFFFF","line-width":8},"source":"maqs-trails-v","source-layer":"trails","type":"line"},
         {"id":"maqs-trails-v-line","layout":{"line-cap":"round","line-join":"round"},"minzoom":11,"paint":{"line-color":"#8A8F96","line-width":4},"source":"maqs-trails-v","source-layer":"trails","type":"line"},
         {"filter":["==",["get","id"],-1],"id":"maqs-trails-v-selected","layout":{"line-cap":"round","line-join":"round"},"paint":{"line-color":"#FF5500","line-width":5},"source":"maqs-trails-v","source-layer":"trails","type":"line"},
         {"filter":["in",["get","kind"],["literal",["city","hamlet","isolated_dwelling","town","village"]]],"id":"maqs-places-v-names","layout":{"symbol-sort-key":["-",0,["get","rank_score"]],"text-field":["get","name"],"text-font":["noto_sans_bold"],"text-size":13},"paint":{"text-color":"#101620","text-halo-color":"#FFFFFF","text-halo-width":2},"source":"maqs-places-v","source-layer":"places","type":"symbol"},
         {"filter":["all",["has","ref"],["!=",["get","ref"],""]],"id":"maqs-trails-v-plate","layout":{"icon-image":"maqs-plate-light","icon-text-fit":"both","symbol-placement":"line","text-field":["get","ref"],"text-font":["noto_sans_bold"],"text-size":11},"minzoom":11,"paint":{"text-color":"#101620"},"source":"maqs-trails-v","source-layer":"trails","type":"symbol"},
         {"filter":["!",["in",["get","kind"],["literal",["city","hamlet","isolated_dwelling","town","village"]]]],"id":"maqs-places-v-markers","layout":{"icon-image":["coalesce",["image",["concat","maqs-place-",["get","kind"],"-light"]],["image","maqs-place-other-light"]],"symbol-sort-key":["-",0,["get","rank_score"]],"text-anchor":"top","text-field":["get","name"],"text-font":["noto_sans_bold"],"text-offset":[0,0.8],"text-optional":true,"text-size":13},"paint":{"text-color":"#101620","text-halo-color":"#FFFFFF","text-halo-width":2},"source":"maqs-places-v","source-layer":"places","type":"symbol"},
         {"id":"name","source":"basemap","source-layer":"place_labels","type":"symbol"},
         {"filter":["==",["get","maqs_style"],"hidden"],"id":"maqs-lines-hidden","layout":{"line-cap":"round","line-join":"round"},"paint":{"line-color":"rgba(16,22,32,0.5)","line-dasharray":[1.333,1.667],"line-width":3},"source":"maqs-lines","type":"line"},
         {"filter":["all",["==",["get","maqs_style"],"solid"],["==",["get","maqs_casing"],true]],"id":"maqs-lines-casing-edge","layout":{"line-cap":"round","line-join":"round"},"paint":{"line-color":"#101620","line-opacity":0.25,"line-width":["+",["coalesce",["get","maqs_width"],4],5]},"source":"maqs-lines","type":"line"},
         {"filter":["all",["==",["get","maqs_style"],"solid"],["==",["get","maqs_casing"],true]],"id":"maqs-lines-casing","layout":{"line-cap":"round","line-join":"round"},"paint":{"line-color":"#FFFFFF","line-width":["+",["coalesce",["get","maqs_width"],4],4]},"source":"maqs-lines","type":"line"},
         {"filter":["all",["==",["get","maqs_style"],"solid"],["!=",["get","maqs_active"],true]],"id":"maqs-lines-solid","layout":{"line-cap":"round","line-join":"round"},"paint":{"line-color":["coalesce",["get","maqs_color"],"#8A8F96"],"line-width":["coalesce",["get","maqs_width"],4]},"source":"maqs-lines","type":"line"},
         {"filter":["all",["==",["get","maqs_style"],"solid"],["==",["get","maqs_active"],true]],"id":"maqs-lines-active","layout":{"line-cap":"round","line-join":"round"},"paint":{"line-color":["coalesce",["get","maqs_color"],"#FF5500"],"line-width":["coalesce",["get","maqs_width"],5]},"source":"maqs-lines","type":"line"},
         {"filter":["all",["has","maqs_rank"],["!=",["get","maqs_selected"],true]],"id":"maqs-markers-ranked","layout":{"icon-allow-overlap":false,"icon-anchor":["coalesce",["get","maqs_anchor"],"center"],"icon-image":["get","maqs_image"],"icon-offset":["coalesce",["get","maqs_offset"],["literal",[0,0]]],"symbol-sort-key":["-",0,["get","maqs_rank"]],"text-anchor":"top","text-field":["get","maqs_label"],"text-font":["noto_sans_bold"],"text-offset":[0,0.8],"text-optional":true,"text-size":13},"paint":{"text-color":"#101620","text-halo-color":"#FFFFFF","text-halo-width":2},"source":"maqs-markers","type":"symbol"},
         {"filter":["all",["!",["has","maqs_rank"]],["!=",["get","maqs_selected"],true]],"id":"maqs-markers","layout":{"icon-allow-overlap":true,"icon-anchor":["coalesce",["get","maqs_anchor"],"center"],"icon-image":["get","maqs_image"],"icon-offset":["coalesce",["get","maqs_offset"],["literal",[0,0]]],"symbol-sort-key":["get","maqs_order"],"text-anchor":"top","text-field":["get","maqs_label"],"text-font":["noto_sans_bold"],"text-offset":[0,0.8],"text-optional":true,"text-size":13},"paint":{"text-color":"#101620","text-halo-color":"#FFFFFF","text-halo-width":2},"source":"maqs-markers","type":"symbol"},
         {"filter":["==",["get","maqs_selected"],true],"id":"maqs-markers-selected","layout":{"icon-allow-overlap":true,"icon-anchor":["coalesce",["get","maqs_anchor"],"center"],"icon-image":["get","maqs_image"],"icon-offset":["coalesce",["get","maqs_offset"],["literal",[0,0]]],"symbol-sort-key":["get","maqs_order"],"text-anchor":"top","text-field":["get","maqs_label"],"text-font":["noto_sans_bold"],"text-offset":[0,0.8],"text-optional":true,"text-size":13},"paint":{"text-color":"#101620","text-halo-color":"#FFFFFF","text-halo-width":2},"source":"maqs-markers","type":"symbol"},
         {"id":"maqs-moving","layout":{"icon-allow-overlap":true,"icon-anchor":["coalesce",["get","maqs_anchor"],"center"],"icon-ignore-placement":true,"icon-image":["get","maqs_image"],"icon-offset":["coalesce",["get","maqs_offset"],["literal",[0,0]]]},"source":"maqs-moving","type":"symbol"}]}
        """#

    private static let darkBefore = #"""
        {"glyphs":"glyphs://{fontstack}/{range}","sprite":"sprite://base","version":8,"sources":{
         "basemap":{"attribution":"A · B","maxzoom":14,"minzoom":0,"tiles":["https://tiles.example/osm/{z}/{x}/{y}"],"type":"vector"},
         "maqs-areas":{"data":{"features":[],"type":"FeatureCollection"},"type":"geojson"},
         "maqs-lines":{"data":{"features":[],"type":"FeatureCollection"},"type":"geojson"},
         "maqs-markers":{"data":{"features":[],"type":"FeatureCollection"},"type":"geojson"},
         "maqs-moving":{"data":{"features":[],"type":"FeatureCollection"},"type":"geojson"},
         "maqs-places-v":{"type":"vector","url":"pmtiles://file:///data/v-places.pmtiles"},
         "maqs-trails-v":{"type":"vector","url":"pmtiles://file:///data/v-trails.pmtiles"}},"layers":[
         {"id":"ground","type":"background"},
         {"id":"maqs-areas","paint":{"fill-color":["to-color",["coalesce",["feature-state","maqs_fill"],["get","maqs_fill"]],"rgba(0,0,0,0)"]},"source":"maqs-areas","type":"fill"},
         {"id":"road","source":"basemap","source-layer":"streets","type":"line"},
         {"id":"maqs-trails-v-casing","layout":{"line-cap":"round","line-join":"round"},"minzoom":11,"paint":{"line-color":"#191F28","line-width":8},"source":"maqs-trails-v","source-layer":"trails","type":"line"},
         {"id":"maqs-trails-v-line","layout":{"line-cap":"round","line-join":"round"},"minzoom":11,"paint":{"line-color":"#737980","line-width":4},"source":"maqs-trails-v","source-layer":"trails","type":"line"},
         {"filter":["==",["get","id"],-1],"id":"maqs-trails-v-selected","layout":{"line-cap":"round","line-join":"round"},"paint":{"line-color":"#FF5500","line-width":5},"source":"maqs-trails-v","source-layer":"trails","type":"line"},
         {"filter":["in",["get","kind"],["literal",["city","hamlet","isolated_dwelling","town","village"]]],"id":"maqs-places-v-names","layout":{"symbol-sort-key":["-",0,["get","rank_score"]],"text-field":["get","name"],"text-font":["noto_sans_bold"],"text-size":13},"paint":{"text-color":"#E6EDF3","text-halo-color":"#191F28","text-halo-width":2},"source":"maqs-places-v","source-layer":"places","type":"symbol"},
         {"filter":["all",["has","ref"],["!=",["get","ref"],""]],"id":"maqs-trails-v-plate","layout":{"icon-image":"maqs-plate-dark","icon-text-fit":"both","symbol-placement":"line","text-field":["get","ref"],"text-font":["noto_sans_bold"],"text-size":11},"minzoom":11,"paint":{"text-color":"#101620"},"source":"maqs-trails-v","source-layer":"trails","type":"symbol"},
         {"filter":["!",["in",["get","kind"],["literal",["city","hamlet","isolated_dwelling","town","village"]]]],"id":"maqs-places-v-markers","layout":{"icon-image":["coalesce",["image",["concat","maqs-place-",["get","kind"],"-dark"]],["image","maqs-place-other-dark"]],"symbol-sort-key":["-",0,["get","rank_score"]],"text-anchor":"top","text-field":["get","name"],"text-font":["noto_sans_bold"],"text-offset":[0,0.8],"text-optional":true,"text-size":13},"paint":{"text-color":"#E6EDF3","text-halo-color":"#191F28","text-halo-width":2},"source":"maqs-places-v","source-layer":"places","type":"symbol"},
         {"id":"name","source":"basemap","source-layer":"place_labels","type":"symbol"},
         {"filter":["==",["get","maqs_style"],"hidden"],"id":"maqs-lines-hidden","layout":{"line-cap":"round","line-join":"round"},"paint":{"line-color":"rgba(230,237,243,0.5)","line-dasharray":[1.333,1.667],"line-width":3},"source":"maqs-lines","type":"line"},
         {"filter":["all",["==",["get","maqs_style"],"solid"],["==",["get","maqs_glow"],true]],"id":"maqs-lines-glow","layout":{"line-cap":"round","line-join":"round"},"paint":{"line-blur":6,"line-color":["coalesce",["get","maqs_color"],"#FF5500"],"line-opacity":0.6,"line-width":["+",["coalesce",["get","maqs_width"],4],8]},"source":"maqs-lines","type":"line"},
         {"filter":["all",["==",["get","maqs_style"],"solid"],["==",["get","maqs_casing"],true]],"id":"maqs-lines-casing","layout":{"line-cap":"round","line-join":"round"},"paint":{"line-color":"#191F28","line-width":["+",["coalesce",["get","maqs_width"],4],4]},"source":"maqs-lines","type":"line"},
         {"filter":["all",["==",["get","maqs_style"],"solid"],["!=",["get","maqs_active"],true]],"id":"maqs-lines-solid","layout":{"line-cap":"round","line-join":"round"},"paint":{"line-color":["coalesce",["get","maqs_color"],"#737980"],"line-width":["coalesce",["get","maqs_width"],4]},"source":"maqs-lines","type":"line"},
         {"filter":["all",["==",["get","maqs_style"],"solid"],["==",["get","maqs_active"],true]],"id":"maqs-lines-active","layout":{"line-cap":"round","line-join":"round"},"paint":{"line-color":["coalesce",["get","maqs_color"],"#FF5500"],"line-width":["coalesce",["get","maqs_width"],5]},"source":"maqs-lines","type":"line"},
         {"filter":["all",["has","maqs_rank"],["!=",["get","maqs_selected"],true]],"id":"maqs-markers-ranked","layout":{"icon-allow-overlap":false,"icon-anchor":["coalesce",["get","maqs_anchor"],"center"],"icon-image":["get","maqs_image"],"icon-offset":["coalesce",["get","maqs_offset"],["literal",[0,0]]],"symbol-sort-key":["-",0,["get","maqs_rank"]],"text-anchor":"top","text-field":["get","maqs_label"],"text-font":["noto_sans_bold"],"text-offset":[0,0.8],"text-optional":true,"text-size":13},"paint":{"text-color":"#E6EDF3","text-halo-color":"#191F28","text-halo-width":2},"source":"maqs-markers","type":"symbol"},
         {"filter":["all",["!",["has","maqs_rank"]],["!=",["get","maqs_selected"],true]],"id":"maqs-markers","layout":{"icon-allow-overlap":true,"icon-anchor":["coalesce",["get","maqs_anchor"],"center"],"icon-image":["get","maqs_image"],"icon-offset":["coalesce",["get","maqs_offset"],["literal",[0,0]]],"symbol-sort-key":["get","maqs_order"],"text-anchor":"top","text-field":["get","maqs_label"],"text-font":["noto_sans_bold"],"text-offset":[0,0.8],"text-optional":true,"text-size":13},"paint":{"text-color":"#E6EDF3","text-halo-color":"#191F28","text-halo-width":2},"source":"maqs-markers","type":"symbol"},
         {"filter":["==",["get","maqs_selected"],true],"id":"maqs-markers-selected","layout":{"icon-allow-overlap":true,"icon-anchor":["coalesce",["get","maqs_anchor"],"center"],"icon-image":["get","maqs_image"],"icon-offset":["coalesce",["get","maqs_offset"],["literal",[0,0]]],"symbol-sort-key":["get","maqs_order"],"text-anchor":"top","text-field":["get","maqs_label"],"text-font":["noto_sans_bold"],"text-offset":[0,0.8],"text-optional":true,"text-size":13},"paint":{"text-color":"#E6EDF3","text-halo-color":"#191F28","text-halo-width":2},"source":"maqs-markers","type":"symbol"},
         {"id":"maqs-moving","layout":{"icon-allow-overlap":true,"icon-anchor":["coalesce",["get","maqs_anchor"],"center"],"icon-ignore-placement":true,"icon-image":["get","maqs_image"],"icon-offset":["coalesce",["get","maqs_offset"],["literal",[0,0]]]},"source":"maqs-moving","type":"symbol"}]}
        """#
}
