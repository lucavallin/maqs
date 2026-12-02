import Foundation
import Testing

@testable import MaqsUI

extension StyleAssemblerTests {
    @Test func appendsTheContentLayersLastInOrder() throws {
        let light = ids(try bundled(dark: false, Self.inputs()))
        #expect(Array(light.suffix(8)) == [
            "maqs-lines-hidden", "maqs-lines-casing-edge", "maqs-lines-casing", "maqs-lines-solid", "maqs-lines-active",
            "maqs-markers-ranked", "maqs-markers", "maqs-markers-selected",
        ])
        let dark = ids(try bundled(dark: true, Self.inputs(dark: true)))
        #expect(Array(dark.suffix(8)) == [
            "maqs-lines-hidden", "maqs-lines-glow", "maqs-lines-casing", "maqs-lines-solid", "maqs-lines-active",
            "maqs-markers-ranked", "maqs-markers", "maqs-markers-selected",
        ])
        #expect(!light.contains("maqs-lines-glow"))
        #expect(!dark.contains("maqs-lines-casing-edge"))
    }

    @Test func contentSourcesAreEmptyGeoJSON() throws {
        let style = try bundled(dark: false, Self.inputs())
        for name in ["maqs-lines", "maqs-markers"] {
            let source = try #require(sources(style)[name] as? JSON)
            #expect(source["type"] as? String == "geojson")
            #expect(json(source["data"]) == #"{"features":[],"type":"FeatureCollection"}"#)
        }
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
        #expect((casing["paint"] as? JSON)?["line-width"] as? Double == 8)
        #expect((casing["paint"] as? JSON)?["line-color"] as? String == casingColor)
        let solid = try layer(style, "maqs-lines-solid")
        #expect((solid["paint"] as? JSON)?["line-width"] as? Double == 4)
        #expect((solid["paint"] as? JSON)?["line-color"] as? String == (dark ? "#737980" : "#8A8F96"))
        #expect(json(solid["filter"]) == #"["all",["==",["get","maqs_style"],"solid"],["!=",["get","maqs_active"],true]]"#)
        let active = try layer(style, "maqs-lines-active")
        #expect((active["paint"] as? JSON)?["line-width"] as? Double == 5)
        #expect((active["paint"] as? JSON)?["line-color"] as? String == "#FF5500")
        #expect(json(active["filter"]) == #"["all",["==",["get","maqs_style"],"solid"],["==",["get","maqs_active"],true]]"#)
        for id in ["maqs-lines-hidden", "maqs-lines-casing", "maqs-lines-solid", "maqs-lines-active"] {
            let layout = try #require(layer(style, id)["layout"] as? JSON)
            #expect(layout["line-cap"] as? String == "round")
            #expect(layout["line-join"] as? String == "round")
            #expect(try layer(style, id)["source"] as? String == "maqs-lines")
        }
    }

    @Test func glowIsAccentBlurredAndDarkOnly() throws {
        let glow = try layer(bundled(dark: true, Self.inputs(dark: true)), "maqs-lines-glow")
        let paint = try #require(glow["paint"] as? JSON)
        #expect(paint["line-color"] as? String == "#FF5500")
        #expect(paint["line-opacity"] as? Double == 0.6)
        #expect(paint["line-width"] as? Double == 12)
        #expect(paint["line-blur"] as? Double == 6)
        #expect(json(glow["filter"]) == #"["all",["==",["get","maqs_style"],"solid"],["==",["get","maqs_glow"],true]]"#)
    }

    @Test func casingEdgeIsALightOnlyThinOutline() throws {
        let edge = try layer(bundled(dark: false, Self.inputs()), "maqs-lines-casing-edge")
        let paint = try #require(edge["paint"] as? JSON)
        #expect(paint["line-width"] as? Double == 9)
        #expect(paint["line-color"] as? String == "#101620")
        #expect(paint["line-opacity"] as? Double == 0.25)
        #expect(json(edge["filter"]) == #"["==",["get","maqs_style"],"solid"]"#)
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
}
