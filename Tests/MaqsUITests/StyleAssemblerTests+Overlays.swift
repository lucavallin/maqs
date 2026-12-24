import Foundation
import Testing

@testable import MaqsUI

extension StyleAssemblerTests {
    static let trailLines = [
        "maqs-trails-veneto-casing", "maqs-trails-veneto-line", "maqs-trails-veneto-selected",
        "maqs-trails-friuli-casing", "maqs-trails-friuli-line", "maqs-trails-friuli-selected",
    ]
    /// Every overlay layer, in the one block that goes right below the base style's first symbol layer: trail lines,
    /// settlement names, trail plates, place markers.
    static let overlayBlock = trailLines + [
        "maqs-places-veneto-names", "maqs-places-friuli-names",
        "maqs-trails-veneto-plate", "maqs-trails-friuli-plate",
        "maqs-places-veneto-markers", "maqs-places-friuli-markers",
    ]

    @Test func appendsOnlyTheContentLayersAfterTheBaseLayers() throws {
        let overlays = Self.overlays(["veneto", "friuli"])
        let base = try Array(ids(bundled(dark: false, Self.inputs())).dropLast(8))
        let style = try bundled(dark: false, Self.inputs(overlays: overlays))
        // Every overlay layer sits among the base layers (the next test); only the app's content follows them.
        let all = ids(style).filter { !Self.overlayBlock.contains($0) }
        #expect(Array(all.prefix(base.count)) == base)
        #expect(all.dropFirst(base.count).first == "maqs-lines-hidden")
        let source = try #require(sources(style)["maqs-trails-veneto"] as? JSON)
        #expect(source["type"] as? String == "vector")
        #expect(source["url"] as? String == "pmtiles://file:///data/veneto-trails.pmtiles")
        #expect(sources(style)["maqs-places-friuli"] != nil)
        let plate = try layer(style, "maqs-trails-veneto-plate")
        #expect(plate["source"] as? String == "maqs-trails-veneto")
        #expect(plate["source-layer"] as? String == "trails")
        #expect(try layer(style, "maqs-places-veneto-markers")["source-layer"] as? String == "places")
    }

    /// Every base label stays above every overlay layer, so the base map's town and road names always win label
    /// placement; the base layers below them keep their order.
    @Test(arguments: [false, true])
    func putsEveryOverlayLayerRightBelowTheFirstBaseSymbolLayer(dark: Bool) throws {
        let base = try layers(bundled(dark: dark, Self.inputs()))
        let firstSymbol = try #require(base.firstIndex { $0["type"] as? String == "symbol" })
        let style = try bundled(dark: dark, Self.inputs(dark: dark, overlays: Self.overlays(["veneto", "friuli"])))
        let all = ids(style)
        let block = Self.overlayBlock
        #expect(Array(all[firstSymbol..<(firstSymbol + block.count)]) == block)
        #expect(Array(all.prefix(firstSymbol)) == base.prefix(firstSymbol).compactMap { $0["id"] as? String })
        #expect(all[firstSymbol + block.count] == base[firstSymbol]["id"] as? String)
    }

    @Test func putsTheOverlayLayersAfterABaseWithNoSymbolLayer() throws {
        let base = Data(
            """
            {"sources": {"basemap": {"type": "vector"}},
             "layers": [{"id": "background", "type": "background"},
                        {"id": "fill", "type": "fill", "source": "basemap", "source-layer": "land"}]}
            """.utf8)
        let style = try assemble(base, Self.inputs(terrain: nil, overlays: Self.overlays(["v"])))
        #expect(Array(ids(style).prefix(10)) == [
            "background", "fill", "maqs-areas", "maqs-trails-v-casing", "maqs-trails-v-line", "maqs-trails-v-selected",
            "maqs-places-v-names", "maqs-trails-v-plate", "maqs-places-v-markers", "maqs-lines-hidden",
        ])
    }

    /// Every overlay layer id is its source id plus a one-word suffix, so no region id can make one region's layer id
    /// equal another's. Without the suffix on the place markers, a region `x-names` would give them the id of region
    /// `x`'s settlement names, and a duplicate layer id raises an exception MapLibre's caller cannot catch.
    @Test func noRegionIDMakesTwoOverlayLayerIDsEqual() throws {
        let style = try bundled(dark: false, Self.inputs(overlays: Self.overlays(["x", "x-names", "x-markers"])))
        let all = ids(style)
        #expect(Set(all).count == all.count)
        let suffixes: Set<String> = ["casing", "line", "selected", "plate", "names", "markers"]
        let overlay = layers(style).filter { ($0["source"] as? String)?.hasPrefix("maqs-trails-") == true
            || ($0["source"] as? String)?.hasPrefix("maqs-places-") == true }
        #expect(overlay.count == 3 * 6)
        for layer in overlay {
            let id = try #require(layer["id"] as? String), source = try #require(layer["source"] as? String)
            #expect(id.hasPrefix(source + "-") && suffixes.contains(String(id.dropFirst(source.count + 1))), "\(id)")
        }
    }

    @Test func stylesTheTrailOverlay() throws {
        let style = try bundled(dark: false, Self.inputs(overlays: Self.overlays(["veneto"])))
        let casing = try layer(style, "maqs-trails-veneto-casing")
        #expect((casing["paint"] as? JSON)?["line-width"] as? Double == 8)
        #expect((casing["paint"] as? JSON)?["line-color"] as? String == "#FFFFFF")
        #expect(try (layer(style, "maqs-trails-veneto-line")["paint"] as? JSON)?["line-width"] as? Double == 4)
        let selected = try layer(style, "maqs-trails-veneto-selected")
        #expect(json(selected["filter"]) == #"["==",["get","id"],-1]"#)
        #expect((selected["paint"] as? JSON)?["line-color"] as? String == "#FF5500")
        #expect((selected["paint"] as? JSON)?["line-width"] as? Double == 5)
        let plate = try layer(style, "maqs-trails-veneto-plate")
        let layout = try #require(plate["layout"] as? JSON)
        #expect(layout["symbol-placement"] as? String == "line")
        #expect(layout["icon-image"] as? String == "maqs-plate-light")
        #expect(layout["icon-text-fit"] as? String == "both")
        #expect(json(layout["text-field"]) == #"["get","ref"]"#)
        #expect(json(layout["text-font"]) == #"["noto_sans_bold"]"#)
        #expect(layout["text-size"] as? Double == 11)
        #expect((plate["paint"] as? JSON)?["text-color"] as? String == "#101620")
        #expect(json(plate["filter"]) == #"["all",["has","ref"],["!=",["get","ref"],""]]"#)
    }

    @Test(arguments: [false, true])
    func greyTrailsAndTheirPlatesStartAtZoom11AndTheSelectedTrailShowsAtEveryZoom(dark: Bool) throws {
        let style = try bundled(dark: dark, Self.inputs(dark: dark, overlays: Self.overlays(["veneto"])))
        for suffix in ["casing", "line", "plate"] {
            #expect(try layer(style, "maqs-trails-veneto-\(suffix)")["minzoom"] as? Double == 11, "\(suffix)")
        }
        #expect(try layer(style, "maqs-trails-veneto-selected")["minzoom"] == nil)
    }

    @Test func namesThePlateOfTheSchemeInUse() throws {
        let style = try bundled(dark: true, Self.inputs(dark: true, overlays: Self.overlays(["veneto"])))
        let layout = try #require(try layer(style, "maqs-trails-veneto-plate")["layout"] as? JSON)
        #expect(layout["icon-image"] as? String == "maqs-plate-dark")
    }

    @Test func omitsTrailLayersWithoutTrails() throws {
        let style = try bundled(dark: false, Self.inputs(overlays: Self.overlays(["veneto"]), trails: false))
        #expect(!ids(style).contains { $0.hasPrefix("maqs-trails-") })
        #expect(ids(style).contains("maqs-places-veneto-markers"))
    }

    @Test func stylesThePlacesOverlay() throws {
        let style = try bundled(dark: true, Self.inputs(dark: true, language: "de", overlays: Self.overlays(["veneto"])))
        let places = try layer(style, "maqs-places-veneto-markers")
        let layout = try #require(places["layout"] as? JSON)
        #expect(json(layout["icon-image"]) == #"["coalesce",["image",["concat","maqs-place-",["get","kind"],"-dark"]],["image","maqs-place-other-dark"]]"#)
        #expect(json(layout["text-field"]) == #"["coalesce",["get","name_de"],["get","name"]]"#)
        #expect(json(layout["symbol-sort-key"]) == #"["-",0,["get","rank_score"]]"#)
        #expect(layout["text-size"] as? Double == 13)
        #expect(layout["text-offset"] as? [Double] == [0, 0.8])
        #expect((places["paint"] as? JSON)?["text-halo-width"] as? Double == 2)
        #expect((places["paint"] as? JSON)?["text-halo-color"] as? String == "#191F28")
        #expect(json(places["filter"]) == #"["!",["in",["get","kind"],["literal",["city","hamlet","isolated_dwelling","town","village"]]]]"#)
        #expect(layout["visibility"] as? String != "none")
    }

    @Test(arguments: [false, true])
    func settlementsAreANameWithNoIconAndNoOffset(dark: Bool) throws {
        let style = try bundled(dark: dark, Self.inputs(dark: dark, language: "de", overlays: Self.overlays(["veneto"])))
        let names = try layer(style, "maqs-places-veneto-names")
        #expect(names["type"] as? String == "symbol")
        #expect(names["source"] as? String == "maqs-places-veneto")
        #expect(names["source-layer"] as? String == "places")
        #expect(json(names["filter"]) == #"["in",["get","kind"],["literal",["city","hamlet","isolated_dwelling","town","village"]]]"#)
        let layout = try #require(names["layout"] as? JSON)
        #expect(layout["icon-image"] == nil)
        #expect(layout["text-offset"] == nil)
        #expect(layout["text-anchor"] == nil)
        #expect(json(layout["text-field"]) == #"["coalesce",["get","name_de"],["get","name"]]"#)
        #expect(json(layout["text-font"]) == #"["noto_sans_bold"]"#)
        #expect(layout["text-size"] as? Double == 13)
        #expect(json(layout["symbol-sort-key"]) == #"["-",0,["get","rank_score"]]"#)
        #expect((names["paint"] as? JSON)?["text-halo-width"] as? Double == 2)
        #expect((names["paint"] as? JSON)?["text-halo-color"] as? String == (dark ? "#191F28" : "#FFFFFF"))
    }

    @Test func filtersPlaceKindsAndHidesWhenEmpty() throws {
        let some = try bundled(dark: false, Self.inputs(overlays: Self.overlays(["v"]), kinds: ["peak", "village"]))
        let settlements = #"["literal",["city","hamlet","isolated_dwelling","town","village"]]"#
        #expect(json(try layer(some, "maqs-places-v-markers")["filter"])
            == #"["all",["!",["in",["get","kind"],"# + settlements + #"]],["in",["get","kind"],["literal",["peak","village"]]]]"#)
        #expect(json(try layer(some, "maqs-places-v-names")["filter"])
            == #"["all",["in",["get","kind"],"# + settlements + #"],["in",["get","kind"],["literal",["peak","village"]]]]"#)
        let none = try bundled(dark: false, Self.inputs(overlays: Self.overlays(["v"]), kinds: []))
        for id in ["maqs-places-v-markers", "maqs-places-v-names"] {
            #expect((try layer(none, id)["layout"] as? JSON)?["visibility"] as? String == "none", "\(id)")
        }
    }
}
