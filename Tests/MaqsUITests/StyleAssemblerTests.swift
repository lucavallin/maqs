import Foundation
import Testing

@testable import MaqsUI

@Suite struct StyleAssemblerTests {
    typealias JSON = [String: Any]

    static let basemap = TileTemplate(
        template: "https://tiles.example/osm/{z}/{x}/{y}", minZoom: 0, maxZoom: 14, tileSize: nil, attribution: ["A", "B"])
    static let terrain = TileTemplate(
        template: "https://tiles.example/dem/{z}/{x}/{y}", minZoom: 0, maxZoom: 12, tileSize: 512, attribution: ["Terrain"])

    static let landcover = TileTemplate(
        template: "https://tiles.example/cover/{z}/{x}/{y}", minZoom: 0, maxZoom: 10, tileSize: nil, attribution: ["Cover"])

    static func inputs(
        dark: Bool = false, terrain: TileTemplate? = StyleAssemblerTests.terrain,
        landcover: TileTemplate? = StyleAssemblerTests.landcover, language: String? = nil,
        pois: Set<PointOfInterest> = [], overlays: [OverlaySource] = [], kinds: Set<String>? = nil, trails: Bool = true,
        look: MapLineLook = MapLineLook()
    ) -> StyleInputs {
        StyleInputs(
            basemap: basemap, terrain: terrain, landcover: landcover, glyphs: "glyphs://{fontstack}/{range}",
            sprite: "sprite://base",
            labelLanguage: language, pointsOfInterest: pois, overlays: overlays, visiblePlaceKinds: kinds,
            showsTrails: trails, content: ContentStyle(dark: dark, accentHex: "#FF5500", lineLook: look))
    }

    static func overlays(_ regions: [String]) -> [OverlaySource] {
        regions.flatMap { region in
            [OverlayLayer.trails, .places].map {
                OverlaySource(region: region, layer: $0, fileURL: URL(filePath: "/data/\(region)-\($0.rawValue).pmtiles"))
            }
        }
    }

    static let minimal = Data(
        """
        {"version": 8, "sources": {"basemap": {"type": "vector", "tiles": ["maqs://placeholder"]}},
         "layers": [
          {"id": "background", "type": "background"},
          {"id": "fill", "type": "fill", "source": "basemap", "source-layer": "land"},
          {"id": "label", "type": "symbol", "source": "basemap", "source-layer": "place_labels",
           "layout": {"text-field": ["get", "name"]}},
          {"id": "label-brace", "type": "symbol", "source": "basemap", "source-layer": "place_labels",
           "layout": {"text-field": "{name}"}},
          {"id": "label-other", "type": "symbol", "source": "basemap", "source-layer": "place_labels",
           "layout": {"text-field": "{ref}"}},
          {"id": "label-expr", "type": "symbol", "source": "basemap", "source-layer": "place_labels",
           "layout": {"text-field": ["get", "ref"]}},
          {"id": "poi-amenity", "type": "symbol", "source": "basemap", "source-layer": "pois",
           "filter": ["has", "amenity"], "layout": {"visibility": "none"}, "metadata": {"maqs:poi-key": "amenity"}},
          {"id": "poi-tourism", "type": "symbol", "source": "basemap", "source-layer": "pois",
           "layout": {"visibility": "none"}, "metadata": {"maqs:poi-key": "tourism"}}
         ]}
        """.utf8)

    func assemble(_ base: Data, _ inputs: StyleInputs) throws -> JSON {
        let text = try StyleAssembler.assemble(base, inputs)
        return try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? JSON)
    }

    func bundled(dark: Bool, _ inputs: StyleInputs) throws -> JSON {
        try assemble(BundledAssets.defaultStyle(dark: dark), inputs)
    }

    func layers(_ style: JSON) -> [JSON] { style["layers"] as? [JSON] ?? [] }
    func ids(_ style: JSON) -> [String] { layers(style).compactMap { $0["id"] as? String } }
    func layer(_ style: JSON, _ id: String) throws -> JSON { try #require(layers(style).first { $0["id"] as? String == id }) }
    func sources(_ style: JSON) -> JSON { style["sources"] as? JSON ?? [:] }
    func json(_ value: Any?) -> String {
        guard let value, let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    @Test(arguments: [false, true])
    func fillsTheTileTemplatesAndZooms(dark: Bool) throws {
        let style = try bundled(dark: dark, Self.inputs(dark: dark))
        let basemap = try #require(sources(style)["basemap"] as? JSON)
        #expect(basemap["type"] as? String == "vector")
        #expect(basemap["tiles"] as? [String] == [Self.basemap.template])
        #expect(basemap["minzoom"] as? Int == 0)
        #expect(basemap["maxzoom"] as? Int == 14)
        #expect(basemap["attribution"] as? String == "A · B")
        #expect(basemap["tileSize"] == nil)
        let terrain = try #require(sources(style)["terrain"] as? JSON)
        #expect(terrain["type"] as? String == "raster-dem")
        #expect(terrain["tiles"] as? [String] == [Self.terrain.template])
        #expect(terrain["encoding"] as? String == "terrarium")
        #expect(terrain["maxzoom"] as? Int == 12)
        #expect(terrain["tileSize"] as? Int == 512)
        #expect(terrain["attribution"] as? String == "Terrain")
    }

    /// The map compares the JSON it built with the JSON MapLibre shows and loads a style only when they differ, so the
    /// same inputs must give the same text: a reload clears what the map added at run time.
    @Test func theSameInputsGiveTheSameJSON() throws {
        let base = try BundledAssets.defaultStyle(dark: false)
        let inputs = Self.inputs(overlays: Self.overlays(["veneto", "test"]))
        let first = try StyleAssembler.assemble(base, inputs)
        for _ in 0..<5 {
            #expect(try StyleAssembler.assemble(base, inputs) == first)
        }
    }

    @Test(arguments: [false, true])
    func fillsTheLandcoverSourceUnderTheOcean(dark: Bool) throws {
        let style = try bundled(dark: dark, Self.inputs(dark: dark))
        let landcover = try #require(sources(style)["landcover"] as? JSON)
        #expect(landcover["type"] as? String == "vector")
        #expect(landcover["tiles"] as? [String] == [Self.landcover.template])
        #expect(landcover["maxzoom"] as? Int == 10)
        #expect(landcover["attribution"] as? String == "Cover")
        let ids = ids(style)
        let fills = ids.filter { $0.hasPrefix("landcover-") }
        #expect(fills.contains("landcover-land-forest") && fills.contains("landcover-water-area"))
        #expect(try fills.allSatisfy { try layer(style, $0)["source-layer"] as? String == "landcover" })
        let first = try #require(ids.firstIndex(of: fills[0]))
        let last = try #require(ids.firstIndex(of: fills[fills.count - 1]))
        #expect(try #require(ids.firstIndex(of: "slot-below-fills")) < first)
        #expect(last < (try #require(ids.firstIndex(of: "water-ocean"))))
    }

    @Test func removesTheLandcoverFillsAndSourceWithoutLandcover() throws {
        let style = try bundled(dark: false, Self.inputs(landcover: nil))
        #expect(sources(style)["landcover"] == nil)
        #expect(layers(style).allSatisfy { $0["source"] as? String != "landcover" })
        #expect(ids(style).contains("land-forest"))
    }

    @Test func removesTheHillshadeAndTheTerrainSourceWithoutTerrain() throws {
        let style = try bundled(dark: false, Self.inputs(terrain: nil))
        #expect(sources(style)["terrain"] == nil)
        #expect(layers(style).allSatisfy { $0["source"] as? String != "terrain" })
        #expect(!ids(style).contains("hillshade"))
        #expect(ids(style).contains("background"))
    }

    @Test func keepsTheHillshadeWithTerrain() throws {
        #expect(try ids(bundled(dark: false, Self.inputs())).contains("hillshade"))
    }

    @Test func replacesGlyphsAndSprite() throws {
        let style = try bundled(dark: false, Self.inputs())
        #expect(style["glyphs"] as? String == "glyphs://{fontstack}/{range}")
        #expect(style["sprite"] as? String == "sprite://base")
    }

    @Test func coalescesOnlyTheExactNameExpressions() throws {
        let style = try assemble(Self.minimal, Self.inputs(language: "it"))
        let expected = #"["coalesce",["get","name_it"],["get","name"]]"#
        for id in ["label", "label-brace"] {
            let field = try (layer(style, id)["layout"] as? JSON)?["text-field"]
            #expect(json(field) == expected)
        }
        #expect((try layer(style, "label-other")["layout"] as? JSON)?["text-field"] as? String == "{ref}")
        #expect(json((try layer(style, "label-expr")["layout"] as? JSON)?["text-field"]) == #"["get","ref"]"#)
    }

    @Test func leavesNamesAloneWithoutALanguage() throws {
        let style = try assemble(Self.minimal, Self.inputs())
        #expect(json((try layer(style, "label")["layout"] as? JSON)?["text-field"]) == #"["get","name"]"#)
        #expect((try layer(style, "label-brace")["layout"] as? JSON)?["text-field"] as? String == "{name}")
    }

    @Test func showsOnlyThePointsOfInterestAsked() throws {
        let pois: Set = [
            PointOfInterest(key: "amenity", value: "fuel"), PointOfInterest(key: "amenity", value: "shelter"),
        ]
        let style = try assemble(Self.minimal, Self.inputs(pois: pois))
        let amenity = try layer(style, "poi-amenity")
        #expect((amenity["layout"] as? JSON)?["visibility"] as? String == "visible")
        #expect(json(amenity["filter"]) == #"["all",["has","amenity"],["in",["get","amenity"],["literal",["fuel","shelter"]]]]"#)
        let tourism = try layer(style, "poi-tourism")
        #expect((tourism["layout"] as? JSON)?["visibility"] as? String == "none")
        #expect(tourism["filter"] == nil)
    }

    @Test func buildsAFilterWhenThePointOfInterestLayerHadNone() throws {
        let style = try assemble(Self.minimal, Self.inputs(pois: [PointOfInterest(key: "tourism", value: "alpine_hut")]))
        #expect(json(try layer(style, "poi-tourism")["filter"]) == #"["in",["get","tourism"],["literal",["alpine_hut"]]]"#)
    }

    @Test(arguments: [false, true])
    func hidesEveryPointOfInterestLayerByDefault(dark: Bool) throws {
        let style = try bundled(dark: dark, Self.inputs(dark: dark))
        let poi = layers(style).filter { ($0["metadata"] as? JSON)?["maqs:poi-key"] != nil }
        #expect(!poi.isEmpty)
        #expect(poi.allSatisfy { ($0["layout"] as? JSON)?["visibility"] as? String == "none" })
    }

    @Test func worksOnAMinimalCustomStyle() throws {
        let style = try assemble(Self.minimal, Self.inputs(terrain: nil, overlays: Self.overlays(["v"])))
        #expect(ids(style).prefix(15) == [
            "background", "fill", "maqs-areas", "maqs-trails-v-casing", "maqs-trails-v-line", "maqs-trails-v-selected",
            "maqs-places-v-names", "maqs-trails-v-plate", "maqs-places-v-markers",
            "label", "label-brace", "label-other", "label-expr", "poi-amenity", "poi-tourism",
        ])
        #expect(ids(style).last == "maqs-moving")
    }

    /// Each base with the part of the `invalidStyle` reason that names the clash; the rest of the wording is not pinned.
    @Test(arguments: [
        (#"{"sources":{"basemap":{"type":"vector"}},"layers":[{"id":"maqs-x","type":"background"}]}"#,
         #"layer id "maqs-x""#),
        (#"{"sources":{"basemap":{"type":"vector"},"maqs-s":{"type":"vector"}},"layers":[]}"#, #"source id "maqs-s""#),
    ])
    func rejectsABaseWithMaqsIds(_ base: String, reason: String) throws {
        let error = try #require(throws: MapError.self) {
            try StyleAssembler.assemble(Data(base.utf8), Self.inputs())
        }
        guard case .invalidStyle(let given) = error else {
            Issue.record("not an invalid style: \(error)")
            return
        }
        #expect(given.contains(reason), "\(given)")
    }

    @Test func dropsASourceURLSoTheTemplateApplies() throws {
        let base = Data(
            """
            {"sources":{"basemap":{"type":"vector","url":"https://other.example/tiles.json"},
             "terrain":{"type":"raster-dem","url":"https://other.example/dem.json"}},"layers":[]}
            """.utf8)
        let style = try assemble(base, Self.inputs())
        for name in ["basemap", "terrain"] {
            let source = try #require(sources(style)[name] as? JSON)
            #expect(source["url"] == nil)
            #expect(source["tiles"] != nil)
        }
    }

    /// Each base with the part of the `invalidStyle` reason that says what is wrong with it.
    @Test(arguments: [
        ("not json", "not valid JSON"),
        ("[]", "style is not a JSON object"),
        (#"{"sources":{"basemap":{"type":"vector"}}}"#, #"no "layers" array"#),
        (#"{"layers":[]}"#, #"no "basemap" source"#),
        (#"{"sources":{"other":{"type":"vector"}},"layers":[]}"#, #"no "basemap" source"#),
        (#"{"sources":{"basemap":{"type":"raster"}},"layers":[]}"#, "not a vector source"),
        (#"{"sources":{"basemap":{"type":"vector"}},"layers":[{"id":"a","type":"background"},"x"]}"#,
         #"a "layers" element is not a JSON object"#),
        (#"{"sources":{"basemap":{"type":"vector"},"extra":3},"layers":[]}"#, #"source "extra" is not a JSON object"#),
    ])
    func rejectsUnusableBases(_ base: String, reason: String) throws {
        let error = try #require(throws: MapError.self) {
            try StyleAssembler.assemble(Data(base.utf8), Self.inputs())
        }
        guard case .invalidStyle(let given) = error else {
            Issue.record("not an invalid style: \(error)")
            return
        }
        #expect(given.contains(reason), "\(given)")
    }
}
