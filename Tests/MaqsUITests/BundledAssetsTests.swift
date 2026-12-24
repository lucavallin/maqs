import Foundation
import Testing

@testable import MaqsUI

@Suite struct BundledAssetsTests {
    static let stacks = ["noto_sans_regular", "noto_sans_bold"]
    static let ranges = ["0-255", "256-511", "512-767", "768-1023", "8192-8447"]

    private func styleObject(dark: Bool) throws -> Any {
        try JSONSerialization.jsonObject(with: BundledAssets.defaultStyle(dark: dark))
    }

    private func strings(in node: Any) -> [String] {
        if let text = node as? String { return [text] }
        if let list = node as? [Any] { return list.flatMap(strings(in:)) }
        if let object = node as? [String: Any] { return object.values.flatMap(strings(in:)) }
        return []
    }

    @Test(arguments: [false, true])
    func theDefaultStylesNameNoRemoteURL(dark: Bool) throws {
        let remote = try strings(in: styleObject(dark: dark))
            .filter { $0.hasPrefix("http://") || $0.hasPrefix("https://") }
        #expect(remote.isEmpty)
    }

    @Test(arguments: [false, true])
    func everyTextLayerUsesABundledFontStack(dark: Bool) throws {
        let style = try #require(styleObject(dark: dark) as? [String: Any])
        let layers = try #require(style["layers"] as? [[String: Any]])
        var textLayers = 0
        for layer in layers where layer["type"] as? String == "symbol" {
            let layout = layer["layout"] as? [String: Any] ?? [:]
            guard layout["text-field"] != nil else { continue }
            textLayers += 1
            let fonts = try #require(layout["text-font"] as? [String], "\(layer["id"] ?? "?")")
            #expect(fonts.count == 1 && Self.stacks.contains(fonts[0]), "\(layer["id"] ?? "?")")
        }
        #expect(textLayers > 0)
    }

    @Test(arguments: stacks)
    func everyGlyphRangeTheStylesCanAskForIsBundled(stack: String) {
        for range in Self.ranges {
            let file = BundledAssets.directory.appending(path: "glyphs/\(stack)/\(range).pbf")
            #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)), "\(stack)/\(range)")
        }
    }

    @Test func theGlyphAndSpriteURLsPointIntoTheBundle() throws {
        #expect(BundledAssets.glyphsTemplate.hasPrefix("file://"))
        #expect(BundledAssets.glyphsTemplate.hasSuffix("/glyphs/{fontstack}/{range}.pbf"))
        #expect(BundledAssets.spriteURL.hasPrefix("file://"))
        #expect(BundledAssets.spriteURL.hasSuffix("/sprite/base"))
        let sprite = try #require(URL(string: BundledAssets.spriteURL + ".json"))
        #expect(FileManager.default.fileExists(atPath: sprite.path(percentEncoded: false)))
    }

    @Test func theSpriteAndBothStylesLoadFromTheBundle() throws {
        for file in ["base.json", "base.png", "base@2x.json", "base@2x.png"] {
            let url = BundledAssets.directory.appending(path: "sprite/\(file)")
            #expect(try Data(contentsOf: url).count > 0, "\(file)")
        }
        let index = try #require(
            JSONSerialization.jsonObject(
                with: Data(contentsOf: BundledAssets.directory.appending(path: "sprite/base.json"))
            ) as? [String: Any]
        )
        #expect(!index.isEmpty)
        for dark in [false, true] {
            let style = try #require(styleObject(dark: dark) as? [String: Any])
            let metadata = try #require(style["metadata"] as? [String: Any])
            #expect(metadata["maqs:style"] as? String == (dark ? "default-dark" : "default-light"))
        }
    }

    @Test func aMissingBundledFileIsATypedErrorNamingTheFile() {
        #expect(throws: MapError.resourcesMissing("nope.json")) {
            try BundledAssets.data(at: "styles/nope.json")
        }
    }

    /// Every case's message says what went wrong, with its payload, and then what to do about it.
    @Test(arguments: [
        (MapError.invalidStyle("no layers"), "The map style is not valid: no layers.",
         "Check the style JSON the app passes in."),
        (.styleFailedToLoad, "The map style failed to load.",
         "Check the style JSON and that the sources it names are reachable, then try again."),
        (.basemapNotConfigured, "The map needs the basemap layer.",
         "Add .basemap to the layers of the MaqsConfiguration the app creates Maqs with."),
        (.resourcesMissing("x.json"), "The map resource x.json is missing from the app bundle.",
         "Rebuild the app and make sure the Maqs package resources are included."),
        (.tileCacheNotCleared,
         "The map's tile cache could not be cleared, so the map tiles seen earlier may still be on this device.",
         "Try again."),
        (.snapshotFailed, "The picture of the map could not be drawn.", "Try again while the app is open."),
        (.invalidSnapshotRequest, "The picture of the map cannot be drawn as asked.", "Check its size, scale and place."),
    ])
    func everyMapErrorSaysWhatWentWrongThenWhatToDo(error: MapError, wentWrong: String, whatToDo: String) {
        #expect(error.errorDescription == "\(wentWrong) \(whatToDo)")
    }
}
